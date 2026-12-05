"""Smart export: deterministic names and folders (brief sections 8, 9, 16).

plan_export() builds the full list of (source -> new relative path) without
touching any file, so the page can show a preview. run_export() hands the same
plan to app/safety/safe_export.py, which copies original bytes into a new job
folder, verifies every copy and writes manifest.json (source path, new path,
checksums), which is also the reversible rename record.

Names
  default   2026-10-28_11-02-02_Florence_morning_001.HEIC
  original  20261028_110202_IMG_0581.HEIC
  place     2026-10-28_Florence_001.HEIC
  trip      Tuscany-2026_Day-6_Florence-morning_001.HEIC
Folders
  day       2026-10-28_Florence/            (date + most common place of the day)
  date      2026-10-28/
  event     2026-10-28/Florence, morning/
  place     Italy/Florence/
  flat      one folder
Duplicates (non-keepers of exact/near groups): skip, include, or put into
Alternatives/ next to Selected/ (the brief's "curated" output). A non-keeper the
owner marked favourite is never skipped and goes to Selected/ (M9: keep more than
one frame of a moment).

plan['counts'] accounts for every present file exactly once:
  taken == left_out + screenshots + blurry + not_selected + extra_frames + in_album
left_out = marked "left out" by the owner; screenshots = screen captures left out of the album selections
(no_blurry, best) unless the owner keeps them (keep or favourite; 'all' keeps them); blurry = removed by selection no_blurry;
not_selected = removed by selection best; extra_frames = other frames of a moment
(skipped duplicates); in_album = len(entries). A paired secondary file (Live Photo
video, RAW or JPEG partner) is counted as one file and follows its primary: when the
primary is not exported the secondary is counted under the primary's reason; a
secondary removed on its own (e.g. only the RAW was left out) under its own reason.

Facts only: the time is the resolved capture time with accepted clock
corrections; the place comes from GPS; "near X" stays "near-X"; a photo
without a trustworthy time goes to "undated" and keeps its original name
after the prefix "undated_" (documented fallback, never an invented date).
Live Photo, RAW+JPEG and same-name image+video pairs share one name stem.
"""
from __future__ import annotations

import os
import re
import unicodedata
from collections import Counter, defaultdict
from datetime import datetime, timedelta

TEMPLATES = ('default', 'original', 'place', 'trip')
FOLDERS = ('day', 'date', 'event', 'place', 'flat')
DUPLICATES = ('skip', 'alternatives', 'include')
# What the metadata writer may add to the copies besides time, place and favourite (M15). All on by default;
# none of it is written unless the export writes metadata at all (Google Photos preset or write_metadata).
META_FEATURES = ('fill_location', 'video_dates', 'keywords')
SELECTIONS = ('all', 'no_blurry', 'best')
INVALID = re.compile(r'[\\/:*?"<>|\x00-\x1f]')


def clean_part(text: str, maxlen: int = 60) -> str:
    """Filename-safe, keeps Unicode letters (Žaž, Firenze), spaces become dashes."""
    text = unicodedata.normalize('NFC', str(text or '')).strip()
    text = INVALID.sub('', text)
    text = re.sub(r'[\s,;]+', '-', text)
    text = re.sub(r'-{2,}', '-', text).strip('-._')
    return text[:maxlen].rstrip('-._')


def _place_part(r) -> str:
    if not r['place_label']:
        return ''
    if r['place_precision'] == 'in':
        return r['place_name'] or r['place_label']
    if r['place_precision'] == 'near':
        return f"near {r['place_name']}"
    return r['region'] or r['place_label']


def _event_part(r, place: str) -> str:
    name = r['event_name'] or ''
    if r['event_source'] == 'auto' and r['event_place'] and name.startswith(r['event_place']):
        name = name[len(r['event_place']):].lstrip(' ,')          # "Florence, morning" -> "morning"
    return name


