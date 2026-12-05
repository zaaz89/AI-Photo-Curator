# Photo Curator (macOS): accessibility and UX copy audit

Method: WCAG 2.1 AA mapped to macOS, plus the ux-copy principles. This audit comes from reading the code only; nothing was compiled or tested with VoiceOver. Paths are relative to `mac/Sources/`.

**Baseline is strong.** Reduce Motion is handled almost everywhere. Tile labels from CuratorCore don't rely on colour alone. QuickReview has named actions. Errors, undo and Survey confirm are announced. Status colours have AA-checked pairs. The gaps are mostly on secondary surfaces.

## 1. Accessibility findings

| # | Sev | Where | Issue (WCAG) | Fix |
|---|---|---|---|---|
| A1 | P0 | `PhotoCurator/SurveyView.swift:538-544` | A Survey frame has only a default action (tap). VoiceOver users can't pick, add or remove a keeper, or confirm on a frame, because those work only by keyboard or ⇧-click. (2.1.1, 4.1.2) | `.accessibilityAction(named: Text(tr("barPick"))) { session.pick(number) }`, `…("barAdd") { session.toggleKeeper(number) }`, `…("barLeaveOut")`, `…("surveyConfirm") { confirm(accepting:false) }`. |
| A2 | P0 | `PhotoCurator/PhotoGrid.swift:193-196` | A grid tile's only action is "select". Keep, leave out and favourite exist only as single-letter keys (K/X/F), which VoiceOver users won't find. (2.1.1) | Add `.accessibilityAction(named: tr("keep"))`, `tr("leaveOut")`, `tr(photo.favorite ? "unfavourite" : "favourite")` and `tr("quickLook")`. Each should run on `photo`, not on the current selection. |
| A3 | P1 | `PhotoCurator/SurveyView.swift:290-309, 431-436` | Tab is always taken for "next face", and it also turns on zoom. With Full Keyboard Access you can't Tab to Confirm, Skip or the keys button, and pressing Tab changes the view. (2.1.2, 2.4.3, 3.2.1) | Handle `.tab` only while `zoomed`, and return `.ignored` otherwise. Move "next face" to a letter key (e.g. `N`). |
| A4 | P1 | `PhotoCurator/ActivityViews.swift:85-87` and the journey status | Long analysis doesn't announce when its phase changes or when it finishes. The pill's label changes without VoiceOver saying anything. (4.1.3) | In `LibraryModel`, when `job.phase` changes and when `running` goes from true to false, post `AccessibilityNotification.Announcement(activityTitle(…))`. Also announce `stageDone`. Use priority `.low` for phase changes and `.high` for done/failed. Throttle to once per phase, not per percent. Add `.accessibilityAddTraits(.updatesFrequently)` and move the percent into `.accessibilityValue`. |
| A5 | P1 | `PhotoCurator/QuickReview.swift:129`, `StepSelection.swift:13` | `Picker("")` with `.labelsHidden()`, so VoiceOver reads a radio group with no name. (4.1.2, 3.3.2) | `Picker(tr("reviewFilterLabel"), …)` / `Picker(tr("viewMenu"), …)`, keeping `.labelsHidden()`. |
| A6 | P1 | `PhotoCurator/QuickReview.swift:136-138` | The kept / left-out / skipped counters read as bare numbers ("12"), because the icon and colour carry the meaning. (1.1.1, 1.3.1) | Wrap in `.accessibilityElement(children: .ignore).accessibilityLabel(String(format: tr("reviewCounts"), c.kept, c.leftOut, c.skipped))`. |
| A7 | P1 | `PhotoCurator/QuickReview.swift:151` | The keyboard icon button has `.help` but no `.accessibilityLabel`. SurveyView:109 has the label, so the two screens disagree. (4.1.2) | `.accessibilityLabel(tr("reviewKeys"))`. Better still, use `Label(tr("reviewKeys"), systemImage: "keyboard").labelStyle(.iconOnly)`. |
| A8 | P1 | `PhotoCurator/StepSelection.swift:269-272` | The moment row's status glyph (thumbs-up / sparkles / dot) has only `.help`. VoiceOver reads the symbol name or nothing, so "Needs your choice" is lost. (1.1.1) | Combine the row: `.accessibilityElement(children: .combine)` on the `HStack`, plus `.accessibilityLabel(tr(...))` on the image. Also set `.accessibilityValue(needsYou ? tr("needsYou") : …)`. |
| A9 | P1 | `PhotoCurator/StepSelection.swift:297-345` | The FrameColumn photo has no label (`.contain` with an unlabeled image). The badge says "Recommended", but VoiceOver never learns which frame or file it's on. (1.1.1) | `.accessibilityLabel(String(format: tr("surveyFrameA11y"), index+1, count, gridTileAccessibilityLabel(photo, lang)))` on the container. Keep `.contain` so the buttons stay reachable. |
| A10 | P1 | `PhotoCurator/StepSelection.swift:421-438` | ToggleGrid tile: a Button whose label is the photo plus "In album". VoiceOver says "In album, button", with no filename and no toggle semantics. The green text on `.regularMaterial` is about 2:1 in light mode. (1.4.3, 4.1.2) | `.accessibilityLabel(gridTileAccessibilityLabel(p))`, `.accessibilityValue(tr(inAlbum ? "inAlbum" : "notInAlbum"))`, `.accessibilityAddTraits(.isToggle)`. Use `StatusColor.keptText` instead of `Color.green`. |
| A11 | P1 | `PhotoCurator/DesignSystem/UndoToast.swift:41-45`, `MainWindow.swift:447-450` | The undo toast (6 s) and message banner (4 s) dismiss themselves even while hovered or focused, so VoiceOver users can lose Undo. (2.2.1) | Pause the timer while `isHovering`, while `@AccessibilityFocusState` is set, or while VoiceOver is running (`NSWorkspace.shared.isVoiceOverEnabled`). Then make it 10 s+. |
| A12 | P1 | `PhotoCurator/SortingStage.swift:612-620, 812-816` | Stage tiles have Quick Look as their only named action. The hint "Space opens Quick Look" describes a key, not the result. (2.1.1, 3.3.2) | Add named actions "Put back" and "Leave out" for album and removed tiles. Rewrite the hint as "Opens a larger preview" (see C table). |
| A13 | P1 | `PhotoCurator/GuideChrome.swift:276-304` | FaceComparison columns respond only to `onTapGesture`, so they aren't focusable or exposed as buttons. The kept / not-kept glyph has no label, and gray on a photo can fall below 3:1. (2.1.1, 1.4.11) | Wrap the column in a `Button` (plain style). `.accessibilityLabel(...)` + `.accessibilityValue(tr(kept ? "inAlbum" : "notInAlbum"))`. Use `StatusColor.removedFill` with a white glyph instead of gray. |
| A14 | P2 | `PhotoCurator/PhotoGrid.swift:79-98` | Single-character shortcuts (K, X, F, W, 0-3) have no modifier. With VoiceOver Quick Nav or single-key typing they get in the way. 0-3 isn't documented anywhere. (2.1.4) | Add a Settings toggle "Single-key shortcuts" (default on). Keep the ⌘ versions in the Photo menu. Document 0-3 or remove it. |
| A15 | P2 | `PhotoCurator/SettingsView.swift:122-124` | The weight sliders have no accessible label (`LabeledContent` doesn't reliably label a nested Slider). The value is a bare number. | `Slider(…) { Text(tr("w_"+k)) }` + `.accessibilityValue("\(v) %")`. |
| A16 | P2 | `PhotoCurator/StepExport.swift:51-53` | The selected export kind is shown with `Color.green` icons. That's below 3:1 on a light card, though the checkmark shape and `.isSelected` help. (1.4.11) | `StatusColor.keptText` / `.tint`. Consider a `Picker(.radioGroup)` for native semantics. |
| A17-20 | P2 | `AlbumJourneyView.swift:357`; `SortingStage.swift:807, 1166/1188`; `PhotoGrid.swift:166,186` | Four smaller issues. The folder card's `.combine` merges in its remove button. The lift `scaleEffect(1.08)` isn't gated by Reduce Motion. Tray titles use coloured text over a 0.25 scrim (ratio not measured). Left-out grid tiles are shown only by 0.4 opacity. | Use `.contain` + a named action. Use `lifted && !reduceMotion`. Raise the scrim to 0.4 or use white titles. Add an `eye.slash` badge to left-out tiles. |

## 2. Terminology glossary (one word per concept)

| Concept | EN | SL | Retire |
|---|---|---|---|
| Put a photo in the album | **Keep** | **Obdrži** | Yes / In album / Ostane / Še ta |
| Take a photo out of the album | **Leave Out** (state: Left Out) | **Izpusti** (Izpuščeno) | Reject / Remove / Not in album / No |
| Undo a leave-out | **Put Back** | **Vrni** | Bring back / It's fine |
| Choose the single best frame | **Pick** | **Izberi** | Choose / Select / Keep this one |
| Group of near-identical photos | **Moment** | **Trenutek** | similar shots / stacked |
| One photo inside a moment | **Frame** | **Posnetek** | shot |
| Side-by-side comparison view | **Compare** | **Primerjava** | Survey |
| Things the app asks you | **Questions** | **Vprašanja** | Have a look / to look at / Decisions / Needs your choice |
| The 4-part flow | **Step** | **Korak** | station / path / rail |
| Container per trip | **Album** | **Album** | trip, journey |
| Day subdivision | **Chapter** | **Poglavje** | **event** (still used in "Days and events", "Move to Event", "New Event…") |
| Album narrative screen | **Story** | **Zgodba** | |
| Background processing | **Analysis / Analyse** | **Analiza** | sorting, engine, background service, AI |
| Time fix per camera | **Align clocks** | **Uskladi ure** | line up, shift, correction, poravnaj |
| Device that took photos | **Camera** | **Fotoaparat** | device / naprava |

Voice: the app says both "I keep working" / "Delam" and "The app was unsure". Drop the "I" and use status phrases ("Reading photos…" / "Branje fotografij …"). Use US spelling (Favorite, Analyze) to match macOS, or British throughout, but don't mix. Buttons switch between sentence case ("Keep all", "Put back") and title case ("Review Again"); macOS uses title case. SL text should never assume the user's gender ("izbral si").

## 3. Top 25 copy rewrites

| Key | Current EN | Proposed EN | Current SL | Proposed SL | Why |
|---|---|---|---|---|---|
| compare | Survey | Compare | Primerjava | Primerjava | "Survey" is jargon. SL is already right. |
| tray_check | Have a look | Questions | Poglej | Vprašanja | One term. A bare SL imperative reads oddly as a title. |
| counter_check | to look at | to check | za pogled | za pregled | "za pogled" is wrong in SL. |
| itsFine | It's fine | Keep | V redu je | Obdrži | Button labels should be verbs. |
| reason_leftOut | You left it out | Left out by you | Izpustil si jo | Izpuščeno ročno | Gendered SL. |
| why_chosen by you | chosen by you | your pick | izbral si ti | tvoja izbira | Gendered SL. |
| warn_rejected by you | left out by you | left out by you | izpustil ti | izpuščeno ročno | Gendered and ungrammatical SL. |
| exportCount | %d files, %@ | (plural via `Strings.count`) | %d datotek, %@ | (dual/plural) | "1 files" / "2 datotek". Same for `clocksApplied`, `foldersCount`, `pairedFiles`. |
| clocksPending | Clocks that look off: %d. Check the suggested correction. | %d camera clocks may be off. Check the suggested fix. | Ure, ki ne držijo: %d. … | Ure fotoaparatov, ki morda niso točne: %d. Preveri predlagani popravek. | "ne držijo" is slang. |
| cardClocks | Camera clocks | Camera Clocks | Ure naprav | Ure fotoaparatov | Matches `clocksTitle`. |
| m14c_clocks | Aligning cameras | Aligning clocks | Usklajujem fotoaparate | Usklajevanje ur | It's the clocks that get aligned, not the cameras. |
| engineFailed | The Background Service Did Not Start | Photo Curator Couldn't Start Analysis | Storitev v ozadju se ni zagnala | Photo Curator ne more začeti analize | Engine jargon. |
| exportProblems | Exported with problems. See manifest.json in the folder. | Some files couldn't be exported. Open the export folder to see which. | … manifest.json … | Nekaterih datotek ni bilo mogoče izvoziti. Odpri mapo izvoza in preveri, katerih. | Avoid filename jargon; tell the user what to do. |
| err_notFound | This no longer exists. It may have been removed in another window. Open the album again. | This item was removed, possibly in another window. Reopen the album. | Tega ni več; … | Ta element je bil odstranjen, morda v drugem oknu. Znova odpri album. | "This" is vague. |
| stageTileHint | Space opens Quick Look | Opens a larger preview | Preslednica odpre hitri pogled | Odpre večji predogled | A VoiceOver hint should describe the result, not a key. |
| coachZoom | See every face at 100%. Hold Space for a quick look. | See every face at 100%. Hold Space to zoom. | … Drži preslednico za hiter pogled. | … Drži preslednico za povečavo. | "quick look" collides with Quick Look. |
| keyClose | Stop; next time it continues here | Close. You'll continue here next time. | Končaj; naslednjič nadaljuješ tukaj | Zapri. Naslednjič nadaljuješ tukaj. | Calmer, matches the button. |
| journeyWaitReason | Available when every day is sorted. You can close the window; I keep working. | Available when analysis finishes. You can close the window; analysis continues. | … delam naprej. | Na voljo po koncu analize. Okno lahko zapreš; analiza teče naprej. | Avoids "I"; one term. |
| stageWatch | Watch the sorting | Watch the Analysis | Glej, kako sortiram | Spremljaj analizo | Same as `journeyWatch`. "sortiram" is colloquial. |
| replay | Replay | Replay | Ponovi | Predvajaj znova | "Ponovi" is already Redo. |
| toast_putBack | Put back %@ | Put back in album: %@ | Vrnjeno v album: %@ | Vrnjeno v album: %@ | EN reads like a command. |
| acceptRest | Accept the Rest | Accept Remaining Picks | Sprejmi ostale | Sprejmi preostale predloge | Says what gets accepted. |
| reviewSkipped | Review skipped | Review Skipped Photos | Preglej preskočene | Preglej preskočene fotografije | Could read as a status. |
| cardMoments | Best of each moment | Best Frame of Each Moment | Najboljše iz trenutka | Najboljši posnetek vsakega trenutka | Unnatural SL. |
| settingsSummary / gpuShareValue | The analysis may use %d %% of the Mac | Analysis uses up to %d%% of this Mac | … %d %% Maca | Analiza porabi največ %d %% zmogljivosti Maca | "% Maca" is unclear. |
| m14c_sortingDay | Sorting day %d of %d | Analysing day %d of %d | Razvrščam %d. dan od %d | Analiza: dan %d od %d | Mixed ordinal; one term. |

Also: SL "zaslonski posnetki" (`trayHint_check`, `trayShort_check`) should become "posnetki zaslona", as elsewhere. The SL `eventsText` drops the "in". The SL product name is probably "Google Foto" (check this). `badgeWhy_blurry` is a lowercase fragment that gets concatenated; make it a full sentence.

## 4. Ranked top 10 changes

1. **A1, A2, A12**: add named VoiceOver actions to Survey frames, grid tiles and stage tiles. Without them, the main task can't be done with VoiceOver.
2. **A3**: Survey should take Tab only while zoomed, so Full Keyboard Access can reach its buttons.
3. **A4**: announce analysis phase changes and completion.
4. **Glossary**: Keep / Leave Out / Put Back / Pick / Compare / Questions / Chapter in both languages.
5. **A10, A13, A16**: replace raw green and gray with the AA-checked `StatusColor` pairs; add `.isToggle` and labels.
6. **A5-A9**: label the two Pickers, the keyboard button, the review counters, the moment status and FrameColumn.
7. **Plurals and gendered SL**: `exportCount`, `clocksApplied`, `foldersCount`; drop "izbral/izpustil si".
8. **A11**: pause the undo toast and message banner on hover, on VoiceOver focus, or whenever VoiceOver is running.
9. **Jargon-free errors**: say what happened and what to do; put service and manifest details behind "Details".
10. **Voice and case**: no first-person status lines, title-case buttons, one spelling locale.
