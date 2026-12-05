import CuratorCore
import SwiftUI

// MARK: the stage's own state

/// What the sorting stage has shown so far. The verdicts always come from the library; this only says how far
/// the show has got: which photos have flown in, which verdicts are shown, which frames are stacked.
/// Acts run one after another in a queue; every act checks its generation after each pause, so a replay or an
/// album switch makes a running act stop writing at once.
@MainActor final class StageModel: ObservableObject {
    enum Act { case idle, arrival, quality, moments }
    struct Gather: Equatable { let keeper: Int; let layer: Int }

    @Published var arrived = Set<Int>()
    @Published var revealed = Set<Int>()
    @Published var stackedShown = Set<Int>()
    @Published var lifting = Set<Int>()
    @Published var scanning = Set<Int>()
    @Published var gathering: [Int: Gather] = [:]
    @Published var settled = false
    /// M15 (3B, signature 2): counts the times the analysis really finished on screen (not a page opening on a
    /// finished album), so the completion moment plays once per finish.
    @Published private(set) var completions = 0
    @Published var act: Act = .idle
    @Published var images: [Int: NSImage] = [:]
    @Published var aspects: [Int: Double] = [:]
    /// The photos the stage shows (the second file of a RAW+JPEG or Live Photo pair follows its primary, as in
    /// the export) and their verdicts, refreshed once per data change.
    @Published private(set) var shown: [Photo] = []
    @Published private(set) var verdicts: [Int: SortVerdict] = [:]
    /// The analysis passed the face check (its results are worth reading before the moments are built).
    var sawFaces = false
    /// The owner skipped the animation (Space or Esc): the stage shows every change at once until a replay or
    /// another album.
    @Published private(set) var skipped = false

    var busy: Bool { act != .idle }
    /// More photos than the stage animates one by one (`stageChoreographyLimit`): shown at once in a grid.
    var large: Bool { !stageAnimatesEachPhoto(shown.count) }
    /// M14c: the photos do not fit above the trays even at the smallest tile, so the stage shows its scrolling
    /// grid (set by the grid while it is on screen). No flying tiles then: nothing could be seen of them.
    @Published private(set) var overflowing = false
    /// No per-photo animation: skipped, too many photos, or they do not fit.
    var instant: Bool { skipped || large || overflowing }

    func setOverflowing(_ on: Bool) {
        guard on != overflowing else { return }
        overflowing = on
        if on { sync() } else { reconcile() }
    }

    weak var library: LibraryModel?
    var motion = true
    private var trip: String?
    private var generation = 0
    private var queue: Task<Void, Never>?
    private var queued = Set<Int>()              // arrivals waiting in the queue
    private var actPending = false               // a quality or moments act is queued or running
    private var loading = Set<Int>()
    private var toLoad: [Photo] = []
    private var loaders = 0
    private var pendingImages: [Int: NSImage] = [:]
    private var flushScheduled = false

    /// Opening the page: a finished album shows its overview at once; a running analysis is followed live.
    func attach(_ lib: LibraryModel) {
        library = lib
        if trip != lib.tripId { reset(to: lib.tripId) }
        refresh()
        if lib.pendingReplay { lib.pendingReplay = false; replay(); return }
        if !lib.analysing && arrived.isEmpty && !shown.isEmpty { showAll(); return }
        sync()
    }

    /// "Skip animation": the running and queued acts stop, everything is shown where it belongs at once.
    func skip() {
        skipped = true
        snap()
    }

    /// Shows the current state without animation: every photo arrived, verdicts that are known shown, frames
    /// stacked once the analysis is over, the overview when nothing runs.
    private func snap() {
        guard let lib = library else { return }
        generation += 1
        queue?.cancel(); queue = nil
        queued = []; actPending = false
        lifting = []; scanning = []; gathering = [:]
        let ids = present(shown)
        let arrivedBefore = arrived                     // empty: the page has only just opened
        arrived = ids
        revealed = Set(shown.filter(hasResults).map(\.id))
        // M13: while the analysis runs, frames of a settled day stack at once (no per-photo animation).
        stackedShown = lib.analysing ? Set(shown.filter { lib.sortStream.isSettled($0.id) }.map(\.id)) : ids
        act = .idle
        let wasSettled = settled
        settled = !lib.analysing && !shown.isEmpty
        if settled && !wasSettled && !arrivedBefore.isEmpty { completions += 1 }
        load(shown)
    }

    private func reset(to id: String?) {
        generation += 1
        queue?.cancel(); queue = nil
        trip = id
        arrived = []; revealed = []; stackedShown = []; lifting = []; scanning = []; gathering = [:]
        settled = false; act = .idle; queued = []; actPending = false; sawFaces = false; skipped = false
        images = [:]; aspects = [:]; loading = []; toLoad = []; pendingImages = [:]
    }

    private func refresh() {
        guard let lib = library else { return }
        let s = lib.photos.filter { $0.pairedWith == nil }
        shown = s
        verdicts = Dictionary(uniqueKeysWithValues: s.map { ($0.id, sortVerdict($0)) })
    }

    private func showAll() {
        let ids = Set(shown.map(\.id))
        arrived = ids
        revealed = Set(shown.filter(hasResults).map(\.id))
        stackedShown = ids
        settled = true
        load(shown)
    }

    /// Follows the library: new photos fly in, verdicts play out once they are known, then the overview.
    func sync() {
        guard let lib = library else { return }
        if trip != lib.tripId { reset(to: lib.tripId) }
        refresh()
        let present = Set(shown.map(\.id))
        if !arrived.isSubset(of: present) {             // photos left the album (Finish album)
            arrived.formIntersection(present); revealed.formIntersection(present); stackedShown.formIntersection(present)
        }
        if instant { snap(); return }
        let new = shown.filter { !arrived.contains($0.id) && !queued.contains($0.id) }
        if !new.isEmpty {
            animate(.quick) { settled = false }
            load(new)
            queued.formUnion(new.map(\.id))
            let gen = generation
            enqueue { await self.arrive(new.map(\.id), gen); if gen == self.generation { self.reconcile() } }
        }
        reconcile()
    }

    /// What is still to show, in order: verdicts (as soon as every photo has its results), then the moments
    /// (once the analysis is over), then the overview. Runs after every act, so nothing is left unshown.
    func reconcile() {
        guard let lib = library, !actPending, queued.isEmpty, !instant else { return }
        let ready = readyFilter()
        let waiting = shown.filter { arrived.contains($0.id) && hasResults($0) && !revealed.contains($0.id) && ready($0) }
        if !waiting.isEmpty {
            schedule { gen in await self.quality(gen) }
            return
        }
        // M13: the frames of a settled day stack while later days are still being read.
        if shown.contains(where: { verdicts[$0.id] == .stacked && arrived.contains($0.id) && !stackedShown.contains($0.id) && ready($0) }) {
            schedule { gen in await self.moments(gen) }
            return
        }
        guard !lib.analysing else { return }
        if !settled && !shown.isEmpty && present(shown).isSubset(of: arrived) {
            animate(.settle) { settled = true; act = .idle }
            completions += 1
        }
    }

    private func present(_ photos: [Photo]) -> Set<Int> { Set(photos.map(\.id)) }

