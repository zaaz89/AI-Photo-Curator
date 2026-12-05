"""Index local folders into a collection. Read-only by construction.

Source files are only opened with mode 'rb' (for SHA-256) and passed to
ExifTool for reading. Nothing is created, renamed or modified inside a source
folder; everything the importer produces goes into the collection database.

Re-indexing is incremental: a file whose size and mtime are unchanged is not
re-hashed or re-read. Files that disappeared are marked 'missing', not deleted.
"""
from __future__ import annotations

import hashlib
import json
import os
import sqlite3
from collections import Counter
from pathlib import Path
from typing import Callable, Optional

from app.collections import now_iso
from app.metadata.exif_reader import first, read_metadata
from app.metadata.timestamp_resolver import explicit_offset, parse_offset, resolve

IMAGE_EXTS = {'.jpg', '.jpeg', '.png', '.tif', '.tiff', '.bmp', '.webp',
              '.heic', '.heif', '.hif', '.avif', '.dng', '.cr2', '.cr3', '.crw',
              '.nef', '.nrw', '.arw', '.srf', '.sr2', '.raf', '.orf', '.rw2',
              '.pef', '.srw', '.x3f', '.3fr', '.erf', '.kdc', '.mos', '.mrw', '.iiq', '.rwl'}
RAW_EXTS = IMAGE_EXTS - {'.jpg', '.jpeg', '.png', '.tif', '.tiff', '.bmp', '.webp',
                         '.heic', '.heif', '.hif', '.avif'}
VIDEO_EXTS = {'.mov', '.mp4', '.m4v', '.3gp', '.avi', '.mts', '.m2ts', '.mkv'}
CHUNK = 1024 * 1024

Progress = Callable[[str, int, int], None]


def kind_of(ext: str) -> Optional[str]:
    ext = ext.lower()
    if ext in IMAGE_EXTS:
        return 'image'
    if ext in VIDEO_EXTS:
        return 'video'
    return None


SF_DATALESS = 0x40000000     # macOS: an iCloud file whose bytes are not on this Mac (opening it downloads it)


def new_read_report() -> dict:
    """What walk_source saw besides the media files it yields: why a folder can end up with no photos."""
    return {'unreadable': [], 'icloud_only': 0, 'dataless': 0, 'unsupported': {}, 'links_skipped': 0}


def walk_source(root: str, report: Optional[dict] = None):
    """Yield (abs_path, rel_path) of media files. Skips hidden files/folders,
    AppleDouble '._' files and symlinks that point outside the source.

    `report` (optional, from `new_read_report`) is filled with what was skipped and why. os.walk drops a folder it
    cannot list without a word (macOS privacy: Desktop, Documents, Downloads, external and network volumes need
    the app's permission, and an ad-hoc signed app loses it on every rebuild), so a folder that cannot be read
    used to look exactly like an empty one."""
    root_real = os.path.realpath(root)

    def unreadable(err: OSError):
        if report is not None:
            report['unreadable'].append({'path': os.path.relpath(err.filename or root_real, root_real),
                                         'errno': err.errno, 'error': err.strerror or str(err)})
    for dirpath, dirnames, filenames in os.walk(root_real, followlinks=False, onerror=unreadable):
        keep = []
        for d in sorted(dirnames):
            if d.startswith('.'):
                continue
            if report is not None and os.path.islink(os.path.join(dirpath, d)):
                report['links_skipped'] += 1     # os.walk does not follow folder links; say so
            keep.append(d)
        dirnames[:] = keep
        for name in sorted(filenames):
            if name.startswith('.'):
                # iCloud Drive (older macOS) keeps a file that is only in the cloud as ".Name.jpg.icloud".
                if report is not None and name.endswith('.icloud') and kind_of(os.path.splitext(name[1:-7])[1]):
                    report['icloud_only'] += 1
                continue
            ext = os.path.splitext(name)[1]
            if kind_of(ext) is None:
                if report is not None and ext:
                    report['unsupported'][ext.lower()] = report['unsupported'].get(ext.lower(), 0) + 1
                continue
            full = os.path.join(dirpath, name)
            if os.path.islink(full):
                target = os.path.realpath(full)
                if not (target.startswith(root_real + os.sep) and os.path.isfile(target)):
                    if report is not None:
                        report['links_skipped'] += 1
                    continue
            if report is not None:
                try:
                    if getattr(os.stat(full), 'st_flags', 0) & SF_DATALESS:
                        report['dataless'] += 1
                except OSError:
                    pass
            yield full, os.path.relpath(full, root_real)


