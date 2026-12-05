import CuratorCore
import QuickLook
import SwiftUI

struct MainWindow: View {
    @EnvironmentObject var library: LibraryModel
    @Environment(\.openWindow) private var openWindow
    @State private var showInspector = true
    @State private var newEvent = false
    @State private var firstRunNewAlbum = false
    /// The album's folders in a sheet (Folders in the path's primary bar, once the analysis has started).
    @State private var showFolders = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        NavigationSplitView {
            AlbumSidebar()
                .navigationSplitViewColumnWidth(min: 230, ideal: 260, max: 340)
        } detail: {
            DetailPage()
                .id(pageKey)
                .transition(.opacity)
                // A page change cross-fades (no spring, so nothing else changed with it bounces).
                .motionAnimation(.fade, value: pageKey)
                .navigationTitle(title)
                .navigationSubtitle(subtitle)
                .toolbar { toolbar }
                .searchable(text: $library.searchText, placement: .toolbar, prompt: library.tr("searchPrompt"))
                .searchFocused($searchFocused)
                .onSubmit(of: .search) { library.runSearch() }
                .onChange(of: library.searchFocusRequest) { _, _ in searchFocused = true }
                // M15 3A: the one floating glass layer (undo toast, selection bar, the path's primary bar) over the
                // detail column only, never over the inspector (no glass on glass). Pages scroll under it.
                .overlay(alignment: .bottom) {
                    FloatingControls(newEvent: $newEvent, showFolders: $showFolders)
                }
                .inspector(isPresented: Binding(get: { showInspector && !library.destination.isPage && !library.trips.isEmpty },
                                                set: { showInspector = $0 })) {
                    InspectorView().inspectorColumnWidth(min: 260, ideal: 300, max: 380)
                }
                // F8: the animations sit on the overlays they belong to, not on the whole page, so a grid or
                // inspector change in the same transaction does not spring along.
                .overlay(alignment: .top) {
                    VStack(spacing: Space.m) {
                        ErrorBannerHost()
                        MessageBanner()
                    }
                    .motionAnimation(.arrive, value: library.errorBanner)
                }
                .sheet(isPresented: $newEvent) { NewEventSheet() }
                .sheet(isPresented: $showFolders) { FoldersSheet() }
                .onChange(of: library.shownTrip) { _, _ in showFolders = false }
                // A6: the clock questions open over the path (never on a page without the rail and the primary).
                .sheet(isPresented: $library.clocksSheet) { ClocksSheet() }
                .quickLookPreview($library.quickLookURL, in: library.quickLookItems)
        }
        // Under the quick review nothing else takes keys or clicks (a hidden page would act on its own photos).
        .disabled(library.reviewFilter != nil)
        .overlay {
            // Quick Review arrives from slightly smaller (0.96) and fades in, `arrive` motion; a plain cross-fade
            // under Reduce Motion. Only this overlay animates, not the window behind it (F8).
            ZStack {
                if let f = library.reviewFilter {
                    QuickReviewView(filter: f)
                        // From a grid tile the photo itself flies (PhotoZoomLayer), so the review only fades.
                        .motionTransition(library.reviewOpenedFrom == nil
                                          ? AnyTransition.scale(scale: 0.96).combined(with: .opacity) : AnyTransition.opacity)
                }
            }
            .motionAnimation(.arrive, value: library.reviewFilter != nil)
        }
        // M15 3B: the photo flying between a grid tile and Quick Review, above everything, never hit-testable.
        .overlay { PhotoZoomLayer() }
        // M12f: a light haptic on keep / leave out / compare pick (Force Touch trackpads; nothing elsewhere).
        .sensoryFeedback(trigger: library.decisionPulse) { _, new in new.tick == 0 ? nil : new.kind.sensory }
        // M12f first run: once, skippable; "Create an Album" makes a new album after this sheet has closed.
        .sheet(isPresented: Binding(get: { library.firstRunPage != nil }, set: { if !$0 { library.firstRunPage = nil } }),
               onDismiss: firstRunClosed) {
            FirstRunView(wantsNewAlbum: $firstRunNewAlbum)
        }
        .removeAlbumConfirmation()
        // A4: VoiceOver hears each analysis phase once and the end of the analysis.
        .analysisAnnouncements()
        .onAppear {
            if FirstRun.shouldShow(seen: UserDefaults.standard.bool(forKey: FirstRun.seenKey)) { library.firstRunPage = .what }
        }
    }

    func firstRunClosed() {
        UserDefaults.standard.set(true, forKey: FirstRun.seenKey)
        if firstRunNewAlbum {
            firstRunNewAlbum = false
            library.newAlbum()
        }
    }

    /// Which page shows (grid destinations share one, so the grid keeps its state).
    var pageKey: String {
        if library.trips.isEmpty { return "empty" }
        switch library.destination {
        case .journey: return "journey"
        case .moments: return "moments"
        case .chapters: return "chapters"
        case .people: return "people"
        case .settings: return "settings"
        default: return "grid"
        }
    }

    @ToolbarContentBuilder var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) { ActivityPill() }
        if !library.trips.isEmpty {
            ToolbarItem { AlbumViewMenu() }
        }
        if !library.destination.isPage { gridTools }
        ToolbarItem {
            Button { library.startReview() } label: { Label(library.tr("quickReview"), systemImage: "rectangle.stack.badge.play") }
                .help(library.tr("quickReviewHelp"))
                .disabled(library.photos.isEmpty)
        }
        if !library.destination.isPage {
            ToolbarItem {
                Button { showInspector.toggle() } label: { Label(library.tr("inspector"), systemImage: "sidebar.right") }
                    .help(library.tr("inspector"))
            }
        }
    }

    @ToolbarContentBuilder var gridTools: some ToolbarContent {
        ToolbarItem {
            Menu {
                Picker(library.tr("sort"), selection: $library.sort) {
                    ForEach(PhotoSort.allCases, id: \.self) { Text(library.tr("sort_" + $0.rawValue)).tag($0) }
                }
                .pickerStyle(.inline)
            } label: { Label(library.tr("viewOptions"), systemImage: "line.3.horizontal.decrease") }
            .help(library.tr("viewOptions"))
        }
        ToolbarItem {
            Slider(value: $library.tileSize, in: 110...340)
                .frame(width: 110)
                .help(library.tr("thumbSize"))
                .accessibilityLabel(library.tr("thumbSize"))
        }
        ToolbarSpacer(.fixed)
        if library.destination == .blurry {
            ToolbarItem {
                Button(library.tr("leaveOutAllBlurry"), systemImage: "eye.slash") { library.leaveOutAllBlurry() }
            }
        }
    }

    var title: String {
        if library.trips.isEmpty { return "Photo Curator" }
        switch library.destination {
        case .journey: return library.albumName
        case .moments: return library.tr("viewMoments")
        case .chapters: return library.tr("viewChapters")
        case .people: return library.tr("step_photos")
        case .settings: return library.tr("settings")
        case .blurry: return library.tr("blurryNav")
        case .all: return library.tr("allPhotos")
        case .favourites: return library.tr("favourites")
        case .leftOut: return library.tr("leftOut")
        case .videos: return library.tr("videos")
        case .day(let d): return formatDay(d, library.lang, style: .long)
        case .search: return "“\(library.searchResult?.query ?? library.searchText)”"
        }
    }
    var subtitle: String {
        if library.trips.isEmpty { return "" }
        switch library.destination {
        case .journey:
            // A3: the album's facts (dates, places), never a second status or progress readout.
            let facts = albumSubtitle(library)
            if !facts.isEmpty { return facts }
            return library.photos.isEmpty ? "" : Strings.photos(library.photos.count, library.lang)
        case .settings: return library.tr("settingsSubtitle")
        case .moments, .chapters, .people: return library.albumName
        default:
            var s = library.albumName + " · " + Strings.photos(library.flat.count, library.lang)
            if library.destination == .search, let en = library.searchResult?.english, !en.isEmpty {
                s += " · " + library.tr("alsoAs") + " “\(en)”"
            }
            return s
        }
    }
}