    /// Which photos may show their verdict now (M13). Nothing runs: all. While the analysis runs: the photos of
    /// the days the event stream reports as settled, or every photo once all have results (an engine without the
    /// stream, as before).
    private func readyFilter() -> (Photo) -> Bool {
        guard let lib = library, lib.analysing else { return { _ in true } }
        let stream = lib.sortStream
        if shown.allSatisfy(hasResults) { return { _ in true } }
        return { stream.isSettled($0.id) }
    }

    /// "Replay the sorting": everything flies again, from the folders to the overview.
    func replay() {
        skipped = false
        if large { snap(); return }                        // too many photos to fly one by one
        generation += 1
        queue?.cancel(); queue = nil
        let gen = generation
        animate(.fade) {
            arrived = []; revealed = []; stackedShown = []; lifting = []; scanning = []; gathering = [:]
            settled = false; act = .idle
        }
        let ids = shown.map(\.id)
        queued = Set(ids); actPending = true
        load(shown)
        enqueue {
            await self.pause(0.5)
            guard gen == self.generation else { return }
            await self.arrive(ids, gen)
            guard gen == self.generation else { return }
            await self.quality(gen)
            guard gen == self.generation else { return }
            await self.moments(gen)
            guard gen == self.generation else { return }
            self.actPending = false
            self.reconcile()
        }
    }

    private func schedule(_ step: @escaping @MainActor (Int) async -> Void) {
        actPending = true
        let gen = generation
        enqueue {
            await step(gen)
            guard gen == self.generation else { return }
            self.actPending = false
            self.reconcile()
        }
    }

    private func enqueue(_ step: @escaping @MainActor () async -> Void) {
        let previous = queue
        queue = Task { @MainActor in
            await previous?.value
            if Task.isCancelled { return }
            await step()
        }
    }

    private func pause(_ s: Double) async { try? await Task.sleep(for: .milliseconds(Int(s * 1000))) }

    /// A named motion; with Reduce Motion on it becomes the short cross-fade (`Motion`).
    private func animate(_ token: MotionToken, _ change: () -> Void) {
        withMotion(token, reduceMotion: !motion, change)
    }

    /// Thumbnails come from macOS (Quick Look), eight at a time, in time order; they reach the page in small
    /// batches so the stage is not redrawn for every single one.
    private func load(_ photos: [Photo]) {
        guard !large else { return }                       // the grid loads its own thumbnails as they scroll in
        let todo = photos.filter { !loading.contains($0.id) && images[$0.id] == nil }
        loading.formUnion(todo.map(\.id))
        toLoad.append(contentsOf: todo)
        while loaders < 8 && !toLoad.isEmpty {
            loaders += 1
            Task { @MainActor in
                while !toLoad.isEmpty {
                    let p = toLoad.removeFirst()
                    if let img = await ThumbnailCache.shared.image(for: p.fileURL, side: 260) {
                        pendingImages[p.id] = img
                        scheduleFlush()
                    }
                }
                loaders -= 1
            }
        }
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            flushScheduled = false
            let batch = pendingImages
            pendingImages = [:]
            for (id, img) in batch {
                images[id] = img
                if img.size.height > 0 { aspects[id] = img.size.width / img.size.height }
            }
        }
    }

    // Act 1: photos fly from their folders into the album, in time order, a few per frame when there are many.
    private func arrive(_ ids: [Int], _ gen: Int) async {
        guard gen == generation else { return }
        act = .arrival
        let steps = min(ids.count, 45)
        let per = max(1, Int((Double(ids.count) / Double(max(1, steps))).rounded(.up)))
        let gap = stagger(steps, total: 3.0, min: 0.03, max: 0.09)
        for start in stride(from: 0, to: ids.count, by: per) {
            guard gen == generation else { return }
            let chunk = ids[start..<min(ids.count, start + per)]
            animate(.arrive) { arrived.formUnion(chunk) }
            queued.subtract(chunk)
            await pause(gap)
        }
        if gen == generation { act = .idle }
    }

    // Act 2: every judged photo gets its verdict; a few blurry ones lift first and then drop into "Removed".
    private func quality(_ gen: Int) async {
        guard gen == generation else { return }
        act = .quality
        await pause(0.4)
        guard gen == generation else { return }
        let ready = readyFilter()
        let todo = shown.filter { arrived.contains($0.id) && hasResults($0) && !revealed.contains($0.id) && ready($0) }
        let lift = motion && todo.filter { verdicts[$0.id] == .removed }.count <= 12
        let steps = min(todo.count, 60)
        let per = max(1, Int((Double(todo.count) / Double(max(1, steps))).rounded(.up)))
        let gap = stagger(steps, total: 3.0, min: 0.03, max: 0.08)
        var batch: [Int] = []
        func flush() async {
            guard !batch.isEmpty else { return }
            let ids = batch; batch = []
            scanning.formUnion(ids)
            animate(.quick) { revealed.formUnion(ids) }
            await pause(gap)
            scanning.subtract(ids)
        }
        for p in todo {
            guard gen == generation else { return }
            if lift && verdicts[p.id] == .removed {
                await flush()
                guard gen == generation else { return }
                scanning.insert(p.id)
                animate(.quick) { _ = lifting.insert(p.id) }
                await pause(0.3)
                guard gen == generation else { return }
                animate(.drop) { _ = revealed.insert(p.id); _ = lifting.remove(p.id) }
                scanning.remove(p.id)
                await pause(0.12)
            } else {
                batch.append(p.id)
                if batch.count >= per { await flush() }
            }
        }
        guard gen == generation else { return }
        await flush()
        if gen == generation { act = .idle }
    }

    // Act 3: near-identical frames slide onto the best one (when it is in the album), then into "Stacked".
    private func moments(_ gen: Int) async {
        guard gen == generation else { return }
        act = .moments
        let ready = readyFilter()
        let extras = shown.filter { verdicts[$0.id] == .stacked && arrived.contains($0.id) && !stackedShown.contains($0.id) && ready($0) }
        let groups = Dictionary(grouping: extras) { $0.duplicate?.group ?? -1 }
        let gap = stagger(groups.count, total: 4.0, min: 0.05, max: 0.5)
        for (g, frames) in groups.sorted(by: { $0.key < $1.key }) {
            guard gen == generation else { return }
            let keeper = shown.first { $0.duplicate?.group == g && $0.duplicate?.keeper == true }
            let inAlbum = keeper.map { arrived.contains($0.id) && [.album, .check].contains(verdicts[$0.id]) } ?? false
            if let k = keeper, inAlbum, groups.count <= 40, motion {
                animate(.stack) {
                    for (i, f) in frames.enumerated() { gathering[f.id] = Gather(keeper: k.id, layer: i + 1) }
                }
                await pause(0.45)
                guard gen == generation else { return }
            }
            animate(.stack) {
                for f in frames { gathering[f.id] = nil; stackedShown.insert(f.id) }
            }
            await pause(gap)
        }
        if gen == generation { act = .idle }
    }
}

// MARK: the page

private enum StagePlace: Equatable { case source, album, onKeeper(Int, Int), tray(SortVerdict, Int) }

private struct TileFrame: Equatable {
    var rect: CGRect
    var rotation: Double = 0
    var z: Double = 10
    var hidden = false
}

