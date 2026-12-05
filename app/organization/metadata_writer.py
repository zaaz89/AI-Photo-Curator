"""Write corrected time, place, favourite and keywords into EXPORTED COPIES (a description only if a plan asks
for one; since 2026-11-16 the export plan does not).

Owner's decision 2026-11-12: Google Photos only shows what is inside the file,
so the "Export for Google Photos" copies get (photos):
  DateTimeOriginal / OffsetTimeOriginal  when a clock correction was applied or the
                                         file had no offset but the app resolved one
  XMP dc:description + EXIF ImageDescription   the AI description (if any)
  XMP photoshop:City / Country           city only when the photo is in the place (not "near"), country from GPS
  XMP Rating = 5                         favourites
M15 (2026-12-05), each behind its own switch in the export request:
  EXIF GPSLatitude/Longitude (+Ref)      a location borrowed from the album's GPS photos taken at the same time
                                         (location_fill.py); never when the copy already has GPS
  XMP dc:subject + IPTC Keywords         album, chapter, place, country; added to any keywords already there
  videos (.mov .mp4 .m4v)                when a clock correction applies: QuickTime CreateDate / ModifyDate /
                                         TrackCreateDate / MediaCreateDate in UTC and Keys:CreationDate with
                                         the offset; other video formats are skipped with a recorded reason
Originals are never touched: every target must be inside the export job folder and
must not be a source file. After writing, the tags are read back and compared; the manifest records it.
"""
from __future__ import annotations

import json
import os
import subprocess
from pathlib import Path

from app.metadata.exif_reader import exiftool_path

PHOTO_EXTS = {'.jpg', '.jpeg', '.heic', '.heif', '.hif', '.tif', '.tiff', '.png', '.dng', '.webp'}
VIDEO_EXTS = {'.mov', '.mp4', '.m4v'}             # QuickTime-based: ExifTool writes these
IPTC_EXTS = {'.jpg', '.jpeg', '.tif', '.tiff'}     # IPTC IIM only where it is native; XMP everywhere
IPTC_KEYWORD_BYTES = 64                            # IPTC IIM limit for one keyword
VIDEO_KEYS = ('video_utc', 'video_local')


def _inside(path: str, folder: str) -> bool:
    p, f = os.path.realpath(path), os.path.realpath(folder)
    return p.startswith(f.rstrip(os.sep) + os.sep)


def _iptc_keyword(k: str) -> str:
    b = k.encode('utf-8')[:IPTC_KEYWORD_BYTES]
    return b.decode('utf-8', errors='ignore').strip()


def tag_args(meta: dict, ext: str | None = None) -> list[str]:
    """ExifTool arguments for one copy. ext (e.g. '.jpg') decides photo/video specifics; None = a photo."""
    ext = (ext or '.jpg').lower()
    if ext in VIDEO_EXTS:
        return _video_args(meta)
    if ext not in PHOTO_EXTS:
        return []
    args = []
    if meta.get('datetime'):
        args.append(f"-EXIF:DateTimeOriginal={meta['datetime']}")
        if meta.get('offset'):
            args += [f"-EXIF:OffsetTimeOriginal={meta['offset']}", f"-EXIF:OffsetTime={meta['offset']}"]
    if meta.get('description'):
        d = meta['description'].replace('\n', ' ')
        args += [f'-XMP-dc:Description={d}', f'-EXIF:ImageDescription={d}']
    gps = meta.get('gps')
    if gps:
        lat, lon = float(gps['lat']), float(gps['lon'])
        args += [f'-EXIF:GPSLatitude={abs(lat):.7f}', f"-EXIF:GPSLatitudeRef={'N' if lat >= 0 else 'S'}",
                 f'-EXIF:GPSLongitude={abs(lon):.7f}', f"-EXIF:GPSLongitudeRef={'E' if lon >= 0 else 'W'}"]
    if meta.get('city'):
        args.append(f"-XMP-photoshop:City={meta['city']}")
    if meta.get('country'):
        args.append(f"-XMP-photoshop:Country={meta['country']}")
    if meta.get('favorite'):
        args.append('-XMP-xmp:Rating=5')
    keywords = [k for k in (meta.get('keywords') or []) if k]
    if keywords:
        # "-=" then "+=" adds a keyword once and keeps any the file already has (e.g. from Lightroom).
        for k in keywords:
            args += [f'-XMP-dc:Subject-={k}', f'-XMP-dc:Subject+={k}']
        if ext in IPTC_EXTS:
            args.append('-IPTC:CodedCharacterSet=UTF8')
            for k in keywords:
                k = _iptc_keyword(k)
                args += [f'-IPTC:Keywords-={k}', f'-IPTC:Keywords+={k}']
    return args


def _video_args(meta: dict) -> list[str]:
    args = []
    if meta.get('video_utc'):
        u = meta['video_utc']
        args += [f'-QuickTime:CreateDate={u}', f'-QuickTime:ModifyDate={u}',
                 f'-QuickTime:TrackCreateDate={u}', f'-QuickTime:TrackModifyDate={u}',
                 f'-QuickTime:MediaCreateDate={u}', f'-QuickTime:MediaModifyDate={u}']
    if meta.get('video_local'):
        args.append(f"-Keys:CreationDate={meta['video_local']}")
    return args


def _read(exe: str, paths: list[str], tags: list[str]) -> dict:
    """path -> {tag: value} (numbers as numbers, -n)."""
    if not paths:
        return {}
    proc = subprocess.run([exe, '-j', '-n', '-charset', 'filename=utf8', *tags, *paths],
                          capture_output=True, text=True, timeout=max(60, 2 * len(paths)))
    try:
        rows = json.loads(proc.stdout or '[]')
    except json.JSONDecodeError:
        rows = []
    out = {}
    for row in rows:
        src = row.get('SourceFile')
        if src:
            out[os.path.realpath(src)] = row
    return out


