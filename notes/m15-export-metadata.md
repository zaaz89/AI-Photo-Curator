# M15: more metadata in exported copies (Google Photos, Apple Photos)

Status: engine done (2026-12-05), Mac app not wired yet. Nothing here touches an original: every tag is
written by ExifTool into the **copy inside the export job folder**, after the copy is verified by checksum,
and read back afterwards (`app/organization/metadata_writer.py` refuses any path outside the job folder or
inside a source folder). The manifest records per file what was written and whether the read-back matched.

## What is written where

All of it only when the export writes metadata at all: the `google_photos` preset, or `write_metadata: true`.

| What | Tags in the copy | When |
|---|---|---|
| Corrected time (photos, unchanged since M7) | `EXIF:DateTimeOriginal`, `EXIF:OffsetTimeOriginal`, `EXIF:OffsetTime` | a clock correction applies, or the file had no offset but the app resolved one |
| Place from the photo's own GPS (unchanged) | `XMP-photoshop:City` (only "in" a place, never "near"), `XMP-photoshop:Country` | photo has GPS and offline geodata is installed |
| Favourite (unchanged) | `XMP-xmp:Rating = 5` | marked favourite |
| **Borrowed location** (new, `fill_location`) | `EXIF:GPSLatitude/GPSLatitudeRef/GPSLongitude/GPSLongitudeRef`; City/Country from the donor photo's place | photo without GPS; see the rule below |
| **Video dates** (new, `video_dates`) | `QuickTime:CreateDate`, `ModifyDate`, `TrackCreateDate`, `TrackModifyDate`, `MediaCreateDate`, `MediaModifyDate` in **UTC**; `Keys:CreationDate` as local time **with offset** (`2026:10:24 10:10:00+02:00`) | a clock correction applies to the video, its offset is known, and it is `.mov`, `.mp4` or `.m4v` |
| **Keywords** (new, `keywords`) | `XMP-dc:Subject` (all photo formats) and `IPTC:Keywords` (JPEG/TIFF only, UTF-8, max 64 bytes each) | photos; keywords are *added*, any the file already has stay |

Keywords, in order, trimmed and de-duplicated (case-insensitive): album name, the chapter name **only when you
named the chapter yourself** (automatic names are "place, part of day"; the place is already a keyword and
"morning" only clutters the keyword list), city (only "in" a place), country. Nothing from AI.

### The borrowed location rule (`app/organization/location_fill.py`)

Typical case: the camera has no GPS, the phone in your pocket has. After the clock correction both clocks
agree, so a camera photo taken 2 minutes after a phone photo was taken at (nearly) the same place.

- Candidates: the album's photos and videos with GPS, by their **corrected** time (`WINDOW_S = 15 min`, edge
  inclusive). All files of the album count, also ones left out of the export.
- `(0, 0)` is "no GPS written as zeros" and never counts.
- All candidates must be within `AGREE_KM = 1 km` of their median position; otherwise nothing is written (you
  were moving, or two people were in different places).
- The position written is the one of the candidate **nearest in time** (ties: the earlier one, then the lower id).
  City/Country come from that photo's place (when geodata is installed).