/// Everything the page needs for one drawing, computed in one pass over the photos.
private struct StageScene {
    var places: [Int: StagePlace] = [:]
    var trays: [SortVerdict: [Int]] = [:]
    var stackedBehind: [Int: Int] = [:]          // keeper id -> frames stacked behind it
    var counts = StageCounts()
    var bySource: [Int: (arrived: Int, total: Int)] = [:]
}

/// The sorting stage (M12): photos fly in by day, a light sweep follows the analysis, blurry ones drop into
/// "Removed", near-identical frames stack behind the best one, and everything settles into one overview with
/// three trays. Every photo can be put back from its tray.
struct SortingStage: View {
    @EnvironmentObject var library: LibraryModel
    @StateObject private var stage = StageModel()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var openTray: SortVerdict?
    /// The album tile with keyboard focus once the stage has settled (M12e, #14): arrows move, Space is Quick Look.
    @FocusState private var focusedTile: Int?

    var body: some View {
        GeometryReader { g in
            let geo = StageGeometry(size: g.size, settled: stage.settled)
            let scene = makeScene()
            let flow = stage.large ? StageFlow() : stageFlow(albumItems(scene), in: geo.albumRect, maxHeight: stage.settled ? 230 : 170)
            // Too many photos, or photos that do not fit above the trays even at the smallest tile (M14c: while
            // the analysis runs too, not only once settled): a scrollable grid by day, clipped to the album area,
            // so no photo is drawn over the trays. Up to the limit and while they fit, the animation stays.
            let grid = stage.large || !flow.fits || flow.height > geo.albumRect.height + 1
            let frames = grid ? [:] : tileFrames(scene, flow: flow, geo: geo)
            let sweep = grid ? [] : sweepIds()
            ZStack(alignment: .topLeading) {
                StageBackground()
                StageHeader(stage: stage, counts: scene.counts).frame(width: g.size.width)
                if !stage.settled {
                    ForEach(Array(library.sources.enumerated()), id: \.element.id) { i, s in
                        SourceChip(source: s, index: i, name: sourceChipName(s, among: library.sources),
                                   detail: sourceChipDetail(s, arrived: scene.bySource[s.id]?.arrived ?? 0,
                                                            shown: scene.bySource[s.id]?.total ?? 0, library.lang),
                                   count: scene.bySource[s.id]?.arrived ?? 0)
                            .position(geo.sourcePoint(i))
                            .motionTransition(.move(edge: .leading).combined(with: .opacity))
                    }
                }
                if grid {
                    StageGrid(stage: stage, ids: stage.shown.filter { scene.places[$0.id] == .album }.map(\.id),
                              stackedBehind: scene.stackedBehind, settledDays: settledDays) { openTray = $0 }
                        .frame(width: geo.albumRect.width, height: geo.albumRect.height)
                        .clipped()
                        .position(x: geo.albumRect.midX, y: geo.albumRect.midY)
                        .onAppear { stage.setOverflowing(!stage.large) }
                        .onDisappear { stage.setOverflowing(false) }
                }
                ForEach(Array((grid ? [] : flow.days).enumerated()), id: \.offset) { _, d in
                    StageDayLabel(text: dayLabel(d.day), settled: settledDays.contains(d.day), large: stage.settled,
                                  lang: library.lang)
                        .modifier(LeadingAnchor(x: d.origin.x, y: d.origin.y + 11))
                }
                // Signature 2: one soft green glow around the album when the analysis finishes (once, not looping).
                AlbumSettleGlow(rect: geo.albumRect, trigger: stage.completions)
                ForEach(SortVerdict.trays, id: \.self) { v in
                    TrayCard(verdict: v, count: scene.trays[v]?.count ?? 0, rect: geo.trayRect(v), settled: stage.settled) { openTray = v }
                        .popover(isPresented: Binding(get: { openTray == v }, set: { if !$0 { openTray = nil } }),
                                 arrowEdge: .top) { TrayContents(verdict: v, ids: scene.trays[v] ?? []) { openTray = nil } }
                }
                ForEach(stage.shown) { p in
                    if let f = frames[p.id] { tile(p, f, scene, sweep: sweep) }
                }
            }
        }
        .clipped()
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            guard stage.settled, let id = focusedTile else { return .ignored }
            let order = albumOrder()
            guard let i = order.firstIndex(of: id), !order.isEmpty else { return .ignored }
            let step = press.key == .leftArrow || press.key == .upArrow ? -1 : 1
            focusedTile = order[max(0, min(order.count - 1, i + step))]
            return .handled
        }
        .onKeyPress(.space) {
            guard stage.settled, let id = focusedTile else { return .ignored }
            library.quickLook(ids: albumOrder(), at: id)
            return .handled
        }
        .onKeyPress(.return) {
            guard stage.settled, let id = focusedTile, let p = library.photo(id) else { return .ignored }
            tapped(p, makeScene())
            return .handled
        }
        // The funnel's "screenshots" (and any other caller) opens a tray when the stage shows (M12e, #17).
        .task(id: library.pendingTray) {
            guard let t = library.pendingTray else { return }
            try? await Task.sleep(for: .milliseconds(350))         // the tray card is laid out before its popover opens
            openTray = t
            library.pendingTray = nil
        }
        .onAppear { stage.motion = !reduceMotion; stage.attach(library) }
        .onChange(of: library.photos) { _, _ in stage.sync() }
        .onChange(of: library.tripId) { _, _ in stage.attach(library) }
        .onChange(of: library.analysisFinishedTick) { _, _ in stage.sawFaces = false; stage.sync() }
        .onChange(of: library.sortStream.settledCount) { _, _ in stage.sync() }     // M13: a day settled
        .onChange(of: library.job.phase) { _, phase in
            // Focus and faces are done: read the results now, so blurry photos drop while the moments are built.
            if phase == .faces { stage.sawFaces = true }
            if stage.sawFaces && library.analysing && [.videos, .duplicates].contains(phase) {
                stage.sawFaces = false
                Task { await library.reload() }
            }
        }
        .onChange(of: library.pendingReplay) { _, now in if now { library.pendingReplay = false; stage.replay() } }
        .onChange(of: reduceMotion) { _, r in stage.motion = !r }
    }

    // MARK: where everything is

    private func makeScene() -> StageScene {
        var s = StageScene()
        var trayOrder: [SortVerdict: [Int]] = [:]
        var check: [Int] = []
        for p in stage.shown {
            var src = s.bySource[p.sourceId] ?? (0, 0)
            src.total += 1
            let v = stage.verdicts[p.id] ?? .album
            let place: StagePlace
            if !stage.arrived.contains(p.id) {
                place = .source
            } else if let g = stage.gathering[p.id] {
                place = .onKeeper(g.keeper, g.layer)
            } else if v == .removed && stage.revealed.contains(p.id) || v == .stacked && stage.stackedShown.contains(p.id) {
                place = .tray(v, trayOrder[v, default: []].count)
                trayOrder[v, default: []].append(p.id)
            } else {
                place = .album
            }
            s.places[p.id] = place
            if place != .source {
                src.arrived += 1
                s.counts.read += 1
                switch place {
                case .tray(.removed, _): s.counts.removed += 1
                case .tray(.stacked, _): s.counts.stacked += 1
                default:
                    s.counts.inAlbum += 1
                    if stage.revealed.contains(p.id) && v == .check { s.counts.check += 1; check.append(p.id) }
                }
            }
            s.bySource[p.sourceId] = src
        }
        s.trays = trayOrder
        s.trays[.check] = check
        // Frames stacked behind each keeper that is in the album.
        var keeperOf: [Int: Int] = [:]
        for p in stage.shown where p.duplicate?.keeper == true { if let g = p.duplicate?.group { keeperOf[g] = p.id } }
        for id in trayOrder[.stacked] ?? [] {
            if let p = library.photo(id), let g = p.duplicate?.group, let k = keeperOf[g], s.places[k] == .album {
                s.stackedBehind[k, default: 0] += 1
            }
        }
        return s
    }

    private func albumItems(_ scene: StageScene) -> [StageItem] {
        stage.shown.filter { scene.places[$0.id] == .album }.map { p in
            StageItem(id: p.id, day: p.day, aspect: stage.aspects[p.id] ?? defaultAspect(p))
        }
    }

    private func defaultAspect(_ p: Photo) -> Double {
        guard let w = p.width, let h = p.height, w > 0, h > 0 else { return 1.5 }
        return Double(w) / Double(h)
    }

    private func tileFrames(_ scene: StageScene, flow: StageFlow, geo: StageGeometry) -> [Int: TileFrame] {
        var out: [Int: TileFrame] = [:]
        let sourceIndex = Dictionary(uniqueKeysWithValues: library.sources.enumerated().map { ($1.id, $0) })
        let visibleInTray = 12
        for p in stage.shown {
            guard let place = scene.places[p.id] else { continue }
            let aspect = min(2.5, max(0.4, stage.aspects[p.id] ?? defaultAspect(p)))
            let jitter = Double((p.id * 7919) % 13) / 6.0 - 1.0
            switch place {
            case .source:
                let c = geo.sourcePoint(sourceIndex[p.sourceId] ?? 0)
                out[p.id] = TileFrame(rect: CGRect(x: c.x - 20 * aspect, y: c.y - 20, width: 40 * aspect, height: 40),
                                      rotation: jitter * 12, z: 1)
            case .album:
                if let r = flow.slots[p.id] { out[p.id] = TileFrame(rect: r, z: stage.lifting.contains(p.id) ? 70 : 10) }
            case .onKeeper:
                break
            case .tray(let v, let slot):
                // The last twelve show, fanned out inside the tray; older ones wait hidden under the first.
                let r = geo.trayRect(v)
                let h: CGFloat = min(76, r.height - 90)
                let n = scene.trays[v]?.count ?? 1
                let first = max(0, n - visibleInTray)
                let shownSlot = max(0, slot - first)
                let maxW = h * 2.5
                let room = max(0, r.width - 48 - maxW)
                let step = min(h * 0.85, room / CGFloat(max(1, min(n, visibleInTray) - 1)))
                let x = r.minX + 24 + CGFloat(shownSlot) * step
                out[p.id] = TileFrame(rect: CGRect(x: x, y: r.maxY - h - 18, width: h * aspect, height: h),
                                      rotation: -6 + Double(slot % 5) * 3 + jitter, z: 30 + Double(shownSlot) * 0.01,
                                      hidden: slot < first)
            }
            if stage.lifting.contains(p.id), var f = out[p.id] { f.rect = f.rect.offsetBy(dx: 0, dy: -18); out[p.id] = f }
        }
        for p in stage.shown {
            if case .onKeeper(let k, let layer) = scene.places[p.id], let kf = out[k] {
                out[p.id] = TileFrame(rect: kf.rect.offsetBy(dx: CGFloat(layer) * 9, dy: CGFloat(layer) * -9),
                                      rotation: Double(layer) * 3.5, z: 40 + Double(layer))
            }
        }
        return out
    }

    /// The days whose photos have their final place (the engine's `settled_day` events; every day once nothing
    /// runs and the stage has settled), for the day headers that light up (M14c).
    private var settledDays: Set<String> {
        if !library.analysing && stage.settled { return Set(stage.shown.map(\.day)) }
        return library.sortStream.settledDays
    }

    /// M14c: the shimmer sits on the photo the engine is looking at now: the plan says "day 3 of 7, focus 12 of
    /// 40", so it is the twelfth fortieth of day 3's photos in time order. Nothing between days, during moments
    /// (no counter) or above the choreography limit.
    private func sweepIds() -> Set<Int> {
        guard library.analysing, !stage.instant, let status = analysisStatus(library.job) else { return [] }
        let days = analysisDayOrder(stage.shown.map(\.day))
        guard let day = currentAnalysisDay(status, days: days) else { return [] }
        let photos = stage.shown.filter { $0.day == day && stage.arrived.contains($0.id) && (!$0.isVideo || status.step == "videos") }
        guard let at = analysedIndex(status, photosInDay: photos.count) else { return [] }
        return [photos[at].id]
    }

    /// One flying tile (split out of `body` to keep it quick to type-check).
    private func tile(_ p: Photo, _ f: TileFrame, _ scene: StageScene, sweep: Set<Int>) -> some View {
        StageTile(photo: p, image: stage.images[p.id], size: f.rect.size,
                  verdict: stage.revealed.contains(p.id) ? stage.verdicts[p.id] : nil,
                  scanning: stage.scanning.contains(p.id) || sweep.contains(p.id),
                  analysing: sweep.contains(p.id),
                  lifted: stage.lifting.contains(p.id),
                  stacked: scene.stackedBehind[p.id] ?? 0, lang: library.lang,
                  focused: focusedTile == p.id)
            .rotationEffect(.degrees(f.rotation))
            .position(x: f.rect.midX, y: f.rect.midY)
            .zIndex(f.z)
            .opacity(scene.places[p.id] == .source || f.hidden ? 0 : 1)
            .allowsHitTesting(!f.hidden)
            .accessibilityHidden(scene.places[p.id] == .source || f.hidden)
            .animation(reduceMotion ? nil : Motion.settle, value: f)
            // Settled album tiles take the keyboard (Tab, arrows, Space); a click previews (M12e, #14).
            .focusable(stage.settled && scene.places[p.id] == .album)
            .focusEffectDisabled()
            .focused($focusedTile, equals: p.id)
            .onTapGesture { tapped(p, scene) }
            .accessibilityAction { tapped(p, scene) }
            .accessibilityAction(named: library.tr("quickLook")) { preview(p.id, scene) }
            .accessibilityActions { if stage.settled { albumActions(p, scene) } }
    }

    /// VoiceOver actions once the stage has settled (A2): a photo in the album can be left out, a photo in a
    /// tray (left out, stacked) put back. "Have a look" photos are decided in their tray, which the tap opens.
    @ViewBuilder private func albumActions(_ p: Photo, _ scene: StageScene) -> some View {
        switch scene.places[p.id] {
        case .album?:
            Button(library.tr("leaveOut")) { library.offerUndo(.leaveOut, count: library.setInAlbum([p.id], false)) }
        case .tray(let v, _)? where v != .check:
            Button(library.tr("putBack")) { library.offerUndo(.putBack, count: library.setInAlbum([p.id], true)) }
        default:
            EmptyView()
        }
    }

    /// A tray photo opens its tray, a photo to check opens "Have a look"; any other album photo is previewed in
    /// Quick Look (M12e, #14: no dead end).
    private func tapped(_ p: Photo, _ scene: StageScene) {
        if case .tray(let v, _) = scene.places[p.id] { openTray = v; return }
        if stage.revealed.contains(p.id) && stage.verdicts[p.id] == .check { openTray = .check; return }
        if scene.places[p.id] == .album {
            if stage.settled { focusedTile = p.id }
            preview(p.id, scene)
        }
    }

    private func preview(_ id: Int, _ scene: StageScene) {
        let ids = stage.shown.filter { scene.places[$0.id] == .album }.map(\.id)
        library.quickLook(ids: ids.isEmpty ? [id] : ids, at: id)
    }

    /// The album photos in the order they are laid out (by day, then time), for the arrow keys and Quick Look.
    private func albumOrder() -> [Int] {
        let scene = makeScene()
        return albumItems(scene).map(\.id)
    }

    private func dayLabel(_ day: String) -> String {
        day == Photo.undated ? library.tr("stageUndated") : formatDay(day, library.lang, style: .short)
    }
}

