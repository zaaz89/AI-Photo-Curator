"""M15: more metadata in exported copies for Google Photos / Apple Photos.

1. a location for photos without GPS, borrowed from the album's GPS photos taken at the same (corrected) time;
2. corrected dates inside camera videos;
3. keywords (album, chapter, place, country);
all only in the copies, behind the export's metadata switch, each with its own flag.
"""
import json
import shutil
import subprocess
from pathlib import Path

import pytest

from app import collections as col
from app.analysis import analyze_collection
from app.organization.export_plan import _keywords, meta_features, plan_export, run_export
from app.organization.location_fill import AGREE_KM, WINDOW_S, Donors, has_gps, infer_location, km
from app.organization.metadata_writer import tag_args, write_into_copies
from app.places import geocoder
from app.places.geocoder import Index
from app.timeline import event_detector as ed
from conftest import make_photo, snapshot

HAS_EXIFTOOL = shutil.which('exiftool') is not None
HAS_FFMPEG = shutil.which('ffmpeg') is not None

# Bigtown centre and points around it (1e-3 degree latitude ~ 111 m).
BIG = (43.7701, 11.2501)


def d(id_, t, lat=BIG[0], lon=BIG[1]):
    return {'id': id_, 't': t, 'lat': lat, 'lon': lon}


# ---------- 1. the pure inference ----------

def test_constants_are_the_documented_ones():
    assert WINDOW_S == 15 * 60 and AGREE_KM == 1.0


def test_no_gps_photos_means_no_location():
    assert infer_location(1000, []) == {'ok': False, 'reason': 'no_gps_nearby'}
    assert infer_location(None, [d(1, 1000)])['reason'] == 'no_time'


def test_nearest_gps_photo_in_time_wins():
    donors = [d(1, 1000 - 600, 43.7701, 11.2501), d(2, 1000 + 120, 43.7708, 11.2509), d(3, 1000 + 800)]
    got = infer_location(1000, donors)
    assert got['ok'] and got['from_id'] == 2 and got['gap_s'] == 120
    assert (got['lat'], got['lon']) == (43.7708, 11.2509)
    assert got['nearby'] == 3 and got['spread_km'] < AGREE_KM


def test_window_edge_is_inclusive_and_one_second_more_is_not():
    assert infer_location(0, [d(1, WINDOW_S)])['ok']
    assert infer_location(0, [d(1, -WINDOW_S)])['ok']
    assert infer_location(0, [d(1, WINDOW_S + 1)])['reason'] == 'no_gps_nearby'
    assert infer_location(0, [d(1, -WINDOW_S - 1)])['reason'] == 'no_gps_nearby'
    # A photo just outside the window does not take part in the agreement check either.
    assert infer_location(0, [d(1, 60), d(2, WINDOW_S + 1, 45.0, 12.0)])['ok']


def test_two_candidates_in_disagreement_give_nothing():
    far = (BIG[0] + 0.05, BIG[1])                                        # ~5.5 km north
    got = infer_location(0, [d(1, -60), d(2, 300, *far)])
    assert got == {'ok': False, 'reason': 'gps_disagrees', 'nearby': 2, 'spread_km': got['spread_km']}
    assert got['spread_km'] > AGREE_KM


def test_agreement_radius_is_measured_from_the_median():
    # Three photos ~0.6 km apart in a line: all within 1 km of the median one.
    pts = [d(1, -300, BIG[0] - 0.0054, BIG[1]), d(2, 0, *BIG), d(3, 300, BIG[0] + 0.0054, BIG[1])]
    assert infer_location(10, pts)['ok']
    # One outlier 1.5 km away from the others breaks the agreement.
    pts.append(d(4, 400, BIG[0] + 0.0054 + 0.0135, BIG[1]))
    assert infer_location(10, pts)['reason'] == 'gps_disagrees'
    # A wider radius lets it through (the radius is a parameter, the constant only the default).
    assert infer_location(10, pts, radius_km=5)['ok']


