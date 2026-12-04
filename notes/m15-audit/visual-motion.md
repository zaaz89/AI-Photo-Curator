# Visual and motion audit: Photo Curator (mac/, macOS 27)

Scope: a code-reading audit only. Nothing was compiled or run, so every performance claim below needs an Instruments check (SwiftUI template plus Animation Hitches). Paths are relative to `mac/Sources/PhotoCurator/` unless they say otherwise.

## 1. Verdict

The foundations are better than in most SwiftUI apps. There is one motion module (`Motion.swift`), tokens are unit-tested in CuratorCore, Reduce Motion is handled centrally (`withMotion`, `motionTransition`), and a token ratchet script exists that currently reports 0 raw animation curves. Glass placement follows AGENTS.md: the inspector uses `.bordered` buttons, and glass appears only on floating bars, toasts and the journey rail. The thinking behind the motion design ("one hero motion per screen", "≤ 0.6 s", "never block input") is the right one.

The execution is still roughly two thirds of the way to Apple's level:
- **Static tokens are only half adopted.** There are 119 raw `spacing:` values against 78 tokens, 108 raw paddings, and 9 distinct corner radii (8, 10, 12, 14, 16, 18, 20, 22, 24). Photo tiles use 8 even though the token for them is 16.
- **The ratchet misses several patterns** (see F4), so its numbers look better than the code is.
- **Too much ambient "AI" decoration runs continuously** (window-edge glow, drifting blurred blobs, a timeline per tile, a spinning ring plus a pulsing symbol), and some of it is costly.
- **The one moment that would make the app feel native is missing:** a spatial zoom from a photo tile into Quick Review.

Fix the performance item, cut the decoration, finish the token migration, and add the zoom. That gets the app to the bar.

## 2. Findings

