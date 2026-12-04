"""M15 fix: a folder that gave 0 photos (owner 2026-11-26: "Toskana 2026" on the Mac) now says why, and one bad
folder or one bad batch no longer costs the photos of the others.

Root causes found in the importer: os.walk drops a folder it cannot list without a word (macOS privacy: Desktop,
Documents, Downloads, external and network volumes need the app's permission, and the ad-hoc signed app loses it on
every rebuild), so an unreadable folder looked exactly like an empty one; iCloud-only files (".x.jpg.icloud") were
skipped as hidden files; and a folder was saved in one transaction at its very end, so an error while reading it
(ExifTool timeout, a file gone) left it at 0 photos and stopped every folder after it."""
import json
import os

from app import collections as col
from app.importers import local_importer as li
from app.importers.local_importer import index_collection, index_source, new_read_report, walk_source
from app.source_chips import source_state
from conftest import make_photo


def _album(tmp_path, name, folders):
    slug = col.create(name)
    conn = col.open_db(slug)
    for f in folders:
        col.add_source(conn, str(f), f.name)
    return slug, conn


def _deny(monkeypatch, *denied):
    """Makes os.scandir fail on the given folders the way macOS privacy does (EPERM)."""
    real = os.scandir
    denied = {os.path.realpath(str(d)) for d in denied}

    def scandir(path='.'):
        if os.path.realpath(os.fspath(path)) in denied:
            raise PermissionError(1, 'Operation not permitted', os.fspath(path))
        return real(path)
    monkeypatch.setattr(os, 'scandir', scandir)


def _state(conn, sid):
    row = dict(conn.execute("SELECT s.*, (SELECT COUNT(*) FROM assets a WHERE a.source_id = s.id "
                            "AND a.status = 'present') AS assets FROM sources s WHERE s.id = ?", (sid,)).fetchone())
    return source_state(row, 0, True, None)


def test_a_folder_the_app_may_not_read_says_so_and_the_others_are_read(tmp_path, monkeypatch):
    a, b = tmp_path / 'Ceremony', tmp_path / 'Toskana 2026'
    make_photo(a / 'A1.jpg', seed=1)
    make_photo(b / 'B1.jpg', seed=2)
    slug, conn = _album(tmp_path, 'NoAccess', [a, b])
    _deny(monkeypatch, b)
    res = index_collection(conn)
    ids = {r['path']: r['id'] for r in conn.execute('SELECT id, path FROM sources')}
    assert _state(conn, ids[str(a.resolve())])['state'] == 'read'
    st = _state(conn, ids[str(b.resolve())])
    assert st['state'] == 'failed' and st['reason'] == 'no_access'
    assert any(v.get('problem', {}).get('reason') == 'no_access' for v in res['sources'].values())


def test_an_unreadable_subfolder_is_reported_but_the_rest_is_read(tmp_path, monkeypatch):
    root = tmp_path / 'Trip'
    make_photo(root / 'day1' / 'A.jpg', seed=3)
    make_photo(root / 'day2' / 'B.jpg', seed=4)
    _deny(monkeypatch, root / 'day2')
    report = new_read_report()
    files = [rel for _, rel in walk_source(str(root), report)]
    assert files == [os.path.join('day1', 'A.jpg')]
    assert [u['path'] for u in report['unreadable']] == ['day2']


def test_icloud_only_folder_says_so(tmp_path):
    root = tmp_path / 'Toskana 2026'
    root.mkdir()
    for n in ('IMG_1.HEIC', 'IMG_2.JPG', 'IMG_3.MOV'):
        (root / f'.{n}.icloud').write_bytes(b'bplist00')
    slug, conn = _album(tmp_path, 'Cloud', [root])
    index_collection(conn)
    st = _state(conn, conn.execute('SELECT id FROM sources').fetchone()[0])
    assert st == {'state': 'failed', 'done': 0, 'total': 0, 'reason': 'icloud_only', 'count': 3}


