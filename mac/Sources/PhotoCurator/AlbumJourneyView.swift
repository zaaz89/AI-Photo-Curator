import AppKit
import CuratorCore
import SwiftUI

// M14a "one album, one path"; M15b: three steps (Analysis, Questions, Album). The old Photos step is the empty and
// adding state of Analysis (F3): folders are dropped there and the analysis starts by itself. A slim rail at the
// top and ONE primary button at the bottom. Where the album is comes from `AlbumJourney` (CuratorCore, pure and
// tested); this file only draws it. See notes/m14a-journey.md and notes/m15-apple-polish.md.

/// The floating glass layer's measures (M15 3A). The rail floats at the top, the primary bar at the bottom; the step
/// under them fills the window and its scroll content passes beneath both (safe-area padding, not a layout gap).
enum JourneyLayout {
    /// Minimum height of the floating primary bar (a glass capsule; the status line, its hint and the button).
    static let barHeight: CGFloat = 64
    /// Gap between the floating layer and the window's bottom edge (and between its pieces and the side edges).
    static let barMargin: CGFloat = Space.xl
    /// The primary bar's widest: centred and calm on wide windows, never a full-width strip.
    static let barMaxWidth: CGFloat = 760
    /// Bottom safe-area padding of content under the floating layer: the bar, its margin and some air, so the last
    /// row scrolls clear of the glass. Photo grids use it too (room for the selection bar).
    static let contentClearance: CGFloat = barHeight + barMargin + Space.l
    /// The rail's height before it has been measured (it follows the text size).
    static let railEstimate: CGFloat = 44
}

/// The album's path: rail, the step on screen, the primary bar.
struct AlbumJourneyView: View {
    @EnvironmentObject var library: LibraryModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The step shown before the last change (sets the direction of the horizontal settle).
    @State private var lastShown: JourneyStation = .analysis
    /// The step whose completion moment plays (≤ 0.6 s, never blocks).
    @State private var completing: JourneyStation?
    /// The floating rail's measured height: the step's top safe area (the step scrolls under the rail).
    @State private var railHeight = JourneyLayout.railEstimate

    /// The album and its current step, so a change of album never plays a completion moment.
    struct Key: Equatable { let trip: String?; let station: JourneyStation }

    var body: some View {
        let journey = library.journey
        let shown = journey.shown(library.station)
        let forward = shown >= lastShown
        // F3: before the analysis has started (or with no folder left) the Analysis step is where folders go.
        let adding = journey.input.folders == 0 || !journey.input.started
        // M15 3A: one floating glass layer. The step fills the window edge to edge; the rail floats over its top and
        // the primary bar (in `FloatingControls`, MainWindow.swift) over its bottom. Scrolling steps pass under both
        // and under the toolbar; the Sorting Stage lays out between them (it reads the safe area) and its dark
        // backdrop runs on under the bar. Not clipped: a clip would stop the content at the toolbar's edge.
        ZStack {
            station(shown, adding: adding)
                .id("\(shown.rawValue)-\(adding)")
                .motionTransition(.asymmetric(
                    insertion: .offset(x: forward ? 56 : -56).combined(with: .opacity),
                    removal: .offset(x: forward ? -56 : 56).combined(with: .opacity)))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(shown == .analysis && !adding ? StageBackground.base : Color.clear, ignoresSafeAreaEdges: .bottom)
        .safeAreaPadding(.top, railHeight + Space.m + Space.m)
        .safeAreaPadding(.bottom, JourneyLayout.contentClearance)
        // The content softens into the bar zone as it scrolls under the glass (never on photos at rest).
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .overlay(alignment: .top) {
            JourneyRail(journey: journey, shown: shown, completing: completing)
                .onGeometryChange(for: CGFloat.self) { proxy in proxy.size.height } action: { h in railHeight = h }
                .padding(.top, Space.m)
        }
        .motionAnimation(.settle, value: shown)
        .motionAnimation(.settle, value: adding)
        .onChange(of: shown) { _, new in lastShown = new }
        .onAppear { lastShown = shown }
        .onChange(of: Key(trip: library.shownTrip, station: journey.current)) { old, new in
            guard old.trip != nil, old.trip == new.trip else { return }
            let done = completedStations(from: old.station, to: new.station)
            guard let last = done.last else { return }
            library.station = nil                                   // the path follows the album forward
            // Analysis went straight to the album: nothing was unsure. Say so instead of a silent skip.
            if done.contains(.decisions) && old.station < .decisions { library.message = library.tr("journeyNoQuestions") }
            completing = last
            Task {
                try? await Task.sleep(for: .seconds(motionBudget))
                if completing == last { withMotion(.fade, reduceMotion: reduceMotion) { completing = nil } }
            }
        }
    }

    @ViewBuilder func station(_ s: JourneyStation, adding: Bool) -> some View {
        switch s {
        case .analysis: if adding { PhotosStation() } else { SortingStage() }
        case .decisions: QuestionsStation()
        case .album: AlbumStation()
        }
    }
}

// MARK: rail

/// The three steps as one slim rail. The current step and every one before it can be opened; the pill under the
/// step on screen slides between them (matched geometry). A step that just completed shows its check with one
/// bounce and a short ring (Reduce Motion: the check only). The rail shows numbers, never a second progress ring
/// (A3: the stage and the sidebar carry the progress).
struct JourneyRail: View {
    @EnvironmentObject var library: LibraryModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var rail
    let journey: AlbumJourney
    let shown: JourneyStation
    let completing: JourneyStation?

