import AppKit
import CuratorCore
import SwiftUI

// M14c: Survey, the default way to decide a moment. Every frame side by side at equal height (more than six: a
// filmstrip with the focused frame larger), the recommended one pre-selected with "Best", reason chips and the
// faces lined up per person under every frame. 1–9 / click pick, ⇧ adds, Return confirms, A accepts, Z zooms all
// frames together. State and rules: `SurveySession` (CuratorCore/Survey.swift); keys: `ReviewKeymap` (.survey).
// M15b: the only place a moment is decided (R1); the footer has Skip and Next only (R5: A and ⌫ are keys, listed
// in the shortcut bar and the keys card); help is the bar plus the keys card behind ? (R4: no coach, no button).
// M15c (owner, 2026-12-05): the default layout is one frame large (the suggested one first) with every frame in a
// strip below; side by side stays as the other layout. Nothing zooms by itself; chips show only what tells the
// frames apart; the reason is plain language (`CompareReason`). Presentation only: the choice is unchanged.
// Writes: `LibraryModel.applySurvey` / `undoSurvey`. Motion never delays a key: the state changes at once and the
// leaving moment is drawn by a separate, non-interactive layer that clears itself after `motionBudget`.

/// The frames of a confirmed moment, drawn once more while keepers lift and the others drop.
struct SurveyDeparture: Equatable {
    let token = UUID()
    let frames: [Int]
    let keepers: Set<Int>
}

struct SurveyView: View {
    @EnvironmentObject var library: LibraryModel
    /// The survey is over: `finished` when every moment went through, false when it was stopped (Esc).
    let onEnd: (_ finished: Bool) -> Void
    /// Photos the single review goes through afterwards (completion copy).
    let singlesNext: Int
    let standalone: Bool

    @State private var session: SurveySession
    @State private var zoom = false
    /// Space held: 100% until it is released (or focus / the moment / the app's state changes, so a lost key-up
    /// never leaves the zoom stuck).
    @State private var holdZoom = false
    @State private var centre = ZoomPoint.centre
    @State private var showKeys = false
    @State private var departure: SurveyDeparture?
    @State private var forward = true
    @State private var completionTask: Task<Void, Never>?
    /// M15c: Large Photo (default) or Side by Side, remembered across moments and launches.
    @AppStorage("compare.layout") private var layoutRaw = CompareLayout.large.rawValue
    @FocusState private var focused: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(request: SurveyRequest, singlesNext: Int, onEnd: @escaping (Bool) -> Void) {
        self.onEnd = onEnd
        self.singlesNext = singlesNext
        self.standalone = request.standalone
        _session = State(initialValue: SurveySession(moments: request.moments, ordered: request.ordered))
    }

    var zoomed: Bool { zoom || holdZoom }
    var layout: CompareLayout { CompareLayout(rawValue: layoutRaw) ?? .large }