def test_zero_zero_and_missing_coordinates_are_ignored():
    assert not has_gps(0.0, 0.0) and not has_gps(None, 11.0) and not has_gps(43.0, None)
    assert not has_gps(float('nan'), 1.0) and not has_gps(91, 0) and not has_gps('x', 1)
    assert has_gps(0.0, 11.25) and has_gps(-33.9, 151.2)
    # A (0,0) photo next in time neither gives its position nor breaks the agreement.
    got = infer_location(0, [d(1, 10, 0.0, 0.0), d(2, 200)])
    assert got['ok'] and got['from_id'] == 2 and got['nearby'] == 1
    assert infer_location(0, [d(1, 10, 0.0, 0.0)])['reason'] == 'no_gps_nearby'
    assert infer_location(0, [{'id': 1, 't': None, 'lat': 1.0, 'lon': 1.0}])['reason'] == 'no_gps_nearby'


def test_ties_are_deterministic():
    got = infer_location(0, [d(5, 60, BIG[0] + 0.001, BIG[1]), d(4, -60)])
    assert got['from_id'] == 4                                           # same gap: the earlier photo
    got = infer_location(0, [d(9, 60, BIG[0] + 0.001, BIG[1]), d(3, 60)])
    assert got['from_id'] == 3                                           # same time: the lower id


def test_donors_index_handles_many_photos_and_unsorted_input():
    donors = Donors([d(i, 10_000 - i * 30) for i in range(300)])         # given in reverse order
    assert len(donors) == 300
    got = donors.infer(10_000 - 95)
    assert got['ok'] and got['gap_s'] == 5


def test_km_is_sane():
    assert km(*BIG, *BIG) == 0
    assert 110 < km(43.0, 11.0, 44.0, 11.0) < 112


# ---------- tag arguments ----------

def test_tag_args_for_a_borrowed_location_and_keywords():
    meta = {'gps': {'lat': -33.8568, 'lon': -151.2153}, 'keywords': ['Toskana 2026', 'Žaž'], 'city': 'Firenze'}
    args = tag_args(meta, '.jpg')
    assert '-EXIF:GPSLatitude=33.8568000' in args and '-EXIF:GPSLatitudeRef=S' in args
    assert '-EXIF:GPSLongitude=151.2153000' in args and '-EXIF:GPSLongitudeRef=W' in args
    assert '-XMP-dc:Subject+=Toskana 2026' in args and '-XMP-dc:Subject-=Toskana 2026' in args
    assert '-IPTC:Keywords+=Žaž' in args and '-IPTC:CodedCharacterSet=UTF8' in args
    north = tag_args({'gps': {'lat': 43.77, 'lon': 11.25}})
    assert '-EXIF:GPSLatitudeRef=N' in north and '-EXIF:GPSLongitudeRef=E' in north
    # HEIC and PNG get XMP keywords only (no IPTC IIM there).
    for ext in ('.HEIC', '.png'):
        a = tag_args({'keywords': ['Rome']}, ext)
        assert '-XMP-dc:Subject+=Rome' in a and not any(x.startswith('-IPTC') for x in a)
    long_kw = 'Ž' * 40                                                   # 80 bytes in UTF-8
    iptc = [x for x in tag_args({'keywords': [long_kw]}, '.jpg') if x.startswith('-IPTC:Keywords+=')][0]
    assert len(iptc.split('=', 1)[1].encode()) <= 64


def test_tag_args_for_videos():
    meta = {'video_utc': '2026:10:24 08:10:00', 'video_local': '2026:10:24 10:10:00+02:00'}
    a = tag_args(meta, '.MP4')
    for t in ('CreateDate', 'ModifyDate', 'TrackCreateDate', 'MediaCreateDate'):
        assert f'-QuickTime:{t}=2026:10:24 08:10:00' in a
    assert '-Keys:CreationDate=2026:10:24 10:10:00+02:00' in a
    assert tag_args(meta, '.mts') == []                                  # not writable: nothing
    assert tag_args(meta, '.jpg') == []                                  # video keys mean nothing for a photo
    assert tag_args({'datetime': '2026:10:24 09:00:00'}, '.mov') == []    # photo keys mean nothing for a video


