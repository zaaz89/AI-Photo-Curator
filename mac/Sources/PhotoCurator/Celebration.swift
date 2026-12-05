import CuratorCore
import SwiftUI

/// M12f: the completion moment after an export is verified. Plays once per export (`shouldCelebrateExport`).
/// M15 (3B, signature 3): staged with one `KeyframeAnimator` instead of a sleep and a spring: the album cover shrinks
/// and drops into a folder (0–0.3 s), the folder pops 0.7 → 1.05 → 1 (bouncy, 0.18–0.5 s), the check mark lands on it
/// (0.38–0.56 s) while the number rolls up. ≤ 0.6 s. It never blocks: the buttons next to it work at once.
/// Reduce Motion, or already celebrated: the end state, still (a check mark and the number).
/// M15b (E2): it is the one "done" signal of an export; the primary button says Open Folder.
struct ExportCelebration: View {
    @EnvironmentObject var library: LibraryModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let cover: Photo?
    let photos: Int
    /// The line under the number (what was done, and for Google Photos where the folder goes next).
    let detail: String
    /// false: show the end state without motion (already celebrated).
    let play: Bool
    /// Called once when the moment starts, so the caller records it and it never plays twice.
    var played: () -> Void = {}
    /// 0 until the moment starts; 1 plays the keyframes (once: it is set once per appearance and `play` is false
    /// on every later appearance).
    @State private var trigger = 0
    @State private var shown = 0
    /// Latched when the moment starts: `played()` makes the caller pass `play: false` from then on, and the moment
    /// must still finish.
    @State private var playing = false

    init(cover: Photo?, photos: Int, play: Bool, detail: String, played: @escaping () -> Void = {}) {
        self.cover = cover; self.photos = photos; self.play = play; self.detail = detail; self.played = played
    }

    var body: some View {
        HStack(spacing: Space.xl) {
            symbol.frame(width: 84, height: 84)
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(Strings.photos(shown, library.lang))
                    .font(TypeRole.counter)
                    .contentTransition(.numericText(value: Double(shown)))
                Text(detail).font(TypeRole.supporting).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .onAppear(perform: start)
    }

    var animated: Bool { (play || playing) && !reduceMotion }

    @ViewBuilder var symbol: some View {
        if reduceMotion {
            Image(systemName: "checkmark.circle.fill").font(TypeRole.heroSymbol).foregroundStyle(StatusColor.kept)
        } else if animated {
            // One trigger drives three keyframe tracks (cover, folder, check mark), so they stay in step. The
            // animators rest at `Pose.done` (their initial value); until the trigger fires they show `Pose.start`.
            // The closures use only `content` and plain values, so they are safe whatever actor the SDK runs them on.
            let armed = trigger != 0
            ZStack {
                folder
                    .overlay(alignment: .bottomTrailing) {
                        checkBadge
                            .keyframeAnimator(initialValue: Pose.done, trigger: trigger) { content, v in
                                let c = armed ? v.check : Pose.start.check
                                return content.scaleEffect(0.6 + 0.4 * c).opacity(c)
                            } keyframes: { _ in
                                KeyframeTrack(\.check) {
                                    MoveKeyframe(0)
                                    LinearKeyframe(0, duration: 0.38)
                                    SpringKeyframe(1, duration: 0.18, spring: Pose.pop)
                                }
                            }
                    }
                    .keyframeAnimator(initialValue: Pose.done, trigger: trigger) { content, v in
                        let p = armed ? v : Pose.start
                        return content.scaleEffect(p.folderScale).opacity(p.folderOpacity)
                    } keyframes: { _ in
                        KeyframeTrack(\.folderScale) {
                            MoveKeyframe(0.7)
                            LinearKeyframe(0.7, duration: 0.18)
                            SpringKeyframe(1.05, duration: 0.16, spring: Pose.pop)
                            SpringKeyframe(1, duration: 0.16, spring: Pose.pop)
                        }
                        KeyframeTrack(\.folderOpacity) {
                            MoveKeyframe(0.4)
                            LinearKeyframe(0.4, duration: 0.12)
                            LinearKeyframe(1, duration: 0.16)
                        }
                    }
                if let cover {
                    PhotoCover(photo: cover, side: 260, radius: Radius.medium)
                        .frame(width: 84, height: 84)
                        .keyframeAnimator(initialValue: Pose.done, trigger: trigger) { content, v in
                            let p = armed ? v : Pose.start
                            return content.scaleEffect(p.coverScale).offset(y: p.coverDrop).opacity(p.coverOpacity)
                        } keyframes: { _ in
                            KeyframeTrack(\.coverScale) {
                                MoveKeyframe(1)
                                CubicKeyframe(0.2, duration: 0.3)
                            }
                            KeyframeTrack(\.coverDrop) {
                                MoveKeyframe(0)
                                CubicKeyframe(Space.s, duration: 0.3)
                            }
                            KeyframeTrack(\.coverOpacity) {
                                MoveKeyframe(1)
                                LinearKeyframe(1, duration: 0.16)
                                LinearKeyframe(0, duration: 0.14)
                            }
                        }
                        .allowsHitTesting(false)
                }
            }
        } else {
            // Already celebrated: the folder with its check mark, still.
            folder.overlay(alignment: .bottomTrailing) { checkBadge }
        }
    }

    var folder: some View {
        Image(systemName: "folder.fill").font(TypeRole.heroSymbol)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(StatusColor.accent)
    }

    var checkBadge: some View {
        Image(systemName: "checkmark.circle.fill").font(TypeRole.cardTitle)
            .foregroundStyle(.white, StatusColor.kept)
    }

    /// One frame of the moment.
    struct Pose {
        var coverScale: CGFloat = 1
        var coverDrop: CGFloat = 0
        var coverOpacity: Double = 1
        var folderScale: CGFloat = 0.7
        var folderOpacity: Double = 0.4
        var check: Double = 0

        static var start: Pose { Pose() }
        static var done: Pose {
            Pose(coverScale: 0.2, coverDrop: Space.s, coverOpacity: 0, folderScale: 1, folderOpacity: 1, check: 1)
        }
        /// The folder's and the check mark's pop. A keyframe spring, not an `Animation`, so it is named here rather
        /// than in `Motion`; it only runs on the animated path (never under Reduce Motion). Candidate for a
        /// `celebrate` token.
        static var pop: Spring { Spring(duration: 0.32, bounce: 0.4) }
    }

    func start() {
        if play { played() }
        guard play, !reduceMotion else {
            shown = photos
            if play { AccessibilityNotification.Announcement(library.tr("celebrateTitle")).post() }
            return
        }
        AccessibilityNotification.Announcement(library.tr("celebrateTitle")).post()
        playing = true
        trigger = 1
        withMotion(.settle, reduceMotion: reduceMotion) { shown = photos }      // the number rolls with the drop
    }
}
