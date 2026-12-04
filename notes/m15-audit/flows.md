# Photo Curator: core-flow UX audit (code reading)

Static audit of `mac/Sources` (not compiled or run). Severity: **P0** blocks or confuses, **P1** below the Apple bar, **P2** polish. Also P2, not tabled: the safety copy repeats 5× (`AlbumJourneyView.swift:255`, `MainWindow.swift:400`, `StepExport.swift:160`, `Strings.swift:662`, FirstRun); one page has two titles (`MainWindow.swift:148` vs `StepPhotos.swift:12`); rename exists twice (`AlbumHero.swift:56`, sidebar alert); `compare` is "Survey" in EN but "Primerjava" in SL (`Strings.swift:492`); `runModal()` panels should be sheets (`StepExport.swift:247`).

## 1. Verdict

The M14a path is the right backbone: the `AlbumJourney` state machine, one primary button and an albums-only sidebar. Even so, the app is about two quality tiers below Photos, Pixelmator Pro or Lightroom. The reason is not missing features. Each milestone added a surface and almost none were removed:
- Moments can be decided in 3 places.
- Left-out photos can be fixed in 4 places.
- Settings live in 3 places.
- The analysis shows 5 progress indicators at once.
- The read-only promise appears 5 times.
- There are about 20 named concepts.

The visuals fight the photos: coloured glows sit behind them, and an animated rainbow runs around the window. Photo-app basics are thin: zoom is binary, the Inspector never says why a photo is out, and keys change meaning between screens. The fix is mostly subtraction.

## 2. Friction per flow

### 2.1 First run and adding folders
| # | Sev | Evidence | Problem | Fix |
|---|---|---|---|---|
| F1 | P1 | `FirstRun.swift:8-131`, `MainWindow.swift:68-75` | A 3-page carousel runs before an empty state that already explains the app and holds a drop zone (`MainWindow.swift:368-404`). No Apple pro app on the Mac does this. | Delete `FirstRunView`. Put one line of copy in `EmptyAlbums`. Keep the safety promise as one `Label` there. |
| F2 | P1 | `LibraryModel.swift:693-709`, `AlbumJourneyView.swift:235-318` | "+ New Album" creates an empty "New Album" in the sidebar, then asks for folders on a second page. A user who stops halfway leaves empty albums behind. | ⌘N opens `NSOpenPanel` (as a sheet, `beginSheetModal`) first and calls `newAlbum(with:)` only on OK. The drop zone on `EmptyAlbums` already does this. |
| F3 | P1 | `AlbumJourneyView.swift:222`, `LibraryModel.swift:1076`, `LibraryModel.swift:655-658` | "Start" is a manual gate, yet adding folders after Start already restarts the analysis incrementally. The gate costs a click and a station. | Start the analysis automatically about 2 s after the last folder is added (cancel the timer on each new add). The Photos station then becomes a short state of the Analysis station. |
| F4 | P1 | `StepPhotos.swift:53-142` vs `AlbumJourneyView.swift:322-365` | There are two folder UIs: `SourceCard`/`AddFolderCard` with its own NSOpenPanel copy at `StepPhotos.swift:133-141`, and `FolderChip`/drop zone. Rename is only in one, × only in the other. | Keep `FolderChip`, add inline rename to it, and delete `SourceCard`/`AddFolderCard`. Use `library.chooseFolders()` everywhere. |

### 2.2 Analysis and clock sync
| # | Sev | Evidence | Problem | Fix |
|---|---|---|---|---|
| A1 | P1 | `MainWindow.swift:58`, `ActivityViews.swift:141-172` | `AIGlow` draws a blurred rotating rainbow border, redrawn every frame by `TimelineView(.animation)`, over the whole window, including photos and the sidebar, for the whole analysis. It casts colour on the photos and costs battery. | Remove it. Progress belongs in the sidebar ring and the stage. |
| A2 | P1 | `SortingStage.swift:687-705`, `Tokens.swift:115` | The stage forces dark mode and moves coloured blobs (`blur 120`) behind the photos, while the rail and primary bar stay in system appearance. In light mode the window is split light/dark/light. | Use a neutral background (`Color(white: 0.11)` in dark, `.background.secondary` in light). Drop `stageDarkSurface` or apply it to the whole journey view. |
| A3 | P1 | `SortingStage.swift:1033-1072`, `AlbumJourneyView.swift:120,186`, `MainWindow.swift:320`, `MainWindow.swift:164` | 5 progress readouts are on screen at once: the header AIRing, a ProgressView bar, the rail AIRing, the primary-bar status and the sidebar ring, plus the window subtitle "Step 2 of 4 · Analysing…". | Keep the stage header bar and the sidebar ring. On Analysis, show the rail step number. Make the window subtitle the album's facts, not the status. |
| A4 | P1 | `SortingStage.swift:1047-1051` vs `1140-1196` | 5 counters (read, in the album, stacked, left out, to look at) repeat 3 tray cards with different nouns ("to look at" vs "Have a look", "stacked" vs "Stacked into moments"). | Drop `StageCounter`. The trays carry the counts. Keep one summary line, "236 taken · 187 in the album". |
| A5 | P1 | `AlbumJourney` primary while analysing (`AlbumJourneyView.swift:208`) | Through the whole analysis, which takes minutes, the one primary button is a disabled "Continue". M13 already settles day by day. | Allow `Answer N questions` for the days that have settled. Until then, the bar shows only the status and no disabled button (hide it, as Photos does during import). |
| A6 | P0 | `LibraryModel.swift:1147-1149` | If only clock questions are left, "Answer N questions" moves the user to a secondary page outside the path (`destination = .people`), where the rail and the primary button disappear. | Show the clock lanes as a step inside the question flow (a sheet over the journey), or open the People page with a "Done" that returns to the path and marks `times`. |

