import AppKit
import CuratorCore
import SwiftUI

/// The export, inline on the path's Album step (M14a): what leaves the Mac, as copies. Three ways (the whole album
/// for Google Photos, the best few to share, folders for an archive) and one line with how many photos and how
/// much space. The path's primary button ("Export 187 photos") starts it; this panel has no button of its own for
/// it (one primary per screen).
///
/// M15b (E1, S1, E2): the choice, the plan and the progress live in `LibraryModel` per album, so leaving the step
/// during an export loses nothing and the primary number stays right. No thumbnail preview (the cover and the days
/// already show the album); the size line stays. A finished export shows one celebration, once.
struct StepExport: View {
    @EnvironmentObject var library: LibraryModel
    @State private var loading = false
    /// Why the plan could not be loaded (M12e, #20): shown with Try Again instead of a spinner forever.
    @State private var previewError: HumanError?
    @State private var previewAttempt = 0

    var choice: ExportChoice { library.exportChoice }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xxxl) {
            runSection
            VStack(alignment: .leading, spacing: Space.xl) {
                SectionTitle(title: library.tr("stepTitle_export"), detail: library.tr("lead_export"))
                choices
                if choice.kind == .best { bestOptions }
                if choice.kind == .archive { archiveOptions }
                sizeLine
            }
        }
        .motionAnimation(.settle, value: library.exporting)
        .task(id: "\(library.exportPlanKey)|\(previewAttempt)") { await loadPreview() }
    }

    // MARK: the three ways

    var choices: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.xl), count: ExportKind.allCases.count), spacing: Space.xl) {
            ForEach(ExportKind.allCases) { k in
                let selected = choice.kind == k
                Button { withMotion(.quick) { library.exportChoice.kind = k } } label: {
                    VStack(alignment: .leading, spacing: Space.m) {
                        HStack {
                            Image(systemName: icon(k)).font(.title2).foregroundStyle(selected ? StatusColor.keptText : .secondary)
                            Spacer()
                            // Selected is marked by shape and a word, not by colour alone (A16, WCAG 1.4.1).
                            if selected {
                                Text(library.tr("exportKindSelected")).font(TypeRole.label.weight(.semibold))
                                    .foregroundStyle(StatusColor.keptText)
                            }
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.title3).foregroundStyle(selected ? StatusColor.keptText : Color.secondary)
                        }
                        Text(library.tr("exportKind_" + k.rawValue)).font(.title3.weight(.semibold))
                        Text(library.tr("exportKindText_" + k.rawValue)).font(TypeRole.supporting).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(Space.xl).frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .card(hover: true, highlight: selected ? StatusColor.kept : nil)
                .disabled(library.exporting)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    func icon(_ k: ExportKind) -> String {
        switch k {
        case .googlePhotos: "photo.stack"
        case .best: "star.square.on.square"
        case .archive: "folder"
        }
    }

    var bestOptions: some View {
        HStack(spacing: Space.l) {
            Text(library.tr("bestHowMany")).font(TypeRole.cardTitle)
            Stepper(value: $library.exportChoice.bestCount, in: 5...200, step: 5) {
                Text("\(choice.bestCount)").font(.title3.weight(.semibold)).monospacedDigit().frame(minWidth: 40)
            }
            Text(library.tr("bestHowManyText")).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(Space.xl).card()
    }

    var archiveOptions: some View {
        HStack(spacing: Space.xxxl) {
            Picker(library.tr("archiveFolders"), selection: $library.exportChoice.folders) {
                ForEach(["day", "event", "date", "place", "flat"], id: \.self) { Text(library.tr("folders_" + $0)).tag($0) }
            }
            .frame(maxWidth: 300)
            Picker(library.tr("archiveNames"), selection: $library.exportChoice.template) {
                ForEach(["default", "place", "trip", "original"], id: \.self) { Text(library.tr("names_" + $0)).tag($0) }
            }
            .frame(maxWidth: 360)
            Spacer()
        }
        .padding(Space.xl).card()
    }

    // MARK: how much (S1: the size line, no thumbnails)

    @ViewBuilder var sizeLine: some View {
        if let e = previewError {
            VStack(alignment: .leading, spacing: Space.m) {
                Text(library.tr("previewFailed")).font(TypeRole.cardTitle)
                ErrorBanner(error: e, retry: { previewAttempt += 1 }, floating: false)
            }
        } else if let p = library.exportPreview {
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                    Text(String(format: library.tr("previewTitle"), Strings.photos(p.photoIds.count, library.lang)))
                        .font(TypeRole.cardTitle)
                        .contentTransition(.numericText(value: Double(p.photoIds.count)))
                    Text(previewDetail(p)).font(TypeRole.supporting).foregroundStyle(.secondary)
                    if loading { ProgressView().controlSize(.small) }
                }
                let notes = (p.warnings ?? [:]).filter { $0.value > 0 }.sorted { $0.key < $1.key }
                ForEach(notes, id: \.key) { k, n in
                    // "Left out by you: 3": a label and a number, so no plural form is needed.
                    Label(library.trCode("warn_", k, other: "warn_other") + ": \(n)", systemImage: "info.circle")
                        .font(TypeRole.supporting).foregroundStyle(.secondary)
                }
            }
            .opacity(library.exportPreviewFresh ? 1 : 0.5)
            .motionAnimation(.quick, value: p.photoIds.count)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    func previewDetail(_ p: ExportPreview) -> String {
        var parts = [ByteCountFormatter.string(fromByteCount: Int64(p.bytes), countStyle: .file)]
        let l = library.lang
        if p.files != p.photoIds.count {
            parts.append(String(format: library.tr("pairedFiles"), Strings.count(p.files - p.photoIds.count, .file, l)))
        }
        if let f = p.foldersCount, choice.kind == .archive { parts.append(Strings.count(f, .folder, l)) }
        if p.writesMetadata == true { parts.append(library.tr("withTimePlace")) }
        return parts.joined(separator: " · ")
    }

    // MARK: run (from the model: the engine's job of this album)

    /// The export of this album stopped with an error (the engine's last job of the album was this export).
    var exportFailed: Bool {
        let j = library.job
        return !j.running && j.kind == "export" && j.collection != nil && j.collection == library.tripId && j.error != nil
    }

    @ViewBuilder var runSection: some View {
        let job = library.job
        if library.exporting {
            HStack(spacing: Space.l) {
                AIRing(symbol: "square.and.arrow.up", size: 44, spinning: true, progress: job.progress / 100)
                VStack(alignment: .leading, spacing: Space.xs) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                        Text(library.tr("exporting")).font(TypeRole.cardTitle)
                        Text("\(Int(job.progress.rounded())) %").font(TypeRole.label).monospacedDigit().foregroundStyle(.secondary)
                            .contentTransition(.numericText(value: job.progress))
                            .motionAnimation(.quick, value: Int(job.progress.rounded()))
                    }
                    Text(job.status).font(TypeRole.supporting).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                // Cancel next to the progress (M12e, #20); files already copied stay, nothing else changes.
                Button(library.tr("cancelExport"), role: .cancel) { library.cancelExport() }
                    .buttonStyle(.bordered)
            }
            .runCard()
        } else if library.tripId != nil && library.exportCancelledTrip == library.tripId {
            Label(library.tr("exportCancelled"), systemImage: "xmark.circle")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .runCard()
        } else if exportFailed, let error = job.error {
            VStack(alignment: .leading, spacing: Space.m) {
                Text(library.tr("exportFailed")).font(TypeRole.cardTitle)
                ErrorBanner(error: humanError(engineText: error, library.lang), retry: { library.requestExport() }, floating: false)
            }
            .runCard()
        } else if let last = library.shownExportResult {
            if last.ok {
                // E2: the one signal that the export is done (plays once; the end state stays after that).
                ExportCelebration(cover: albumCover(library.photos, coverId: library.overview?.coverId,
                                                    highlights: library.overview?.highlights ?? []),
                                  photos: library.exportPreview?.photoIds.count ?? library.overview?.funnel?.inAlbum ?? 0,
                                  play: shouldCelebrateExport(ok: last.ok, folder: last.folder, celebrated: library.celebratedExports),
                                  detail: library.tr(choice.kind == .googlePhotos ? "celebrateGooglePhotos" : "celebrateText"),
                                  played: { library.exportCelebrated(last.folder) })
                    .runCard()
                    .motionTransition(.scale(scale: 0.96).combined(with: .opacity))
            } else {
                Label(library.tr("exportProblems"), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(StatusColor.lookText).font(TypeRole.cardTitle)
                    .fixedSize(horizontal: false, vertical: true)
                    .runCard()
            }
        }
    }

    func loadPreview() async {
        guard library.tripId != nil else { return }
        loading = true
        defer { loading = false }
        do {
            try await library.loadExportPreview()
            previewError = nil
        } catch is CancellationError {
            return                                          // a newer choice replaced this request
        } catch {
            if (error as? URLError)?.code == .cancelled { return }
            previewError = humanError(error, library.lang)
        }
    }
}

private extension View {
    /// The card around the export's progress or result.
    func runCard() -> some View {
        padding(Space.xxl).frame(maxWidth: .infinity, alignment: .leading).card()
    }
}