- Not filled: a photo without a trustworthy time, a photo whose time zone is unknown (its time cannot be
  compared with the phone's), a photo that has any GPS already (also `0, 0`). The writer checks the copy once
  more right before writing and never replaces a location that is there.
- File names are not changed by this (the name still has no place for such a photo; see open questions).

Manifest per file: `location_inferred: {asset_id, name, gap_s, gps_photos_nearby, inferred: true}`; if the
copy turned out to have GPS: `location_skipped`. Videos that could not be changed: `metadata_skipped` with the
reason (for example `ExifTool cannot write dates into .mts files`).

## API (for the Mac app)

`POST /api/collections/<id>/export/preview` and `POST /api/collections/<id>/export` take, next to the existing
fields (`preset`, `template`, `folders`, `duplicates`, `selection`, `topn`, `write_metadata`, `dest`,
`resume_dir`), three optional booleans at the top level of the body, all **default true**:

```json
{"preset": "google_photos", "fill_location": true, "video_dates": true, "keywords": false}
```

They only matter when metadata is written (`writes_metadata` in the preview says so).

The preview response has, besides the plan:

```json
"writes_metadata": true,
"metadata_features": {"fill_location": true, "video_dates": true, "keywords": true},
"metadata_summary": {
  "dates_fixed": 84,            // photos whose time is written (correction or resolved offset)
  "favorites": 12,
  "place_from_gps": 140,        // photos with City/Country from their own GPS
  "location_filled": 84,        // photos that get a borrowed location
  "location_not_filled": {"no_gps_nearby": 9, "gps_disagrees": 2, "time_zone_unknown": 0, "no_time": 1},
  "video_dates_fixed": 5,
  "video_dates_skipped": {"time_zone_unknown": 0, "format_not_writable": 1},
  "with_keywords": 236
}
```

Counts are over the files in this export (keys with zero are left out of the two reason maps). Each entry's
`meta` shows exactly what would be written (`gps`, `location_from`, `keywords`, `video_utc`, `video_local`, ...).

Suggested sheet text: "Location filled in for 84 camera photos from your phone" (`location_filled`), "Dates
fixed in 5 videos" (`video_dates_fixed`), and if `location_not_filled.gps_disagrees > 0`: "2 photos have no
location: your GPS photos from that time are far apart".

After the job, `GET` job status → `result.export.metadata`:
`{written, verified, failed, skipped, location_filled, video_dates, keywords}` (verified counts, read back).

## What Google Photos and Apple Photos are expected to use

**These are expectations from the formats' documentation and common behaviour, not yet verified by a real
import.** Check them with the list below before telling users.

- Google Photos: date from `DateTimeOriginal` (+ offset) for photos and from the QuickTime `CreateDate`
  (UTC) for videos; map location from EXIF GPS. It is expected to ignore keywords, City/Country and Rating
  (harmless). Google may also estimate locations by itself from your Location History; ours is in the file.
- Apple Photos: date from `DateTimeOriginal`/offset (photos) and `Keys:CreationDate` (videos, preferred over
  `CreateDate`); location from EXIF GPS (Places map, "Info" panel); keywords from IPTC/XMP appear as
  Keywords (Window > Keyword Manager, searchable); Rating 5 may *not* become a Favorite (unverified).
- iCloud Photos uploads what Apple Photos imported, so the same applies.

## Manual verification checklist (on the Mac)

1. Export a small album (`test-10` plus a few phone photos with GPS from the same hour) with the Google Photos
   preset into a new folder. Note `metadata_summary` from the preview.
2. `exiftool -G1 -a -gps:all -XMP-dc:Subject -IPTC:Keywords -DateTimeOriginal <copy>` on one camera copy:
   GPS present, keywords present. Same on the original: unchanged (also compare `shasum`).
3. `exiftool -G1 -a -time:all -Keys:all <video copy>` for a camera video with a corrected clock.
4. Apple Photos: import the folder into a **new test library** (hold Option while opening Photos).
   - [ ] camera photos sit at the corrected time next to the phone photos
   - [ ] camera photos appear on the Places map at the phone's location; Info shows the place
   - [ ] keywords visible in Info and in the Keyword Manager; search for the album name finds the photos
   - [ ] the camera video sits at the corrected time
   - [ ] favourites: is Rating 5 shown as a Favorite? (expected no)
5. Google Photos: upload the same folder to a test account (or archive the uploads afterwards).
   - [ ] dates of photos and the video are the corrected ones (Info panel)
   - [ ] camera photos show the map location
   - [ ] keywords are ignored (expected) and nothing odd appears in the description
6. Record the results in `project-log.md` and fix this note where an expectation was wrong.

## Open questions

- Videos without GPS could get `Keys:GPSCoordinates` the same way (Apple reads it); not done.
- Should a borrowed location also change the file name / folder (place part)? Today only the tags change.
- RAW files (other than DNG) and RAW partners of RAW+JPEG pairs get no metadata (unchanged since M7).
- Some cameras also write `UserData:DateTimeOriginal` (©day) into videos; it is left as it is. If Google or
  Apple prefer it, the wrong camera date could still win; check in the import test.
- Favourite as Rating 5: Apple Photos favourites are not read from Rating (expected); no other tag exists.