def _rows(conn):
    return conn.execute(
        "SELECT a.id, a.filename, a.ext, a.kind, a.size, a.sha256, a.source_id, s.path || '/' || a.rel_path AS path, "
        'a.gps_lat, a.gps_lon, '
        'c.local_time, c.confidence, c.rule, c.offset_minutes, '
        'c.sort_key + COALESCE(cc.applied_s, 0) AS t, COALESCE(cc.applied_s, 0) AS shift, '
        'p.name AS place_name, p.label AS place_label, p.precision AS place_precision, p.region, p.country, '
        'e.id AS event_id, e.name AS event_name, e.name_source AS event_source, e.place_label AS event_place, e.day '
        'FROM assets a JOIN sources s ON s.id = a.source_id '
        'LEFT JOIN capture_time c ON c.asset_id = a.id '
        "LEFT JOIN clocks k ON k.source_id = a.source_id AND k.make = COALESCE(a.make, '') "
        "  AND k.model = COALESCE(a.model, '') "
        'LEFT JOIN clock_corrections cc ON cc.clock_id = k.id '
        'LEFT JOIN places p ON p.asset_id = a.id '
        'LEFT JOIN event_members em ON em.asset_id = a.id LEFT JOIN events e ON e.id = em.event_id '
        "WHERE a.status = 'present' ORDER BY t IS NULL, t, a.source_id, a.rel_path").fetchall()


def _local_dt(r):
    if not r['local_time'] or r['confidence'] == 'unknown':
        return None
    return datetime.fromisoformat(r['local_time']) + timedelta(seconds=r['shift'] or 0)


def _pairs(conn):
    """secondary asset id -> primary asset id (files that must share a name)."""
    out = {}
    for r in conn.execute("SELECT kind, asset_a, asset_b FROM relationships "
                          "WHERE kind IN ('live_photo', 'raw_jpeg', 'live_photo_candidate')"):
        a, b = r['asset_a'], r['asset_b']
        if r['kind'] == 'raw_jpeg':
            a, b = min(a, b), max(a, b)
        out.setdefault(b, a)
    return out


def _non_keepers(conn, favorites=()):
    """Other frames of a moment (exact/near groups) that are not exported; favourites are kept."""
    return {r[0] for r in conn.execute(
        'SELECT m.asset_id FROM duplicate_members m JOIN duplicate_groups g ON g.id = m.group_id '
        "WHERE g.category IN ('exact', 'near') AND g.keeper_id IS NOT NULL AND g.keeper_id != m.asset_id")} - set(favorites)


def google_photos_options() -> dict:
    """The "Export for Google Photos" preset: one folder, the kept photos (no rejected, no blurry
    unless favourite, no extra frames of a moment unless favourite), Live Photo videos next to their stills."""
    from app import settings
    return {'template': 'default', 'folders': 'flat', 'duplicates': 'skip', 'selection': 'no_blurry',
            'topn': 50, 'weights': settings.load()['rank_weights']}