/// Places a label by its leading edge (positions are centres otherwise).
private struct LeadingAnchor: ViewModifier {
    let x: CGFloat, y: CGFloat
    func body(content: Content) -> some View {
        content.frame(width: 260, alignment: .leading).position(x: x + 130, y: y)
    }
}

extension SortVerdict {
    static let trays: [SortVerdict] = [.removed, .stacked, .check]
}

struct StageCounts { var read = 0, inAlbum = 0, stacked = 0, removed = 0, check = 0 }

struct StageGeometry {
    let size: CGSize
    let settled: Bool
    let headerH: CGFloat = 150
    let trayH: CGFloat = 170
    var trayTop: CGFloat { size.height - trayH - 20 }
    var albumRect: CGRect {
        let left: CGFloat = settled ? 36 : 250
        return CGRect(x: left, y: headerH, width: max(100, size.width - left - 36), height: max(100, trayTop - headerH - 22))
    }
    func trayRect(_ v: SortVerdict) -> CGRect {
        let i = CGFloat(SortVerdict.trays.firstIndex(of: v) ?? 0)
        let gap: CGFloat = 16, w = (size.width - 72 - 2 * gap) / 3
        return CGRect(x: 36 + i * (w + gap), y: trayTop, width: w, height: trayH)
    }
    func sourcePoint(_ i: Int) -> CGPoint { CGPoint(x: 130, y: headerH + 36 + CGFloat(i) * 84) }
}

