import AppKit
import CuratorCore
import SwiftUI

struct PhotoGrid: View {
    @EnvironmentObject var library: LibraryModel
    @FocusState private var focused: Bool
    @State private var columns = 4
    private let spacing: CGFloat = Space.xs
    /// One horizontal inset for the tiles and the section headers (visual audit F13), so header text lines up with
    /// the tiles' edge.
    private let padding: CGFloat = Space.xl

    var body: some View {
        let sections = library.visibleSections
        GeometryReader { geo in
            ScrollViewReader { scroller in
                ScrollView {
                    if sections.isEmpty {
                        emptyState.frame(width: geo.size.width, height: geo.size.height)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                            ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                                SwiftUI.Section {
                                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: columns),
                                              spacing: spacing) {
                                        ForEach(section.photos) { photo in
                                            tile(photo)
                                        }
                                    }
                                    .padding(.horizontal, padding)
                                } header: {
                                    SectionHeader(section: section,
                                                  continuesDay: index > 0 && !section.day.isEmpty && sections[index - 1].day == section.day)
                                }
                            }
                        }
                    }
                }
                // M15 3A: edge to edge. The grid scrolls under the toolbar and under the floating selection bar; its
                // last row clears the floating layer, and the content softens into the bar zone as it passes under.
                // The floating layer grows by the selection bar while several photos are selected (it sits above the toast).
                .contentMargins(.bottom, sections.isEmpty ? 0 : JourneyLayout.contentClearance
                                + (library.selection.count > 1 ? Space.giant + Space.xxxl : 0), for: .scrollContent)
                .scrollEdgeEffectStyle(.soft, for: .bottom)
                .onChange(of: library.cursor) { _, _ in
                    guard let id = library.cursorId else { return }
                    withMotion(.quick) { scroller.scrollTo(id) }
                    library.quickLookFollowCursor()
                }
            }
            .onAppear { columns = columnCount(geo.size.width) }
            .onChange(of: geo.size.width) { _, w in columns = columnCount(w) }
            .onChange(of: library.tileSize) { _, _ in columns = columnCount(geo.size.width) }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        // The grid takes the keyboard when the window opens and after every sidebar choice,
        // so F, X, arrows and Space act on photos (as in Photos).
        .task(id: library.destination) {
            try? await Task.sleep(for: .milliseconds(120))
            focused = true
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            let dir: Direction = switch press.key {
            case .leftArrow: .left
            case .rightArrow: .right
            case .upArrow: .up
            default: .down
            }
            library.moveCursor(dir, columns: columns, extend: press.modifiers.contains(.shift))
            return .handled
        }
        .onKeyPress(.space) { library.toggleQuickLook(); return .handled }
        // Photo keys live here, not as menu shortcuts: menu shortcuts would also fire while
        // typing in the search field or a sheet. K keeps and X leaves out, the grid's form of the quick review's
        // → and ← (the arrows move the cursor here); Space is Quick Look; Esc closes Quick Look, then clears the
        // selection; ⌘Z undoes (M12e, #18; `gridKeyAction` in CuratorCore).
        .onKeyPress(phases: .down) { press in
            let key = press.characters.lowercased()
            if press.modifiers == .command && key == "a" { library.selectAll(); return .handled }
            guard press.modifiers.isEmpty || press.modifiers == .shift, let action = gridKeyAction(key) else { return .ignored }
            switch action {
            case .keep: library.keepTargets()
            case .leaveOut: library.leaveOutTargets()
            case .favourite: library.toggleFavourite()
            case .wallpaper: library.toggleWallpaper()
            }
            return .handled
        }
        // M15 3B: Return opens the cursor's photo in Quick Review with the zoom from its tile.
        // Down only and without modifiers: a held Return does not reopen it, and ⌘Return stays the path's primary.
        .onKeyPress(.return, phases: .down) { press in
            guard press.modifiers.isEmpty, let id = library.cursorId else { return .ignored }
            library.startReview(from: id)
            return .handled
        }
        .onKeyPress(.escape) {
            if library.quickLookURL != nil { library.quickLookURL = nil } else { library.clearSelection() }
            return .handled
        }
        // M15b (R2): no digit keys in the grid (digits pick frames in Survey); the focus override is in the
        // Inspector, under Advanced.
    }

    /// One tile. The tile itself gets plain values only (no `LibraryModel`), so it is re-evaluated when its own
    /// photo or state changes, not on every job-progress tick (audit F1). Clicks, the context menu and the
    /// VoiceOver actions are attached here and act on this tile's photo, never on the current selection (A2).
    func tile(_ photo: Photo) -> some View {
        let inAlbum = photo.goesToAlbumDespiteFocus
        return PhotoTile(photo: photo, selected: library.selection.contains(photo.id),
                         isCursor: library.cursorId == photo.id,
                         side: library.tileSize,
                         pending: library.isPending(photo),
                         dimmed: photo.rejected && library.destination != .leftOut,
                         lang: library.lang)
            .equatable()
            .frame(height: library.tileSize)
            .photoZoomSource(photo.id)
            // M15 3A: a small lift under the pointer (scale ≤ 1.02 and a soft shadow; under Reduce Motion the shadow only).
            .hoverLift(radius: PhotoTile.radius)
            .id(photo.id)
            .onTapGesture { tap(photo) }
            .contextMenu { TileMenu(photo: photo) }
            .accessibilityAction { library.click(photo, modifiers: []) }
            .accessibilityAction(named: Text(library.tr(inAlbum ? "leaveOut" : "keep"))) {
                library.offerUndo(inAlbum ? .leaveOut : .putBack, count: library.setInAlbum([photo.id], !inAlbum))
            }
            .accessibilityAction(named: Text(library.tr(photo.favorite ? "unfavourite" : "favourite"))) {
                library.mark([photo], ["favorite": .bool(!photo.favorite)], name: library.tr("favourite"))
            }
            .accessibilityAction(named: Text(library.tr("quickLook"))) {
                library.click(photo, modifiers: [])
                if library.quickLookURL == nil { library.toggleQuickLook() }
            }
    }

    func columnCount(_ width: CGFloat) -> Int {
        max(1, Int((width - 2 * padding + spacing) / (library.tileSize + spacing)))
    }

    func tap(_ photo: Photo) {
        focused = true
        library.click(photo, modifiers: NSEvent.modifierFlags)
        // M15 3B: a double-click opens the photo in Quick Review, growing out of its tile (Space stays Quick Look).
        if NSApp.currentEvent?.clickCount == 2 { library.startReview(from: photo.id) }
    }

    @ViewBuilder var emptyState: some View {
        if library.loading {
            LoadingTiles(side: library.tileSize, lang: library.lang)
        } else if library.trips.isEmpty {
            ContentUnavailableView {
                Label(library.tr("noTripsTitle"), systemImage: "photo.stack")
            } description: { Text(library.tr("noTripsText")) } actions: {
                Button(library.tr("newTrip")) { library.newAlbum() }.buttonStyle(.glassProminent).controlSize(.large)
            }
        } else if library.destination == .search {
            ContentUnavailableView.search(text: library.searchResult?.query ?? library.searchText)
        } else {
            ContentUnavailableView(library.tr("nothingHere"), systemImage: "photo.on.rectangle.angled",
                                   description: Text(library.tr("nothingHereText")))
        }
    }
}