def read_problem(report: Optional[dict], files: int) -> Optional[dict]:
    """Why a folder gave no photos, as a reason code the app translates (None when it gave some or no report).
    no_access: macOS did not let the app list the folder. icloud_only: only iCloud placeholders.
    unsupported: files, but none of a photo or video type. empty: nothing at all."""
    if files or report is None:
        return None
    if any(u['path'] == '.' for u in report.get('unreadable', [])):
        return {'reason': 'no_access'}
    if report.get('icloud_only'):
        return {'reason': 'icloud_only', 'count': report['icloud_only']}
    if report.get('unreadable'):
        return {'reason': 'no_access'}
    if report.get('unsupported'):
        top = sorted(report['unsupported'].items(), key=lambda kv: -kv[1])[:3]
        return {'reason': 'unsupported', 'types': [k for k, _ in top]}
    return {'reason': 'empty'}


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(CHUNK), b''):
            h.update(chunk)
    return h.hexdigest()


def index_source(conn: sqlite3.Connection, source_id: int,
                 progress: Optional[Progress] = None, cancelled: Callable[[], bool] = lambda: False,
                 chunk: int = 200) -> dict:
    """Reads one folder. Photos are hashed, read and saved `chunk` at a time, so a long folder shows its photos
    as it goes and a failure late in a folder keeps what was read before it (before: one transaction per folder,
    and a folder whose reading failed stayed at 0 photos). What was skipped and why goes to `sources.read_json`."""
    src = conn.execute('SELECT * FROM sources WHERE id = ?', (source_id,)).fetchone()
    root = src['path']
    if not os.path.isdir(root):
        raise FileNotFoundError(f'source folder not found: {root}')
    known = {r['rel_path']: r for r in conn.execute(
        'SELECT id, rel_path, size, mtime, status FROM assets WHERE source_id = ?', (source_id,))}
    report = new_read_report()
    files = list(walk_source(root, report))
    seen, todo = set(), []
    stats = {'files': len(files), 'new': 0, 'changed': 0, 'unchanged': 0, 'missing': 0, 'errors': 0}
    for full, rel in files:
        seen.add(rel)
        try:
            st = os.stat(full)
        except OSError as e:                       # gone or not readable between listing and now
            report['unreadable'].append({'path': rel, 'errno': e.errno, 'error': e.strerror or str(e)})
            stats['errors'] += 1
            continue
        old = known.get(rel)
        if old and old['size'] == st.st_size and abs(old['mtime'] - st.st_mtime) < 1e-6 \
                and old['status'] == 'present':
            stats['unchanged'] += 1
            continue
        todo.append((full, rel, st, old))

    ts = now_iso()
    reader = ''
    done = 0
    for start in range(0, len(todo), max(1, chunk)):
        if cancelled():
            break
        # Hash (cancellable), then read the chunk's metadata in one ExifTool call, then save it.
        hashed = []
        for full, rel, st, old in todo[start:start + chunk]:
            if cancelled():
                break
            if progress:
                progress(f'Hashing {rel}', done, len(todo))
            done += 1
            try:
                hashed.append((full, rel, st, old, sha256_file(full), None))
            except OSError as e:
                hashed.append((full, rel, st, old, '', str(e)))
                stats['errors'] += 1
        if not hashed:
            break
        try:
            meta, reader = read_metadata([h[0] for h in hashed])
        except Exception as e:                     # ExifTool hung or crashed: keep the photos, without tags
            meta, reader = {}, reader or 'none'
            report.setdefault('metadata_errors', []).append(str(e)[:200])
        with conn:
            _save_chunk(conn, source_id, hashed, meta, reader, ts, stats)
    if progress and todo:
        progress('Reading metadata', done, len(todo))

    with conn:
        if not cancelled():
            gone = [r['id'] for rel, r in known.items() if rel not in seen and r['status'] == 'present']
            stats['missing'] = len(gone)
            conn.executemany("UPDATE assets SET status = 'missing' WHERE id = ?", [(g,) for g in gone])
            conn.execute('UPDATE sources SET last_indexed_at = ? WHERE id = ?', (ts, source_id))
        problem = read_problem(report, len(files))
        report['unreadable'] = report['unreadable'][:20]
        conn.execute('UPDATE sources SET read_json = ? WHERE id = ?',
                     (json.dumps({**report, 'files': len(files), 'problem': problem}, ensure_ascii=False), source_id))
    stats['cancelled'] = cancelled()
    stats['reader'] = reader
    if problem:
        stats['problem'] = problem
    return stats