def test_keywords_are_trimmed_and_deduplicated():
    assert _keywords(' Toskana  2026 ', 'Bigtown', 'bigtown', None, '', 'Italy', 'Toskana 2026') == \
        ['Toskana 2026', 'Bigtown', 'Italy']


def test_meta_features_default_on_and_ignore_unknown_keys():
    assert meta_features() == {'fill_location': True, 'video_dates': True, 'keywords': True}
    assert meta_features({'keywords': False, 'evil': True, 'video_dates': None}) == \
        {'fill_location': True, 'video_dates': True, 'keywords': False}


# ---------- the album: a phone with GPS and a camera whose clock is one hour behind ----------

def _video(path: Path, creation_utc: str):
    path.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(['ffmpeg', '-loglevel', 'error', '-y', '-f', 'lavfi', '-i', 'testsrc=duration=1:size=64x48:rate=5',
                    '-metadata', f'creation_time={creation_utc}', '-c:v', 'mpeg4', str(path)],
                   check=True, timeout=60)


@pytest.fixture
def geo():
    geocoder.set_index(Index.from_rows([('Bigtown', 43.77, 11.25, 360000, 'IT', '16'),
                                        ('Hilltown', 43.90, 11.25, 5000, 'IT', '16')],
                                       {'IT.16': 'Tuscany'}, {'IT': 'Italy'}))
    yield
    geocoder.set_index(None)


@pytest.fixture
def album(tmp_path, geo):
    phone, camera = tmp_path / 'phone', tmp_path / 'camera'
    make_photo(phone / 'P1.jpg', seed=1, dto='2026:10:24 10:00:00', model='iPhone 15')
    make_photo(phone / 'P2.jpg', seed=2, dto='2026:10:24 10:05:00', model='iPhone 15')
    make_photo(phone / 'P3.jpg', seed=3, dto='2026:10:24 14:00:00', model='iPhone 15')
    make_photo(phone / 'P4.jpg', seed=4, dto='2026:10:24 14:06:00', model='iPhone 15')
    # The camera's clock is one hour behind: C1 was really taken at 10:03, C2 at 14:03, C3 at 18:00.
    sony = {'make': 'Sony', 'model': 'ILCE-7M4'}
    make_photo(camera / 'C1.jpg', seed=11, dto='2026:10:24 09:03:00', **sony)
    make_photo(camera / 'C2.jpg', seed=12, dto='2026:10:24 13:03:00', **sony)
    make_photo(camera / 'C3.jpg', seed=13, dto='2026:10:24 17:00:00', **sony)
    make_photo(camera / 'C4.jpg', seed=14, dto='2026:10:24 09:04:00', **sony)   # its own (0,0) "GPS"
    if HAS_FFMPEG:
        _video(camera / 'V1.mp4', '2026-10-24T07:10:00Z')                # really 08:10Z = 10:10 local
    slug = col.create('Toskana 2026')
    conn = col.open_db(slug)
    col.add_source(conn, str(phone), 'Phone')
    col.add_source(conn, str(camera), 'Camera')
    analyze_collection(conn)
    gps = {'P1.jpg': (43.7701, 11.2501), 'P2.jpg': (43.7708, 11.2509),     # agree (Bigtown)
           'P3.jpg': (43.9001, 11.2501), 'P4.jpg': (43.7701, 11.2501),     # 14 km apart: disagree
           'C4.jpg': (0.0, 0.0)}
    with conn:
        for name, (lat, lon) in gps.items():
            conn.execute('UPDATE assets SET gps_lat = ?, gps_lon = ? WHERE filename = ?', (lat, lon, name))
    from app.places.places import assign_places
    assign_places(conn)
    ed.detect_events(conn)
    from app.timeline.clock_sync import set_correction
    for k in conn.execute("SELECT k.id FROM clocks k JOIN sources s ON s.id = k.source_id "
                          "WHERE s.path LIKE '%camera'").fetchall():
        conn.execute('INSERT OR IGNORE INTO clock_corrections (clock_id, updated_at) VALUES (?, ?)', (k[0], 'x'))
        set_correction(conn, k[0], 'manual', 3600)
    return phone, camera, conn, slug