| # | Sev | Where | Issue | Fix |
|---|---|---|---|---|
| F1 | **P0 (perf)** | PhotoGrid.swift:160-170, 247-264; LibraryModel.swift:33 | `PhotoTile` holds `@EnvironmentObject LibraryModel`, an `ObservableObject` with 45 `@Published` properties. Every job-progress tick re-evaluates every visible tile. Each pending tile also runs its own `TimelineView(.animation)` with a `GeometryReader` (`Shimmer`), so N timelines tick at display rate while analysis runs, and the plan says the owner can browse during analysis. | Pass plain values into `PhotoTile` (`pending`, `dimmed`, `lang`) and drop the environment object. Replace the per-tile shimmer with a static scrim, `Rectangle().fill(.white.opacity(0.12))`. If motion is wanted, use one clock at grid level. Longer term, move to `@Observable` so tiles track only the properties they read. |
| F2 | P1 (perf) | SortingStage.swift:688-703 | `StageBackground`: four 560 pt circles with `.blur(radius: 120)`, moved by a 9 s `repeatForever` animation. A large-radius blur is re-rasterised on every frame. | Draw the blobs as `RadialGradient` fills (no blur filter), or add `.drawingGroup()` on the ZStack. Better still, use a static `MeshGradient` (macOS 15+). Stop the drift when the window is inactive (`@Environment(\.controlActiveState)`). |
| F3 | P1 (perf) | ActivityViews.swift:141-172 | `AIGlow` runs a `TimelineView(.animation)` driving an `AngularGradient` stroke with `.blur(radius: 18)` around the whole window for the whole AI run (minutes). It costs GPU and battery, and it is decoration. Its corner radius is hard-coded at 16 instead of following the window. | Remove it (the activity pill already says the app is working). If it stays, make it static and use `ConcentricRectangle()` (macOS 26) instead of `RoundedRectangle(cornerRadius: 16)`. |
| F4 | P1 | scripts/check-design-tokens.sh | The ratchet misses: `spacing: 10` (119 hits), `.font(.system(size: max(…)))` and `size * 0.4` (10 real fixed sizes against a baseline of 5), `cornerRadius: corner` variables, opacity literals on the stage, and `CardStyle`'s default of `22` (GuideChrome.swift:14, 32). | Add `spacing: *[0-9]` and `\.system\(size:` (any argument) as metrics. Make `.card(radius: CGFloat = Radius.card)` the default. |
| F5 | P1 | PhotoGrid.swift:171, 187; Inspector.swift:19; PhotoCover (GuideChrome.swift:41) uses 14; QuickReview.swift:71 uses 18; TrayCard SortingStage.swift:1184-1190 | The radius vocabulary is broken. The tray alone uses `Radius.hero` (26) for its scrim but 24 for the glass and the hit shape, so the scrim corners show outside the glass. | Map all photos to `Radius.medium` (thumbnails, inspector) or `Radius.large` (grid tiles). Map the tray to `Radius.hero` everywhere. Delete 10, 14, 18, 20 and 24. |
| F6 | P1 (HIG) | About 40 `.buttonStyle(.glass)` calls inside content cards: StepSelection.swift:118-119, 354, 362, 406-407; StepExport.swift:176, 204; StepPhotos.swift:259-267; AlbumJourneyView.swift:306, 421, 442, 520-521 | Glass is meant for the navigation and control layer. Glass buttons on an opaque `.card()` read as glass on content, and Apple's own apps use `.bordered` there. The raw `.tint(.green)` also bypasses `StatusColor`. | Keep `.glass` / `.glassProminent` for floating bars, toolbars, Quick Review and Survey controls. Inside cards use `.buttonStyle(.bordered)` or `.borderedProminent` with `.tint(StatusColor.kept)`. |
| F7 | P1 | QuickReview.swift:71, 156-158, 176, 215; SurveyView.swift:564 | Raw `.white.opacity(…)` and `Color.gray` on the dark stage break the rule in notes/m12b ("must use `StageInk`"). Increase Contrast is ignored in Quick Review. | Use `StageInk.outline(contrast)` for the progress track and `StageInk.secondary(contrast)` for the flash and chips. |
| F8 | P1 (motion) | MainWindow.swift:21, 51-52, 64 | Implicit `.motionAnimation(.settle / .arrive, value:)` sits on the whole `DetailPage` and on the whole window. Any other change committed in the same transaction (grid layout, inspector) also springs. | Scope the animation: `.animation(Motion.animation(.arrive, reduceMotion: rm)) { $0.overlay(alignment: .top) { … } }` (the `animation(_:body:)` form, macOS 14+). Alternatively put `withMotion` at the mutation site (`library.report`, selection changes). |
| F9 | P1 (glass) | MainWindow.swift:33-50, 437-466; UndoToast.swift:37; Inspector.swift:157-188 | The undo toast, selection bar, message and error banner are separate glass shapes in a plain `VStack`. They do not merge or morph, and the selection bar pops in with a move transition. | Wrap the bottom stack in a single `GlassEffectContainer(spacing: Space.m)` and give the items `.glassEffectID("toast", in: ns)` / `"selection"` so glass merges and splits natively. Use `.glassEffectTransition(.materialize)` instead of `.move`. These are macOS 26 APIs; check the exact transition case names in the 27 SDK. |
| F10 | P2 | AlbumJourneyView.swift:215 | The bottom primary bar uses `.background(.bar)` plus a `Divider`, which is the pre-26 look, with no scroll-edge effect. | Use `.safeAreaBar(edge: .bottom) { JourneyBar() }` (iOS/macOS 26; confirm it exists on macOS 27) so the system draws the scroll-edge effect, or a bottom `.toolbar`. |
| F11 | P2 | 17 legacy materials: QuickReview.swift:203, 492; SurveyView.swift:126, 263, 272, 551-556, 659; ZoomablePhoto.swift:90, 98; StepSelection.swift:373-377, 432; SortingStage.swift:792, 904, 964; StepStory.swift:175 | `.ultraThinMaterial` / `.regularMaterial` chips are mixed with glass. A chip sitting on a photo is a label, not a control. | Floating controls or status over a photo use `.glassEffect(.regular, in: .capsule)`. Static labels on photos use a solid scrim (`.black.opacity(0.55)`), which is legible and needs no blur. |
| F12 | P2 (type) | 111 raw `.font(.callout/.headline/…)` against 80 `TypeRole`. PhotoGrid.swift:136 `.title2.weight(.bold)` versus `TypeRole.sectionTitle` (semibold). Decorative fixed sizes at QuickReview.swift:175 (96), 458 (64), GuideChrome.swift:199 (40), StepPhotos.swift:114 (34) | The hierarchy drifts: section headers are bold in the grid and semibold elsewhere. | Migrate to `TypeRole`. Add `TypeRole.decisionGlyph` and `TypeRole.endSymbol` (or reuse `heroSymbol`). |
| F13 | P2 | PhotoGrid.swift:10 vs 144 | The grid has 16 pt horizontal padding but section headers have 20 pt, so header text is 4 pt off the tile edge. Headers also use an opaque `.background(.background)` under a glass toolbar. | Use `Space.xl` for both. Drop the opaque header background and let the scroll-edge effect handle it. |
| F14 | P2 | MainWindow.swift:317; AlbumHero.swift:142; AlbumJourneyView.swift:188 | `.contentTransition(.numericText())` is applied to prose ("Sorting · day 3 of 7"), which makes letters roll. | Use `.numericText(value:)` only on numbers, and `.interpolate` or `.opacity` for status strings. |
| F15 | P2 | ActivityViews.swift:38; SortingStage.swift:810, 1191 | Doubled or ambient motion: `AIRing` spins and also pulses its symbol; every stage tile (up to 400) has a shadow that animates in flight; `TrayCard` combines interactive glass with `.hoverLift`. | Drop the pulse. Shadow only when `lifted`. No `hoverLift` on glass surfaces. |
| F16 | P2 (motion) | CuratorCore/DesignTokens.swift:73-84 | The motion tokens use the legacy `response`/`dampingFraction` springs. `drop` is the bounciest (0.72), but a photo falling into "Removed" should not bounce. | Express the tokens in the modern vocabulary: arrive `.spring(duration: 0.45, bounce: 0.15)`, settle `.smooth(duration: 0.5)`, drop `.smooth(duration: 0.45)`, stack `.snappy(duration: 0.4)`, quick `.snappy(duration: 0.2)`, plus a new `celebrate` `.bouncy(duration: 0.5)` used only for hero moments. Add a `MotionCurve.spring(duration:bounce:)` case. |
| F17 | P2 (SF Symbols) | App-wide | Only 2 `symbolRenderingMode` calls, no variable values, and no SF Symbols 7 Draw effects. | Use `.symbolRenderingMode(.hierarchical)` on status glyphs. Use `.contentTransition(.symbolEffect(.replace.magic(fallback: .downUp)))` for heart/eye.slash (Inspector.swift:35, 44). Use `.symbolEffect(.drawOn)` for completion check marks (macOS 26 / SF Symbols 7; confirm the case name). |
| F18 | P2 (a11y) | Only TrayCard reads `accessibilityReduceTransparency` | Custom translucency (AIGlow, AlbumHero gradient, stage blobs, chip scrims) ignores Reduce Transparency. Text on the album hero uses `.white.opacity(0.88)` with no Increase Contrast path. | Add a `HeroInk` helper like `StageInk`. Under Reduce Transparency, use opaque scrims and turn off the glow and blobs. |