def _save_chunk(conn, source_id, hashed, meta, reader, ts, stats) -> None:
    for full, rel, st, old, digest, err in hashed:
        tags = meta.get(full, {})
        ext = os.path.splitext(rel)[1].lower()
        row = dict(
            source_id=source_id, rel_path=rel, filename=os.path.basename(rel), ext=ext,
            kind=kind_of(ext), size=st.st_size, mtime=st.st_mtime, sha256=digest,
            make=first(tags, 'EXIF:Make', 'QuickTime:Make', 'Make'),
            model=first(tags, 'EXIF:Model', 'QuickTime:Model', 'Model'),
            lens=first(tags, 'EXIF:LensModel', 'LensModel'),
            width=_int(first(tags, 'File:ImageWidth', 'EXIF:ExifImageWidth', 'QuickTime:ImageWidth', 'ImageWidth')),
            height=_int(first(tags, 'File:ImageHeight', 'EXIF:ExifImageHeight', 'QuickTime:ImageHeight', 'ImageHeight')),
            gps_lat=_float(first(tags, 'Composite:GPSLatitude', 'EXIF:GPSLatitude', 'GPSLatitude')),
            gps_lon=_float(first(tags, 'Composite:GPSLongitude', 'EXIF:GPSLongitude', 'GPSLongitude')),
            indexed_at=ts, error=err, status='present')
        if old:
            stats['changed'] += 1
            conn.execute(f"UPDATE assets SET {', '.join(f'{k} = :{k}' for k in row)} WHERE id = :id",
                         {**row, 'id': old['id']})
            asset_id = old['id']
            conn.execute('DELETE FROM screenshot_checks WHERE asset_id = ?', (asset_id,))   # file changed: check again
        else:
            stats['new'] += 1
            cur = conn.execute(f"INSERT INTO assets ({', '.join(row)}) VALUES ({', '.join(':' + k for k in row)})", row)
            asset_id = cur.lastrowid
        conn.execute('INSERT INTO metadata_raw (asset_id, reader, tags_json) VALUES (?, ?, ?) '
                     'ON CONFLICT(asset_id) DO UPDATE SET reader = excluded.reader, tags_json = excluded.tags_json',
                     (asset_id, reader, json.dumps(tags, ensure_ascii=False, default=str)))