def plan_export(conn, template: str = 'default', folders: str = 'day', duplicates: str = 'skip',
                selection: str = 'all', topn: int = 50, weights: dict | None = None,
                features: dict | None = None) -> dict:
    if template not in TEMPLATES:
        raise ValueError(f'template must be one of {TEMPLATES}')
    if folders not in FOLDERS:
        raise ValueError(f'folders must be one of {FOLDERS}')
    if duplicates not in DUPLICATES:
        raise ValueError(f'duplicates must be one of {DUPLICATES}')
    if selection not in SELECTIONS:
        raise ValueError(f'selection must be one of {SELECTIONS}')
    keep_only = None
    marks = {r['sha256']: r for r in conn.execute('SELECT sha256, favorite, rejected FROM marks')}
    favorites = {r[0] for r in conn.execute("SELECT a.id FROM assets a JOIN marks m ON m.sha256 = a.sha256 "
                                             "WHERE m.favorite = 1")}
    # Frames the owner keeps as well as the moment's best ("keep too", or a favourite) are not extra frames.
    kept_too = favorites | {r[0] for r in conn.execute("SELECT a.id FROM assets a JOIN marks m ON m.sha256 = a.sha256 "
                                                       "WHERE m.keep = 1")}
    rejected = {r[0] for r in conn.execute("SELECT a.id FROM assets a JOIN marks m ON m.sha256 = a.sha256 "
                                            "WHERE m.rejected = 1")}
    if selection == 'no_blurry':
        from app.quality.scoring import focus_tiers
        blurry = {a for a, v in focus_tiers(conn).items() if v['tier'] == 'blurry'} - favorites
    else:
        blurry = set()
    if selection == 'best':
        from app.quality.scoring import best_photos
        keep_only = {b['id'] for b in best_photos(conn, weights, topn, frozenset(kept_too))}
    album_name = conn.execute('SELECT name FROM collection WHERE id = 1').fetchone()[0]
    trip = clean_part(album_name) or 'Collection'
    rows = _rows(conn)
    ctx = _meta_context(rows, album_name, features)
    pairs = _pairs(conn)
    skip_dups = _non_keepers(conn, kept_too)
    warnings = Counter()
    days = sorted({_local_dt(r).date() for r in rows if _local_dt(r)})
    day_no = {d: (d - days[0]).days + 1 for d in days}          # calendar days since the first photo
    day_place = {}
    for d in days:
        c = Counter(r['place_name'] for r in rows if _local_dt(r) and _local_dt(r).date() == d
                    and r['place_precision'] == 'in' and r['place_name'])
        day_place[d] = c.most_common(1)[0][0] if c else ''

    taken = len(rows)
    taken_photos = sum(1 for r in rows if r['id'] not in pairs)
    why = {}                              # asset id -> why it is not exported (counts)
    if rejected:
        before = len(rows)
        for r in rows:
            if r['id'] in rejected or pairs.get(r['id']) in rejected:
                why[r['id']] = 'left_out'
        rows = [r for r in rows if r['id'] not in why]
        warnings['rejected by you'] = before - len(rows)
    if selection in ('no_blurry', 'best'):
        from app.quality.screenshots import screenshot_ids
        shots = screenshot_ids(conn) - kept_too
        if shots:
            before = len(rows)
            for r in rows:
                if r['id'] in shots or pairs.get(r['id']) in shots:
                    why[r['id']] = 'screenshot'
            rows = [r for r in rows if r['id'] not in why]
            warnings['screenshots left out'] = before - len(rows)
    excluded_by_selection = 0
    if keep_only is not None or blurry:
        before = len(rows)
        for r in rows:
            if r['id'] in blurry:
                why[r['id']] = 'blurry'
            elif keep_only is not None and r['id'] not in keep_only and pairs.get(r['id']) not in keep_only:
                why[r['id']] = 'not_selected'
        rows = [r for r in rows if r['id'] not in why]
        excluded_by_selection = before - len(rows)
    primary_rows = [r for r in rows if r['id'] not in pairs]
    by_id = {r['id']: r for r in rows}
    seq = defaultdict(int)
    stems = {}
    entries = []

    def folder_for(r, dt):
        top = []
        if duplicates == 'alternatives':
            top = ['Alternatives' if r['id'] in skip_dups else 'Selected']
        if dt is None:
            return top + ['undated'] if folders != 'flat' else top
        d = dt.date().isoformat()
        if folders == 'day':
            return top + [clean_part(f'{d}_{day_place[dt.date()]}' if day_place[dt.date()] else d)]
        if folders == 'date':
            return top + [d]
        if folders == 'event':
            return top + [d, clean_part(r['event_name'] or 'Other', 80)]
        if folders == 'place':
            if not r['place_label']:
                return top + ['Unknown place']
            city = r['place_name'] if r['place_precision'] in ('in', 'near') else (r['region'] or 'Unknown place')
            return top + [clean_part(r['country'] or 'Unknown country'), clean_part(city)]
        return top

    for r in primary_rows:
        if duplicates == 'skip' and r['id'] in skip_dups:
            warnings['duplicates skipped'] += 1
            why[r['id']] = 'extra_frames'
            continue
        dt = _local_dt(r)
        folder = '/'.join(folder_for(r, dt))
        stem_original = clean_part(os.path.splitext(r['filename'])[0], 80) or 'file'
        if dt is None:
            stem = f'undated_{stem_original}'
            warnings['no trustworthy capture time'] += 1
        else:
            seq[folder] += 1
            n = f'{seq[folder]:03d}'
            place = clean_part(_place_part(r))
            event = clean_part(_event_part(r, place))
            if not r['place_label']:
                warnings['no place (no GPS)'] += 1
            if template == 'default':
                parts = [dt.strftime('%Y-%m-%d_%H-%M-%S'), place, event, n]
            elif template == 'original':
                parts = [dt.strftime('%Y%m%d_%H%M%S'), stem_original]
            elif template == 'place':
                parts = [dt.strftime('%Y-%m-%d'), place, n]
            else:
                parts = [trip, f'Day-{day_no[dt.date()]}', clean_part(r['event_name'] or ''), n]
            stem = '_'.join(p for p in parts if p)
        stems[r['id']] = (folder, stem)
        entries.append(_entry(r, folder, stem, r['id'] in skip_dups, meta=_meta(r, dt, r['id'] in favorites, ctx)))

    for sec, pri in pairs.items():
        r = by_id.get(sec)
        if r is None:
            continue
        if pri not in stems:              # its partner was skipped (duplicate, blurry ...): it follows
            why[sec] = why.get(pri, 'extra_frames')
            continue
        folder, stem = stems[pri]
        entries.append(_entry(r, folder, stem, False, paired_with=pri,
                              meta=_video_meta(r, _local_dt(r), ctx) if r['kind'] == 'video' else None))
        warnings['paired files kept together'] += 1

    if excluded_by_selection:
        warnings[f'left out by selection ({selection})'] = excluded_by_selection
    entries.sort(key=lambda e: (e['dest'].lower()))
    reasons = Counter(why.values())
    counts = {'taken': taken, 'left_out': reasons['left_out'], 'screenshots': reasons['screenshot'],
              'blurry': reasons['blurry'],
              'not_selected': reasons['not_selected'], 'extra_frames': reasons['extra_frames'],
              'in_album': len(entries)}
    counts['extra_frames'] += taken - (sum(counts.values()) - taken)    # safety net: the identity always holds
    # The same by photo, as the owner sees it: a paired secondary (Live Photo video, RAW partner) is not
    # counted on its own; it goes wherever its primary goes.
    photo_reasons = Counter(v for k, v in why.items() if k not in pairs)
    photo_counts = {'taken': taken_photos, 'left_out': photo_reasons['left_out'],
                    'screenshots': photo_reasons['screenshot'], 'blurry': photo_reasons['blurry'],
                    'not_selected': photo_reasons['not_selected'], 'extra_frames': photo_reasons['extra_frames'],
                    'in_album': sum(1 for e in entries if e['paired_with'] is None)}
    photo_counts['extra_frames'] += taken_photos - (sum(photo_counts.values()) - taken_photos)
    total = sum(e['size'] for e in entries)
    return {'trip': trip, 'template': template, 'folders': folders, 'duplicates': duplicates, 'selection': selection,
            'files': len(entries), 'bytes': total, 'folders_count': len({os.path.dirname(e['dest']) for e in entries}),
            'warnings': dict(warnings), 'counts': counts, 'photo_counts': photo_counts, 'secondaries': sorted(pairs),
            'metadata_features': ctx['features'], 'metadata_summary': _meta_summary(entries, ctx),
            'entries': entries}


