# M15: Apple-level polish (plan and package 1)

Owner's goal (2026-12-04): a top-tier Mac app, visually and in use; Apple style; high-quality motion.
Method: three independent code-reading audits (core flows, visual + motion + HIG, accessibility + UX copy), kept in
`notes/m15-audit/`. Main conclusion of all three: the foundations (tokens, Motion, Reduce Motion, M14a path) are
right; the gap to Photos / Pixelmator Pro is mostly **too many surfaces and ambient decoration**, not missing
features. So the plan is subtraction first, then a few hero moments.

## Package 1 = M15a (this branch, `claude/apple-polish`)

Calm and fast:
- Removed the window-edge rainbow `AIGlow`, the AIRing symbol pulse, the 96 pt decision flash in Quick Review and
  the drifting blurred stage blobs (static neutral backdrop; opaque under Reduce Transparency / Increase Contrast).
- Grid: `PhotoTile` no longer observes `LibraryModel` (plain values, `Equatable`), per-tile shimmer timelines
  replaced by a static scrim, left-out tiles get a badge (not opacity only).
- Motion tokens in the modern vocabulary: arrive spring 0.45/0.15, settle smooth 0.5, drop smooth 0.45 (no bounce),
  stack snappy 0.4, quick snappy 0.2. Page switch = fade; animations scoped to their overlays (no stray springs).
- Quick Review arrives with scale 0.96 + fade (cross-fade under Reduce Motion); decision feedback moved into the
  rolling counters. Pinch zoom and double-click 100% on the clicked point (Quick Review); Z still works.

Correctness:
- P0 fix: switching the review filter during a question review could mark every question answered (R3).
- Inspector: first row says whether the photo is in or left out and why, with Put Back (with undo).
  Focus override moved under "Advanced".

Accessibility:
- Named VoiceOver actions on grid tiles, stage tiles and Survey frames (Keep / Leave Out / Put Back / Pick /
  Confirm / Favorite / Quick Look). Labels on pickers, counters, icon buttons, moment rows, frame columns,
  toggle tiles, face columns, settings sliders.
- Survey no longer traps Tab (only while zoomed); next face = N.
- Analysis phases and the end of the analysis are announced once (`AnalysisAnnouncer.swift`), not per percent.
- Undo toast 10 s and message banner 6 s, paused while hovered or VoiceOver runs.

Copy (EN + SL, about 150 keys): one glossary (Keep/Obdrži, Leave Out/Izpusti, Put Back/Vrni, Compare/Primerjava,
Questions/Vprašanja, Analysis/Analiza, Align clocks/Uskladi ure, Camera/Fotoaparat), no gendered Slovenian, no engine
jargon in errors, correct file/folder plurals. New StringsTests guard gender neutrality, jargon and plurals.

Glass inside content cards replaced by `.bordered` (AGENTS.md: glass only on floating/navigation controls).

**Not compiled** (written on Linux). Three reviews by reading, including a dedicated "human compiler" pass that
checked every key, call site, switch and test expectation. Compile-risk spots to look at first in Xcode:
`PhotoTile` `nonisolated static func ==`; `.accessibilityActions {}` with `switch … where` in SortingStage;
`MagnifyGesture` / `SpatialTapGesture(count: 2)` in ZoomablePhoto; `.scale(scale: 0.96)` through `motionTransition`;
`PausingAutoDismiss` `.task(id:)` with a generic Equatable id; Swift Regex in StringsTests.
Known fragility: `LibraryModel.questionReview` is not `@Published` (the picker hides because other state changes
at the same time); make it published in package 2.

### Visual checklist (test-10, background channel only, no synthetic input)
1. Analysis running: no coloured border around the window, no moving blobs behind the stage; stage reads calm in
   light and dark appearance. Activity Monitor: GPU noticeably lower than before while analysing.
2. Grid while analysing: scroll is smooth; pending tiles show a light static veil; left-out tiles show the minus badge.
3. Quick Review opens with a soft scale-in; K / X roll the counters (no big glyph over the photo); pinch zooms,
   double-click goes to 100% where clicked, Esc first zooms out, then closes.
4. Questions review: the filter picker is hidden; closing early leaves questions open.
5. Inspector: top row "In album" or "Left out · reason"; Put Back shows the undo toast; Focus under Advanced.
6. Undo toast stays while the pointer is on it; VoiceOver: toast stays until dismissed.
7. VoiceOver (⌘F5): grid tile actions (VO-⌘-Space), Survey frame actions, announcements "Reading photos" →
   "Aligning clocks" → "Analysing …" → "Analysis complete", once each.