def _as_list(v) -> list[str]:
    if v is None:
        return []
    if isinstance(v, list):
        return [str(x) for x in v]
    return [str(v)]


def _verify(meta: dict, row: dict, ext: str) -> bool:
    ok = True
    if ext in VIDEO_EXTS:
        if meta.get('video_utc'):
            ok &= str(row.get('CreateDate', '')).startswith(meta['video_utc'])
        if meta.get('video_local'):
            ok &= str(row.get('CreationDate', '')).replace('.000', '') == meta['video_local']
        return bool(ok)
    if meta.get('datetime'):
        ok &= str(row.get('DateTimeOriginal', '')).startswith(meta['datetime'])
    if meta.get('description'):
        ok &= str(row.get('Description', '')).strip() == meta['description'].replace('\n', ' ').strip()
    gps = meta.get('gps')
    if gps:
        try:
            lat = float(row.get('GPSLatitude')) * (-1 if row.get('GPSLatitudeRef') == 'S' else 1)
            lon = float(row.get('GPSLongitude')) * (-1 if row.get('GPSLongitudeRef') == 'W' else 1)
            ok &= abs(lat - float(gps['lat'])) < 1e-5 and abs(lon - float(gps['lon'])) < 1e-5
        except (TypeError, ValueError):
            ok = False
    keywords = [k for k in (meta.get('keywords') or []) if k]
    if keywords:
        subject = set(_as_list(row.get('Subject')))
        ok &= all(k in subject for k in keywords)
        if ext in IPTC_EXTS:
            iptc = set(_as_list(row.get('Keywords')))
            ok &= all(_iptc_keyword(k) in iptc for k in keywords)
    return bool(ok)


READBACK = ['-EXIF:DateTimeOriginal', '-XMP-dc:Description', '-EXIF:GPSLatitude', '-EXIF:GPSLatitudeRef',
            '-EXIF:GPSLongitude', '-EXIF:GPSLongitudeRef', '-XMP-dc:Subject', '-IPTC:Keywords',
            '-QuickTime:CreateDate', '-Keys:CreationDate']


def write_into_copies(job_dir: str, items: list[dict], source_roots: list[str]) -> dict:
    """items: [{'dest': path, 'meta': {...}}]. Returns counts; updates items in place:
    metadata_written / metadata_verified, metadata_error, metadata_skipped (why nothing was written),
    location_skipped (the copy already had GPS, so no borrowed location was written)."""
    exe = exiftool_path()
    if not exe:
        return {'skipped': 'ExifTool not installed'}
    roots = [os.path.realpath(r) for r in source_roots]
    written = verified = failed = skipped = 0
    todo = []
    for it in items:
        dest, meta = it['dest'], it.get('meta') or {}
        ext = Path(dest).suffix.lower()
        if ext not in PHOTO_EXTS and ext not in VIDEO_EXTS:
            if any(meta.get(k) for k in VIDEO_KEYS):
                it['metadata_skipped'] = f'ExifTool cannot write dates into {ext or "these"} files'
                skipped += 1
            continue
        if not tag_args(meta, ext):
            continue
        real = os.path.realpath(dest)
        if not _inside(real, job_dir) or any(real == r or real.startswith(r + os.sep) for r in roots):
            it['metadata_error'] = 'refused: not inside the export folder'
            failed += 1
            continue
        todo.append(it)
    # Never overwrite a location: check the copies that would get a borrowed one (one ExifTool call).
    gps_targets = [it['dest'] for it in todo if (it.get('meta') or {}).get('gps')]
    have = _read(exe, gps_targets, ['-EXIF:GPSLatitude', '-EXIF:GPSLongitude', '-Composite:GPSPosition'])
    for it in todo:
        meta = it.get('meta') or {}
        row = have.get(os.path.realpath(it['dest'])) if meta.get('gps') else None
        if row and any(row.get(k) not in (None, '') for k in ('GPSLatitude', 'GPSLongitude', 'GPSPosition')):
            drop = {'gps', 'location_from'} | ({'city', 'country'} if meta.get('location_from') else set())
            it['meta'] = {k: v for k, v in meta.items() if k not in drop}
            it['location_skipped'] = 'the copy already has a location'
    counts = {'location_filled': 0, 'video_dates': 0, 'keywords': 0}
    done = []
    for it in todo:
        ext = Path(it['dest']).suffix.lower()
        targs = tag_args(it['meta'], ext)
        if not targs:
            continue
        args = [exe, '-q', '-q', '-overwrite_original', '-P', '-charset', 'filename=utf8',
                *targs, it['dest']]
        proc = subprocess.run(args, capture_output=True, text=True, timeout=300)
        if proc.returncode != 0:
            err = (proc.stderr or 'exiftool failed').strip()[:300]
            if ext in VIDEO_EXTS:
                it['metadata_skipped'] = f'ExifTool could not write this video: {err}'
                skipped += 1
            else:
                it['metadata_error'] = err
                failed += 1
            continue
        written += 1
        done.append(it)
    back = _read(exe, [it['dest'] for it in done], READBACK)
    for it in done:
        ext = Path(it['dest']).suffix.lower()
        ok = _verify(it['meta'], back.get(os.path.realpath(it['dest']), {}), ext)
        it['metadata_written'] = it['meta']
        it['metadata_verified'] = ok
        verified += int(ok)
        if ok:
            m = it['meta']
            counts['location_filled'] += int(bool(m.get('gps') and m.get('location_from')))
            counts['video_dates'] += int(bool(m.get('video_utc')))
            counts['keywords'] += int(bool(m.get('keywords')))
    return {'written': written, 'verified': verified, 'failed': failed, 'skipped': skipped, **counts}