/// The window's one floating glass layer (M15 3A; visual audit F9, F10, hero 5). The undo toast, the selection bar
/// and the path's primary bar float over the page in ONE `GlassEffectContainer` with glass ids, so their glass
/// materialises out of and merges back into each other instead of stacking separate shapes. Inset from the window's
/// edges and centred; the page scrolls underneath (it pads its content by `JourneyLayout.contentClearance`).
/// Over the dark Sorting Stage the layer takes the dark appearance, like the stage itself. The animations sit here,
/// on the layer (F8), not on the page.
struct FloatingControls: View {
    @EnvironmentObject var library: LibraryModel
    @Environment(\.colorScheme) private var colorScheme
    @Binding var newEvent: Bool
    @Binding var showFolders: Bool
    @Namespace private var glass

    var body: some View {
        let selecting = library.selection.count > 1
        let journey: AlbumJourney? = library.destination == .journey && !library.trips.isEmpty ? library.journey : nil
        let shown = journey?.shown(library.station)
        let overStage = shown == .analysis && (journey?.input.folders ?? 0) > 0 && journey?.input.started == true
        GlassEffectContainer(spacing: Space.m) {
            VStack(spacing: Space.m) {
                UndoToast(glass: glass)
                if selecting {
                    SelectionBar(newEvent: $newEvent, glass: glass)
                        .motionTransition(.move(edge: .bottom).combined(with: .opacity))
                }
                if let journey, let shown {
                    JourneyPrimaryBar(journey: journey, shown: shown, showFolders: $showFolders, glass: glass)
                        .motionTransition(.opacity)
                }
            }
            .padding(.horizontal, JourneyLayout.barMargin)
            .padding(.bottom, JourneyLayout.barMargin)
        }
        .environment(\.colorScheme, overStage ? .dark : colorScheme)
        .motionAnimation(.arrive, value: selecting)
        .motionAnimation(.arrive, value: library.undoToast)
        .motionAnimation(.fade, value: journey == nil)
    }
}