def _by_name(plan):
    return {e['original_name']: e for e in plan['entries']}


def test_plan_fills_location_only_where_the_phone_agrees(album):
    _, _, conn, _ = album
    plan = plan_export(conn, folders='flat')
    e = _by_name(plan)
    c1 = e['C1.jpg']['meta']
    assert c1['gps'] == {'lat': 43.7708, 'lon': 11.2509}                  # P2 is 2 min away, P1 3 min
    assert c1['location_from']['name'] == 'P2.jpg' and c1['location_from']['gap_s'] == 120
    assert c1['city'] == 'Bigtown' and c1['country'] == 'Italy'           # from P2's place
    assert c1['datetime'] == '2026:10:24 10:03:00'                        # the corrected time
    assert 'gps' not in e['C2.jpg']['meta']                               # P3 and P4 disagree
    assert 'gps' not in e['C3.jpg']['meta']                               # nothing within 15 minutes
    assert 'gps' not in e['C4.jpg']['meta']                               # never replaces a location, even 0,0
    assert 'gps' not in e['P1.jpg']['meta'] and 'location_from' not in e['P1.jpg']['meta']
    s = plan['metadata_summary']
    assert s['location_filled'] == 1
    assert s['location_not_filled'] == {'gps_disagrees': 1, 'no_gps_nearby': 1}
    assert plan['metadata_features'] == {'fill_location': True, 'video_dates': True, 'keywords': True}


def test_keywords_in_the_plan(album):
    _, _, conn, _ = album
    e = _by_name(plan_export(conn, folders='flat'))
    kw = e['C1.jpg']['meta']['keywords']
    assert kw[0] == 'Toskana 2026' and 'Bigtown' in kw and 'Italy' in kw
    assert len(kw) == len({k.casefold() for k in kw})
    assert kw == ['Toskana 2026', 'Bigtown', 'Italy']                    # automatic chapter names are not keywords
    assert e['C3.jpg']['meta']['keywords'] == ['Toskana 2026']             # no place: the album only
    # A chapter the owner named becomes a keyword.
    c1 = conn.execute("SELECT id FROM assets WHERE filename = 'C1.jpg'").fetchone()[0]
    eid = conn.execute('SELECT event_id FROM event_members WHERE asset_id = ?', (c1,)).fetchone()[0]
    ed.rename_event(conn, eid, '  Ponte   Vecchio ')
    kw = _by_name(plan_export(conn, folders='flat'))['C1.jpg']['meta']['keywords']
    assert kw == ['Toskana 2026', 'Ponte Vecchio', 'Bigtown', 'Italy']


@pytest.mark.skipif(not HAS_FFMPEG, reason='ffmpeg not installed (makes the test video)')
def test_plan_fixes_the_camera_video_dates(album):
    _, _, conn, _ = album
    plan = plan_export(conn, folders='flat')
    v = _by_name(plan)['V1.mp4']['meta']
    assert v['video_utc'] == '2026:10:24 08:10:00'                        # recorded 07:10Z + 1 h correction
    assert v['video_local'].startswith('2026:10:24 ') and v['video_local'][-6] in '+-'
    assert plan['metadata_summary']['video_dates_fixed'] == 1


def test_feature_flags_turn_each_part_off(album):
    _, _, conn, _ = album
    plan = plan_export(conn, folders='flat', features={'fill_location': False, 'video_dates': False,
                                                       'keywords': False})
    for e in plan['entries']:
        m = e['meta']
        assert not ({'gps', 'location_from', 'keywords', 'video_utc', 'video_local'} & set(m))
    s = plan['metadata_summary']
    assert s['location_filled'] == 0 and s['video_dates_fixed'] == 0 and s['with_keywords'] == 0
    assert s['location_not_filled'] == {}
    # The time correction itself stays (it is not one of the new switches).
    assert _by_name(plan)['C1.jpg']['meta']['datetime'] == '2026:10:24 10:03:00'