def resolve_all(conn: sqlite3.Connection) -> dict:
    """(Re)compute capture times for every asset of the collection.

    Runs after indexing because an assumed offset depends on the other files
    of the same source. Cheap: no file access, only stored metadata."""
    tz_row = conn.execute('SELECT timezone FROM collection WHERE id = 1').fetchone()
    coll_tz = tz_row['timezone'] if tz_row else None
    rows = conn.execute(
        'SELECT a.id, a.source_id, a.filename, a.mtime, a.kind, s.owner, s.path AS source_path, m.tags_json '
        'FROM assets a JOIN sources s ON s.id = a.source_id '
        "LEFT JOIN metadata_raw m ON m.asset_id = a.id WHERE a.status = 'present'").fetchall()
    tags_by_id = {r['id']: json.loads(r['tags_json'] or '{}') for r in rows}
    shifts = bench_time_shifts()

    per_source: dict[int, Counter] = {}
    for r in rows:
        off = explicit_offset(tags_by_id[r['id']])
        if off is not None:
            per_source.setdefault(r['source_id'], Counter())[off] += 1

    coll_offset = parse_offset(coll_tz) if coll_tz else None
    counts = Counter()
    with conn:
        for r in rows:
            c = per_source.get(r['source_id'])
            if c:
                off, n = c.most_common(1)[0]
                why = (f'most common offset among {sum(c.values())} files of source "{r["owner"]}" '
                       f'({n} of them)')
            elif coll_offset is not None:
                off, why = coll_offset, f'collection time zone {coll_tz}'
            else:
                off, why = None, ''
            res = resolve(tags_by_id[r['id']], r['filename'], r['mtime'], r['kind'] or 'image', off, why)
            if shifts:
                _apply_bench_shift(res, shifts, r['source_path'], r['filename'])
            counts[res.confidence] += 1
            conn.execute(
                'INSERT INTO capture_time (asset_id, local_time, utc_time, offset_minutes, rule, confidence, '
                'notes_json, sort_key) VALUES (?, ?, ?, ?, ?, ?, ?, ?) '
                'ON CONFLICT(asset_id) DO UPDATE SET local_time = excluded.local_time, '
                'utc_time = excluded.utc_time, offset_minutes = excluded.offset_minutes, rule = excluded.rule, '
                'confidence = excluded.confidence, notes_json = excluded.notes_json, sort_key = excluded.sort_key',
                (r['id'], res.local_time, res.utc_time, res.offset_minutes, res.rule, res.confidence,
                 json.dumps(res.notes, ensure_ascii=False), res.sort_key))
    return dict(counts)


def bench_time_shifts() -> dict:
    """Benchmark mode only (M13, scripts/bench.sh): PHOTOCURATOR_BENCH_TIMES names the sidecar map
    {filename: seconds} written by scripts/make-bench-set.py. The generated variants keep the EXIF of the
    test photos they were made from; the map spreads them over a week without writing any EXIF. Without the
    variable (every normal run) this is empty and nothing changes."""
    import os
    path = os.environ.get('PHOTOCURATOR_BENCH_TIMES')
    if not path or not os.path.isfile(path):
        return {}
    with open(path, encoding='utf-8') as f:
        data = json.load(f)
    return {'root': os.path.realpath(os.path.dirname(path)), 'shift': data.get('shift_s') or {}}


def _apply_bench_shift(res, shifts: dict, source_path: str, filename: str) -> None:
    """Moves one capture time by its sidecar shift, only for files inside the bench folder."""
    import os
    from datetime import datetime, timedelta
    real = os.path.realpath(source_path)
    if not (real == shifts['root'] or real.startswith(shifts['root'] + os.sep)):
        return
    s = shifts['shift'].get(filename)
    if not s or res.confidence == 'unknown':
        return
    for attr in ('local_time', 'utc_time'):
        v = getattr(res, attr)
        if v:
            z = v.endswith('Z')
            t = datetime.fromisoformat(v[:-1] if z else v) + timedelta(seconds=s)
            setattr(res, attr, t.isoformat() + ('Z' if z else ''))
    res.sort_key += s
    res.notes.append(f'benchmark time shift {s:+.0f} s (sidecar map, EXIF untouched)')


