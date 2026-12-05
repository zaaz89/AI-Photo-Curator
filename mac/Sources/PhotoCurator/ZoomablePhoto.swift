import AppKit
import CuratorCore
import ImageIO
import SwiftUI

// M12d (UX audit #12, #19): real 100% zoom from the original. Z toggles between the whole photo and 100%
// (one image pixel on one screen pixel), centred on the main face; drag to look around. R6: where the owner
// passes `onZoomChange` (the quick review), a pinch zooms freely (whole photo up to twice 100%) and a double-click
// toggles the whole photo / 100% on the clicked point. Only the photo on
// screen is decoded at full size, off the main thread; until it is ready the 2048 px thumbnail is shown
// enlarged with a spinner, and if the original can't be decoded that thumbnail stays (with a note).

/// A decoded original, handed from the decoding task to the view (CGImage is immutable).
final class DecodedOriginal: @unchecked Sendable {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}

enum OriginalImage {
    /// The whole original at full resolution with its orientation applied, or nil if ImageIO can't decode it.
    /// Read only: ImageIO opens the file for reading; nothing is written or cached on disk.
    static func load(_ url: URL) async -> DecodedOriginal? {
        await Task.detached(priority: .userInitiated) { () -> DecodedOriginal? in
            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
            let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            let side = max(width, height)
            guard side > 0 else { return nil }
            // A "thumbnail" as large as the image: the one ImageIO call that decodes RAW and HEIC alike and
            // applies the EXIF orientation.
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceShouldCacheImmediately: true,
                                            kCGImageSourceThumbnailMaxPixelSize: side]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return DecodedOriginal(image)
        }.value
    }
}

/// A photo that fits its space, or shows at 100% when `zoomed`. `centre` (unit coordinates) is what is in the
/// middle when zoomed; the compare view passes the same binding to both panes, so zoom and pan stay in sync.
struct ZoomablePhoto: View {
    @EnvironmentObject var library: LibraryModel
    let url: URL
    /// Width / height from the engine (replaced by the original's once decoded).
    let ratio: Double
    /// The original's width in pixels from the engine, for the 100% size before the original is decoded.
    let pixelWidth: Int?
    let zoomed: Bool
    @Binding var centre: ZoomPoint
    /// Pinch and double-click ask the owner to change `zoomed` through this; nil (Survey) keeps Z-only zoom, so
    /// the owner's own clicks on the photo are not delayed by a double-click recogniser.
    var onZoomChange: (@MainActor (Bool) -> Void)? = nil
    @Environment(\.displayScale) private var displayScale
    @State private var original: DecodedOriginal?
    @State private var loading = false
    @State private var failed = false
    @State private var dragStart: ZoomPoint?
    /// A pinched scale (relative to the whole photo) that wins over `zoomed`; nil: the whole photo or 100%.
    @State private var freeScale: Double?
    /// The live pinch while the fingers move (1 otherwise).
    @State private var pinch: Double = 1
    /// Set while a pinch tells the owner it is zoomed, so that `zoomed` turning true keeps the pinched scale.
    @State private var keepPinchedScale = false

    var interactive: Bool { onZoomChange != nil }
    /// Larger than the whole photo: by Z, double-click or a pinch.
    var magnified: Bool { zoomed || freeScale != nil }