    var body: some View {
        HStack(spacing: Space.xs) {
            ForEach(JourneyStation.allCases) { s in
                stationButton(s)
                if s != .album {
                    Capsule()
                        .fill(journey.isComplete(s) ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator))
                        .frame(width: Space.xxxl, height: 2)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.horizontal, Space.s).padding(.vertical, Space.xs)
        .glassEffect(.regular, in: .capsule)                  // navigation: Liquid Glass is allowed here
        .motionAnimation(.settle, value: shown)
        .motionAnimation(.quick, value: journey.current)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(library.tr("journeyRail"))
    }

    func stationButton(_ s: JourneyStation) -> some View {
        let open = journey.canOpen(s)
        let complete = journey.isComplete(s)
        let isShown = s == shown
        return Button { withMotion(.settle, reduceMotion: reduceMotion) { library.open(station: s) } } label: {
            HStack(spacing: Space.s) {
                ZStack {
                    Circle().fill(isShown ? AnyShapeStyle(.tint) : AnyShapeStyle(.fill.tertiary))
                    if complete {
                        Image(systemName: "checkmark")
                            .font(TypeRole.caption.weight(.bold))
                            .foregroundStyle(isShown ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
                            .symbolBounce(on: completing == s)
                    } else {
                        Text("\(s.number)").font(TypeRole.caption.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(isShown ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                    }
                }
                .frame(width: 22, height: 22)
                .overlay {
                    if completing == s && !reduceMotion { CompletionRing() }
                }
                Text(s.title(library.lang))
                    .font(TypeRole.label.weight(isShown ? .semibold : .regular))
                    .foregroundStyle(!open ? AnyShapeStyle(.tertiary) : (isShown ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)))
                if s == .decisions, open, case .answer(let n) = journey.action, !isShown {
                    Text("\(n)").font(TypeRole.caption.weight(.bold)).monospacedDigit()
                        .padding(.horizontal, Space.s).padding(.vertical, Space.xxs)
                        .background(StatusColor.look.opacity(0.18), in: .capsule)
                        .foregroundStyle(StatusColor.lookText)
                        .contentTransition(.numericText(value: Double(n)))
                }
            }
            .padding(.horizontal, Space.l).padding(.vertical, Space.s)
            .background {
                if isShown {
                    Capsule().fill(.tint.opacity(0.14))
                        .matchedGeometryEffect(id: "shownStation", in: rail)
                }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .disabled(!open)
        .help(open ? s.title(library.lang) + "  (⌘\(s.menuDigit))" : library.tr("journeyStationLater"))
        .accessibilityLabel("\(s.number). " + s.title(library.lang))
        .accessibilityValue(complete ? library.tr("journeyStationDone") : (s == journey.current ? library.tr("journeyStationNow") : ""))
        .accessibilityAddTraits(isShown ? .isSelected : [])
    }
}

/// The short ring of a step that just completed: grows and fades once (≤ 0.6 s).
private struct CompletionRing: View {
    @State private var on = false
    var body: some View {
        Circle().strokeBorder(.tint, lineWidth: 2)
            .scaleEffect(on ? 1.9 : 1)
            .opacity(on ? 0 : 0.7)
            .onAppear { withMotion(.arrive) { on = true } }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: primary bar

/// The one primary button of the album, with what it is about. Its label morphs when the action changes
/// ("Start" → "Answer 6 questions" → "Export 187 photos" → "Open Folder"). ⌘Return. While something runs and there
/// is nothing to press, the button is hidden, not disabled (A5), and the bar never repeats the progress (A3).
/// M15 3A: a floating glass capsule, centred and inset from the window's edges, in the window's one floating layer
/// (`FloatingControls`): its glass merges with the undo toast's and the selection bar's. The buttons on it are solid
/// (bordered), never glass on glass.
struct JourneyPrimaryBar: View {
    @EnvironmentObject var library: LibraryModel
    let journey: AlbumJourney
    let shown: JourneyStation
    @Binding var showFolders: Bool
    /// The floating layer's glass namespace (`FloatingControls`).
    let glass: Namespace.ID

    var body: some View {
        let title = journey.actionTitle(library.lang)
        let status = journey.barStatus(library.lang)
        let action = journey.action
        let input = journey.input
        HStack(spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(status)
                    .font(TypeRole.cardTitle)
                    .contentTransition(.opacity)                // prose: a cross-fade, no rolling letters (F14)
                    .motionAnimation(.fade, value: status)
                if let why = journey.waitReason(library.lang) ?? hint {
                    Text(why).font(TypeRole.supporting).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: Space.l)
            if shown == .analysis && input.folders > 0 && input.started {
                // The folders stay reachable after the analysis started (add one more, take one out).
                Button { showFolders = true } label: { Label(library.tr("journeyFolders"), systemImage: "folder") }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
                    .help(library.tr("journeyFoldersHelp"))
            }
            if action == .openFolder { moreMenu }
            if !action.isWaiting {
                Button { library.performPrimary() } label: {
                    Label {
                        Text(title).contentTransition(.interpolate)
                    } icon: {
                        Image(systemName: journey.actionSymbol).contentTransition(.symbolEffect(.replace))
                    }
                    .padding(.horizontal, Space.s)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.extraLarge)
                .disabled(!action.isEnabled)
                .keyboardShortcut(.return, modifiers: .command)
                .help(title + "  (⌘↩)")
                .accessibilityHint(journey.waitReason(library.lang) ?? "")
                .motionAnimation(.quick, value: title)
                .motionTransition(.opacity)
            }
        }
        // Concentric: the trailing inset equals the vertical one, so the button's capsule sits inside the bar's.
        .padding(.leading, Space.xxxl).padding(.trailing, Space.l).padding(.vertical, Space.m)
        .frame(minHeight: JourneyLayout.barHeight)
        .frame(maxWidth: JourneyLayout.barMaxWidth)
        .glassEffect(.regular, in: .capsule)
        .glassEffectID("primaryBar", in: glass)
        .motionAnimation(.fade, value: action.isWaiting)
    }

    /// E2: after the export, Export Again… and Clear Working Data… sit in a "…" menu next to Open Folder.
    var moreMenu: some View {
        Menu {
            Button(library.tr("albumExportAgain")) { library.requestExport() }
            if library.exportChoice.kind == .googlePhotos, let url = URL(string: "https://photos.google.com/") {
                Button(library.tr("openGooglePhotos")) { NSWorkspace.shared.open(url) }
            }
            Divider()
            Button(library.tr("clearWorkingData"), role: .destructive) { library.removeAlbumRequest = library.tripId }
        } label: {
            Label(library.tr("journeyMore"), systemImage: "ellipsis").labelStyle(.iconOnly)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.extraLarge)
        .fixedSize()
        .help(library.tr("journeyMore"))
        .accessibilityLabel(library.tr("journeyMore"))
    }

    /// A line under the status that says what the button will do, where it helps.
    var hint: String? {
        switch journey.action {
        case .start: library.tr("journeyStartHint")
        case .resume: library.tr("journeyResumeHint")
        case .answer: library.tr("journeyAnswerHint")
        default: nil
        }
    }
}

// MARK: step 1, before the analysis: the folders

/// Whose photos are in the album: one chip per folder (person and camera), drop or add more, remove one with ×.
/// It is the Analysis step until the analysis has started (F3), and the Folders sheet afterwards. The promise that
/// the originals are only read is said here once, while the album has no folder yet.
struct PhotosStation: View {
    @EnvironmentObject var library: LibraryModel
    @State private var targeted = false
    @State private var removing: SourceInfo?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xxxl) {
                StationHeader(title: library.tr("photosStationTitle"), lead: library.tr("photosStationLead"))
                if !library.sources.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: Space.l)], spacing: Space.l) {
                        ForEach(Array(library.sources.enumerated()), id: \.element.id) { i, s in
                            FolderChip(source: s, index: i, removable: !library.job.running) { removing = s }
                                .motionTransition(.scale(scale: 0.94).combined(with: .opacity))
                        }
                    }
                }
                dropZone(big: library.sources.isEmpty)
                if library.sources.isEmpty {
                    Label(library.tr("readOnlyNote"), systemImage: "lock.shield")
                        .font(TypeRole.supporting).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, Space.huge).padding(.vertical, Space.xxxl)
            .frame(maxWidth: 980).frame(maxWidth: .infinity)
        }
        .motionAnimation(.arrive, value: library.sources)
        .confirmationDialog(removing.map { confirm($0).title } ?? "", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { s in
            Button(confirm(s).button, role: .destructive) { library.removeFolder(s); removing = nil }
            Button(library.tr("removeFolderKeep"), role: .cancel) { removing = nil }
        } message: { s in
            Text(confirm(s).message)
        }
    }

    func confirm(_ s: SourceInfo) -> (title: String, message: String, button: String) {
        removeFolderConfirm(sourceChipName(s, among: library.sources), photos: s.assets ?? 0, library.lang)
    }

    func dropZone(big: Bool) -> some View {
        Button { library.chooseFolders() } label: {
            VStack(spacing: Space.m) {
                Image(systemName: "folder.badge.plus").font(big ? TypeRole.heroSymbol : .title2).foregroundStyle(.tint)
                    .symbolEffect(.bounce, value: targeted)
                Text(library.tr(big ? "dropFolders" : "photosStationAddMore")).font(TypeRole.cardTitle)
                if big { Text(library.tr("photosStationDropHint")).font(TypeRole.supporting).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, minHeight: big ? 220 : 96)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background {
            RoundedRectangle(cornerRadius: Radius.large)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [7, 6]))
                .foregroundStyle(targeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .background(targeted ? Color.accentColor.opacity(0.08) : .clear, in: .rect(cornerRadius: Radius.large))
        }
        .dropDestination(for: URL.self) { urls, _ in library.addFolders(urls); return true } isTargeted: { targeted = $0 }
        .motionAnimation(.quick, value: targeted)
        .accessibilityLabel(library.tr("dropFolders"))
        .accessibilityHint(library.tr("photosStationDropHint"))
    }
}

/// The album's folders once the analysis has started (Folders in the primary bar): add one more or take one out.
struct FoldersSheet: View {
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            PhotosStation()
            Divider()
            HStack {
                Spacer()
                Button(library.tr("done")) { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(Space.xl)
        }
        .frame(minWidth: 720, idealWidth: 860, minHeight: 460, idealHeight: 620)
    }
}

/// One folder of the album as a chip: the person's badge, "Ana · iPhone 15", the folder and its photo count,
/// and × to take it out of the album (with a confirmation; the folder itself is never touched).
struct FolderChip: View {
    @EnvironmentObject var library: LibraryModel
    let source: SourceInfo
    let index: Int
    let removable: Bool
    let remove: () -> Void

    var body: some View {
        HStack(spacing: Space.l) {
            PersonBadge(name: source.owner, index: index, size: 40)
            VStack(alignment: .leading, spacing: Space.xxs) {
                // M14c: unique in the album ("Jarek Pawlak · Ceremony"), from the engine.
                Text(sourceChipName(source, among: library.sources))
                    .font(TypeRole.cardTitle).lineLimit(1).truncationMode(.middle)
                Text(details).font(TypeRole.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: Space.s)
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(!removable)
            .help(removable ? library.tr("removeFolderHelp") : library.tr("removeFolderBusy"))
            .accessibilityLabel(String(format: library.tr("removeFolderA11y"), sourceChipName(source, among: library.sources)))
        }
        .padding(Space.l)
        .card(radius: Radius.large, hover: true)
        .contextMenu {
            Button(library.tr("showInFinder")) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: source.path)])
            }
            Button(library.tr("photosStationPeople")) { library.destination = .people }
            Divider()
            Button(library.tr("removeFolderMenu"), role: .destructive, action: remove).disabled(!removable)
        }
        // A17: .contain keeps the × reachable as its own button (.combine merged it into the chip's label); the
        // remove action is also a named VoiceOver action on the chip.
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: Text(library.tr("removeFolderMenu"))) { if removable { remove() } }
    }