def test_preview_api_reports_counts_and_flags(client, H, album):
    _, _, conn, slug = album
    r = client.post(f'/api/collections/{slug}/export/preview',
                    json={'preset': 'google_photos', 'keywords': False}, headers=H).get_json()
    assert r['writes_metadata'] is True
    assert r['metadata_features'] == {'fill_location': True, 'video_dates': True, 'keywords': False}
    s = r['metadata_summary']
    assert set(s) >= {'dates_fixed', 'favorites', 'place_from_gps', 'location_filled', 'location_not_filled',
                      'video_dates_fixed', 'video_dates_skipped', 'with_keywords'}
    assert s['with_keywords'] == 0
    r2 = client.post(f'/api/collections/{slug}/export/preview', json={'folders': 'flat'}, headers=H).get_json()
    assert r2['writes_metadata'] is False and r2['metadata_features']['keywords'] is True


# ---------- end to end, with ExifTool ----------

def _read(paths, *tags):
    out = subprocess.run(['exiftool', '-j', '-n', *tags, *map(str, paths)], capture_output=True, text=True,
                         timeout=60).stdout
    return {Path(o['SourceFile']).name: o for o in json.loads(out)}


@pytest.mark.skipif(not HAS_EXIFTOOL, reason='ExifTool not installed')
def test_export_writes_location_keywords_and_video_dates_into_copies_only(album, tmp_path):
    phone, camera, conn, _ = album
    before = {**{f'phone/{k}': v for k, v in snapshot(phone).items()},
              **{f'camera/{k}': v for k, v in snapshot(camera).items()}}
    orig_tags = _read([*phone.iterdir(), *camera.iterdir()], '-GPSLatitude', '-XMP-dc:Subject', '-QuickTime:CreateDate')
    plan = plan_export(conn, folders='flat')
    dest = tmp_path / 'export'
    dest.mkdir()
    res = run_export(conn, str(dest), plan, write_meta=True)
    assert res.ok
    after = {**{f'phone/{k}': v for k, v in snapshot(phone).items()},
             **{f'camera/{k}': v for k, v in snapshot(camera).items()}}
    assert after == before                                               # originals: same bytes
    assert _read([*phone.iterdir(), *camera.iterdir()], '-GPSLatitude', '-XMP-dc:Subject',
                 '-QuickTime:CreateDate') == orig_tags                   # and same tags
    assert res.metadata['failed'] == 0 and res.metadata['location_filled'] == 1
    assert res.metadata['keywords'] >= 8

    manifest = json.loads(Path(res.manifest).read_text())
    items = {Path(i['source']).name: i for i in manifest['items']}
    c1 = items['C1.jpg']
    assert c1['metadata_verified'] is True
    assert c1['location_inferred']['inferred'] is True and c1['location_inferred']['name'] == 'P2.jpg'
    p2 = conn.execute("SELECT id FROM assets WHERE filename = 'P2.jpg'").fetchone()[0]
    assert c1['location_inferred']['asset_id'] == p2
    assert 'location_inferred' not in items['C2.jpg'] and 'location_inferred' not in items['P1.jpg']

    copies = {Path(i['source']).name: i['dest'] for i in manifest['items']}
    tags = _read(copies.values(), '-EXIF:GPSLatitude', '-EXIF:GPSLatitudeRef', '-EXIF:GPSLongitude',
                 '-XMP-dc:Subject', '-IPTC:Keywords', '-XMP-photoshop:City', '-EXIF:DateTimeOriginal')
    t1 = tags[Path(copies['C1.jpg']).name]
    assert abs(t1['GPSLatitude'] - 43.7708) < 1e-6 and t1['GPSLatitudeRef'] == 'N'
    assert abs(t1['GPSLongitude'] - 11.2509) < 1e-6
    assert t1['City'] == 'Bigtown' and t1['DateTimeOriginal'] == '2026:10:24 10:03:00'
    assert 'Toskana 2026' in t1['Subject'] and 'Toskana 2026' in t1['Keywords']
    assert 'GPSLatitude' not in tags[Path(copies['C2.jpg']).name]
    assert tags[Path(copies['C4.jpg']).name].get('GPSLatitude') in (0, None)   # its own 0,0 left alone

    if HAS_FFMPEG:
        v = items['V1.mp4']
        assert v['metadata_verified'] is True
        vt = _read([copies['V1.mp4']], '-QuickTime:CreateDate', '-Keys:CreationDate', '-Track1:TrackCreateDate',
                   '-Track1:MediaCreateDate')[Path(copies['V1.mp4']).name]
        assert vt['CreateDate'] == '2026:10:24 08:10:00'
        assert vt['TrackCreateDate'] == vt['MediaCreateDate'] == '2026:10:24 08:10:00'
        assert str(vt['CreationDate']).startswith('2026:10:24 ')
        assert res.metadata['video_dates'] == 1