8. Survey: Tab moves focus between buttons unless zoomed; N goes to the next face.
9. Slovenian UI: read the Album, Questions and Export pages once for tone; no "izbral si".
10. Reduce Motion on: everything cross-fades, nothing scales or bounces.

## Package 2 = M15b, journey part (2A)

Same branch. The moment UI consolidation (Survey only, one key family) is the parallel part 2B and has its own notes.

What changed (audit ids from `notes/m15-audit/flows.md`):
- **3 steps, not 4 (F3).** `JourneyStation` is `analysis = 1, decisions, album` (⌘1 … ⌘3 follow by themselves in
  App.swift). The old Photos station is the adding state of Analysis: `PhotosStation` shows while the album has no
  folder or was never started, then the stage. The analysis starts by itself 2 s after the last folder arrived
  (`LibraryModel.scheduleAutoStart`; every add restarts the wait; nothing starts without folders; Start still starts
  at once; Stop stays on the stage). Adding a folder while the album's analysis runs stops it and starts a new pass
  when the job has ended (`pendingRestart`), instead of the old 409 error banner. After the start, the album's
  folders are in a sheet (Folders in the primary bar on the Analysis step).
- **⌘N asks for folders first (F2).** `newAlbum()` opens the folder panel as a sheet (`NSOpenPanel.beginSheetModal`,
  async) and calls `newAlbum(with:)` only on OK; Cancel makes nothing. The menu still calls `newAlbum()`, so App.swift
  needed no change. All folder panels (add folders, export destination) go through `pickFolders` (sheet when the main
  window is on screen and has no sheet, else `runModal`).
- **No disabled primary while analysing (A5).** The engine builds moments per settled day (`build_groups(day=…)`)
  and the stream says which photos are settled (`SortStream.isSettled`), so the questions of settled days are known
  during the analysis. `JourneyInput.earlyQuestions` → primary "Answer N questions" for those; otherwise
  `JourneyAction.wait` hides the button (`isWaiting`) and the bar only says what happens. Answers given during the
  analysis are remembered per album (`questions.answered.<album>` in UserDefaults) and not asked again after it; the
  album's questions are marked answered only by the review after the analysis (as before). Pure part tested:
  `earlyQuestions(moments:singles:isSettled:…)`.
- **Clock questions stay on the path (A6).** "Answer 1 question" with only clocks left, the clocks row on Questions
  and the end of a question review with clocks left open `ClocksSheet` (StepPhotos.swift) over the window. Done marks
  `times` (and `duplicates` when the clocks were the last question) and returns to the path; Not Now leaves the
  question. `unsureClocks` counts 0 once `times` is marked.
- **`questionReview` is `@Published`.**
- **Export state in the model (E1, S1, E2).** `exportChoice` per album, the plan (`exportPlan`, stamped with album,
  choice and a photos revision), cancel and the result (`ExportResult` per album) live in `LibraryModel`;
  `exporting` comes from the engine job (kind export, this album). The Album step is compact hero (200 pt) → export
  choice → days; no thumbnail preview, the size line stays. After the export: one celebration (plays once per folder,
  then its end state), primary Open Folder, and a "…" menu with Export Again…, Open Google Photos (for that kind) and
  Clear Working Data…. The Done card, "Exported and verified", the after-export paragraph and the bar hint are gone.
- **Progress readouts (A3).** While analysing: the stage header and the sidebar ring only. The rail shows the step
  number (no ring); the bar shows no percentage (`AlbumJourney.barStatus`); the window subtitle is the album's dates
  and places (`albumSubtitle`), never the status. The export card is the only export progress besides the sidebar.
- **Copy.** "Your originals are only read, never changed." once: the empty state and the Analysis step while the
  album has no folder. Removed from the folder panel message, the start hint, the export panel, the celebration, the
  cancelled-export text and the export lead. Package 2B's keys added (`surveyNext`, `momentOpenHint`,
  `momentListKeys`); the 32 keys 2B no longer uses removed after a grep. Sidebar snapshot cache key bumped to v2
  (new `JourneyInput` fields; old caches are ignored, not misread).

**Not compiled** (Linux). Compile-risk spots, most likely first:
1. `await panel.beginSheetModal(for: window)` in `LibraryModel.pickFolders` (the async import of
   `beginSheetModalForWindow:completionHandler:`). Fallback if it does not compile: `withCheckedContinuation` around
   the completion-handler form, or `runModal()`.