    var details: String {
        var parts = [URL(fileURLWithPath: source.path).lastPathComponent]
        if let n = source.assets, n > 0 { parts.append(Strings.photos(n, library.lang)) }
        return parts.joined(separator: " · ")
    }
}

/// The title and lead of a station page.
struct StationHeader: View {
    let title: String
    let lead: String
    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(title).scaledFont(30, weight: .bold, relativeTo: .title)
            Text(lead).font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: step 2: questions

/// The open questions as one card stack: how many, about how long, what kind. "Answer N questions" (the primary
/// button) runs a quick review of exactly those photos; "Accept the Rest" keeps the app's choices.
struct QuestionsStation: View {
    @EnvironmentObject var library: LibraryModel

    var body: some View {
        let journey = library.journey
        let input = journey.input
        ScrollView {
            VStack(spacing: Space.xxxl) {
                if journey.questions > 0 {
                    CardStack(photos: samplePhotos)
                        .frame(width: 300, height: 220)
                        .padding(.top, Space.xl)
                    VStack(spacing: Space.s) {
                        // Only the number rolls (F14); the word follows the number's grammar.
                        let n = journey.questions
                        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                            Text("\(n)").monospacedDigit()
                                .contentTransition(.numericText(value: Double(n)))
                            Text(countWords(Strings.count(n, .question, library.lang), n))
                        }
                        .scaledFont(34, weight: .bold, design: .rounded, relativeTo: .largeTitle)
                        .accessibilityElement(children: .combine)
                        Text(Strings.duration(questionsEstimate(moments: input.openMoments, look: input.haveALook,
                                                                clocks: input.unsureClocks), library.lang))
                            .font(.title3).foregroundStyle(.secondary)
                        Text(library.tr("questionsLead")).font(TypeRole.body).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center).frame(maxWidth: 520)
                    }
                    VStack(spacing: Space.s) {
                        if input.openMoments > 0 {
                            questionRow("square.stack.3d.up", String(format: library.tr("questionsMoments"), Strings.count(input.openMoments, .moment, library.lang)),
                                action: library.tr("questionsOpenMoments")) { library.destination = .moments }
                        }
                        if input.haveALook > 0 {
                            questionRow("eye", String(format: library.tr("questionsLook"), Strings.photos(input.haveALook, library.lang)), action: nil) {}
                        }
                        if input.unsureClocks > 0 {
                            questionRow("clock.badge.questionmark", String(format: library.tr("questionsClocks"), input.unsureClocks),
                                action: library.tr("photosStationClocksCheck")) { library.clocksSheet = true }
                        }
                    }
                    .frame(maxWidth: 560)
                    Button(library.tr("acceptRest")) { library.acceptQuestions() }
                        .buttonStyle(.bordered).controlSize(.large)
                        .help(library.tr("questionsAcceptHelp"))
                    SettingsStrip().frame(maxWidth: 560)
                } else {
                    answered
                }
            }
            .padding(.horizontal, Space.huge).padding(.vertical, Space.xxxl)
            .frame(maxWidth: .infinity)
        }
        .motionAnimation(.settle, value: journey.questions)
    }

    var answered: some View {
        VStack(spacing: Space.l) {
            Image(systemName: "checkmark.seal.fill").font(TypeRole.heroSymbol).foregroundStyle(StatusColor.kept.gradient)
                .symbolBounce(on: true)
            Text(library.tr("questionsDoneTitle")).font(TypeRole.pageTitle)
            Text(library.tr("questionsDoneText")).font(TypeRole.body).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 480)
            HStack(spacing: Space.l) {
                Button(library.tr("questionsReviewAgain")) { library.startReview() }.buttonStyle(.bordered)
                Button(library.tr("questionsOpenMoments")) { library.destination = .moments }.buttonStyle(.link)
            }
        }
        .padding(.top, Space.giant)
    }

    func questionRow(_ symbol: String, _ text: String, action: String?, perform: @escaping () -> Void) -> some View {
        HStack(spacing: Space.l) {
            Image(systemName: symbol).foregroundStyle(StatusColor.look).frame(width: 24)
            Text(text).font(TypeRole.body)
            Spacer()
            if let action { Button(action, action: perform).buttonStyle(.link) }
        }
        .padding(.horizontal, Space.xl).padding(.vertical, Space.l)
        .card(radius: Radius.medium)
    }

    /// Up to three photos for the stack: the "Have a look" ones first, then the best frames of moments.
    var samplePhotos: [Photo] {
        let look = library.photos.filter { sortVerdict($0) == .check }
        let moments = library.photos.filter { isMomentFrame($0) && $0.duplicate?.keeper == true }
        return Array((look + moments).prefix(3))
    }
}