@pytest.mark.skipif(not HAS_EXIFTOOL, reason='ExifTool not installed')
def test_writer_never_replaces_a_location_the_copy_already_has(tmp_path):
    job = tmp_path / 'job'
    make_photo(job / 'has_gps.jpg', seed=5, gps_utc='2026:10:24 08:00:00')     # writes N 43.075 E 11.68
    src = tmp_path / 'src'
    src.mkdir()
    items = [{'dest': str(job / 'has_gps.jpg'),
              'meta': {'gps': {'lat': 10.0, 'lon': 10.0}, 'location_from': {'asset_id': 1},
                       'city': 'Elsewhere', 'keywords': ['Album']}}]
    res = write_into_copies(str(job), items, [str(src)])
    assert res['failed'] == 0 and res['location_filled'] == 0
    assert items[0]['location_skipped'] == 'the copy already has a location'
    assert 'gps' not in items[0]['metadata_written'] and 'city' not in items[0]['metadata_written']
    t = _read([job / 'has_gps.jpg'], '-EXIF:GPSLatitude', '-XMP-dc:Subject', '-XMP-photoshop:City')['has_gps.jpg']
    assert abs(t['GPSLatitude'] - 43.075) < 1e-3 and 'City' not in t
    assert t['Subject'] in ('Album', ['Album'])


@pytest.mark.skipif(not HAS_EXIFTOOL, reason='ExifTool not installed')
def test_writer_records_why_a_video_was_not_changed(tmp_path):
    job = tmp_path / 'job'
    job.mkdir()
    (job / 'clip.MTS').write_bytes(b'not really a video')
    (job / 'broken.mp4').write_bytes(b'not really a video either')
    meta = {'video_utc': '2026:10:24 08:10:00', 'video_local': '2026:10:24 10:10:00+02:00'}
    items = [{'dest': str(job / 'clip.MTS'), 'meta': dict(meta)}, {'dest': str(job / 'broken.mp4'), 'meta': dict(meta)}]
    before = snapshot(job)
    res = write_into_copies(str(job), items, [str(tmp_path / 'src')])
    assert res['skipped'] == 2 and res['failed'] == 0 and res['written'] == 0
    assert 'cannot write' in items[0]['metadata_skipped'] and 'could not write' in items[1]['metadata_skipped']
    assert snapshot(job) == before


@pytest.mark.skipif(not HAS_EXIFTOOL, reason='ExifTool not installed')
def test_writer_refuses_videos_outside_the_export(tmp_path):
    src = tmp_path / 'src'
    src.mkdir()
    (src / 'orig.mp4').write_bytes(b'x')
    job = tmp_path / 'out' / 'job'
    job.mkdir(parents=True)
    before = snapshot(src)
    items = [{'dest': str(src / 'orig.mp4'), 'meta': {'video_utc': '2026:10:24 08:10:00'}}]
    res = write_into_copies(str(job), items, [str(src)])
    assert res['failed'] == 1 and 'refused' in items[0]['metadata_error']
    assert snapshot(src) == before