Also checked: `.sensoryFeedback` with `.alignment`/`.levelChange` (MainWindow.swift:66) is valid on macOS, but it is only felt with a finger on a Force Touch trackpad, so do not add more haptics. No Liquid Glass placement violations were found. The inspector correctly avoids glass on glass (Inspector.swift:29).

## 3. Motion signature

**Five hero moments (keep, build or refine):**

1. **Photo tile → Quick Review zoom (new; the signature).** As far as I know, `navigationTransition(.zoom)` / `matchedTransitionSource` are not available on macOS (check the 27 SDK; if they are, prefer them). Quick Review is an overlay in the same hierarchy (MainWindow.swift:59-63), so `matchedGeometryEffect` works:
   ```swift
   // MainWindow: @Namespace var photoNS; .environment(\.photoNamespace, photoNS)
   // PhotoTile
   .matchedGeometryEffect(id: photo.id, in: ns, isSource: library.reviewFilter == nil)
   .opacity(library.reviewOpenedFrom == photo.id ? 0 : 1)   // avoid two copies
   // QuickReview stage, first photo only
   .matchedGeometryEffect(id: p.id, in: ns, isSource: false)
   // open/close with withMotion(.arrive); the black backdrop fades separately (.fade)
   ```
   On close, scroll the grid to `session.current` first and then match back. Under Reduce Motion it is a cross-fade, which `Motion` already provides. This replaces the `.transition(.opacity)` at MainWindow.swift:61 and needs a `reviewOpenedFrom` id in `LibraryModel`.