def link_relationships(conn: sqlite3.Connection) -> dict:
    """Live Photo pairs (same ContentIdentifier) and RAW+JPEG pairs (same folder
    and file stem). Pairs are only recorded; no file is hidden or dropped."""
    rows = conn.execute(
        'SELECT a.id, a.source_id, a.rel_path, a.ext, a.kind, m.tags_json FROM assets a '
        "LEFT JOIN metadata_raw m ON m.asset_id = a.id WHERE a.status = 'present'").fetchall()
    pairs = []
    by_cid: dict[str, dict] = {}
    by_stem: dict[tuple, list] = {}
    for r in rows:
        tags = json.loads(r['tags_json'] or '{}')
        cid = first(tags, 'MakerNotes:ContentIdentifier', 'QuickTime:ContentIdentifier', 'ContentIdentifier')
        if cid:
            by_cid.setdefault(str(cid), {}).setdefault(r['kind'], []).append(r['id'])
        stem = os.path.splitext(r['rel_path'])[0].lower()
        by_stem.setdefault((r['source_id'], stem), []).append(r)
    live_ids = set()
    for cid, kinds in by_cid.items():
        for img in kinds.get('image', []):
            for vid in kinds.get('video', []):
                pairs.append(('live_photo', img, vid, f'ContentIdentifier {cid}'))
                live_ids.update((img, vid))
    for (_, stem), group in by_stem.items():
        raws = [g for g in group if g['ext'] in RAW_EXTS]
        jpgs = [g for g in group if g['kind'] == 'image' and g['ext'] not in RAW_EXTS]
        vids = [g for g in group if g['kind'] == 'video']
        for a in raws:
            for b in jpgs:
                pairs.append(('raw_jpeg', a['id'], b['id'], 'same folder and file name'))
        for a in jpgs + raws:
            for b in vids:
                if a['id'] not in live_ids and b['id'] not in live_ids:
                    pairs.append(('live_photo_candidate', a['id'], b['id'],
                                  'same folder and file name, no ContentIdentifier'))
    with conn:
        conn.execute('DELETE FROM relationships')
        conn.executemany('INSERT OR IGNORE INTO relationships (kind, asset_a, asset_b, evidence) '
                         'VALUES (?, ?, ?, ?)', pairs)
    return dict(Counter(p[0] for p in pairs))


def index_collection(conn: sqlite3.Connection, progress: Optional[Progress] = None,
                     cancelled: Callable[[], bool] = lambda: False,
                     on_source: Optional[Callable[[int, int, int], None]] = None) -> dict:
    """`on_source(index, count, source_id)` (optional, M14c) is called before each folder is read."""
    out = {'sources': {}}
    sources = conn.execute('SELECT id, path, owner FROM sources ORDER BY id').fetchall()
    for k, s in enumerate(sources):
        if cancelled():
            break
        if on_source:
            on_source(k, len(sources), s['id'])
        step = (lambda msg, i, n, o=s['owner']: progress(f'[{o}] {msg}', i, n)) if progress else None
        try:
            out['sources'][s['owner'] + ' · ' + s['path']] = index_source(conn, s['id'], step, cancelled)
        except Exception as e:             # one folder that cannot be read does not stop the others
            out['sources'][s['owner'] + ' · ' + s['path']] = {'error': str(e)[:300]}
            with conn:
                conn.execute('UPDATE sources SET read_json = ? WHERE id = ?',
                             (json.dumps({'problem': {'reason': 'failed', 'detail': str(e)[:300]}}), s['id']))
    if progress:
        progress('Resolving capture times', 0, 0)
    out['confidence'] = resolve_all(conn)
    out['relationships'] = link_relationships(conn)
    return out


def _int(v):
    try:
        return int(float(v))
    except (TypeError, ValueError):
        return None


def _float(v):
    try:
        return float(v)
    except (TypeError, ValueError):
        return None
