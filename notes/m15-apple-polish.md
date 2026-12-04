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

## Next packages (owner decides order)

**Package 2, core flow simplification (recommended next):**
- One moment UI: Survey (Compare) is the only place to decide a moment; the Moments page becomes a list that opens it;
  one key family (remove the grid's 1/2/3 focus keys; F stays Favorite).
- 3 steps instead of 4: Photos folds into Analysis; analysis auto-starts ~2 s after the last folder; ⌘N opens the
  folder panel first (no empty "New Album" leftovers).
- Questions open per settled day during analysis (no disabled Continue for minutes).
- Clock questions stay on the path (sheet or People page with Done back to the path; fixes a dead end).
- Export choice and progress move into the model (survive navigation); choice above the fold; one completion signal.
- `questionReview` published; `LibraryModel` split (`JourneyController`, `ExportState`).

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