2. **Keep / leave out.** Remove the 96 pt glyph flash (QuickReview.swift:172-180). It covers the photo and duplicates the meaning. Keep the directional exit (QuickReview.swift:405-409) and make it read: removal is `.offset(x: ±Space.giant)` plus opacity; the next photo arrives with `.scale(0.98).combined(with: .opacity)` using `.arrive`. Move the feedback into the counters: `Label("\(c.kept)")` at QuickReview.swift:136 gets `.contentTransition(.numericText(value: Double(c.kept)))` and `.symbolBounce(on: c.kept)`. The progress capsule (QuickReview.swift:158) gets `.motionAnimation(.quick, value: session.index)`.
3. **Analysis complete.** A single sequence of at most 0.6 s when `stage.settled` flips: the AIRing goes to a check mark with `.contentTransition(.symbolEffect(.replace))` and `.drawOn`, the tray counts roll (already there), the rail's `CompletionRing` plays once (already there), and the glow and blobs fade to static with `.fade`. Post one VoiceOver announcement.
4. **Export success.** Keep `ExportCelebration` and make its staging explicit with `keyframeAnimator(initialValue:trigger:)`: cover scale 1 → 0.2 and y offset 0 → 6 over 0.3 s, then folder scale 0.7 → 1.05 → 1 using `.bouncy`, then the check mark draws on. This replaces the `Task.sleep(120 ms)` (Celebration.swift:72-75). It runs once per export, which is already enforced.
5. **Selection bar materialises.** Use `GlassEffectContainer` plus `glassEffectID` (F9). The count capsule morphs out of the toast position, and the bar and toast merge when both are on screen.

**Remove or tone down (decoration):**
- `AIGlow` window edge (ActivityViews.swift:141): remove.
- `StageBackground` drift (SortingStage.swift:702): make it static, or pause it when inactive.
- The per-tile `Shimmer` in the grid (PhotoGrid.swift:170): make it a static scrim.
- The `AIRing` symbol pulse (ActivityViews.swift:38).
- The Quick Review decision flash glyph (QuickReview.swift:172-180).
- The day-card edge fade to 0.55 (AlbumStory.swift:91-92): use opacity 0.85 at most, or remove.
- `hoverLift` on the glass trays (SortingStage.swift:1191).
- `numericText` on prose (F14).
- The page-level `.settle` spring on the whole detail page (MainWindow.swift:21): make it `.fade`.

## 4. Top 10 changes, ranked by impact/effort

| Rank | Change | Impact | Effort |
|---|---|---|---|
| 1 | F1: de-observe `PhotoTile` and replace the shimmer with a static scrim | High (grid jank during analysis) | S |
| 2 | Remove `AIGlow`, the `AIRing` pulse and the decision flash glyph | High (calmer, cheaper) | S |
| 3 | Tile → Quick Review `matchedGeometryEffect` zoom (hero 1) | High (native feel) | M |
| 4 | Radius cleanup to 5 tokens, `.card()` default = `Radius.card`, tray radius fix (F5) | Med-high (visual coherence) | S |
| 5 | Close the ratchet's blind spots (F4) and migrate `spacing:` and fonts to `Space`/`TypeRole` | Med-high | M |
| 6 | `.bordered` instead of `.glass` for buttons inside cards (F6) | Med (HIG correctness) | S |
| 7 | `StageBackground` drawn without the blur filter, paused when inactive (F2) | Med (GPU/battery) | S |
| 8 | Scoped animations instead of whole-tree `motionAnimation` (F8) | Med (removes stray springs) | S |
| 9 | One `GlassEffectContainer` plus `glassEffectID` for floating bars and toasts (F9, hero 5) | Med (Liquid Glass polish) | M |
| 10 | Motion tokens in the `.smooth`/`.snappy`/`.bouncy` vocabulary, `drop` without bounce, `StageInk`/`HeroInk` for Increase Contrast and Reduce Transparency (F16, F7, F18) | Med | M |

APIs I could not confirm for the macOS 27 SDK: `navigationTransition(.zoom)` on macOS, `safeAreaBar`, the `glassEffectTransition` case names, and `symbolEffect(.drawOn)`. All of them exist in the iOS/macOS 26 announcements, but check them in Xcode 27 before relying on them.
