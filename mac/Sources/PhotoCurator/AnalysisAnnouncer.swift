import CuratorCore
import SwiftUI

// A4 (a11y audit, WCAG 4.1.3): a long analysis tells VoiceOver what it is doing. One announcement when the
// analysis of the open album enters a new phase ("Reading photos", "Aligning clocks", "Analysing day 1 of 7"),
// and one when it ends ("Analysis complete", "Analysis stopped", or the error). Never per percent or per day:
// the phase key leaves the day and the counters out. Read-only: it only observes `LibraryModel`.
// Attach once, high in the window: `.analysisAnnouncements()`.

struct AnalysisAnnouncements: ViewModifier {
    @EnvironmentObject var library: LibraryModel

    /// The phase of the open album's analysis ("reading", "days", "paused"), nil when none runs.
    var phaseKey: String? {
        guard library.analysing, let s = analysisStatus(library.job) else { return nil }
        return s.paused ? "paused" : s.phase.rawValue
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: phaseKey) { _, key in
                guard key != nil, let s = analysisStatus(library.job) else { return }
                post(analysisTitle(s, library.lang))
            }
            .onChange(of: library.analysing) { was, now in
                // Only when the job itself ended: switching to another album while it runs also turns `analysing`
                // off, and must not announce "Analysis complete".
                guard was, !now, !library.job.running else { return }
                post(endText)
            }
    }

    /// How the analysis ended, from the job the engine reported last.
    var endText: String {
        let job = library.job
        if job.phase == .failed {
            let reason = failureReason(job)
            let title = library.tr("stageFailed")
            return reason.isEmpty ? title : title + ". " + reason
        }
        if job.status.hasPrefix("Cancelled") { return library.tr("stageStopped") }
        return library.tr("stageDone")
    }

    func post(_ text: String) {
        guard !text.isEmpty else { return }
        AccessibilityNotification.Announcement(text).post()
    }
}

extension View {
    /// Announces the open album's analysis phases and its end to VoiceOver (see `AnalysisAnnouncements`).
    func analysisAnnouncements() -> some View { modifier(AnalysisAnnouncements()) }
}