def meta_features(features: dict | None = None) -> dict:
    """The M15 switches, all on unless the request turns one off (unknown keys are ignored)."""
    f = {k: True for k in META_FEATURES}
    for k, v in (features or {}).items():
        if k in f and v is not None:
            f[k] = bool(v)
    return f


def _meta_context(rows, album_name, features) -> dict:
    from app.organization.location_fill import Donors
    feats = meta_features(features)
    donors = None
    if feats['fill_location']:
        # Only GPS photos whose time is comparable (time zone known): their t is UTC plus the clock correction.
        donors = Donors({'id': r['id'], 't': r['t'], 'lat': r['gps_lat'], 'lon': r['gps_lon']} for r in rows
                        if r['t'] is not None and r['offset_minutes'] is not None and r['confidence'] != 'unknown')
    return {'features': feats, 'album': str(album_name or '').strip(), 'donors': donors,
            'by_id': {r['id']: r for r in rows}, 'not_filled': Counter(), 'video_skipped': Counter()}


def _meta_summary(entries, ctx) -> dict:
    """Counts for the export sheet, over the files in the export (what is written when metadata is on)."""
    from app.organization.metadata_writer import VIDEO_EXTS
    metas = [e['meta'] for e in entries if e.get('meta')]
    videos_fixed = sum(1 for e in entries if (e.get('meta') or {}).get('video_utc')
                       and os.path.splitext(e['dest'])[1].lower() in VIDEO_EXTS)
    return {'dates_fixed': sum(1 for m in metas if m.get('datetime')),
            'favorites': sum(1 for m in metas if m.get('favorite')),
            'place_from_gps': sum(1 for m in metas if (m.get('city') or m.get('country')) and not m.get('location_from')),
            'location_filled': sum(1 for m in metas if m.get('location_from')),
            'location_not_filled': dict(ctx['not_filled']),
            'video_dates_fixed': videos_fixed,
            'video_dates_skipped': dict(ctx['video_skipped']),
            'with_keywords': sum(1 for m in metas if m.get('keywords'))}