2. `Menu { … }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.glass)` (the "…" menu in `JourneyPrimaryBar`).
3. Labelled tuple arrays `[(id: Int, frames: [Int])]` passed to `earlyQuestions` (LibraryModel, AlbumJourneyTests).
4. `if questionReview && finished, let asked {` (shorthand optional binding after a boolean) in `reviewClosed`.
5. Bindings through a computed get/set property: `$library.exportChoice.bestCount` / `.folders` / `.template`
   (StepExport) and `library.exportChoice.kind = k`.
6. `case .analysis: if adding { PhotosStation() } else { SortingStage() }` inside a `@ViewBuilder` switch.
7. `case .answer where input.analysing:` (enum case with an associated value matched without binding, plus `where`).
8. `ExportCelebration` gained a `detail:` parameter (only call site: StepExport).
9. `LibraryModelTests.automaticStartWaitsAndNeverStartsWithoutFolders` sleeps 2.3 s (real timer).

### Visual checklist, package 2A (test-10, background channel only, no synthetic input)
1. ⌘N (or sidebar + New Album): the folder panel slides down as a sheet on the window; Cancel leaves no album behind.
   OK with test-10 makes the album; the rail shows 1 Analysis · 2 Questions · 3 Album.
2. Right after the folder: chips, bar "Analysis starts in a moment" with Start; about 2 s later the stage takes over
   by itself. Adding a second folder within 2 s restarts the wait (one analysis, not two).
3. While analysing: no button in the bar (no disabled "Continue"), the bar says "Analysis is running" without a
   percentage; the rail circle 1 shows "1", not a ring; window subtitle = dates and places. On a larger album, once a
   day with an unclear moment settles: "N questions ready to answer" and an Answer button; answering does not end
   the analysis and the same photos are not asked again at the end.
4. Folders button (Analysis step, after the start) opens the folder sheet; × removes a folder with the confirmation.
5. Only clock questions left: "Answer 1 question" opens the clocks sheet over the path (rail and bar stay behind it);
   Done returns to the path and the question is gone; Not Now keeps it.
6. Album step: compact cover, the three export choices right under it, then the days; one line "N photos will be
   copied · size"; no thumbnail grid. Choose "Best", go to All Photos and back: the choice is still Best and the
   primary says the same number.
7. Export: leave the Album step during the copy and come back: the progress card is there; Cancel works. When done:
   one celebration (once; going away and back shows it still), primary Open Folder, "…" menu with Export Again… and
   Clear Working Data…; no second "Exported" text anywhere.
8. Slovenian: Analiza · Vprašanja · Album; "Že zdaj lahko odgovoriš na 3 vprašanja"; folder panel "Ustvari album".
9. Reduce Motion: the switch from the folders to the stage and the bar's button appearing are cross-fades.

## Package 2 = M15b, moment part (2B)
- One moment UI: the Moments page is a list (strip of frames, status pill); click or Return opens Compare at that
  moment. In-page deciding (MomentsPanel, FrameColumn, ToggleGrid) and the Quick Review FaceComparison side panel
  are gone; Quick Review decides single photos, with a small "Compare C" button on frames of a moment.
- One key family: grid 0-3 focus keys removed (focus override stays in the Inspector); K / X / F mean the same
  everywhere, digits only pick frames in Compare.
- Help: Survey coach and the keyboard toolbar buttons removed; ShortcutBar stays; keys card on "?".
- Compare footer: Skip and Next ↩ (applies the current keepers, the suggestion when untouched); A and ⌫ keys only.
- App: SidebarCommands + InspectorCommands; the Classic web window scene is removed (ClassicWebView.swift unused).
- Review fix: a second Export press while the folder panel is open can no longer start two exports.
- Early answers are dropped when new folders arrive (they point at moments of the old analysis).
Known open edges (rare): a folder added to a non-open album during its analysis does not restart it; "Not Now" on
the clocks sheet after a full review leaves clocks unmarked; the export celebration plays once per folder.

### Visual checklist, package 2B
1. Moments page: rows with frame strips and a status; ↑/↓ moves, Return or click opens Compare at that moment.
2. Compare: only Skip and Next ↩ in the footer; no coach on first open; "?" shows the keys card; Tab moves focus.
3. Quick Review on a moment frame: no side panel; "Compare C" opens Compare.
4. Grid: 1/2/3 do nothing; K / X / F work as before. View menu: Sidebar ⌃⌘S and Inspector toggle exist.