def test_folder_of_unsupported_files_names_the_types(tmp_path):
    root = tmp_path / 'Exports'
    root.mkdir()
    for n in ('a.gif', 'b.gif', 'c.psd', 'notes.txt'):
        (root / n).write_bytes(b'x')
    slug, conn = _album(tmp_path, 'Types', [root])
    index_collection(conn)
    st = _state(conn, conn.execute('SELECT id FROM sources').fetchone()[0])
    assert st['state'] == 'failed' and st['reason'] == 'unsupported' and st['types'][0] == '.gif'


def test_really_empty_folder_stays_empty(tmp_path):
    root = tmp_path / 'Nothing'
    root.mkdir()
    slug, conn = _album(tmp_path, 'Empty', [root])
    index_collection(conn)
    assert _state(conn, conn.execute('SELECT id FROM sources').fetchone()[0])['state'] == 'empty'


def test_uppercase_heic_and_nested_folders_are_found(tmp_path):
    root = tmp_path / 'Toskana 2026'
    make_photo(root / 'Day 1' / 'IMG_0001.JPG', seed=5)
    (root / 'Day 2').mkdir()
    (root / 'Day 2' / 'IMG_0002.HEIC').write_bytes(b'\x00\x00\x00\x18ftypheic')
    rels = sorted(rel for _, rel in walk_source(str(root)))
    assert rels == [os.path.join('Day 1', 'IMG_0001.JPG'), os.path.join('Day 2', 'IMG_0002.HEIC')]


def test_photos_are_saved_as_they_are_read_and_a_metadata_failure_keeps_them(tmp_path, monkeypatch):
    root = tmp_path / 'Big'
    for i in range(5):
        make_photo(root / f'P{i}.jpg', seed=10 + i)
    slug, conn = _album(tmp_path, 'Chunks', [root])
    sid = conn.execute('SELECT id FROM sources').fetchone()[0]
    seen = []

    def progress(msg, i, n):
        seen.append(conn.execute('SELECT COUNT(*) FROM assets').fetchone()[0])
    calls = {'n': 0}
    real = li.read_metadata

    def flaky(paths):
        calls['n'] += 1
        if calls['n'] == 2:
            raise TimeoutError('exiftool did not answer')
        return real(paths)
    monkeypatch.setattr(li, 'read_metadata', flaky)
    stats = index_source(conn, sid, progress, chunk=2)
    assert stats['new'] == 5
    assert max(seen) >= 2 and min(seen) == 0          # photos appear during the folder, not only at its end
    rows = conn.execute('SELECT filename, make FROM assets ORDER BY filename').fetchall()
    assert len(rows) == 5
    assert [r['make'] for r in rows].count(None) == 2  # the failed batch is kept, without tags
    rj = json.loads(conn.execute('SELECT read_json FROM sources').fetchone()[0])
    assert rj['metadata_errors'] and rj['problem'] is None


def test_a_folder_that_fails_does_not_stop_the_next_one(tmp_path, monkeypatch):
    a, b = tmp_path / 'First', tmp_path / 'Second'
    make_photo(a / 'A.jpg', seed=20)
    make_photo(b / 'B.jpg', seed=21)
    slug, conn = _album(tmp_path, 'Robust', [a, b])
    real = li.index_source

    def boom(conn, source_id, *args, **kw):
        if source_id == 1:
            raise OSError(5, 'Input/output error')
        return real(conn, source_id, *args, **kw)
    monkeypatch.setattr(li, 'index_source', boom)
    index_collection(conn)
    n = {r['source_id']: r['n'] for r in conn.execute('SELECT source_id, COUNT(*) AS n FROM assets GROUP BY source_id')}
    assert n == {2: 1}
    st = _state(conn, 1)
    assert st['state'] == 'failed' and st['reason'] == 'failed' and 'Input/output' in st['detail']


def test_new_album_says_why_a_folder_has_no_photos(tmp_path, monkeypatch):
    from app.assistant import suggest
    ok, denied = tmp_path / 'Ok', tmp_path / 'Denied'
    make_photo(ok / 'A.jpg', seed=30)
    make_photo(denied / 'B.jpg', seed=31)
    _deny(monkeypatch, denied)
    out = suggest([str(ok), str(denied)])
    assert [f['path'] for f in out['folders']] == [str(ok.resolve())]
    assert out['rejected'] == [{'path': str(denied), 'problem': 'no access'}]