    var body: some View {
        GeometryReader { g in
            let view = ZoomSize(width: Double(g.size.width), height: Double(g.size.height))
            let fitted = ZoomMath.fit(ratio: shownRatio, in: view)
            // Before the original is ready: the engine's width; without that the thumbnail's 2048 px.
            let pixels = original.map { Double($0.image.width) } ?? Double(pixelWidth ?? 2048)
            let actual = ZoomMath.actualPixelsFactor(pixelWidth: pixels, fittedWidth: fitted.width,
                                                     displayScale: Double(displayScale))
            let factor = Self.clampScale((freeScale ?? (zoomed ? actual : 1)) * pinch, actual: actual)
            let content = ZoomSize(width: fitted.width * factor, height: fitted.height * factor)
            let enlarged = factor > 1.001
            let offset = enlarged ? ZoomMath.offset(centre: centre, content: content, view: view) : ZoomSize(width: 0, height: 0)
            ZStack {
                Thumbnail(url: url, side: 2048, fill: false)
                if magnified, let original {
                    Image(decorative: original.image, scale: 1).resizable().interpolation(.high)
                }
            }
            .frame(width: CGFloat(content.width), height: CGFloat(content.height))
            .clipShape(.rect(cornerRadius: enlarged ? 0 : Radius.medium))
            .offset(x: CGFloat(offset.width), y: CGFloat(offset.height))
            .frame(width: g.size.width, height: g.size.height)
            .clipped()
            .contentShape(.rect)
            .gesture(drag(content: content, view: view), including: enlarged ? .all : .subviews)
            .simultaneousGesture(magnify(actual: actual), including: interactive ? .all : .subviews)
            .simultaneousGesture(doubleClick(content: content, view: view), including: interactive ? .all : .subviews)
            .motionAnimation(.quick, value: zoomed)
            .motionAnimation(.quick, value: freeScale)
        }
        .overlay {
            if magnified && loading {
                HStack(spacing: Space.m) {
                    ProgressView().controlSize(.small)
                    Text(library.tr("zoomLoading")).font(TypeRole.caption)
                }
                .padding(.horizontal, Space.l).padding(.vertical, Space.s)
                .background(.ultraThinMaterial, in: .capsule)
                .accessibilityElement(children: .combine)
            }
        }
        .overlay(alignment: .bottom) {
            if magnified && failed {
                Text(library.tr("zoomFallback")).font(TypeRole.caption)
                    .padding(.horizontal, Space.l).padding(.vertical, Space.s)
                    .background(.ultraThinMaterial, in: .capsule)
                    .padding(.bottom, Space.l)
            }
        }
        .task(id: magnified) { await loadOriginal() }
        // Z (or the owner resetting the zoom) goes back to the two fixed levels.
        .onChange(of: zoomed) { _, _ in
            if keepPinchedScale { keepPinchedScale = false } else { freeScale = nil }
        }
    }

    /// Never smaller than the whole photo, never larger than twice 100% (or twice the whole photo for small ones).
    static func clampScale(_ scale: Double, actual: Double) -> Double {
        min(max(scale, 1), max(2, actual * 2))
    }

    /// Pinch (R6): follows the fingers live, then keeps the scale; pinching back to the whole photo ends the zoom.
    func magnify(actual: Double) -> some Gesture {
        MagnifyGesture()
            .onChanged { v in
                if !magnified && pinch == 1 { centre = .centre }
                pinch = Double(v.magnification)
            }
            .onEnded { v in
                let scale = Self.clampScale((freeScale ?? (zoomed ? actual : 1)) * Double(v.magnification), actual: actual)
                pinch = 1
                if scale <= 1.02 {
                    freeScale = nil
                    if zoomed { onZoomChange?(false) }
                } else {
                    freeScale = scale
                    // The owner (Esc, Z, VoiceOver value) must know the photo is enlarged.
                    if !zoomed, let onZoomChange {
                        keepPinchedScale = true
                        onZoomChange(true)
                    }
                }
            }
    }

    /// Double-click (R6): 100% on the clicked point, or back to the whole photo.
    func doubleClick(content: ZoomSize, view: ZoomSize) -> some Gesture {
        SpatialTapGesture(count: 2)
            .onEnded { v in
                if magnified {
                    freeScale = nil
                    onZoomChange?(false)
                } else {
                    // The fitted photo is centred in the view: the click in its unit coordinates.
                    let left = (view.width - content.width) / 2, top = (view.height - content.height) / 2
                    let x = (Double(v.location.x) - left) / max(content.width, 1)
                    let y = (Double(v.location.y) - top) / max(content.height, 1)
                    centre = ZoomPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
                    onZoomChange?(true)
                }
            }
    }

    var shownRatio: Double {
        guard let o = original, o.image.height > 0 else { return ratio }
        return Double(o.image.width) / Double(o.image.height)
    }

    func drag(content: ZoomSize, view: ZoomSize) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { v in
                let start = dragStart ?? ZoomMath.clamp(centre, content: content, view: view)
                if dragStart == nil { dragStart = start }
                centre = ZoomMath.pan(start, by: ZoomSize(width: Double(v.translation.width), height: Double(v.translation.height)),
                                      content: content, view: view)
            }
            .onEnded { _ in dragStart = nil }
    }

    func loadOriginal() async {
        guard magnified, original == nil, !failed, !loading else { return }
        loading = true
        let decoded = await OriginalImage.load(url)
        // Kept even if the zoom was turned off meanwhile: the next Z on this photo is instant.
        original = decoded
        failed = decoded == nil
        loading = false
    }
}