struct SectionHeader: View {
    @EnvironmentObject var library: LibraryModel
    let section: PhotoSection
    var continuesDay = false           // another event of the same day: show only the event, smaller
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            if !continuesDay { Text(title).font(TypeRole.sectionTitle) }
            if let e = section.eventName, !e.isEmpty {
                Text(e).font(continuesDay ? TypeRole.cardTitle : .title3).foregroundStyle(continuesDay ? .primary : .secondary)
            }
            Spacer()
            Text(Strings.photos(section.photos.count, library.lang))
                .font(TypeRole.supporting).monospacedDigit().foregroundStyle(.secondary)
        }
        // F13: the same inset as the tiles (`PhotoGrid.padding`, Space.xl).
        .padding(.horizontal, Space.xl).padding(.top, continuesDay ? Space.m : Space.xl).padding(.bottom, Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        // No opaque band (F13): a pinned header fades the photos out under its text only while they scroll beneath
        // it, like a scroll edge; at rest it sits on the window background and nothing covers a photo.
        .background {
            Rectangle().fill(.background)
                .mask {
                    LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.6),
                                           .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .allowsHitTesting(false)
        }
        .accessibilityAddTraits(.isHeader)
    }
    var title: String {
        if !section.day.isEmpty { return formatDay(section.day, library.lang, style: .long) }
        if section.id == "results" { return library.tr("searchResults") }
        if section.title.isEmpty {
            return library.tr(library.sort == .place ? "noPlace" : library.sort == .quality ? "notRated" : "unknown")
        }
        return library.sort == .quality ? library.tr("tier_" + section.title) : section.title
    }
}