## Next packages (owner decides order)

**Package 2: done above (M15b).** Remaining from it: LibraryModel split (JourneyController, ExportState).

**Package 2 original list:**
- One moment UI: Survey (Compare) is the only place to decide a moment; the Moments page becomes a list that opens it;
  one key family (remove the grid's 1/2/3 focus keys; F stays Favorite).
- 3 steps instead of 4: Photos folds into Analysis; analysis auto-starts ~2 s after the last folder; ⌘N opens the
  folder panel first (no empty "New Album" leftovers).
- Questions open per settled day during analysis (no disabled Continue for minutes).
- Clock questions stay on the path (sheet or People page with Done back to the path; fixes a dead end).
- Export choice and progress move into the model (survive navigation); choice above the fold; one completion signal.
- `questionReview` published; `LibraryModel` split (`JourneyController`, `ExportState`). (2A did all of these except
  the split: the export and question state are grouped in their own MARK sections, ready to move.)

**Package 3, signature motion and native chrome:**
- Tile → Quick Review spatial zoom (`matchedGeometryEffect` with a source id and a removal flag after arrival),
  after package 2 settles where Quick Review is opened from.
- `GlassEffectContainer` + `glassEffectID` for the bottom stack (undo toast, selection bar) so they merge and morph.
- Analysis-complete sequence (≤ 0.6 s) and export success staged with `keyframeAnimator`.
- `NavigationStack` for secondary pages (toolbar back, ⌘[), `SidebarCommands`/`InspectorCommands`,
  SF Symbols hierarchical rendering and `.symbolEffect(.replace)` on toggles.

**Package 4, token migration and cleanup:** radii to 5 tokens, `spacing:` and fonts to `Space`/`TypeRole`, ratchet
covers `spacing:` and computed font sizes; removals pending the owner's OK: first-run carousel, Survey coach,
stage counters, settings strip and sidebar Settings page (keep ⌘,), Wallpaper mark, Classic web window, export preview grid.

## M15c: Compare screen redesign (2026-12-05, owner's screenshot)
Problem seen in the running app: a close call opened every frame at 100% on the face (only skin visible), the same
chips stood under all four frames, the reason said "Other reason, best overall look", ~60% of the window was empty,
face avatars carried "?" badges. Presentation only (a separate thread reworks the selection logic).
- Default layout **Large Photo**: the suggested frame whole and large, every frame in a strip below (centred when it
  fits, scrolling with the focus when not). ←/→ or a click in the strip changes the large frame; 1–9 keep only that
  frame; ⇧-click / ⇧digit / the tick on the large frame keep it too or leave it out; "Keep Only This" under it.
  Z, holding Space, pinch or double-click zoom the large frame. **Side by Side** stays (header picker, remembered).
- No automatic zoom on any moment; "Close call" is a quiet capsule whose help says Z compares the faces.
- Chips only where they tell frames apart (`distinctChips`); the reason in plain language (`CompareReason`:
  engine reasons the app has words for, else the suggested frame's own telling chips, else "The frames are very
  similar; frame 3 looks best overall."). "Confidence: high/medium" capsule removed. "Best" badge now "Suggested".
- Faces only under the large frame, without "?" placeholders; Side by Side keeps empty slots so people line up.
Not compiled (Linux). Risk spots: `largeStage` GeometryReader arithmetic, `hero` modifier chain, the segmented
`Picker` taking keyboard focus (click the photo if arrows stop working).
### Visual checklist
1. Open Compare on a close-call moment: whole photos, suggested frame large, strip of all frames below, no empty half.
2. ←/→: the large frame changes with a soft cross-fade; the strip ring follows. 2: only frame 2 kept.
3. Chips: none when all frames look alike; the subtitle then says the frames are very similar.
4. Z zooms the large frame on the face; double-click zooms where clicked; Esc / Z back to whole.
5. Layout picker → Side by Side: the old layout, without auto zoom and "?" faces; the choice is remembered.
6. Next ↩ applies the ticked frames; Back (⌫) restores the previous moment with its large frame.
7. VoiceOver: strip thumbnails read "Frame 2 of 4 …, Kept"; the large frame has Keep Only This / Also Keep actions.

## M15d: premium glass layer + signature motion (package 3) + export metadata (2026-12-05)
Direction (owner: "WOW, premium glass UI"): glass is the floating control layer over edge-to-edge, crisp photos;
never on photos (AGENTS.md). Three signature moments, no ambient decoration.
- Floating glass: undo toast, selection bar and the path's primary bar in one `GlassEffectContainer`
  (`FloatingControls` in MainWindow, `glassEffectID` so they merge and split); primary bar is a centred capsule;
  content scrolls under it (`safeAreaPadding`/`contentMargins`, `scrollEdgeEffectStyle(.soft, for: .bottom)`).
- Grid: one inset for tiles and headers, no opaque header band, hover lift 1.015, accent selection ring.
- Typography: display album title, stat blocks with rolling numbers only (`TypeRole.displaySize/heroStat`, `HeroInk`).
- Signature 1: tile → Quick Review zoom (double-click, Return, or "Quick Review from Here"; `PhotoZoomTransition.swift`).
  Keep/leave-out exits in the decision direction (ghost layer, never delays keys).
- Signature 2: analysis complete = ring closes into a check, one green glow on the album tray (once).
- Signature 3: export success = cover drops into the folder (keyframeAnimator), check appears.
- Empty state (`EmptyStates.swift`): one sentence, big drop zone that lights up, Choose Folders…; static loading tiles.
- Compare refinement: looking at a frame other than the suggestion shows both large side by side, zoomed together.
- Export metadata (copies only; Python, 214 tests pass incl. ExifTool end to end): borrowed location for camera photos
  from GPS photos within ±15 min that agree within 1 km; corrected dates into exported videos (QuickTime + Keys);
  keywords (album, named chapter, city, country). Details: `notes/m15-export-metadata.md`. The Mac app does not yet
  show the new counts (`metadata_summary.location_filled` etc.); flags default on.
Not compiled. Uncertain APIs: `scrollEdgeEffectStyle`, `keyframeAnimator` closure isolation, `glassEffectID` String ids,
`symbolEffect(.bounce, options: .nonRepeating, value:)`, `onGeometryChange` initial fire. If a zoom starts beside the
tile, the `.global` frame is offset by the sidebar (known risk).
### Visual checklist
1. Bottom: one glass capsule; select 3 photos → selection bar grows out of the same glass; undo toast merges.
2. Grid scrolls under the bar and toolbar; last row reachable; headers have no grey band.
3. Double-click a tile: photo grows from the tile into Quick Review; Esc: shrinks back into its tile.
4. K / X in Quick Review: photo lifts away up-right / sinks down; next photo is there at once.
5. End of analysis: ring closes to a green check, one glow on the album tray, nothing repeats.
6. Export: cover drops into the folder, check appears, once.
7. No albums: calm empty state; drag folders over it: zone lights up; drop → new album.
8. Compare: → to a non-suggested frame: two large photos side by side, the viewed one ringed.
9. Reduce Motion: all of the above cross-fade only. Reduce Transparency: bars stay legible.
10. Export for Google Photos with test-10 + a phone photo: copies of camera photos carry GPS; import a few into
    Apple Photos and Google Photos and check map, date, keywords (see notes/m15-export-metadata.md).

## M15e: photo-to-photo navigation like Photos (2026-12-05, owner: "the jumps between photos are weird")
Causes found in code: (1) every new photo first drew an empty grey box (Thumbnail filled its image only after the
first render), then faded in, then swapped again to the sharp version with a second fade; (2) Quick Review scaled the
next photo in from 0.98 while a "ghost" of the last one flew away over it; (3) Compare switched between one large
frame and a pair whenever focus left the suggestion (layout jump on every ← / →), and slid whole moments in by 80 pt
with a departing copy on top; (4) the tile zoom landed with a bounce and was handed over before it finished.
Fix: Thumbnail draws what is cached in its first frame and swaps sharper versions in place without a fade; next/previous
photos (Quick Review) and all frames of this and the next moment (Compare) are decoded ahead; photos and moments are
replaced in place (`.transition(.identity)`, no springs on the stage); ghosts, pair view and departing row removed; tile
zoom lands with `settle` and hands over at 0.5 s. Decision feedback stays in the counters and the strip ring.
### Checklist
1. Quick Review: hold → or press K / X quickly: each photo appears sharp in the same place, no grey flash, no scale.
2. Compare: ← / → swap the large frame in place; the layout never changes; Next shows the next moment at once.
3. Double-click a tile: the zoom lands without overshoot and the real photo takes over without a visible jump.
