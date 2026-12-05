import AppKit
import CuratorCore
import SwiftUI

// M15 package 3B, signature 1: a grid tile grows into Quick Review and shrinks back into its tile on close.
//
// How it works (no matchedGeometryEffect: Quick Review is an overlay on the whole window while the tiles live in the
// split view's detail column, so both ends are measured in the window's `.global` space instead):
// 1. Every visible grid tile reports its frame into `PhotoZoomRegistry` (`.photoZoomSource(id)`, a plain lock-guarded
//    dictionary, never published, so scrolling re-renders nothing).
// 2. `LibraryModel.startReview(from:)` reads the tile's frame into `zoomSourceRect` and opens the review on it.
// 3. Quick Review measures its stage, and once it knows where the photo will sit it starts a `ZoomFlight`; the real
//    photo stays hidden until the flight lands, then the flight fades out over it (hand-off).
// 4. Closing on a photo whose tile is on screen flies the other way; the review itself only fades.
// `PhotoZoomLayer` (an overlay on the window, above the review) draws the flight. It never takes clicks or keys, and
// the model clears the flight after `PhotoZoom.flightSeconds` whether or not the layer is on screen, so no photo can
// stay hidden. Reduce Motion: no flight at all, the review cross-fades.

enum PhotoZoom {
    /// The flight itself (the `arrive` / `settle` curve is logically done by then); the fade-out of the flying copy
    /// follows (`fade`, 0.2 s), so the whole moment stays within 0.6 s.
    static let flightSeconds = 0.5      // M15e: the length of `settle`, so the copy lands before the hand-off

    /// Where a photo of this aspect ratio sits when it is fitted into `frame`, centred (as `ZoomablePhoto` draws it).
    static func fitted(ratio: Double, in frame: CGRect) -> CGRect {
        let s = ZoomMath.fit(ratio: ratio, in: ZoomSize(width: Double(frame.width), height: Double(frame.height)))
        let w = CGFloat(s.width), h = CGFloat(s.height)
        return CGRect(x: frame.midX - w / 2, y: frame.midY - h / 2, width: w, height: h)
    }

    /// A frame worth flying from or to: not empty and at least partly inside `bounds`.
    static func usable(_ rect: CGRect, in bounds: CGRect) -> Bool {
        rect.width > 1 && rect.height > 1 && bounds.width > 1 && rect.intersects(bounds)
    }
}

/// The last known window frame of every grid tile on screen. Not observable on purpose: tiles write into it while the
/// grid scrolls, and only `startReview(from:)` and Quick Review's close read it.
final class PhotoZoomRegistry: @unchecked Sendable {
    static let shared = PhotoZoomRegistry()
    private let lock = NSLock()
    private var frames: [Int: CGRect] = [:]

    func set(_ rect: CGRect?, for id: Int) {
        lock.lock()
        frames[id] = rect
        lock.unlock()
    }

    func frame(for id: Int) -> CGRect? {
        lock.lock()
        defer { lock.unlock() }
        return frames[id]
    }
}

extension View {
    /// Reports this grid tile's window frame for the zoom into Quick Review (and back). Cheap: one dictionary write
    /// when the frame changes, nothing published.
    func photoZoomSource(_ id: Int) -> some View {
        onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .global)
        } action: { rect in
            PhotoZoomRegistry.shared.set(rect, for: id)
        }
        .onDisappear { PhotoZoomRegistry.shared.set(nil, for: id) }
    }
}

/// One photo flying between a grid tile and the Quick Review stage (frames in the window's `.global` space).
struct ZoomFlight: Identifiable, Equatable {
    enum Kind { case open, close }
    let id = UUID()
    let photoId: Int
    let image: NSImage
    let from: CGRect
    let to: CGRect
    let kind: Kind

    static func == (a: ZoomFlight, b: ZoomFlight) -> Bool { a.id == b.id }
}

/// Draws the current `ZoomFlight` above everything in the window. Put it as the last overlay of the main window.
/// Never hit-testable, hidden from VoiceOver (the review announces itself).
struct PhotoZoomLayer: View {
    @EnvironmentObject var library: LibraryModel

    var body: some View {
        GeometryReader { g in
            let origin = g.frame(in: .global).origin
            ZStack(alignment: .topLeading) {
                if let f = library.zoomFlight {
                    ZoomFlightView(flight: f, origin: origin)
                        .id(f.id)
                        .transition(.opacity)
                }
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The flying copy: the tile's crop (aspect fill) opening up into the whole photo, or closing back into the tile.
private struct ZoomFlightView: View {
    let flight: ZoomFlight
    /// The layer's own origin in `.global`, to turn the flight's window frames into layer coordinates.
    let origin: CGPoint
    @State private var landed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let r = landed ? flight.to : flight.from
        // Grid tiles have small corners, the stage photo medium ones.
        let atStage = landed == (flight.kind == .open)
        Image(nsImage: flight.image)
            .resizable()
            .scaledToFill()
            .frame(width: r.width, height: r.height)
            .clipShape(.rect(cornerRadius: atStage ? Radius.medium : Radius.small))
            .shadow(color: .black.opacity(0.28), radius: Space.l, y: Space.s)
            .position(x: r.midX - origin.x, y: r.midY - origin.y)
            .onAppear {
                // Open: the `arrive` spring (a little life as it lands). Close: `settle`, no bounce into the tile.
                // M15e: no overshoot on landing (a bounce right before the hand-off read as a jump).
                withMotion(.settle, reduceMotion: reduceMotion) { landed = true }
            }
    }
}

/// A photo leaving the Quick Review stage after a decision (signature 5): kept photos lift up and to the right,
/// left-out ones sink and lose their colour, skipped ones just fade. Drawn over the next photo, which arrives
/// underneath at once (0.98 → 1), so the next key press never waits for this. Never hit-testable.
struct DecisionGhost: View {
    let image: NSImage
    let ratio: Double
    let action: ReviewAction
    @State private var gone = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .aspectRatio(CGFloat(ratio), contentMode: .fit)
            .clipShape(.rect(cornerRadius: Radius.medium))
            .saturation(gone && action == .leaveOut ? 0.2 : 1)
            .scaleEffect(gone ? endScale : 1)
            .offset(gone ? endOffset : .zero)
            .opacity(gone ? 0 : 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                // Reduce Motion: `withMotion` turns every token into the short cross-fade, and the offsets are zero.
                withMotion(action == .leaveOut ? .drop : .stack, reduceMotion: reduceMotion) { gone = true }
            }
    }

    var endOffset: CGSize {
        guard !reduceMotion else { return .zero }
        switch action {
        case .keep: return CGSize(width: Space.huge, height: -Space.xxl)
        case .leaveOut: return CGSize(width: 0, height: Space.huge)
        case .skip: return .zero
        }
    }

    var endScale: CGFloat {
        guard !reduceMotion else { return 1 }
        switch action {
        case .keep: return 1.02
        case .leaveOut: return 0.97
        case .skip: return 0.99
        }
    }
}