/// One photo in the grid. Plain values in, no `LibraryModel` (audit F1): a model change re-evaluates a tile only
/// when one of these values changes (`.equatable()` at the call site). Actions are attached by `PhotoGrid.tile`.
struct PhotoTile: View, Equatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let photo: Photo
    let selected: Bool
    let isCursor: Bool
    let side: CGFloat
    /// Not analysed yet while a job runs: a static light scrim (no per-tile animation).
    let pending: Bool
    /// Left out, shown outside the Left Out view: dimmed, with a minus badge so the state is not opacity-only.
    let dimmed: Bool
    let lang: Lang

    /// Corner radius of a grid tile, its selection ring and its hover shadow (continuous corners). Medium, not large:
    /// tiles start at 110 pt, where a 16 pt corner would eat the photo.
    static let radius = Radius.medium

    nonisolated static func == (a: PhotoTile, b: PhotoTile) -> Bool {
        a.photo == b.photo && a.selected == b.selected && a.isCursor == b.isCursor && a.side == b.side
            && a.pending == b.pending && a.dimmed == b.dimmed && a.lang == b.lang
    }

    var body: some View {
        Thumbnail(url: photo.fileURL, side: side)
            .opacity(dimmed ? 0.4 : 1)
            .overlay { if pending { Rectangle().fill(.white.opacity(0.12)).allowsHitTesting(false) } }
            .clipShape(.rect(cornerRadius: Self.radius, style: .continuous))
            .overlay(alignment: .topLeading) { badges.padding(Space.s) }
            .overlay(alignment: .topTrailing) {
                if photo.favorite {
                    Image(systemName: "heart.fill").foregroundStyle(.white).shadow(color: .black.opacity(0.5), radius: 3).padding(Space.m)
                        .motionTransition(.scale.combined(with: .opacity))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if photo.isVideo {
                    Label(duration, systemImage: "play.fill").font(.caption2.weight(.semibold)).labelStyle(.titleAndIcon)
                        .padding(.horizontal, Space.s).padding(.vertical, Space.xxs)
                        .background(.black.opacity(0.55), in: .capsule).foregroundStyle(.white).padding(Space.s)
                }
            }
            .overlay { ring }
            .animation(Motion.animation(.quick, reduceMotion: reduceMotion), value: photo.favorite)
            .animation(Motion.animation(.quick, reduceMotion: reduceMotion), value: selected)
            .contentShape(.rect)
            .accessibilityElement()
            .accessibilityLabel(accessibilityText)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    func tr(_ key: String) -> String { Strings.text(key, lang) }

    /// Selection: an accent ring with a thin light inner line, so it reads on dark and on bright photos alike; the
    /// keyboard cursor alone is a thinner ring. Continuous corners, concentric with the tile.
    @ViewBuilder var ring: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        if selected {
            shape.strokeBorder(Color.accentColor, lineWidth: 3)
                .overlay { shape.inset(by: 3).strokeBorder(.white.opacity(0.8), lineWidth: 1) }
                .allowsHitTesting(false)
                .transition(.opacity)
        } else if isCursor {
            shape.strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 2)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder var badges: some View {
        let auto = autoBadge(photo, lang)
        HStack(spacing: Space.xs) {
            // Left out (A20): a shape, not only the dimming.
            if dimmed {
                Image(systemName: "minus").font(.caption2.weight(.bold)).padding(Space.xs)
                    .background(.black.opacity(0.55), in: .circle).foregroundStyle(.white)
                    .help(tr("leftOut"))
            }
            if let tier = photo.focus?.tier, tier != "sharp", !photo.isVideo {
                Text(tr("tier_" + tier)).font(.caption2.weight(.semibold))
                    .padding(.horizontal, Space.s).padding(.vertical, Space.xxs)
                    .background(tier == "blurry" ? StatusColor.removedFill : StatusColor.look, in: .capsule)
                    .foregroundStyle(tier == "blurry" ? StatusColor.onRemoved : StatusColor.onLook)
                    .help(auto?.kind == .blurry ? auto?.reason ?? "" : "")
            }
            // Left out (or flagged) by the app itself, with the reason in the tooltip (M12e, #21). Blurry photos
            // already carry the tier badge above; it gets the reason as its tooltip.
            if let auto, auto.kind != .blurry {
                Label(auto.label, systemImage: auto.kind == .screenshot ? "camera.viewfinder" : "doc.text")
                    .labelStyle(.titleAndIcon)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, Space.s).padding(.vertical, Space.xxs)
                    .background(auto.kind == .screenshot ? StatusColor.removedFill : StatusColor.look, in: .capsule)
                    .foregroundStyle(auto.kind == .screenshot ? StatusColor.onRemoved : StatusColor.onLook)
                    .help(auto.reason)
            }
            if (photo.faces?.eyesClosed ?? 0) > 0 {
                Image(systemName: "eye.slash.fill").font(.caption2).padding(Space.xs)
                    .background(StatusColor.look, in: .circle).foregroundStyle(StatusColor.onLook)
                    .help(tr("eyesClosed"))
            }
            if photo.duplicate?.keeper == false {
                Image(systemName: "square.stack.3d.up.fill").font(.caption2).padding(Space.xs)
                    .background(.black.opacity(0.55), in: .circle).foregroundStyle(.white)
                    .help(tr("extraFrame"))
            }
        }
    }

    var duration: String {
        guard let d = photo.duration else { return "" }
        return String(format: "%d:%02d", Int(d) / 60, Int(d.rounded()) % 60)
    }

    /// File, time, owner and every status the badges show (CuratorCore, tested), so colour is not the only cue.
    var accessibilityText: String {
        let base = gridTileAccessibilityLabel(photo, lang)
        guard let auto = autoBadge(photo, lang) else { return base }
        return base + ", " + auto.reason
    }
}

struct TileMenu: View {
    @EnvironmentObject var library: LibraryModel
    let photo: Photo
    var body: some View {
        Button(library.tr(photo.favorite ? "unfavourite" : "favourite")) { ensure(); library.toggleFavourite() }
        Button(library.tr(photo.rejected ? "keep" : "leaveOut")) { ensure(); library.toggleLeaveOut() }
        Divider()
        Button(library.tr("quickLook")) { ensure(); library.toggleQuickLook() }
        Button(library.tr("reviewFromHere")) { library.startReview(from: photo.id) }
        Button(library.tr("showInFinder")) { NSWorkspace.shared.activateFileViewerSelecting([photo.fileURL]) }
    }
    /// A right-click on a photo outside the selection acts on that photo only.
    func ensure() { if !library.selection.contains(photo.id) { library.click(photo, modifiers: []) } }
}