### 2.3 Review and selection
| # | Sev | Evidence | Problem | Fix |
|---|---|---|---|---|
| R1 | P0 | `StepSelection.swift:79-84,207-219`; `SurveyView.swift:68`; `QuickReview.swift:52-73`; `App.swift:97-100` | There are 3 UIs for deciding a moment, each with different keys. On the Moments page Return is "keep the highlighted frame and go to the next moment" and F is "keep too". In Survey, 1–9 pick a frame, Return confirms and K/X keep or leave out. In the grid and the Photo menu F is Favourite. | Make Survey the only moment UI. The Moments page becomes a list that opens Survey at a moment. Delete `MomentsPanel.detail`, the `FrameColumn` buttons and the `FaceComparison` side panel in Quick Review. |
| R2 | P1 | `PhotoGrid.swift:95-98` vs `SurveyView` 1–9 | In the grid, plain 1/2/3 silently set the focus tier. Lightroom and Photos users expect digits to be ratings, and in Survey digits pick frames. | Remove the digit keys from the grid. The focus override stays in the Inspector. |
| R3 | P0 | `QuickReview.swift:129-132,302-304`; `LibraryModel.swift:1177-1182` | In the question review, a segmented control lets the user switch to All or Left out partway through. `questionReview` stays set. If the user then finishes that other, possibly short, queue, `close()` calls `reviewClosed(finished: true)` and marks every question answered without asking. | Hide the filter picker while `questionReview` is set, or clear `questionReview` when the filter changes. Elsewhere, move the picker into a menu. |
| R4 | P1 | `SurveyView.swift:34,60,63-64`; `QuickReview.swift:82,151,242` | There are 3 help layers at once: an always-visible `ShortcutBar`, a `KeysCard` and a first-time coach overlay. | Keep `ShortcutBar`, which is what the owner asked for. Delete the coach (`SurveyCoach`, `ReviewKeymap.coach`). Put `KeysCard` behind `?` only and remove the keyboard toolbar button. |
| R5 | P1 | `SurveyView.swift:219-228` | The footer has 4 buttons: Back, Skip, "Accept Suggestion" and "Confirm". "Accept" and "Confirm" both mean "next" to a casual user. | Keep two: secondary "Skip", primary "Next ↩", which applies the current keepers (the suggestion when untouched). Keep A and ⌫ as keys only. |
| R6 | P1 | `ZoomablePhoto.swift:80,110` (only a `DragGesture`; no `MagnifyGesture` in the repo) | Zoom is binary (Z key or button). There is no pinch, no double-click and no scroll zoom. | Add `MagnifyGesture` plus double-click to toggle 100 %, anchored at the pointer. Keep Z. |
| R7 | P1 | `Inspector.swift:9-102` | The Inspector never says *why* a photo is out or in, although `sortReasonText` exists (`StageUX.swift:75`). Low-value controls take the space instead: the Wallpaper toggle (88-92) and the engine-jargon focus picker (72-86). | First row: a status pill ("Left out · Blurred by movement") with a Put Back button, using `verdictText` and `sortReasonText`. Put Focus override behind a `DisclosureGroup`. Remove Wallpaper (see §3). |

### 2.4 Story and album
| # | Sev | Evidence | Problem | Fix |
|---|---|---|---|---|
| S1 | P1 | `AlbumJourneyView.swift:496-507` | The Album station stacks a 360 pt hero, a Done card, the export panel with a 30-thumbnail preview, then DayStory. That is 3 photo surfaces, and the export *choice*, the actual decision, sits below the fold while ⌘↩ exports with the default. | Order: compact hero (200 pt) → export choice → DayStory. Drop the export preview grid (the hero counters and DayStory already show it) and keep the size line. |

