# M15 fix: analysis speed and the folder with 0 photos

**Status:** built 2026-12-04 by Claude on `claude/speed-empty-folder` (base: `claude/m14c-survey`, PR #23).
Python tested on Linux (pytest 191 passed). Swift NOT compiled (one new test file, two small edits). Speed measured
on Linux only; the Mac numbers (helper, Apple Vision, 30 % share) are still to be measured with `scripts/bench.sh`.

## 1. "Toskana 2026" had 0 photos

Not reproduced (the Mac's album database was not available), but the importer had three ways to end up with a
folder of 0 photos and no explanation, all fixed and tested (`tests/test_m15_folder_read.py`, 9 tests):

1. **Folder the app may not read (most likely).** `os.walk` swallows the error when it cannot list a folder, so a
   folder macOS privacy blocks looks exactly like an empty one. Desktop, Documents, Downloads, iCloud Drive,
   external and network volumes each need the app's permission, and `scripts/build-mac-app.sh` signs ad hoc
   (`codesign --sign -`), so every rebuild is a new app to macOS and an earlier "Allow" may no longer apply.
   `os.path.isdir` still says yes (stat is allowed), so nothing failed visibly. Now: `walk_source(root, report)`
   records unreadable folders; the chip says "Couldn't read: no permission, see System Settings › Privacy &
   Security"; New Album rejects it with "no access" instead of "no photos or videos".
2. **iCloud-only files.** Older iCloud Drive keeps a not-downloaded file as `.IMG_1.HEIC.icloud`, skipped as a
   hidden file. Now counted; the chip says "only in iCloud: N". (Newer macOS keeps dataless files under their real
   name: they are read, and opening them downloads them; counted as `dataless` in `sources.read_json`.)
3. **A failure while reading a folder.** A folder was saved in one transaction at its very end: an ExifTool
   timeout or a vanished file late in a folder left it at 0 photos and stopped every folder after it. Now photos
   are hashed, read and saved 200 at a time (they appear on the stage as they are read), a failed ExifTool batch
   keeps its photos without tags, and one failing folder no longer stops the others (chip: the error).

Also reported: files of types the app does not read ("no supported files (.gif, .psd)"). Data: migration 14 adds
`sources.read_json` (what was skipped and why, plus a reason code). `/sources` `read_state` carries `reason`
(`no_access`, `icloud_only`, `unsupported`, `failed`) with `count` / `types` / `detail`.

**Check on the Mac:** open the album with Toskana 2026 again after this build. If the chip says "no permission":
System Settings › Privacy & Security › Files and Folders (or Full Disk Access) › Photo Curator. Then analyse again.

## 2. Speed

### What was slow (profiled on Linux, 600 and 3,000 files)

- **Each photo was decoded 4-5 times:** signature 512 px and ORB 800 px (PIL), focus and ranking 1024 px (OpenCV
  half-size decode), subject sharpness 2048 px from a **full-size** decode, plus Apple Vision in the helper. On real
  camera files the decode, not the measuring, is the work: a 24-33 MP JPEG costs 150-200 ms per decode on one
  core even at reduced scale, an iPhone HEIC about 460 ms.
- **Visual signatures ran on one core** in the engine process, outside the pool and the share.
- **Clock matching decoded every candidate photo one after another** in the engine process (140 s of 658 s on
  3,000 files, growing faster than the file count because candidate windows fill up).
- **Every stage of every day started its own spawn pool** (Python + NumPy + OpenCV per worker).
- **Subject sharpness** made about 5,400 NumPy calls per photo (one `var` per 32 px tile).
- **The helper was started every 12 photos** (Apple Vision loads again on every start).

### What changed

- `app/quality/pixels.py`: one decode per photo at the largest JPEG reduction that keeps the long side at or above
  2048 px (never enlarged); signature, focus and ranking, subject sharpness and ORB keypoints all come from it,
  in the worker pool, at the owner's share. HEIC is reduced before the colour conversion.
- Per-day order is now helper (faces) → pixels (everything else) → videos → moments, so subject sharpness can use
  the same decode. Both pipelines (per day and all at once) use the same code, so they still give equal results
  (`tests/test_m13_scale.py`).
- One worker pool per analysis (`scoring.shared_pool`), started on first use.
- Clock matching computes the ORB keypoints of all candidates first, in the pool (`pixels.prefetch_orb`), same
  decode as before, so the clock evidence is unchanged.
- Subject sharpness from OpenCV integral images: same values (1e-6), half the time.
- Helper calls: up to 40 photos per call, spread over the 3 workers (`faces.chunk_size`): about 3x fewer starts on a large day.

### Measured (Linux, 4 cores, 2 pool workers, share 100 %, per-day pipeline)

The bench sets are re-encoded crops (`scripts/make-bench-set.py`), much cheaper to decode than camera files, so
they understate the gain. A Linux stand-in for the helper (one salient box per photo, no Vision) made the subject
sharpness stage run as on the Mac; Vision itself is not measured.

| Set | Before | After |
|---|---|---|
| 600 files, 5,000+ px, stand-in helper | 138.1 s (clocks 18.3, per day 110.9) | 102.8 s (clocks 11.3, per day 83.0) |
| 3,000 files, 3,000 px, stand-in helper | 658.0 s (clocks 139.6, per day 493.7), day 1 at 67 s | 519.2 s (clocks 107.1, per day 385.6), day 1 at 53 s |
| 3,000 files, no helper | 469.5 s | 446.4 s |
| CPU per photo, one core, real Sony A7 JPEG (24-33 MP) | 865 ms | 351 ms |
| CPU per photo, one core, real iPhone HEIC | 2,268 ms | 571 ms |

Peak engine memory (engine + pool, sampled): 1.67 → 1.88 GB on 3,000 files (budget 2.5 GB). Moments on 3,000
files: near 474 → 476, similar scene 43 → 35 (the signature now comes from the 2048 px decode instead of a
separate 1/4 decode; tests pin the decisions on the test fixtures).

### What this does not answer

- **The Mac at 30 %.** The throttle rests 2.33 s for every second of work, so at share 30 the album takes at least
  3.3 times its work. 3,000 files in 25 minutes at 30 % needs at most about 0.14 s of throttled work per photo.
  Run on the Mac (owner's OK needed, long job):
  `uv run python scripts/make-bench-set.py` then `scripts/bench.sh --share 30 --yes` and `--share 100 --yes`,
  once on `claude/m14c-survey` and once on this branch. Compare `wall_s`, `stages_s`, `throttle`.
- Apple Vision's own time per photo (the helper still decodes the full file; a 2048 px CGImage thumbnail would
  be the next step, Swift, needs the Mac).
- Focus and ranking metrics themselves (about 75 ms per photo on Linux) are unchanged; they are now the largest
  CPU cost after the decode.