    var body: some View {
        VStack(spacing: Space.l) {
            header
            if let m = session.current {
                stage(m).frame(maxWidth: .infinity, maxHeight: .infinity)
                footer(m)
            } else {
                completion.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            ShortcutBar(context: .survey)
        }
        .padding(.horizontal, Space.xxl).padding(.vertical, Space.l)
        .overlay { if showKeys { KeysCard(context: .survey) { showKeys = false } } }
        .focusable().focusEffectDisabled().focused($focused)
        // Down for every key; up only matters for Space (hold to zoom). Repeats are not handled, so a held key never
        // decides moments the owner did not see.
        .onKeyPress(phases: [.down, .up]) { press in handle(press) }
        .onAppear { focused = true; momentChanged() }
        .onDisappear { completionTask?.cancel() }
        .onChange(of: session.current?.id) { _, _ in momentChanged() }
        .onChange(of: session.focus) { _, _ in if zoomed { centreOnFace() } }
        .onChange(of: layoutRaw) { _, _ in focused = true }
        .onChange(of: focused) { _, f in if !f { holdZoom = false } }
        .onChange(of: scenePhase) { _, _ in holdZoom = false }
        .onChange(of: library.reviewUndoRequest) { _, _ in back() }
        .onChange(of: library.automationKeyTick) { _, _ in automationKey() }
    }

    // MARK: layout

    var header: some View {
        HStack(alignment: .center, spacing: Space.l) {
            Button { end(false) } label: { Label(library.tr("done"), systemImage: "xmark") }
                .buttonStyle(.glass)
            SurveyProgressRing(progress: session.progress)
                .frame(width: Space.xxxl, height: Space.xxxl)
            VStack(alignment: .leading, spacing: Space.xxs) {
                HStack(spacing: Space.m) {
                    let pos = session.position
                    Text(String(format: library.tr("surveyMoment"), pos.number, pos.count))
                        .font(TypeRole.sectionTitle).monospacedDigit().foregroundStyle(.white)
                        .contentTransition(.numericText(value: Double(pos.number)))
                        .motionAnimation(.settle, value: pos.number)
                    if let m = session.current { confidence(m) }
                }
                if let m = session.current, let why = whyText(m) {
                    Text(why).font(TypeRole.supporting).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Picker(library.tr("compareLayoutLabel"), selection: $layoutRaw) {
                ForEach(CompareLayout.allCases, id: \.self) { l in
                    Label(library.tr(l.textKey), systemImage: l.symbol).tag(l.rawValue)
                }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .help(library.tr("compareLayoutLabel"))
            Button { toggleZoom() } label: {
                Label(library.tr(zoomed ? "a11yZoomFit" : "zoomToggle"),
                      systemImage: zoomed ? "arrow.down.right.and.arrow.up.left" : "plus.magnifyingglass")
            }
            .buttonStyle(.glass).help(library.tr("keyZoomSurvey") + " (Z)")
            .disabled(session.current == nil)
        }
    }

    /// Only a close call is worth a word (quietly); "Confidence: high" on every other moment was noise (M15c).
    @ViewBuilder
    func confidence(_ m: SurveyMoment) -> some View {
        if m.isCloseCall {
            Label(library.tr("surveyCloseCall"), systemImage: "scalemass")
                .font(TypeRole.label)
                .padding(.horizontal, Space.m).padding(.vertical, Space.xxs)
                .background(.ultraThinMaterial, in: .capsule)
                .foregroundStyle(.secondary)
                .help(library.tr("surveyCloseCallHelp"))
        }
    }

    /// The chips of every frame of the moment, in frame order, with the ones all frames share removed (M15c).
    func distinctChipsOf(_ m: SurveyMoment) -> [[SurveyChip]] {
        distinctChips(m.frames.map { id in library.photo(id).map { surveyChips($0) } ?? [] })
    }

    /// "Frame 2 is the best: sharpest frame, eyes open on all faces", or "The frames are very similar; frame 3 looks
    /// best overall." when nothing tells them apart. Engine codes without words are left out (M15c).
    func whyText(_ m: SurveyMoment) -> String? {
        guard let rec = m.recommended, let n = m.frames.firstIndex(of: rec) else { return nil }
        let known = m.reasons.filter { Strings.codeText(prefix: "why_", code: $0, otherKey: "reason_other", library.lang).known }
        let distinct = distinctChipsOf(m)
        let own = distinct.indices.contains(n) ? distinct[n] : []
        switch CompareReason.make(frame: n + 1, knownCodes: known, distinct: own) {
        case .engine(let frame, let codes):
            let words = codes.map { library.trCode("why_", $0, other: "reason_other") }
            return String(format: library.tr("surveyWhy"), frame, words.joined(separator: ", "))
        case .chips(let frame, let chips):
            let words = chips.map { library.tr($0.textKey).lowercased() }
            return String(format: library.tr("surveyWhy"), frame, words.joined(separator: ", "))
        case .similar(let frame):
            return String(format: library.tr("compareSimilar"), frame)
        }
    }

    func faces(_ m: SurveyMoment) -> SurveyFaces {
        let boxes = m.frames.map { library.photo($0)?.faces?.boxes ?? [] }
        return SurveyFaces(frames: boxes, preferred: m.recommended.flatMap { m.frames.firstIndex(of: $0) } ?? 0)
    }

    /// Points under each photo: the chips row, and the face strip when the moment has faces.
    func below(people: Int) -> Double {
        Double(Space.s + SurveyFrame.chipHeight + (people > 0 ? Space.s + SurveyFrame.maxFace : 0))
    }

    @ViewBuilder
    func stage(_ m: SurveyMoment) -> some View {
        switch layout {
        case .large: largeStage(m)
        case .sideBySide: sideStage(m)
        }
    }

    func sideStage(_ m: SurveyMoment) -> some View {
        let photos = m.frames.compactMap { library.photo($0) }
        let f = faces(m)
        let ratios = photos.map(SurveyFrame.ratio)
        return GeometryReader { g in
            let layout = surveyLayout(ratios: ratios, width: Double(g.size.width), height: Double(g.size.height),
                                      below: below(people: f.people), spacing: Double(Space.l))
            ZStack(alignment: .top) {
                row(m, photos: photos, faces: f, layout: layout)
                    .id(m.id)
                    .motionTransition(.asymmetric(
                        insertion: .offset(x: forward ? Space.giant * 2 : -Space.giant * 2).combined(with: .opacity),
                        removal: .identity))
                if let d = departure, !layout.filmstrip {
                    SurveyDepartingRow(departure: d, height: CGFloat(layout.height))
                        .id(d.token)
                }
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .top)
        }
    }

    // MARK: Large Photo layout (M15c)

    /// One frame large, the suggested one when the moment opens (focus starts on the first keeper), every frame in
    /// a strip below. ←/→ or a click in the strip changes the large frame; 1–9 keep only that frame; Z zooms it.
    func largeStage(_ m: SurveyMoment) -> some View {
        let photos = m.frames.compactMap { library.photo($0) }
        let chips = distinctChipsOf(m)
        let f = faces(m)
        let i = min(max(session.focus, 0), max(photos.count - 1, 0))
        return GeometryReader { g in
            let strip = min(CompareMetrics.stripMax, max(CompareMetrics.stripMin, g.size.height * 0.14))
            let heroHeight = max(g.size.height - strip - CompareMetrics.infoHeight - Space.l * 2, CompareMetrics.stripMax)
            VStack(spacing: Space.l) {
                if photos.indices.contains(i) {
                    let p = photos[i]
                    let r = m.recommended.flatMap { id in photos.firstIndex { $0.id == id } }
                    if let r, r != i, g.size.width >= CompareMetrics.pairMinWidth {
                        // M15c refinement: looking at another frame shows it next to the suggestion, both large,
                        // zoomed together, so the difference is seen, not remembered.
                        let half = (g.size.width - Space.l) / 2
                        HStack(spacing: Space.l) {
                            hero(m, photo: photos[r], index: r, count: photos.count,
                                 box: CGSize(width: half, height: heroHeight))
                                .frame(width: half, height: heroHeight)
                            hero(m, photo: p, index: i, count: photos.count,
                                 box: CGSize(width: half, height: heroHeight), focusRing: true)
                                .frame(width: half, height: heroHeight)
                        }
                    } else {
                        hero(m, photo: p, index: i, count: photos.count,
                             box: CGSize(width: g.size.width, height: heroHeight))
                            .frame(width: g.size.width, height: heroHeight)
                    }
                    heroInfo(photo: p, index: i,
                             chips: chips.indices.contains(i) ? chips[i] : [],
                             faces: f.people > 0 ? f.strip(frame: i).compactMap { $0 } : [])
                        .frame(height: CompareMetrics.infoHeight)
                }
                filmstrip(m, photos: photos, height: strip, width: g.size.width)
                    .frame(height: strip)
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .top)
        }
        .id(m.id)
        .motionTransition(.asymmetric(
            insertion: .offset(x: forward ? Space.giant * 2 : -Space.giant * 2).combined(with: .opacity),
            removal: .opacity))
    }

    /// The large frame: the whole photo, fitted; Z, Space (hold), a pinch or a double-click zoom it.
    func hero(_ m: SurveyMoment, photo p: Photo, index i: Int, count: Int, box: CGSize, focusRing: Bool = false) -> some View {
        let ratio = SurveyFrame.ratio(p)
        let width = min(box.width, box.height * CGFloat(ratio))
        let height = width / CGFloat(ratio)
        let keeper = session.isKeeper(p.id)
        return ZoomablePhoto(url: p.fileURL, ratio: ratio, pixelWidth: p.width, zoomed: zoomed && !p.isVideo,
                             centre: $centre, onZoomChange: { on in
                                 // The double-click / pinch already set `centre` (the clicked point): keep it.
                                 if on && !p.isVideo { zoom = true } else { zoom = false; holdZoom = false }
                             })
            .frame(width: width, height: height)
            .overlay {
                RoundedRectangle(cornerRadius: Radius.medium)
                    .strokeBorder(focusRing ? StatusColor.accent : (keeper ? StatusColor.kept : Color.clear),
                                  lineWidth: focusRing ? 3 : 2)
            }
            .overlay(alignment: .topLeading) {
                CompareBadges(number: i + 1, recommended: p.id == m.recommended).padding(Space.m)
            }
            .overlay(alignment: .topTrailing) { keeperToggle(p, index: i).padding(Space.m) }
            .id(p.id)
            .transition(.opacity)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(String(format: library.tr("surveyFrameA11y"), i + 1, count, gridTileAccessibilityLabel(p, library.lang)))
            .accessibilityValue([p.id == m.recommended ? library.tr("surveyBest") : nil,
                                 library.tr(keeper ? "surveyKeep" : "surveyOut")].compactMap { $0 }.joined(separator: ", "))
            .accessibilityAction(named: Text(library.tr("compareKeepOnly"))) {
                withMotion(.quick, reduceMotion: reduceMotion) { _ = session.pick(i + 1) }
            }
            .accessibilityAction(named: Text(library.tr(keeper ? "compareLeaveOut" : "compareAlsoKeep"))) {
                withMotion(.quick, reduceMotion: reduceMotion) { _ = session.toggleKeeper(i + 1) }
            }
            .accessibilityAction(named: Text(library.tr("surveyConfirm"))) { confirm(accepting: false) }
    }

    /// The tick in the corner of the large frame: in or out of the album, one click to change it (⇧+digit too).
    func keeperToggle(_ p: Photo, index i: Int) -> some View {
        let keeper = session.isKeeper(p.id)
        return Button {
            withMotion(.quick, reduceMotion: reduceMotion) { _ = session.toggleKeeper(i + 1) }
            focused = true
        } label: {
            Image(systemName: keeper ? "checkmark.circle.fill" : "circle")
                .font(TypeRole.sectionTitle)
                .foregroundStyle(keeper ? StatusColor.kept : Color.white.opacity(0.85))
                .shadow(radius: 4)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .help(library.tr(keeper ? "compareLeaveOut" : "compareAlsoKeep") + " (⇧\(i + 1))")
        .accessibilityHidden(true)
    }

    /// Under the large frame: what tells it apart, its faces, and "Keep Only This" when it is not the only keeper.
    func heroInfo(photo p: Photo, index i: Int, chips: [SurveyChip], faces: [Photo.Faces.Box]) -> some View {
        HStack(spacing: Space.l) {
            CompareChips(chips: chips)
            Spacer(minLength: 0)
            if !faces.isEmpty {
                HStack(spacing: Space.s) {
                    ForEach(faces.indices, id: \.self) { r in
                        FaceCrop(url: p.fileURL, box: faces[r], size: CompareMetrics.face)
                    }
                }
                .accessibilityHidden(true)
            }
            if session.keepers != [p.id] {
                Button {
                    withMotion(.quick, reduceMotion: reduceMotion) { _ = session.pick(i + 1) }
                    focused = true
                } label: {
                    Label(library.tr("compareKeepOnly"), systemImage: "checkmark.circle")
                }
                .buttonStyle(.bordered)
                .help(library.tr("compareKeepOnly") + " (\(i + 1))")
            }
        }
    }

    /// Every frame of the moment, small; centred when they fit, scrolling (following the focus) when they don't.
    @ViewBuilder
    func filmstrip(_ m: SurveyMoment, photos: [Photo], height: CGFloat, width: CGFloat) -> some View {
        let total = photos.reduce(CGFloat(0)) { $0 + height * CGFloat(SurveyFrame.ratio($1)) }
            + Space.s * CGFloat(max(photos.count - 1, 0))
        if total <= width {
            thumbs(m, photos: photos, height: height)
                .frame(maxWidth: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    thumbs(m, photos: photos, height: height)
                        .padding(.horizontal, Space.xs)
                }
                .onAppear {
                    // The suggested frame may be past the edge of a long strip: show it when the moment opens.
                    if m.frames.indices.contains(session.focus) { proxy.scrollTo(m.frames[session.focus], anchor: .center) }
                }
                .onChange(of: session.focus) { _, i in
                    guard m.frames.indices.contains(i) else { return }
                    withMotion(.settle, reduceMotion: reduceMotion) { proxy.scrollTo(m.frames[i], anchor: .center) }
                }
            }
        }
    }

    func thumbs(_ m: SurveyMoment, photos: [Photo], height: CGFloat) -> some View {
        HStack(spacing: Space.s) {
            ForEach(Array(photos.enumerated()), id: \.element.id) { i, p in
                CompareThumb(photo: p, number: i + 1, count: photos.count, height: height,
                             recommended: p.id == m.recommended, keeper: session.isKeeper(p.id),
                             focused: i == session.focus) { shift in
                    withMotion(.quick, reduceMotion: reduceMotion) {
                        if shift { _ = session.toggleKeeper(i + 1) } else { session.moveFocus(i - session.focus) }
                    }
                    focused = true
                }
                .id(p.id)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(library.tr("compareStripA11y"))
    }

    @ViewBuilder
    func row(_ m: SurveyMoment, photos: [Photo], faces: SurveyFaces, layout: SurveyLayout) -> some View {
        let chips = distinctChipsOf(m)
        let cells = ForEach(Array(photos.enumerated()), id: \.element.id) { i, p in
            let isFocused = i == session.focus
            SurveyFrame(photo: p, number: i + 1, count: photos.count,
                        height: CGFloat(isFocused ? layout.focusedHeight : layout.height),
                        recommended: p.id == m.recommended, keeper: session.isKeeper(p.id), focused: isFocused,
                        zoomed: zoomed, centre: $centre, chips: chips.indices.contains(i) ? chips[i] : [],
                        faces: faces.strip(frame: i),
                        activeFace: zoomed && faces.people > 1 ? session.face : nil) { shift in
                withMotion(.quick, reduceMotion: reduceMotion) {
                    if shift { session.toggleKeeper(i + 1) } else { session.pick(i + 1) }
                }
                focused = true
            }
            // A1: everything a click or a key does on a frame, as named VoiceOver actions on that frame.
            .accessibilityAction(named: Text(library.tr("barPick"))) {
                withMotion(.quick, reduceMotion: reduceMotion) { _ = session.pick(i + 1) }
            }
            .accessibilityAction(named: Text(library.tr("barAdd"))) {
                guard !session.isKeeper(p.id) else { return }
                withMotion(.quick, reduceMotion: reduceMotion) { _ = session.toggleKeeper(i + 1) }
            }
            .accessibilityAction(named: Text(library.tr("barLeaveOut"))) {
                guard session.isKeeper(p.id) else { return }
                withMotion(.quick, reduceMotion: reduceMotion) { _ = session.toggleKeeper(i + 1) }
            }
            .accessibilityAction(named: Text(library.tr("surveyConfirm"))) { confirm(accepting: false) }
            .id(p.id)
        }
        if layout.filmstrip {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: Space.l) { cells }
                        .padding(.horizontal, Space.xs)
                }
                .onChange(of: session.focus) { _, i in
                    guard m.frames.indices.contains(i) else { return }
                    withMotion(.settle, reduceMotion: reduceMotion) { proxy.scrollTo(m.frames[i], anchor: .center) }
                }
            }
        } else {
            HStack(alignment: .top, spacing: Space.l) { cells }
                .frame(maxWidth: .infinity)
        }
    }

    func footer(_ m: SurveyMoment) -> some View {
        HStack(spacing: Space.l) {
            let kept = session.keepers.count
            Text(kept == 0 ? library.tr("surveyNoKeeper") : String(format: library.tr("surveyTally"), kept, m.frames.count - kept))
                .font(TypeRole.supporting.weight(.semibold)).monospacedDigit()
                .foregroundStyle(kept == 0 ? StatusColor.look : Color.secondary)
                .contentTransition(.numericText(value: Double(kept)))
                .motionAnimation(.quick, value: kept)
            Spacer(minLength: 0)
            // R5: two buttons. Next applies the keepers shown (the suggestion when untouched); A (accept the
            // suggestion) and ⌫ (back) stay keys, listed in the shortcut bar and the keys card.
            GlassEffectContainer(spacing: Space.l) {
                HStack(spacing: Space.l) {
                    Button { skip() } label: { Label(library.tr("surveySkip"), systemImage: "forward") }
                        .buttonStyle(.glass).help(library.tr("keySkipMoment") + " (S)")
                    Button { confirm(accepting: false) } label: {
                        Label(library.tr("surveyNext"), systemImage: "return")
                            .labelStyle(TrailingIconLabel())
                            .frame(minWidth: Space.giant * 3)
                    }
                    .buttonStyle(.glassProminent).tint(StatusColor.kept).help(library.tr("keyConfirm") + " (↩)")
                }
                .controlSize(.large)
            }
        }
    }

    var completion: some View {
        let c = session.counts
        return VStack(spacing: Space.xl) {
            Image(systemName: "checkmark.seal.fill").font(TypeRole.heroSymbol).foregroundStyle(StatusColor.kept)
                .symbolBounce(on: session.history.count)
                .accessibilityHidden(true)
            Text(library.tr("surveyDoneTitle")).font(TypeRole.pageTitle).foregroundStyle(.white)
            Text(String(format: library.tr("surveyTally"), c.kept, c.leftOut))
                .font(TypeRole.body).foregroundStyle(.secondary).monospacedDigit()
            Button { end(true) } label: {
                Label(singlesNext > 0 ? String(format: library.tr("surveyDoneNext"), Strings.photos(singlesNext, library.lang))
                                      : library.tr(standalone ? "surveyContinue" : "surveyDoneAlbum"),
                      systemImage: "arrow.right")
                    .labelStyle(TrailingIconLabel())
            }
            .buttonStyle(.glassProminent).controlSize(.extraLarge)
        }
        .motionTransition(.scale(scale: 0.94).combined(with: .opacity))
    }

    // MARK: keys

    func handle(_ press: KeyPress) -> KeyPress.Result {
        let key = surveyKey(press)
        if press.phase == .up {
            guard key == .space, holdZoom else { return .ignored }
            holdZoom = false
            return .handled
        }
        var mods: ReviewKeyModifiers = []
        if press.modifiers.contains(.shift) { mods.insert(.shift) }
        if press.modifiers.contains(.command) { mods.insert(.command) }
        if press.modifiers.contains(.option) { mods.insert(.option) }
        if press.modifiers.contains(.control) { mods.insert(.control) }
        guard let key else { return .ignored }
        // A3: Tab (and ⇧Tab) is "next face" only while zoomed; otherwise it passes through, so Full Keyboard Access
        // can reach the buttons and Tab never changes the view. N is "next face" at any time.
        if key == .tab && (!zoomed || mods.contains(.shift)) { return .ignored }
        guard let action = ReviewKeymap.action(for: key, modifiers: mods, in: .survey) else { return .ignored }
        perform(action)
        return .handled
    }

    func surveyKey(_ press: KeyPress) -> ReviewKey? {
        // Digits by their physical key, so ⇧1 is "1 with Shift" on every layout (it types "!" on a US keyboard).
        if let e = NSApp.currentEvent, e.type == .keyDown || e.type == .keyUp,
           let n = ReviewKeymap.digit(forKeyCode: e.keyCode) { return .digit(n) }
        let k = press.key
        if k == .rightArrow { return .right }
        if k == .leftArrow { return .left }
        if k == .upArrow { return .up }
        if k == .downArrow { return .down }
        if k == .space { return .space }
        if k == .escape { return .escape }
        if k == .return { return .returnKey }
        if k == .tab { return .tab }
        if k == .delete || k == .deleteForward || press.characters == "\u{8}" || press.characters == "\u{7F}" { return .delete }
        return press.characters.isEmpty ? nil : .character(press.characters)
    }

    func perform(_ a: KeyAction) {
        // With the keys card open only ? and esc work (no decision on a moment behind the card).
        if showKeys && a != .command(.keys) && a != .command(.close) { return }
        if session.finished {
            switch a {
            case .command(.confirm), .command(.accept), .command(.close): end(true)
            case .command(.back): back()
            case .command(.keys): showKeys.toggle()
            default: break
            }
            return
        }
        switch a {
        case .pick(let n): withMotion(.quick, reduceMotion: reduceMotion) { _ = session.pick(n) }
        case .toggleKeeper(let n): withMotion(.quick, reduceMotion: reduceMotion) { _ = session.toggleKeeper(n) }
        case .command(let c):
            switch c {
            case .confirm: confirm(accepting: false)
            case .accept: confirm(accepting: true)
            case .focusNext: withMotion(.quick, reduceMotion: reduceMotion) { session.moveFocus(1) }
            case .focusPrevious: withMotion(.quick, reduceMotion: reduceMotion) { session.moveFocus(-1) }
            case .keep: withMotion(.quick, reduceMotion: reduceMotion) { session.keepFocused() }
            case .leaveOut: withMotion(.quick, reduceMotion: reduceMotion) { session.leaveOutFocused() }
            case .nextFace: nextFace()
            case .zoom: toggleZoom()
            case .zoomHold: if !holdZoom { centreOnFace(); holdZoom = true }
            case .back: back()
            case .favourite: favourite()
            case .skip: skip()
            case .keys: showKeys.toggle()
            case .close: if showKeys { showKeys = false } else { end(false) }
            default: break
            }
        }
    }

    func automationKey() {
        let k: ReviewKey? = switch library.automationKey {
        case "right": ReviewKey.right
        case "left": ReviewKey.left
        case "back": ReviewKey.delete
        case "skip": ReviewKey.character("s")
        case "esc": ReviewKey.escape
        case "favourite": ReviewKey.character("f")
        case "keys": ReviewKey.character("?")
        case "pick1": ReviewKey.digit(1)
        case "pick2": ReviewKey.digit(2)
        case "confirm": ReviewKey.returnKey
        case "accept": ReviewKey.character("a")
        case "zoom": zoom ? nil : ReviewKey.character("z")
        case "unzoom": zoom ? ReviewKey.character("z") : nil
        default: nil
        }
        if let k, let a = ReviewKeymap.action(for: k, in: .survey) { perform(a) }
    }

    // MARK: actions

    /// Return (or A): the decision is written, the next moment comes in at once; the confirmed frames are drawn
    /// once more on top (keepers lift, the others drop) without taking any input.
    func confirm(accepting: Bool) {
        guard let m = session.current else { return }
        let previous = Dictionary(uniqueKeysWithValues: m.frames.map { ($0, library.marksOf($0)) })
        let previousKeeper = m.chosenByOwner ? m.recommended : nil
        var next = session
        let decision = accepting ? next.accept(previous: previous, previousKeeper: previousKeeper)
                                 : next.confirm(previous: previous, previousKeeper: previousKeeper)
        guard let d = decision else { return }
        library.applySurvey(d)
        let pos = session.position
        forward = true
        departure = reduceMotion || layout == .large ? nil : SurveyDeparture(frames: m.frames, keepers: Set(d.keepers))
        withMotion(.arrive, reduceMotion: reduceMotion) {
            session = next
            zoom = false
            holdZoom = false
        }
        clearDeparture()
        AccessibilityNotification.Announcement(String(format: library.tr("surveyConfirmedA11y"), pos.number, pos.count, d.keepers.count)).post()
        if session.finished { startCompletion() }
    }

    func skip() {
        guard session.current != nil else { return }
        forward = true
        departure = nil
        withMotion(.arrive, reduceMotion: reduceMotion) { session.skip() }
        if session.finished { startCompletion() }
    }

    /// ⌫ / ⌘Z: the previous moment again, its frames' marks and keeper restored.
    func back() {
        completionTask?.cancel()
        guard session.canGoBack else { return }
        forward = false
        departure = nil
        var e: SurveyEntry?
        withMotion(.settle, reduceMotion: reduceMotion) { e = session.back() }
        guard let e else { return }
        library.undoSurvey(e)
        AccessibilityNotification.Announcement(String(format: library.tr("surveyBackA11y"), e.index + 1)).post()
    }

    /// F: favourite on the focused frame; a favourite is in the album, so it becomes a keeper too.
    func favourite() {
        guard let id = session.focusedId else { return }
        library.toggleFavourite(id)
        if library.photo(id)?.favorite == true { withMotion(.quick, reduceMotion: reduceMotion) { session.keepFocused() } }
    }

    func toggleZoom() {
        guard session.current != nil else { return }
        if zoom { zoom = false; holdZoom = false; return }
        centreOnFace()
        zoom = true
    }

    func nextFace() {
        guard let m = session.current else { return }
        session.nextFace(people: faces(m).people)
        centreOnFace()
        if !zoomed { zoom = true }
    }

    func centreOnFace() {
        guard let m = session.current else { return }
        let boxes = session.focusedId.flatMap { library.photo($0) }?.faces?.boxes
        centre = faces(m).zoomTarget(person: session.face, frame: session.focus, fallback: boxes)
    }

    /// A new moment always opens on whole photos (M15c: the close-call auto zoom showed only skin; Z zooms).
    func momentChanged() {
        holdZoom = false
        zoom = false
    }

    func clearDeparture() {
        guard let token = departure?.token else { return }
        Task {
            try? await Task.sleep(for: .seconds(motionBudget))
            if departure?.token == token { departure = nil }
        }
    }

    /// The last moment is done: a short completion moment, then the review moves on by itself (Return: now,
    /// ⌫: back to the last moment instead).
    func startCompletion() {
        completionTask?.cancel()
        completionTask = Task {
            try? await Task.sleep(for: .milliseconds(1400))
            if !Task.isCancelled && session.finished { end(true) }
        }
    }

    func end(_ finished: Bool) {
        completionTask?.cancel()
        completionTask = nil
        holdZoom = false
        onEnd(finished && session.finished)
    }
}

/// One frame of a moment in Survey: the photo (zoomable, in sync with the others), its number and badges, up to
/// three reason chips and the faces strip.
struct SurveyFrame: View {
    @EnvironmentObject var library: LibraryModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static let chipHeight = Space.xxxl
    static let maxFace = Space.giant + Space.xxxl
    let photo: Photo
    let number: Int
    let count: Int
    let height: CGFloat
    let recommended: Bool
    let keeper: Bool
    let focused: Bool
    let zoomed: Bool
    @Binding var centre: ZoomPoint
    /// The chips that tell this frame apart from the others (M15c: shared chips are left out).
    let chips: [SurveyChip]
    /// This frame's faces, one per person in the same order under every frame (nil: not found here).
    let faces: [Photo.Faces.Box?]
    /// The person N (or Tab while zoomed) is on (ringed in every frame).
    let activeFace: Int?
    /// Click (true with ⇧).
    let tap: (Bool) -> Void

    static func ratio(_ p: Photo) -> Double { Double(p.width ?? 3) / Double(max(p.height ?? 2, 1)) }

    var body: some View {
        let ratio = Self.ratio(photo)
        let width = height * CGFloat(ratio)
        VStack(alignment: .leading, spacing: Space.s) {
            ZoomablePhoto(url: photo.fileURL, ratio: ratio, pixelWidth: photo.width, zoomed: zoomed && !photo.isVideo,
                          centre: $centre)
                .frame(width: width, height: height)
                .overlay {
                    RoundedRectangle(cornerRadius: Radius.medium)
                        .strokeBorder(focused ? StatusColor.accent : (keeper ? StatusColor.kept : Color.clear),
                                      lineWidth: focused ? 3 : 2)
                }
                .overlay(alignment: .topLeading) { badges.padding(Space.m) }
                .overlay(alignment: .topTrailing) { state.padding(Space.m) }
                // Kept frames stand up; the others sit back (dimmer, a little lower), so the choice reads at a glance.
                .opacity(keeper ? 1 : 0.62)
                .saturation(keeper ? 1 : 0.75)
                .offset(y: keeper || reduceMotion ? 0 : Space.s)
                .motionAnimation(.quick, value: keeper)
                .motionAnimation(.quick, value: focused)
                .motionAnimation(.settle, value: height)
            CompareChips(chips: chips).frame(height: Self.chipHeight, alignment: .leading)
            if !faces.isEmpty { faceStrip(width: width) }
        }
        .frame(width: width, alignment: .leading)
        .contentShape(.rect)
        .onTapGesture { tap(NSEvent.modifierFlags.contains(.shift)) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(format: library.tr("surveyFrameA11y"), number, count, gridTileAccessibilityLabel(photo, library.lang)))
        .accessibilityValue([recommended ? library.tr("surveyBest") : nil, library.tr(keeper ? "surveyKeep" : "surveyOut")]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(focused ? [.isImage, .isSelected] : .isImage)
        .accessibilityAction { tap(false) }
    }

    var badges: some View {
        HStack(spacing: Space.xs) {
            Text("\(number)").font(TypeRole.label.weight(.bold)).monospacedDigit()
                .padding(.horizontal, Space.s).padding(.vertical, Space.xxs)
                .background(.regularMaterial, in: .rect(cornerRadius: Radius.small))
            if recommended {
                Label(library.tr("surveyBest"), systemImage: "sparkles")
                    .font(TypeRole.label.weight(.semibold))
                    .padding(.horizontal, Space.s).padding(.vertical, Space.xxs)
                    .background(.regularMaterial, in: .capsule)
            }
        }
    }

    var state: some View {
        Image(systemName: keeper ? "checkmark.circle.fill" : "circle")
            .font(TypeRole.sectionTitle)
            .foregroundStyle(keeper ? StatusColor.kept : Color.white.opacity(0.8))
            .shadow(radius: 4)
            .symbolBounce(on: keeper)
            .contentTransition(.symbolEffect(.replace))
            .help(library.tr(keeper ? "surveyKeep" : "surveyOut"))
    }

    func faceStrip(width: CGFloat) -> some View {
        let n = CGFloat(max(faces.count, 1))
        let size = min(Self.maxFace, max(Space.xxxl, (width - Space.s * (n - 1)) / n))
        return HStack(spacing: Space.s) {
            ForEach(faces.indices, id: \.self) { r in
                Group {
                    if let b = faces[r] {
                        FaceCrop(url: photo.fileURL, box: b, size: size)
                    } else {
                        // Not found in this frame: an empty slot keeps the people lined up (M15c: no "?" badge).
                        Color.clear.frame(width: size, height: size)
                    }
                }
                .overlay { Circle().strokeBorder(StatusColor.accent, lineWidth: activeFace == r ? 3 : 0) }
            }
        }
    }
}

/// The confirmed moment's frames, once more, for the hand-off: keepers lift away, the others drop. Never takes input.
struct SurveyDepartingRow: View {
    @EnvironmentObject var library: LibraryModel
    let departure: SurveyDeparture
    let height: CGFloat
    @State private var gone = false

    var body: some View {
        HStack(alignment: .top, spacing: Space.l) {
            ForEach(departure.frames, id: \.self) { id in
                if let p = library.photo(id) {
                    let keep = departure.keepers.contains(id)
                    Thumbnail(url: p.fileURL, side: 1024, fill: false)
                        .frame(width: height * CGFloat(SurveyFrame.ratio(p)), height: height)
                        .clipShape(.rect(cornerRadius: Radius.medium))
                        .scaleEffect(gone ? (keep ? 1.03 : 0.94) : 1)
                        .offset(y: gone ? (keep ? -Space.huge : Space.giant * 2) : 0)
                        .opacity(gone ? 0 : 1)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { withMotion(.drop) { gone = true } }
    }
}

/// "Moment 3 of 12" as a ring.
struct SurveyProgressRing: View {
    let progress: Double
    var body: some View {
        ZStack {
            Circle().stroke(.tertiary, lineWidth: 3)
            Circle().trim(from: 0, to: CGFloat(max(0, min(1, progress))))
                .stroke(StatusColor.kept, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .motionAnimation(.settle, value: progress)
        }
        .accessibilityHidden(true)
    }
}

/// The always-visible keys at the bottom of the review (M14c), from `ReviewKeymap.bar`.
struct ShortcutBar: View {
    @EnvironmentObject var library: LibraryModel
    let context: ReviewContext

    var body: some View {
        HStack(spacing: Space.xl) {
            ForEach(ReviewKeymap.bar(context), id: \.textKey) { e in
                HStack(spacing: Space.xs) {
                    Text(e.keys).font(TypeRole.caption.weight(.semibold)).monospaced()
                        .padding(.horizontal, Space.s).padding(.vertical, Space.xxs)
                        .background(.ultraThinMaterial, in: .rect(cornerRadius: Radius.small))
                    Text(library.tr(e.textKey)).font(TypeRole.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(library.tr("barA11y"))
    }
}

// MARK: Compare parts (M15c)

enum CompareMetrics {
    /// The strip's height range under the large frame.
    static let stripMin: CGFloat = Space.giant + Space.xxxl
    static let stripMax: CGFloat = Space.giant * 2 + Space.xxxl
    /// The line under the large frame (chips, faces, Keep Only This).
    static let infoHeight: CGFloat = Space.giant
    static let face: CGFloat = Space.xxxl + Space.l
    /// From this width a frame other than the suggestion is shown next to it (two large photos).
    static let pairMinWidth: CGFloat = Space.giant * 18
}

/// "3" and "Suggested" in the corner of a frame.
struct CompareBadges: View {
    @EnvironmentObject var library: LibraryModel
    let number: Int
    let recommended: Bool

    var body: some View {
        HStack(spacing: Space.xs) {
            Text("\(number)").font(TypeRole.label.weight(.bold)).monospacedDigit()
                .padding(.horizontal, Space.s).padding(.vertical, Space.xxs)
                .background(.regularMaterial, in: .rect(cornerRadius: Radius.small))
            if recommended {
                Label(library.tr("surveyBest"), systemImage: "sparkles")
                    .font(TypeRole.label.weight(.semibold))
                    .padding(.horizontal, Space.s).padding(.vertical, Space.xxs)
                    .background(.regularMaterial, in: .capsule)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The chips that tell a frame apart (problems orange, strengths green); nothing when the frames are alike.
struct CompareChips: View {
    @EnvironmentObject var library: LibraryModel
    let chips: [SurveyChip]

    var body: some View {
        HStack(spacing: Space.xs) {
            ForEach(chips, id: \.self) { c in
                Label(library.tr(c.textKey), systemImage: c.symbol)
                    .font(TypeRole.caption.weight(.medium)).lineLimit(1)
                    .padding(.horizontal, Space.s).padding(.vertical, Space.xxs)
                    .background((c.positive ? StatusColor.kept : StatusColor.look).opacity(0.22), in: .capsule)
                    .foregroundStyle(c.positive ? StatusColor.kept : StatusColor.look)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// One frame in the strip: number, a tick when kept, a sparkle on the suggested one, a ring on the one shown large.
/// Click shows it large; ⇧-click keeps it too or leaves it out.
struct CompareThumb: View {
    @EnvironmentObject var library: LibraryModel
    let photo: Photo
    let number: Int
    let count: Int
    let height: CGFloat
    let recommended: Bool
    let keeper: Bool
    let focused: Bool
    let tap: (Bool) -> Void

    var body: some View {
        let width = height * CGFloat(SurveyFrame.ratio(photo))
        Thumbnail(url: photo.fileURL, side: 512, fill: true)
            .frame(width: width, height: height)
            .clipShape(.rect(cornerRadius: Radius.small))
            .overlay {
                RoundedRectangle(cornerRadius: Radius.small)
                    .strokeBorder(focused ? StatusColor.accent : Color.clear, lineWidth: 3)
            }
            .overlay(alignment: .topLeading) {
                Text("\(number)").font(TypeRole.caption.weight(.bold)).monospacedDigit()
                    .padding(.horizontal, Space.xs).padding(.vertical, Space.xxs)
                    .background(.regularMaterial, in: .rect(cornerRadius: Radius.small))
                    .padding(Space.xs)
            }
            .overlay(alignment: .topTrailing) {
                if keeper {
                    Image(systemName: "checkmark.circle.fill")
                        .font(TypeRole.label).symbolRenderingMode(.palette).foregroundStyle(.white, StatusColor.kept)
                        .padding(Space.xs)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if recommended {
                    Image(systemName: "sparkles").font(TypeRole.caption.weight(.semibold))
                        .padding(Space.xxs)
                        .background(.regularMaterial, in: .circle)
                        .padding(Space.xs)
                }
            }
            .opacity(keeper || focused ? 1 : 0.6)
            .motionAnimation(.quick, value: focused)
            .motionAnimation(.quick, value: keeper)
            .contentShape(.rect)
            .onTapGesture { tap(NSEvent.modifierFlags.contains(.shift)) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(format: library.tr("surveyFrameA11y"), number, count, gridTileAccessibilityLabel(photo, library.lang)))
            .accessibilityValue([recommended ? library.tr("surveyBest") : nil, library.tr(keeper ? "surveyKeep" : "surveyOut")]
                .compactMap { $0 }.joined(separator: ", "))
            .accessibilityHint(library.tr("compareShowFrame"))
            .accessibilityAddTraits(focused ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { tap(false) }
    }
}