/// Three photo cards fanned out a little: the questions as a stack to go through.
struct CardStack: View {
    let photos: [Photo]
    var body: some View {
        ZStack {
            ForEach(Array(photos.prefix(3).enumerated().reversed()), id: \.element.id) { i, p in
                PhotoCover(photo: p, side: 520, radius: Radius.large)
                    .frame(width: 240, height: 170)
                    .shadow(color: .black.opacity(0.18), radius: 10, y: 6)
                    .rotationEffect(.degrees(Double(i) * 5 - 5))
                    .offset(x: CGFloat(i) * 14 - 14, y: CGFloat(i) * -6)
            }
            if photos.isEmpty {
                RoundedRectangle(cornerRadius: Radius.large).fill(.fill.tertiary).frame(width: 240, height: 170)
                Image(systemName: "questionmark.bubble").font(TypeRole.heroSymbol).foregroundStyle(.secondary)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: step 3: album

/// The album as it will be exported (S1): a compact cover with its numbers, then the export choice (the decision,
/// above the fold), then the days. After the export the primary button is Open Folder; Export Again… and Clear
/// Working Data… are in its "…" menu (E2).
struct AlbumStation: View {
    @EnvironmentObject var library: LibraryModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.huge) {
                AlbumHero()
                StepExport()
                DayStory()
            }
            .padding(.horizontal, Space.huge).padding(.vertical, Space.xxxl)
            .frame(maxWidth: 1180).frame(maxWidth: .infinity)
        }
    }
}