// MARK: pieces

let stageColors: [Color] = [Color(red: 0.42, green: 0.36, blue: 1.0), Color(red: 0.0, green: 0.72, blue: 0.95),
                            Color(red: 0.98, green: 0.36, blue: 0.62), Color(red: 1.0, green: 0.62, blue: 0.2)]

/// The stage's backdrop: a calm, static, neutral dark surface, so photos are judged in true colour (no coloured
/// glows behind them, nothing drifting, no blur filter to re-rasterise). A faint top-to-bottom shading keeps it from
/// looking flat; with Reduce Transparency or Increase Contrast it is one solid colour. Always opaque.
struct StageBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    static let base = Color(red: 0.07, green: 0.07, blue: 0.08)
    var body: some View {
        Group {
            if reduceTransparency || contrast == .increased {
                Self.base
            } else {
                LinearGradient(colors: [Color(red: 0.11, green: 0.11, blue: 0.12), Self.base],
                               startPoint: .top, endPoint: .bottom)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Signature 2 (M15 3B): the album area breathes out once in green when the analysis finishes (≈ 0.5 s, fades in and
/// out, never repeats). Plays when `trigger` changes; nothing at all under Reduce Motion (the check mark says it).
private struct AlbumSettleGlow: View {
    let rect: CGRect
    let trigger: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !reduceMotion {
            KeyframeAnimator(initialValue: GlowFrame(), trigger: trigger) { v in
                RoundedRectangle(cornerRadius: Radius.hero)
                    .strokeBorder(StatusColor.kept.opacity(0.6 * v.light), lineWidth: 2)
                    .background { RoundedRectangle(cornerRadius: Radius.hero).fill(StatusColor.kept.opacity(0.07 * v.light)) }
                    .shadow(color: StatusColor.kept.opacity(0.45 * v.light), radius: Space.xl)
            } keyframes: { _ in
                KeyframeTrack(\.light) {
                    CubicKeyframe(1, duration: 0.16)
                    CubicKeyframe(0, duration: 0.38)
                }
            }
            .frame(width: rect.width + Space.l, height: rect.height + Space.l)
            .position(x: rect.midX, y: rect.midY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    struct GlowFrame { var light: Double = 0 }
}

private struct ScanBand: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var x: CGFloat = -1.2
    var body: some View {
        if reduceMotion {
            // Reduce Motion (M12e, #10): the photo being analysed is lit, nothing sweeps across it.
            Rectangle().fill(stageColors[1].opacity(0.22)).blendMode(.plusLighter).allowsHitTesting(false)
        } else {
            GeometryReader { g in
                LinearGradient(colors: [.clear, .white.opacity(0.55), stageColors[1].opacity(0.35), .clear],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: g.size.width * 0.55)
                    .offset(x: x * g.size.width)
                    .blendMode(.plusLighter)
            }
            .onAppear { withMotion(.sweep, reduceMotion: reduceMotion) { x = 1.4 } }
            .allowsHitTesting(false)
        }
    }
}

private struct StageTile: View {
    let photo: Photo
    let image: NSImage?
    let size: CGSize
    let verdict: SortVerdict?
    let scanning: Bool
    /// M14c: the engine is looking at this photo now (a soft lit edge while the scan band passes).
    var analysing = false
    let lifted: Bool
    let stacked: Int
    let lang: Lang
    /// Keyboard focus (M12e, #14): a visible ring, since the system focus effect is off on rotated tiles.
    var focused = false
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var corner: CGFloat { min(12, size.height * 0.12) }

    var body: some View {
        ZStack {
            if let image { Image(nsImage: image).resizable().scaledToFill() } else { Rectangle().fill(.white.opacity(0.08)) }
        }
        .frame(width: size.width, height: size.height)
        .overlay { if scanning { ScanBand() } }
        .overlay { if verdict == .removed { StatusColor.removed.opacity(0.25).blendMode(.multiply) } }
        .saturation(verdict == .removed ? 0.25 : 1)
        .clipShape(.rect(cornerRadius: corner))
        .overlay {
            RoundedRectangle(cornerRadius: corner)
                .strokeBorder(verdict == .check ? AnyShapeStyle(StatusColor.look) : AnyShapeStyle(StageInk.outline(contrast)),
                              lineWidth: verdict == .check ? 2 : 1)
        }
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: corner).strokeBorder(StatusColor.accent, lineWidth: 3)
            }
        }
        .overlay {
            // M14c: the photo being analysed glows at its edge; the band itself is `ScanBand` (Reduce Motion: lit).
            if analysing {
                RoundedRectangle(cornerRadius: corner)
                    .strokeBorder(stageColors[1].opacity(0.9), lineWidth: 2)
                    .shadow(color: stageColors[1].opacity(0.8), radius: 6)
                    .allowsHitTesting(false)
                    .motionTransition(.opacity)
            }
        }
        .motionAnimation(.fade, value: analysing)
        .overlay(alignment: .bottomTrailing) {
            // Small tiles keep a glyph for "to look at" and "left out" (shape, not only colour), and every state
            // glyph when the system asks for it (M12g, #25); under 34 pt it is the minimum size of 10 pt.
            if let verdict, verdict != .stacked, size.height > 34 || verdict == .check || verdict == .removed || differentiate {
                Image(systemName: symbol(verdict))
                    .font(.system(size: max(10, min(18, size.height * 0.16)), weight: .bold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(verdict == .check ? StatusColor.onLook : .white, color(verdict))
                    .shadow(radius: 3).padding(4)
                    .motionTransition(.scale.combined(with: .opacity))
            }
        }
        .overlay(alignment: .topTrailing) {
            if stacked > 0 {
                Text("×\(stacked + 1)").scaledFont(11, weight: .bold, design: .rounded, relativeTo: .caption)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.ultraThinMaterial, in: .capsule).padding(5)
                    .motionTransition(.scale.combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottomLeading) {
            if photo.isVideo && size.height > 30 {
                Image(systemName: "play.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                    .padding(5).shadow(radius: 2)
            }
        }
        .background {
            if stacked > 0 {
                ForEach(0..<min(stacked, 3), id: \.self) { k in
                    RoundedRectangle(cornerRadius: corner).fill(.white.opacity(0.18))
                        .offset(x: CGFloat(k + 1) * 4, y: CGFloat(k + 1) * -4)
                }
            }
        }
        .shadow(color: .black.opacity(lifted ? 0.6 : 0.3), radius: lifted ? 16 : 6, y: lifted ? 10 : 3)
        .scaleEffect(lifted && !reduceMotion ? 1.08 : 1)
        .accessibilityElement()
        .accessibilityLabel(stageTileAccessibilityLabel(photo, verdict: verdict, stacked: stacked, lang)
                            + (analysing ? ", " + Strings.text("m14c_analysingPhoto", lang) : ""))
        .accessibilityHint(Strings.text("stageTileHint", lang))
        .accessibilityAddTraits(.isButton)
    }

    func symbol(_ v: SortVerdict) -> String {
        switch v {
        case .album: "checkmark.circle.fill"
        case .check: "exclamationmark.circle.fill"
        case .removed: "drop.degreesign.slash.fill"
        case .stacked: "square.stack.fill"
        }
    }
    func color(_ v: SortVerdict) -> Color {
        switch v { case .album: StatusColor.kept; case .check: StatusColor.look; case .removed: StatusColor.removed; case .stacked: StatusColor.stacked }
    }
}

/// The stage for many photos, or a settled album that does not fit (M12c): the photos in the album as a
/// scrollable grid by day. Lazy, so only the rows on screen load thumbnails (`ThumbnailCache` caps how many
/// load at once); no per-photo animation. The trays below stay as they are.
private struct StageGrid: View {
    @EnvironmentObject var library: LibraryModel
    @Environment(\.colorSchemeContrast) private var contrast
    @ObservedObject var stage: StageModel
    let ids: [Int]
    let stackedBehind: [Int: Int]
    /// M14c: days whose photos have their final place; their headers light up (also above 400 photos).
    var settledDays: Set<String> = []
    let open: (SortVerdict) -> Void
    /// Keyboard focus on a tile (M12e, #14): Tab reaches the tiles, arrows move, Space is Quick Look.
    @FocusState private var focused: Int?

    private struct Day: Identifiable { let id: String; var ids: [Int] }

    private var days: [Day] {
        var out: [Day] = []
        for id in ids {
            guard let p = library.photo(id) else { continue }
            if out.last?.id == p.day { out[out.count - 1].ids.append(id) } else { out.append(Day(id: p.day, ids: [id])) }
        }
        return out
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.xxl) {
                ForEach(days) { d in
                    VStack(alignment: .leading, spacing: Space.m) {
                        StageDayLabel(text: d.id == Photo.undated ? library.tr("stageUndated") : formatDay(d.id, library.lang, style: .short),
                                      settled: settledDays.contains(d.id), large: true, lang: library.lang)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 150), spacing: Space.m)], spacing: Space.m) {
                            ForEach(d.ids, id: \.self) { id in
                                if let p = library.photo(id) { tile(p) }
                            }
                        }
                    }
                }
            }
            .padding(.bottom, Space.xl)
        }
        .scrollIndicators(.visible)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            guard let id = focused, let i = ids.firstIndex(of: id) else { return .ignored }
            let step = press.key == .leftArrow || press.key == .upArrow ? -1 : 1
            focused = ids[max(0, min(ids.count - 1, i + step))]
            return .handled
        }
        .onKeyPress(.space) {
            guard let id = focused else { return .ignored }
            library.quickLook(ids: ids, at: id)
            return .handled
        }
    }

    func tile(_ p: Photo) -> some View {
        let verdict = stage.revealed.contains(p.id) ? stage.verdicts[p.id] : nil
        let stacked = stackedBehind[p.id] ?? 0
        return Thumbnail(url: p.fileURL, side: 150)          // cells are 96-150 pt: the 160 bucket (M13)
            .aspectRatio(1, contentMode: .fit)
            .clipShape(.rect(cornerRadius: Radius.small))
            .overlay {
                RoundedRectangle(cornerRadius: Radius.small)
                    .strokeBorder(verdict == .check ? AnyShapeStyle(StatusColor.look) : AnyShapeStyle(StageInk.outline(contrast)),
                                  lineWidth: verdict == .check ? 2 : 1)
            }
            .overlay(alignment: .topTrailing) {
                if stacked > 0 {
                    Text("×\(stacked + 1)").font(TypeRole.caption.weight(.bold)).monospacedDigit()
                        .padding(.horizontal, Space.s).padding(.vertical, Space.xxs)
                        .background(.ultraThinMaterial, in: .capsule).padding(Space.xs)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if verdict == .check {
                    Image(systemName: "exclamationmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(StatusColor.onLook, StatusColor.look)
                        .padding(Space.xs)
                }
            }
            .overlay {
                if focused == p.id {
                    RoundedRectangle(cornerRadius: Radius.small).strokeBorder(StatusColor.accent, lineWidth: 3)
                }
            }
            .contentShape(.rect)
            .focusable()
            .focusEffectDisabled()
            .focused($focused, equals: p.id)
            // A photo to check opens "Have a look"; any other photo is previewed (M12e, #14: no dead end).
            .onTapGesture { focused = p.id; activate(p, verdict) }
            .accessibilityElement()
            .accessibilityLabel(stageTileAccessibilityLabel(p, verdict: verdict, stacked: stacked, library.lang))
            .accessibilityHint(library.tr("stageTileHint"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { activate(p, verdict) }
            .accessibilityActions {
                // Every photo here is in the album; once the stage has settled VoiceOver can leave it out (A2).
                if stage.settled {
                    Button(library.tr("leaveOut")) { library.offerUndo(.leaveOut, count: library.setInAlbum([p.id], false)) }
                }
            }
    }
}

extension StageGrid {
    func activate(_ p: Photo, _ verdict: SortVerdict?) {
        if verdict == .check { open(.check) } else { library.quickLook(ids: ids, at: p.id) }
    }
}

/// One folder on the stage (M14c): a name that tells it apart from the others ("Jarek Pawlak · Ceremony",
/// "iPhone 15 Pro · Toskana 2026") and what the engine does with it: waiting, reading 12 of 80, 120/212, no photos
/// found, or why it could not be read. Never a bare "…".
private struct SourceChip: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let source: SourceInfo
    let index: Int
    let name: String
    let detail: String
    let count: Int
    var failed: Bool { source.readState?.state == "failed" }
    var body: some View {
        HStack(spacing: Space.m) {
            PersonBadge(name: source.owner.isEmpty ? name : source.owner, index: index, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.caption).monospacedDigit().lineLimit(1)
                    .foregroundStyle(failed ? AnyShapeStyle(StatusColor.warning) : AnyShapeStyle(StageInk.secondary(contrast)))
                    .contentTransition(.numericText(value: Double(count)))
                    .motionAnimation(.quick, value: detail)
            }
        }
        .padding(.horizontal, Space.l).padding(.vertical, Space.m)
        .frame(width: 212, alignment: .leading)
        .background(.ultraThinMaterial, in: .rect(cornerRadius: Radius.large))
        .help(name)
        // One element: "Jarek Pawlak · Ceremony, Reading 12 of 80" (M12g, #24).
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(detail)
    }
}

/// A day's header on the stage (M14c): dim while the day is still being sorted, lit with a check once its photos
/// have their final place (`settled_day`). The light comes with one soft glow (`settle`); Reduce Motion: the check
/// and the brighter text only. Shown in the grid above 400 photos too.
private struct StageDayLabel: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let text: String
    let settled: Bool
    var large = false
    let lang: Lang
    var body: some View {
        HStack(spacing: Space.xs) {
            if settled {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(StatusColor.kept)
                    .symbolBounce(on: settled)
                    .motionTransition(.scale.combined(with: .opacity))
                    .accessibilityHidden(true)
            }
            Text(text).lineLimit(1)
        }
        .font(large ? TypeRole.cardTitle : TypeRole.label.weight(.semibold))
        .foregroundStyle(.white.opacity(settled ? 0.95 : (contrast == .increased ? 0.8 : 0.6)))
        .shadow(color: StatusColor.kept.opacity(settled ? 0.45 : 0), radius: settled ? 8 : 0)
        .motionAnimation(.settle, value: settled)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(settled ? String(format: Strings.text("m14c_daySettled", lang), text) : text)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct StageHeader: View {
    @EnvironmentObject var library: LibraryModel
    @Environment(\.colorSchemeContrast) private var contrast
    @ObservedObject var stage: StageModel
    let counts: StageCounts

    /// Running, failed, stopped, waiting or done (CuratorCore, tested).
    var state: StageState {
        stageState(job: library.job, analysing: library.analysing, trip: library.tripId, photos: stage.shown)
    }

    /// M14c: the one status of the analysis (the toolbar pill and the sidebar read the same).
    var status: AnalysisStatus? { library.analysing ? analysisStatus(library.job) : nil }

    var title: String {
        if !stage.busy, let t = stageStateTexts(state, library.lang) { return t.title }
        // "Reading photos", "Aligning cameras", "Finding places", "Sorting day 3 of 7", "Comparing similar shots".
        if let status { return analysisTitle(status, library.lang) }
        switch stage.act {
        case .arrival: return library.tr("stagePhase_reading")
        case .quality: return library.tr("stagePhase_reveal")
        case .moments: return library.tr("stagePhase_moments")
        case .idle: return library.photos.isEmpty ? library.tr("stageWaiting") : library.tr("stageDone")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 16) {
                // Signature 2 (M15 3B): when the analysis finishes on screen the arc closes in green, the sparkles
                // become a check mark (symbol replace) that bounces once; the counters beside it roll to their totals.
                AIRing(symbol: state.needsRestart ? "exclamationmark" : (stage.settled ? "checkmark" : "sparkles"), size: 46,
                       spinning: library.analysing || stage.busy, progress: library.analysing ? activityFraction(library.job) : 1,
                       complete: stage.settled && !state.needsRestart, completions: stage.completions)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).scaledFont(26, weight: .bold, relativeTo: .title).foregroundStyle(.white)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .id(title).motionTransition(.push(from: .bottom).combined(with: .opacity))
                    Text(subtitle)
                        .foregroundStyle(StageInk.secondary(contrast)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .motionAnimation(.quick, value: subtitle)
                }
                .motionAnimation(.quick, value: title)
                Spacer()
                StageCounter(value: counts.read, label: library.tr("counter_read"), color: .white)
                StageCounter(value: counts.inAlbum, label: library.tr("counter_album"), color: StatusColor.kept)
                StageCounter(value: counts.stacked, label: library.tr("counter_stacked"), color: StatusColor.stacked)
                StageCounter(value: counts.removed, label: library.tr("counter_removed"), color: StatusColor.removed)
                StageCounter(value: counts.check, label: library.tr("counter_check"), color: StatusColor.look)
            }
            HStack(spacing: 10) {
                if stage.settled {
                    Text(String(format: library.tr("stageSummary"), summary.taken, summary.inAlbum))
                        .scaledFont(20, weight: .semibold, relativeTo: .title3).foregroundStyle(.white)
                        .contentTransition(.numericText())
                        .motionTransition(.push(from: .bottom).combined(with: .opacity))
                    Spacer()
                    // Next / Resume / Try Again are the path's one primary button below the stage (M14a).
                    Button { library.showSorting(replay: true) } label: { Label(library.tr("replay"), systemImage: "arrow.counterclockwise") }
                        .buttonStyle(.glass)
                } else {
                    if library.analysing {
                        // M14c: the plan's progress (one bar over reading, clocks, places and every day; it never
                        // jumps back for a new folder or day).
                        ProgressView(value: activityFraction(library.job), total: 1).tint(stageColors[1]).frame(maxWidth: 520)
                            .motionAnimation(.settle, value: activityFraction(library.job))
                            .accessibilityLabel(title)
                    }
                    Spacer()
                    if showSkip { skipButton }
                    if library.analysing { Button(library.tr("stop")) { library.stopJob() }.buttonStyle(.glass) }
                }
            }
            .frame(height: 34)
        }
        .padding(.horizontal, 36).padding(.top, 26)
        .stageDarkSurface()
    }

    var subtitle: String {
        if !stage.busy, let t = stageStateTexts(state, library.lang) { return t.subtitle }
        if let status {
            // M14c: album · days sorted · what the step does and its counter ("Day 3 of 7 · checking focus · 12 / 40").
            var parts = [library.albumName]
            if let days = stageDaysText(library.sortStream, library.lang) { parts.append(days) }
            let detail = analysisDetail(status, library.lang)
            if !detail.isEmpty { parts.append(detail) }
            return parts.joined(separator: " · ")
        }
        return stage.settled ? library.tr("stageDoneSub") : library.albumName
    }

    /// "Skip animation" shows from the first frame of any act or replay until the overview.
    var showSkip: Bool {
        !stage.instant && !stage.settled && !stage.shown.isEmpty && (stage.busy || !library.analysing)
    }

    /// Esc and Space both skip (Space through a second, invisible button: one shortcut per button).
    var skipButton: some View {
        Button { stage.skip() } label: { Label(library.tr("skipAnimation"), systemImage: "forward.end") }
            .buttonStyle(.glass)
            .keyboardShortcut(.cancelAction)
            .help(library.tr("skipAnimationHelp"))
            .background {
                Button("") { stage.skip() }
                    .keyboardShortcut(.space, modifiers: [])
                    .opacity(0).frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
    }

    /// The same numbers as the album home's funnel (a RAW+JPEG or Live Photo pair counts once).
    var summary: (taken: Int, inAlbum: Int) {
        if let f = library.overview?.funnel, f.taken > 0 { return (f.taken, f.inAlbum) }
        return (library.photos.count, library.photos.filter(\.goesToAlbumDespiteFocus).count)
    }
}

private struct StageCounter: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let value: Int
    let label: String
    let color: Color
    var body: some View {
        VStack(spacing: 2) {
            Text("\(value)").scaledFont(26, weight: .semibold, design: .rounded, relativeTo: .title).monospacedDigit()
                .foregroundStyle(color)
                .contentTransition(.numericText(value: Double(value)))
                .motionAnimation(.quick, value: value)
            Text(label).font(.caption).foregroundStyle(StageInk.secondary(contrast))
        }
        .frame(minWidth: 64)
        // One element: "12 in the album" instead of "12" and "in the album" (M12g, #24).
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(value) \(label)")
    }
}

