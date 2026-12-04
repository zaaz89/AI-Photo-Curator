import CuratorCore
import SwiftUI

/// The Moments page (M15b, R1): a calm list of the album's moments. Each row shows its frames as a strip, whether
/// it is decided or waits for the owner, and how many frames it has. Click or Return opens Compare (Survey) at that
/// moment: Survey is the only place a moment is decided. Blurry and Left Out are the View menu's photo views (no
/// second copy here). Nothing is deleted; left-out photos only stay out of the export.
struct StepSelection: View {
    @EnvironmentObject var library: LibraryModel

    var body: some View {
        StepPage(title: library.tr("stepTitle_selection"), symbol: "square.stack.3d.up", lead: library.tr("lead_selection"),
                 status: status, scrolls: false) {
            MomentsList()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    var status: String {
        let n = library.overview?.moments.needYou ?? 0
        return n > 0 ? String(format: library.tr("momentsWait"), Strings.count(n, .moment, library.lang)) : library.tr("selectionStatusDone")
    }
}

// MARK: moments

/// The moments, those that wait for the owner first. ↑ ↓ move the highlight, Return or a click opens Survey there.
struct MomentsList: View {
    @EnvironmentObject var library: LibraryModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var groups: [MomentGroup] = []
    @State private var selected: Int?
    @State private var loaded = false
    @FocusState private var focused: Bool

    var currentIndex: Int? { groups.firstIndex { $0.id == selected } }

    var body: some View {
        Group {
            if library.analysing && groups.isEmpty {
                AnalysisCard().frame(maxWidth: 640).frame(maxHeight: .infinity)
            } else if loaded && groups.isEmpty {
                GuideEmpty(symbol: "square.stack.3d.up.slash", title: library.tr("noMomentsTitle"), text: library.tr("noMomentsText"))
            } else {
                VStack(alignment: .leading, spacing: Space.l) {
                    actions
                    list
                    Text(library.tr("momentListKeys")).font(TypeRole.caption).foregroundStyle(.tertiary)
                        .padding(.horizontal, Space.m)
                }
            }
        }
        .focusable().focusEffectDisabled().focused($focused)
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.return) { open(selected); return .handled }
        // Also after Survey closes: the keepers picked there show here (M12d).
        .task(id: "\(library.tripId ?? "")\(library.analysing)\(library.reviewFilter == nil)") {
            if library.reviewFilter == nil { await library.writesSettled() }
            await load()
        }
    }

    /// Compare from the highlighted moment on; the app's picks for it and every moment after it.
    var actions: some View {
        HStack(spacing: Space.l) {
            Spacer(minLength: 0)
            Button(library.tr("acceptRest")) { acceptRest() }
                .buttonStyle(.bordered).controlSize(.large)
                .help(library.tr("acceptRestHelp"))
                .disabled(selected == nil)
            // Bordered, not glass: the page's content (Liquid Glass is for floating controls only, AGENTS.md).
            Button { open(selected) } label: { Label(library.tr("compare"), systemImage: "rectangle.split.3x1") }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .help(library.tr("momentOpenHint") + "  (↩)")
                .disabled(selected == nil)
        }
    }

    var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: Space.xxs) {
                    ForEach(Array(groups.enumerated()), id: \.element.id) { i, g in
                        Button { open(g.id) } label: {
                            MomentRow(group: g, number: i + 1, highlighted: g.id == selected)
                        }
                        .buttonStyle(.plain)
                        // One row, one VoiceOver stop: "Moment 3, 14:02 · 4 photos", the status as its value;
                        // activating it opens Compare.
                        .accessibilityLabel(MomentRow.title(g, number: i + 1, library))
                        .accessibilityValue(MomentRow.status(g, library))
                        .accessibilityHint(library.tr("momentOpenHint"))
                        .accessibilityAddTraits(g.id == selected ? .isSelected : [])
                        .id(g.id)
                    }
                }
                .padding(Space.s)
            }
            .background(.background.secondary, in: .rect(cornerRadius: Radius.card))
            .clipShape(.rect(cornerRadius: Radius.card))
            .onChange(of: selected) { _, id in
                guard let id else { return }
                withMotion(.settle, reduceMotion: reduceMotion) { proxy.scrollTo(id) }
            }
        }
    }

    func load() async {
        guard let trip = library.tripId else { return }
        let all = (try? await library.api.moments(trip: trip)) ?? []
        // Moments that need the owner first, then the ones decided automatically, each in time order.
        groups = all.filter { !$0.clear } + all.filter(\.clear)
        if selected == nil || !groups.contains(where: { $0.id == selected }) { selected = groups.first?.id }
        loaded = true
        if library.reviewFilter == nil { focused = true }
    }

    func move(_ d: Int) {
        guard !groups.isEmpty else { return }
        let i = currentIndex ?? 0
        selected = groups[max(0, min(groups.count - 1, i + d))].id
    }

    /// Survey (Compare) at this moment, then on through the moments after it in the page's order. Closing it
    /// comes back here.
    func open(_ id: Int?) {
        guard let id, let i = groups.firstIndex(where: { $0.id == id }) else { return }
        selected = id
        let moments = groups[i...].filter { $0.members.count > 1 }.map { SurveyMoment($0) }
        library.startSurvey(moments, ordered: false)
    }

    func acceptRest() {
        guard let i = currentIndex else { return }
        library.acceptRest(groups[i...].map(\.id))     // undoable; the toast says so
    }
}