### 2.5 Export
| # | Sev | Evidence | Problem | Fix |
|---|---|---|---|---|
| E1 | P1 | `StepExport.swift:11,14,37` | `choice` and `started` are `@State` in a view that disappears when the station changes. The kind and count are lost. Coming back during an export hides the progress card (`exporting = started && …`, line 158), and the primary number falls back (`exportPreviewCount = nil`). | Move `ExportChoice` and "export in progress for this trip" into `LibraryModel`, per trip. Derive `exporting` from `job.kind == "export" && job.collection == tripId`. |
| E2 | P1 | `AlbumJourneyView.swift:510-526`, `StepExport.swift:189-207`, `AlbumJourneyView.swift:225` | Finishing an export shows 5 signals at once: a celebration, the Done card, the "Export finished" label, the `afterExport` text and the bar hint. | Keep the celebration (once) and the primary "Open Folder". Fold "Export Again…" and "Clear Working Data…" into a `…` menu next to it. |

## 3. Information architecture and navigation

**The station model is right, but there is one station too many and too many side doors.**
- **3 stations, not 4.** Photos becomes the empty and adding state of Analysis (F3). The path is Sort → Questions → Album, and the rail stops numbering a station that is just a folder picker.
- **One decision surface.** Questions = Survey for moments plus the single review for "Have a look". Delete the Moments page detail (R1), the Selection segmented control with its Blurry and Left Out `ToggleGrid`s (`StepSelection.swift:10-49,392-460`), which repeat View › Blurry and View › Left Out, the Quick Review `FaceComparison` side panel and `LibraryModel.selectionView`.
- **Trays vs Questions.** The stage's "Have a look" tray and the Questions station are the same set under two names ("to look at", "Have a look", "questions", "Decisions" in `review_decisions`). Pick **Questions** everywhere. The stage tray then links to Questions.
- **Secondary pages.** Put `DetailPage` in a `NavigationStack(path:)` so Moments, Chapters and People get a native toolbar back button and ⌘[. Delete the `StepPage` header (`GuideChrome.swift:111-157`) and its in-content "Back to Album". Rename the toolbar "View" menu, which clashes with the menu-bar View menu, to "Show".
- **Remove:**
  - `FirstRunView` and `FirstRun` state (F1)
  - `AIGlow` (A1)
  - `StageCounter` (A4)
  - `SurveyCoach` and the coach entries (R4)
  - `SettingsStrip` in Questions (`AlbumJourneyView.swift:423`) and the sidebar Settings page (`MainWindow.swift:259-268`). Keep the ⌘, `Settings` scene only, which is the Mac convention.
  - The Wallpaper mark (Inspector, the `B` key, `App.swift:101`)
  - The Classic web window (`App.swift:44-49`; the web UI is frozen)
  - The dead `funnelParts` and `FunnelPart` (`Guide.swift:5-17`, unused in PhotoCurator)
  - `SourceCard`/`AddFolderCard` (F4)
  - The export preview grid (S1)
- **Glass in content** (against AGENTS.md): the tray cards (`SortingStage.swift:1189`) and the in-card `.glass` buttons (`StepSelection.swift:21,118`, `StepPhotos.swift:259`) should be `.card()` and `.bordered`. **Tokens:** the clock page uses raw `.orange` and 34/14/16/22 values (`StepPhotos.swift:13-16,121,224`), and Export uses raw `Color.green` (`StepExport.swift:51,199`).
- **Missing standard commands:** `SidebarCommands()` and `InspectorCommands()` in `App.swift` (⌃⌘S, ⌃⌘I).
- **`LibraryModel` (1237 lines)** mixes navigation, the write queue, export, questions and the sidebar cache. Split out `JourneyController` (lines 1030-1230) and `ExportState` (E1) before more is added.

## 4. Top 10 changes (impact ÷ effort)

| Rank | Change | Impact | Effort |
|---|---|---|---|
| 1 | Remove `AIGlow` and the coloured stage glows; use a neutral photo background (A1, A2) | High: photos are judged in true colour, and the app looks pro | S |
| 2 | One moment UI: Survey only, with the Moments page as a list that opens it, and one key family (R1, R2) | High: kills the biggest source of confusion | M |
| 3 | Inspector "why" row with Put Back; drop Wallpaper (R7) | High: answers the #1 trust question | S |
| 4 | Fold Photos into Analysis with auto-start; ⌘N opens the folder panel first (F2, F3) | High: one less station, one less click, no empty albums | M |
| 5 | Questions open per settled day; no disabled primary during analysis (A5) | High: minutes of waiting become work | M |
| 6 | Keep the question flow honest: clock questions stay on the path, and switching the review filter cannot mark questions answered (A6, R3) | High: one dead end and one silent wrong state | S |
| 7 | Cut duplicate chrome: FirstRun, the coach, StageCounter, SettingsStrip, the sidebar Settings page, the Classic window, the export preview grid, the 5× safety copy (§3) | Medium-high: about 15 % less UI | S |
| 8 | Export state into the model; choice above the fold; one completion signal (E1, S1, E2) | Medium: export is reliable across navigation | M |
| 9 | Pinch and double-click zoom (R6) | Medium: meets the Photos baseline | S |
| 10 | `NavigationStack` for secondary pages; glass out of content; tokens (§3) | Medium: native feel, compliance with AGENTS.md | M |