private struct TrayCard: View {
    @EnvironmentObject var library: LibraryModel
    let verdict: SortVerdict
    let count: Int
    let rect: CGRect
    let settled: Bool
    let open: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var color: Color { verdict == .removed ? StatusColor.removed : (verdict == .stacked ? StatusColor.stacked : StatusColor.look) }
    var symbol: String {
        switch verdict { case .removed: "drop.degreesign.slash"; case .stacked: "square.stack.3d.down.right"; default: "exclamationmark.circle" }
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label {
                        Text(library.tr("tray_" + verdict.rawValue))
                    } icon: {
                        // Bounces when the trays settle and whenever their count changes afterwards (M12f); never
                        // during the fly-in, so 400 photos do not make it jitter.
                        Image(systemName: symbol).symbolBounce(on: settled ? count : -1)
                    }
                    .font(.headline).foregroundStyle(color)
                    Spacer()
                    Text("\(count)").scaledFont(22, weight: .bold, design: .rounded, relativeTo: .title2).monospacedDigit()
                        .foregroundStyle(.white)
                        .contentTransition(.numericText(value: Double(count)))
                }
                if settled && count > 0 {
                    Text(library.tr("trayShort_" + verdict.rawValue)).font(.caption).foregroundStyle(StageInk.secondary(contrast)).lineLimit(1)
                }
                Spacer()
                if count == 0 && settled {
                    Text(library.tr("trayEmpty_" + verdict.rawValue)).font(.callout).foregroundStyle(StageInk.secondary(contrast))
                    Spacer()
                }

            }
            .padding(16)
            .frame(width: rect.width, height: rect.height, alignment: .topLeading)
            .contentShape(.rect(cornerRadius: 24))
        }
        .buttonStyle(.plain)
        // A dark scrim between the glass and its text keeps the text readable over the animated glows (M12g, #27).
        .background { RoundedRectangle(cornerRadius: Radius.hero).fill(.black.opacity(reduceTransparency ? 0.7 : (contrast == .increased ? 0.45 : 0.25))) }
        .glassEffect(.regular.tint(color.opacity(count > 0 ? 0.12 : 0.03)).interactive(), in: .rect(cornerRadius: 24))
        .disabled(count == 0)
        .hoverLift(count > 0, radius: 24)
        .position(x: rect.midX, y: rect.midY)
        .motionAnimation(.quick, value: count)
        .help(library.tr("trayHint_" + verdict.rawValue))
    }
}