def _keywords(*parts) -> list[str]:
    """Trimmed, one space, no duplicates (case-insensitive), order kept."""
    out, seen = [], set()
    for p in parts:
        k = ' '.join(str(p or '').split())
        if k and k.casefold() not in seen:
            seen.add(k.casefold())
            out.append(k)
    return out


def _video_meta(r, dt, ctx) -> dict:
    """A camera video with a corrected clock: its QuickTime dates (UTC) and Keys:CreationDate (with offset)."""
    if not ctx['features']['video_dates'] or not r['shift'] or dt is None:
        return {}
    off = r['offset_minutes']
    if off is None:
        ctx['video_skipped']['time_zone_unknown'] += 1          # UTC cannot be computed without the offset
        return {}
    ext = (os.path.splitext(r['filename'])[1] or r['ext'] or '').lower()
    from app.organization.metadata_writer import VIDEO_EXTS
    if ext not in VIDEO_EXTS:
        # Kept in the plan so the manifest records why this copy keeps its wrong date (the writer skips it).
        ctx['video_skipped']['format_not_writable'] += 1
    utc = dt - timedelta(minutes=off)
    return {'video_utc': utc.strftime('%Y:%m:%d %H:%M:%S'),
            'video_local': dt.strftime('%Y:%m:%d %H:%M:%S') + _fmt_offset(off)}


def _fmt_offset(off: int) -> str:
    return f"{'+' if off >= 0 else '-'}{abs(off) // 60:02d}:{abs(off) % 60:02d}"