/// One moment in the list: its name, time and frame count, the frames as a strip (the chosen one ringed), and its
/// status in words.
struct MomentRow: View {
    @EnvironmentObject var library: LibraryModel
    let group: MomentGroup
    let number: Int
    let highlighted: Bool
    static let stripHeight: CGFloat = 56
    static let stripLimit = 6

    var body: some View {
        HStack(spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(String(format: library.tr("momentN"), number)).font(TypeRole.cardTitle)
                Text(Self.detail(group, library)).font(TypeRole.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .frame(width: Space.giant * 4, alignment: .leading)
            strip
            Spacer(minLength: Space.l)
            statusPill
            Image(systemName: "chevron.right").font(TypeRole.label).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, Space.l).padding(.vertical, Space.m)
        .background(highlighted ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(Color.clear),
                    in: .rect(cornerRadius: Radius.medium))
        .contentShape(.rect)
        .help(reasons)
    }

    /// "14:02 · 4 photos": the time of the chosen frame and the frame count.
    static func detail(_ g: MomentGroup, _ library: LibraryModel) -> String {
        let keeper = g.members.first { $0.id == g.keeperId } ?? g.members.first
        return String((keeper?.localTime ?? "").dropFirst(11).prefix(5)) + " · " + Strings.photos(g.members.count, library.lang)
    }

    /// "Moment 3, 14:02 · 4 photos", for VoiceOver.
    static func title(_ g: MomentGroup, number: Int, _ library: LibraryModel) -> String {
        String(format: library.tr("momentN"), number) + ", " + detail(g, library)
    }

    static func status(_ g: MomentGroup, _ library: LibraryModel) -> String {
        library.tr(g.chosenByOwner ? "yourChoice" : (g.clear ? "decidedAuto" : "needsYou"))
    }

    var strip: some View {
        HStack(spacing: Space.xs) {
            ForEach(group.members.prefix(Self.stripLimit), id: \.id) { m in
                let ratio = CGFloat(m.width ?? 3) / CGFloat(max(m.height ?? 2, 1))
                let isKeeper = m.id == group.keeperId
                Thumbnail(url: URL(fileURLWithPath: m.path), side: 260)
                    .frame(width: Self.stripHeight * min(max(ratio, 0.6), 1.8), height: Self.stripHeight)
                    .clipShape(.rect(cornerRadius: Radius.small))
                    .overlay {
                        RoundedRectangle(cornerRadius: Radius.small)
                            .strokeBorder(isKeeper ? StatusColor.kept : Color.clear, lineWidth: 2)
                    }
                    .opacity(m.rejected == true && !isKeeper ? 0.5 : 1)
            }
            if group.members.count > Self.stripLimit {
                Text("+\(group.members.count - Self.stripLimit)")
                    .font(TypeRole.caption.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
                    .padding(.horizontal, Space.s)
            }
        }
        .accessibilityHidden(true)
    }

    var statusPill: some View {
        let needsYou = !group.clear
        return Label(statusText, systemImage: group.chosenByOwner ? "checkmark.circle.fill" : (needsYou ? "circle.dotted" : "sparkles"))
            .font(TypeRole.label.weight(.medium))
            .padding(.horizontal, Space.m).padding(.vertical, Space.xxs)
            .background(needsYou ? AnyShapeStyle(StatusColor.look) : AnyShapeStyle(.fill.tertiary), in: .capsule)
            .foregroundStyle(needsYou ? AnyShapeStyle(StatusColor.onLook)
                                      : (group.chosenByOwner ? AnyShapeStyle(StatusColor.keptText) : AnyShapeStyle(.secondary)))
            .lineLimit(1)
            .fixedSize()
    }

    var statusText: String { Self.status(group, library) }

    /// The app's reasons for its pick, as the row's tooltip.
    var reasons: String {
        if group.chosenByOwner { return library.tr("yourChoiceLong") }
        let r = (group.reasons.keeper ?? []).filter { !$0.hasPrefix("a recommendation") }
        guard !r.isEmpty else { return statusText }
        let text = r.map { library.trCode("why_", $0, other: "reason_other") }.joined(separator: ", ")
        return (group.clear ? library.tr("decidedBecause") : library.tr("suggestedBecause")) + " " + text
    }
}