/// A tray opened: its photos with the reason, put back one or all; "Have a look" reviews exactly these photos.
/// Keyboard (M12e, #13): arrows move between photos, Space opens Quick Look on the focused one, Esc closes.
private struct TrayContents: View {
    @EnvironmentObject var library: LibraryModel
    let verdict: SortVerdict
    let ids: [Int]
    let close: () -> Void
    @FocusState private var focused: Int?
    /// Cells per row (fixed, so ↑ / ↓ move by a row).
    private let columns = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(library.tr("tray_" + verdict.rawValue)).font(.title3.weight(.semibold))
            Text(library.tr("trayHint_" + verdict.rawValue)).font(.callout).foregroundStyle(.secondary)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.l), count: columns), spacing: Space.xl) {
                        ForEach(ids, id: \.self) { id in
                            if let p = library.photo(id) { cell(p).id(id) }
                        }
                    }
                    .padding(Space.xs)
                }
                .frame(minHeight: 220, maxHeight: 560)
                .onChange(of: focused) { _, id in if let id { withMotion(.quick) { proxy.scrollTo(id) } } }
            }
            Text(library.tr("trayKeys")).font(TypeRole.caption).foregroundStyle(.secondary)
            HStack {
                if verdict == .check {
                    Button(library.tr("reviewThese")) { close(); library.startReview(.decisions, ids: ids) }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button(library.tr("putBackAll")) { library.offerUndo(.putBack, count: library.setInAlbum(ids, true)) }
                }
                Spacer()
                Button(library.tr("done")) { close() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 680)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            guard !ids.isEmpty else { return .ignored }
            let i = focused.flatMap { ids.firstIndex(of: $0) } ?? -1
            let step = switch press.key {
            case .leftArrow: -1
            case .rightArrow: 1
            case .upArrow: -columns
            default: columns
            }
            focused = ids[max(0, min(ids.count - 1, i < 0 ? 0 : i + step))]
            return .handled
        }
        .onKeyPress(.space) {
            guard let id = focused ?? ids.first else { return .ignored }
            library.quickLook(ids: ids, at: id)
            return .handled
        }
        .task {
            try? await Task.sleep(for: .milliseconds(150))      // after the popover is on screen
            if focused == nil { focused = ids.first }
        }
    }

    func cell(_ p: Photo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Thumbnail(url: p.fileURL, side: 520)
                .frame(height: 150).frame(maxWidth: .infinity)
                .clipShape(.rect(cornerRadius: Radius.small))
                .overlay {
                    RoundedRectangle(cornerRadius: Radius.small)
                        .strokeBorder(StatusColor.accent, lineWidth: focused == p.id ? 3 : 0)
                }
                .contentShape(.rect)
                .focusable()
                .focusEffectDisabled()
                .focused($focused, equals: p.id)
                .onTapGesture(count: 2) { library.quickLook(ids: ids, at: p.id) }
                .onTapGesture { focused = p.id }
                .accessibilityElement()
                .accessibilityLabel(p.filename + ", " + reason(p))
                .accessibilityHint(library.tr("stageTileHint"))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { library.quickLook(ids: ids, at: p.id) }
            Text(reason(p)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            if verdict == .check {
                HStack(spacing: 6) {
                    Button(library.tr("itsFine")) {
                        library.mark([p], ["keep": .bool(true)], name: library.tr("keep"))
                        library.offerUndo(.keptInAlbum, count: 1)
                    }
                    Button(library.tr("leaveOut")) { library.offerUndo(.leaveOut, count: library.setInAlbum([p.id], false)) }
                }
                .controlSize(.small)
            } else {
                Button(library.tr("putBack")) { library.offerUndo(.putBack, count: library.setInAlbum([p.id], true)) }.controlSize(.small)
            }
        }
    }

    func reason(_ p: Photo) -> String {
        guard let code = sortReason(p) else { return "" }
        return code == "leftOut" ? library.tr("reason_leftOut") : library.trCode("why2_", code, other: "reason_other")
    }
}