def _meta(r, dt, favorite, ctx=None) -> dict:
    """What the Google Photos export writes into a copy: corrected time, place, favourite; M15: a location
    borrowed from the phone, keywords, and for videos the corrected dates.
    No description (decided 2026-11-16): Google Photos writes its own."""
    ctx = ctx or _meta_context([], '', None)
    if r['kind'] == 'video':
        return _video_meta(r, dt, ctx)
    if r['kind'] != 'image':
        return {}
    m = {}
    off = r['offset_minutes']
    if dt is not None and (r['shift'] or (off is not None and r['rule'] != 'exif_dto_offset')):
        m['datetime'] = dt.strftime('%Y:%m:%d %H:%M:%S')
        if off is not None:
            m['offset'] = _fmt_offset(off)
    place = r
    if ctx['donors'] is not None and r['gps_lat'] is None and r['gps_lon'] is None:
        if dt is None:
            ctx['not_filled']['no_time'] += 1
        elif r['offset_minutes'] is None:
            ctx['not_filled']['time_zone_unknown'] += 1           # its time cannot be compared with the phone's
        else:
            got = ctx['donors'].infer(r['t'])
            if got['ok']:
                donor = ctx['by_id'][got['from_id']]
                m['gps'] = {'lat': got['lat'], 'lon': got['lon']}
                m['location_from'] = {'asset_id': donor['id'], 'name': donor['filename'], 'gap_s': got['gap_s'],
                                      'gps_photos_nearby': got['nearby']}
                place = donor
            else:
                ctx['not_filled'][got['reason']] += 1
    if place['place_precision'] == 'in' and place['place_name']:     # 'near X' is not written as city X
        m['city'] = place['place_name']
    if place['place_precision'] in ('in', 'near', 'region') and place['country']:
        m['country'] = place['country']
    if favorite:
        m['favorite'] = True
    if ctx['features']['keywords']:
        # A chapter name only when the owner named it: automatic names are "place, part of day", and the
        # place is already a keyword ("morning" or "Evening" as a keyword only clutters Apple Photos' list).
        chapter = r['event_name'] if r['event_source'] == 'user' else None
        kw = _keywords(ctx['album'], chapter, m.get('city'), m.get('country'))
        if kw:
            m['keywords'] = kw
    return m


def _entry(r, folder, stem, alternative, paired_with=None, meta=None):
    ext = os.path.splitext(r['filename'])[1] or r['ext']          # original case kept (.HEIC stays .HEIC)
    dest = f'{folder}/{stem}{ext}' if folder else f'{stem}{ext}'
    return {'asset_id': r['id'], 'source': r['path'], 'original_name': r['filename'], 'dest': dest,
            'size': r['size'], 'sha256': r['sha256'], 'alternative': alternative, 'paired_with': paired_with,
            'meta': meta or {}}


def run_export(conn, dest_root: str, plan: dict, resume_dir: str | None = None, progress=None,
               write_meta: bool = False):
    from app.safety.safe_export import ExportItem, export_copies
    items = [ExportItem(source=e['source'], dest_name=e['dest']) for e in plan['entries']]
    # Never export into any album's photo folders, not only this album's.
    from app.collections import all_source_paths
    roots = sorted({r[0] for r in conn.execute('SELECT path FROM sources')} | set(all_source_paths()))
    res = export_copies(items, dest_root, roots, plan['trip'], resume_dir=resume_dir, progress=progress,
                         extra={'plan': {k: plan[k] for k in ('template', 'folders', 'duplicates', 'selection', 'files', 'bytes')},
                                'original_names': {e['dest']: e['original_name'] for e in plan['entries']}})
    if write_meta and res.verified:
        import json
        from app.organization.metadata_writer import write_into_copies
        if progress:
            progress('Writing time, place and keywords into the copies', 0, 0)
        work = [{'dest': it['dest'], 'meta': e['meta']} for it, e in zip(res.items, plan['entries'])
                if it['status'] == 'verified' and e.get('meta')]
        res.metadata = write_into_copies(res.job_dir, work, roots)
        m = json.loads(open(res.manifest, encoding='utf-8').read())
        by_dest = {w['dest']: w for w in work}
        for it in m['items']:
            w = by_dest.get(it['dest'])
            if w and 'metadata_written' in w:
                it['metadata_written'] = w['metadata_written']
                it['metadata_verified'] = w['metadata_verified']
                if w['metadata_written'].get('location_from'):
                    # The location was borrowed from another photo of the album taken at the same time.
                    it['location_inferred'] = {**w['metadata_written']['location_from'], 'inferred': True}
                from app.safety.safe_export import sha256_file
                it['sha256_dest_after_metadata'] = sha256_file(it['dest'])
            elif w and 'metadata_error' in w:
                it['metadata_error'] = w['metadata_error']
            for k in ('metadata_skipped', 'location_skipped'):
                if w and k in w:
                    it[k] = w[k]
        m['metadata'] = res.metadata
        from app.safety.safe_export import _write_manifest
        from pathlib import Path as _P
        _write_manifest(_P(res.manifest), m)
    else:
        res.metadata = None
    return res