/// The toolbar's View menu (M14a): the album's secondary views, which are views of one album, not steps.
struct AlbumViewMenu: View {
    @EnvironmentObject var library: LibraryModel

    var body: some View {
        Menu {
            Button { library.open(station: nil) } label: { Label(library.tr("viewPath"), systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
            Divider()
            Section(library.tr("viewPhotos")) {
                item(.all, library.tr("allPhotos"), "photo.on.rectangle")
                item(.favourites, library.tr("favourites"), "heart")
                item(.videos, library.tr("videos"), "video")
                if library.count(.blurry) > 0 { item(.blurry, library.tr("blurryNav"), "camera.aperture") }
                item(.leftOut, library.tr("leftOut"), "eye.slash")
                if library.searchResult != nil { item(.search, library.tr("searchResults"), "magnifyingglass") }
            }
            if !library.days.isEmpty {
                Menu(library.tr("days")) {
                    ForEach(library.days, id: \.self) { d in
                        Button(formatDay(d, library.lang, style: .short) + "  ·  \(library.count(.day(d)))") { library.destination = .day(d) }
                    }
                }
            }
            Divider()
            Section(library.tr("viewDetails")) {
                item(.moments, library.tr("viewMoments"), "square.stack.3d.up")
                item(.chapters, library.tr("viewChapters"), "book.pages")
                item(.people, library.tr("step_photos"), "person.2")
            }
        } label: {
            Label(library.tr("viewMenu"), systemImage: "rectangle.3.group")
        }
        .help(library.tr("viewMenuHelp"))
    }

    func item(_ d: Destination, _ title: String, _ symbol: String) -> some View {
        Button {
            library.reviewFilter = nil
            library.destination = d
        } label: {
            if library.destination == d { Label(title, systemImage: "checkmark") } else { Label(title, systemImage: symbol) }
        }
    }
}

// MARK: sidebar (M14a): albums only

/// The sidebar is the list of albums, nothing else: a cover, the name and one status line each, with a small
/// ring while it is being sorted. "+ New Album" on top; Rename, Add Folder…, Show in album, Remove Album… in the
/// context menu; ⌫ removes the selected album (after a confirmation).
struct AlbumSidebar: View {
    @EnvironmentObject var library: LibraryModel
    @State private var renaming: Trip?
    @State private var newName = ""

    var body: some View {
        List(selection: Binding(get: { library.tripId }, set: { id in
            guard let id, id != library.tripId else { return }
            library.reviewFilter = nil
            library.tripId = id                       // opens the album on its path
        })) {
            ForEach(library.trips) { t in
                AlbumRow(trip: t)
                    .tag(t.id)
                    // A click on the open album goes back to its path (from a grid or a secondary view).
                    .simultaneousGesture(TapGesture().onEnded {
                        if t.id == library.tripId && library.destination != .journey { library.open(station: nil) }
                    })
                    .motionTransition(.move(edge: .top).combined(with: .opacity))
                    .contextMenu { menu(t) }
            }
        }
        .onDeleteCommand { if let id = library.tripId { library.removeAlbumRequest = id } }
        .safeAreaInset(edge: .top) {
            Button { library.newAlbum() } label: {
                Label(library.tr("newAlbumButton"), systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)                    // no glass inside the sidebar (it is glass already)
            .controlSize(.large)
            .padding(.horizontal, Space.l).padding(.bottom, Space.s)
            .help(library.tr("newAlbumButton") + "  (⌘N)")
        }
        .safeAreaInset(edge: .bottom) {
            Button { library.reviewFilter = nil; library.destination = .settings } label: {
                Label(library.tr("settings"), systemImage: "gearshape").frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .foregroundStyle(library.destination == .settings ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .font(TypeRole.supporting)
            .help(library.tr("settings") + "  (⌘,)")
            .padding(Space.l)
        }
        .overlay {
            if library.trips.isEmpty {
                Text(library.tr("sidebarEmpty")).font(TypeRole.supporting).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).padding(Space.xl)
            }
        }
        .alert(library.tr("renameAlbum"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(library.tr("albumNamePrompt"), text: $newName)
            Button(library.tr("rename")) { if let t = renaming { library.renameAlbum(newName, trip: t.id) }; renaming = nil }
                .keyboardShortcut(.defaultAction)
            Button(library.tr("cancel"), role: .cancel) { renaming = nil }
        }
    }

    @ViewBuilder func menu(_ t: Trip) -> some View {
        Button(library.tr("rename") + "…") { newName = t.name; renaming = t }
        Button(library.tr("addFolderMenu")) { library.chooseFolders(trip: t.id) }
        Menu(library.tr("showInAlbum")) {
            Button(library.tr("allPhotos")) { show(t, .all) }
            Button(library.tr("leftOut")) { show(t, .leftOut) }
        }
        Divider()
        Button(library.tr("removeAlbumMenu"), role: .destructive) { library.removeAlbumRequest = t.id }
            .disabled(library.job.running && library.job.collection == t.id)
    }

    func show(_ t: Trip, _ d: Destination) {
        library.reviewFilter = nil
        if library.tripId != t.id { library.tripId = t.id }
        library.destination = d
    }
}

/// One album in the sidebar: cover, name, status ("Sorting · day 3 of 7", "6 questions", "Exported").
struct AlbumRow: View {
    @EnvironmentObject var library: LibraryModel
    let trip: Trip

    var body: some View {
        let journey = library.journeyOf(trip)
        let status = library.statusLine(for: trip)
        HStack(spacing: Space.m) {
            cover
                .frame(width: 34, height: 34)
                .clipShape(.rect(cornerRadius: Radius.small))
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(trip.name).font(TypeRole.body.weight(.medium)).lineLimit(1)
                // Prose, not a number: a cross-fade, not rolling letters (F14).
                Text(status).font(TypeRole.caption).foregroundStyle(statusStyle(journey)).lineLimit(1)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 0)
            if let p = journey?.ringProgress {
                ProgressRing(progress: p).frame(width: 16, height: 16)
                    .motionTransition(.scale.combined(with: .opacity))
            } else if journey?.isDone == true {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(StatusColor.kept).font(TypeRole.caption)
            }
        }
        .padding(.vertical, Space.xxs)
        .motionAnimation(.fade, value: status)
        .motionAnimation(.quick, value: journey?.ringProgress == nil)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(trip.name + ", " + status)
    }

    @ViewBuilder var cover: some View {
        if let url = library.coverURL(for: trip) {
            Thumbnail(url: url, side: 160)
        } else {
            ZStack {
                Rectangle().fill(.fill.tertiary)
                Image(systemName: "photo.on.rectangle.angled").foregroundStyle(.secondary).font(TypeRole.caption)
            }
        }
    }

    func statusStyle(_ j: AlbumJourney?) -> AnyShapeStyle {
        if case .answer? = j?.action { return AnyShapeStyle(StatusColor.lookText) }
        if case .retry? = j?.action { return AnyShapeStyle(StatusColor.removed) }
        return AnyShapeStyle(.secondary)
    }
}

/// A small determinate ring (sidebar rows): the album's sorting or export progress.
struct ProgressRing: View {
    let progress: Double
    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 2.5)
            Circle().trim(from: 0, to: max(0.03, min(1, progress)))
                .stroke(.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .motionAnimation(.settle, value: progress)
        .accessibilityHidden(true)
    }
}

/// The one confirmation for removing an album (sidebar ⌫, context menu, ⌘⌫, Clear Working Data…). It says plainly
/// what goes (the album and its working data in Photo Curator) and what stays (the photos, the exported folder),
/// and that it cannot be undone.
private struct RemoveAlbumConfirmation: ViewModifier {
    @EnvironmentObject var library: LibraryModel

    func body(content: Content) -> some View {
        let trip = library.trips.first { $0.id == library.removeAlbumRequest }
        let exported = trip.map { library.journeyOf($0)?.input.exported ?? false } ?? false
        let text = removeAlbumConfirm(trip?.name ?? "", exported: exported, library.lang)
        return content.confirmationDialog(text.title,
                                          isPresented: Binding(get: { trip != nil }, set: { if !$0 { library.removeAlbumRequest = nil } }),
                                          titleVisibility: .visible, presenting: trip) { t in
            Button(text.button, role: .destructive) {
                library.removeAlbumRequest = nil
                Task { await library.removeAlbum(t.id) }
            }
            Button(library.tr("removeAlbumKeep"), role: .cancel) { library.removeAlbumRequest = nil }
        } message: { _ in
            Text(text.message)
        }
    }
}

extension View {
    func removeAlbumConfirmation() -> some View { modifier(RemoveAlbumConfirmation()) }
}

/// A short information at the top of the page ("moved to …", "freed 50 MB"); fades out and is announced.
/// Errors go to `ErrorBannerHost` instead, which stays until dismissed (M12e, #8).
struct MessageBanner: View {
    @EnvironmentObject var library: LibraryModel
    var body: some View {
        if let m = library.message {
            Text(m)
                .font(.callout)
                .padding(.horizontal, Space.xl).padding(.vertical, Space.m)
                .glassEffect(.regular, in: .capsule)
                .padding(.top, Space.l)
                .motionTransition(.move(edge: .top).combined(with: .opacity))
                .task(id: m) { AccessibilityNotification.Announcement(m).post() }
                // A11: stays while the pointer is on it or VoiceOver runs.
                .pausingAutoDismiss(id: m, after: 6) { withMotion(.fade) { library.message = nil } }
        }
    }
}

/// The sticky error banner at the top of the window (M12e, #8): human text, Details, Try Again, Dismiss.
struct ErrorBannerHost: View {
    @EnvironmentObject var library: LibraryModel
    var body: some View {
        if let e = library.errorBanner {
            ErrorBanner(error: e.error, retry: e.retry, dismiss: { withMotion(.fade) { library.errorBanner = nil } })
                .id(e.id)
                .padding(.top, Space.l)
                .padding(.horizontal, Space.xl)
                .motionTransition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

enum DayStyle { case short, long }

func formatDay(_ day: String, _ lang: Lang, style: DayStyle) -> String {
    if day == Photo.undated { return Strings.text("noDate", lang) }
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = TimeZone(identifier: "UTC")
    guard let date = f.date(from: day) else { return day }
    let o = DateFormatter(); o.timeZone = TimeZone(identifier: "UTC")
    o.locale = Locale(identifier: lang == .sl ? "sl_SI" : "en_GB")
    o.setLocalizedDateFormatFromTemplate(style == .short ? "EEEdMMM" : "EEEEdMMMMyyyy")
    return o.string(from: date)
}


/// The page on screen: the album's path, one of its secondary views, settings, or a photo grid.
struct DetailPage: View {
    @EnvironmentObject var library: LibraryModel
    var body: some View {
        if library.trips.isEmpty {
            EmptyAlbumsState()
        } else {
            switch library.destination {
            case .journey: AlbumJourneyView()
            case .moments: StepSelection()
            case .chapters: StepStory()
            case .people: StepPhotos()
            case .settings: SettingsPage()
            default: PhotoGrid()
            }
        }
    }
}
