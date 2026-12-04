"""One decode per photo (M15 speed): visual signature, focus and ranking scores, subject sharpness and ORB
keypoints all come from the same pixels.

Before, a photo was decoded four or five times on its way through a day (signature 512 px, ORB 800 px in the
main process, focus and ranking 1024 px and subject sharpness 2048 px in worker processes, faces in the helper).
On large camera JPEGs the decode, not the measuring, is most of the work: entropy decoding costs the same at any
scale, so a 24-33 MP file costs 100-200 ms per decode on one core whatever size is asked for.

`decode_work` decodes once at the largest JPEG reduction (1/2, 1/4, 1/8) that still leaves the long side at or
above WORK_LONG (2048, the subject sharpness size), so every measure gets at least the pixels it had before; smaller
images are never enlarged. Each measure then takes its own size from those pixels with the same resampling as
before. The numbers differ from the old separate decodes only by the resampling path (tests pin the decisions).
"""
from __future__ import annotations

import os
from typing import Optional

import cv2
import numpy as np
from PIL import Image

WORK_LONG = 2048
QUALITY_LONG = 1024          # photo_ranking_v3 AdvancedPhotoAnalyzer work size
SIG_LONG = 512               # visual signature (app/duplicates/visual.py)
ORB_LONG = 800               # ORB scene matching (app/duplicates/visual.py)
_JPEG = {'.jpg', '.jpeg', '.jpe', '.jfif'}
_HEIF = {'.heic', '.heif', '.hif'}
_REDUCED = {2: cv2.IMREAD_REDUCED_COLOR_2, 4: cv2.IMREAD_REDUCED_COLOR_4, 8: cv2.IMREAD_REDUCED_COLOR_8}


def _area(img: np.ndarray, long_side: int) -> np.ndarray:
    h, w = img.shape[:2]
    if max(h, w) <= long_side:
        return img
    s = long_side / max(h, w)
    return cv2.resize(img, (max(1, int(round(w * s))), max(1, int(round(h * s)))), interpolation=cv2.INTER_AREA)


def decode_work(path: str) -> tuple[Optional[np.ndarray], int]:
    """(BGR with EXIF orientation applied and long side <= WORK_LONG, long side of the file) or (None, 0)."""
    ext = os.path.splitext(path)[1].lower()
    bgr, full = None, 0
    if ext in _JPEG:
        try:
            with Image.open(path) as im:           # header only
                full = max(im.size)
        except Exception:
            full = 0
        factor = 1
        for f in (8, 4, 2):
            if full and full / f >= WORK_LONG:
                factor = f
                break
        bgr = cv2.imread(path, _REDUCED[factor]) if factor > 1 else cv2.imread(path, cv2.IMREAD_COLOR)
    elif ext in _HEIF:
        bgr, full = _decode_heif(path)
    if bgr is None:
        from raw_loader import imread_bgr          # PNG, TIFF, HEIC, RAW (embedded preview), or a JPEG cv2 refused
        bgr = imread_bgr(path, reduced=False)
        if bgr is None:
            return None, 0
        full = max(bgr.shape[:2])
    if not full:
        full = max(bgr.shape[:2])
    return _area(bgr, WORK_LONG), full


def _decode_heif(path: str):
    """HEIC/HEIF through pillow-heif (no reduced decode exists), reduced to WORK_LONG with a box filter before the
    colour conversion, which then works on a quarter of the pixels. Orientation as raw_loader (pillow-heif's)."""
    try:
        with Image.open(path) as im:
            full = max(im.size)
            im = im.convert('RGB') if im.mode not in ('RGB', 'L') else im
            if full > WORK_LONG:
                im = im.resize(_fit(im.size, WORK_LONG), Image.Resampling.BOX)
            return cv2.cvtColor(np.asarray(im.convert('RGB')), cv2.COLOR_RGB2BGR), full
    except Exception:
        return None, 0


def _fit(size, long_side):
    w, h = size
    s = long_side / max(w, h)
    return max(1, int(round(w * s))), max(1, int(round(h * s)))


def quality_pixels(bgr: np.ndarray, full: int) -> tuple[np.ndarray, np.ndarray]:
    """The pixels AdvancedPhotoAnalyzer._load gave: a half-size decode, then at most QUALITY_LONG."""
    target = min(QUALITY_LONG, max(1, full // 2))
    small = _area(bgr, target)
    return small, cv2.cvtColor(small, cv2.COLOR_BGR2GRAY)


def _pil_small(gray: np.ndarray, long_side: int) -> Image.Image:
    im = Image.fromarray(gray)
    im.thumbnail((long_side, long_side), Image.Resampling.BILINEAR)
    return im


def signature(gray: np.ndarray) -> tuple[bytes, float]:
    from app.duplicates.visual import signature_from_image
    return signature_from_image(_pil_small(gray, SIG_LONG))


def orb(gray: np.ndarray):
    from app.duplicates.visual import orb_from_array
    return orb_from_array(np.asarray(_pil_small(gray, ORB_LONG)))


def analyze_photo(job: dict) -> Optional[dict]:
    """job: path, need (subset of features, quality, subject, orb), and for subject: kind, boxes, faces.
    One decode, then every measure asked for. None when the file cannot be decoded."""
    try:
        import multiprocessing
        if multiprocessing.parent_process() is not None:
            cv2.setNumThreads(1)                  # in a pool worker: the pool is the parallelism
        bgr, full = decode_work(job['path'])
        if bgr is None:
            return None
        gray = cv2.cvtColor(bgr, cv2.COLOR_BGR2GRAY)
        need = set(job.get('need') or ())
        out: dict = {}
        if 'features' in need:
            out['features'] = signature(gray)
        if 'quality' in need:
            from app.quality.scoring import analyze_arrays
            out['quality'] = analyze_arrays(*quality_pixels(bgr, full))
        if 'subject' in need:
            from app.quality.subject import measure
            out['subject'] = measure(gray, job['kind'], job['boxes'], job.get('faces'))
        if 'orb' in need:
            out['orb'] = orb(gray)
        return out
    except Exception:
        return None


def compute_pixels(conn, progress=None, cancelled=lambda: False, shas: Optional[set] = None,
                   prime_orb: bool = False) -> dict:
    """Every measure a photo still lacks (visual signature, focus and ranking, subject sharpness once the helper
    has measured it), from one decode per photo in the worker pool, at the owner's share. `prime_orb`: also the
    ORB keypoints for the day's moments (`visual.PRIMED`), so matching does not decode the photo again."""
    import json
    from app.ai.throttle import Throttle, throttled_map
    from app.collections import now_iso
    from app.duplicates import visual
    from app.quality import scoring, subject
    rows = conn.execute(
        "SELECT a.sha256, MIN(s.path || '/' || a.rel_path) AS path FROM assets a JOIN sources s ON s.id = a.source_id "
        "WHERE a.status = 'present' AND a.kind = 'image' AND a.sha256 != '' GROUP BY a.sha256 "
        'ORDER BY MIN(a.id)').fetchall()
    if shas is not None:
        rows = [r for r in rows if r['sha256'] in shas]
    out = {'features_computed': 0, 'quality': {'scored': 0, 'failed': 0}, 'subject': {'measured': 0}}
    if not rows:
        return out
    want = {r['sha256'] for r in rows}
    have_feat = {r[0] for r in conn.execute('SELECT sha256 FROM visual_features')} & want
    have_q = {r[0] for r in conn.execute('SELECT sha256 FROM quality')} & want
    subj = {}
    for r in conn.execute('SELECT sha256, faces_json, vision_json FROM faces '
                          'WHERE sha256 NOT IN (SELECT sha256 FROM subject_focus)'):
        if r['sha256'] in want:
            faces = json.loads(r['faces_json'] or '[]')
            kind, boxes = subject.subject_boxes(faces, json.loads(r['vision_json'] or '{}').get('salient'))
            subj[r['sha256']] = (kind, boxes, faces)
    jobs = []
    for r in rows:
        need = []
        if r['sha256'] not in have_feat:
            need.append('features')
        if r['sha256'] not in have_q:
            need.append('quality')
        if r['sha256'] in subj:
            need.append('subject')
        if not need:
            continue                              # nothing to measure: matching decodes lazily if it must
        if prime_orb:
            need.append('orb')
        job = {'sha256': r['sha256'], 'path': r['path'], 'need': need}
        if r['sha256'] in subj:
            job['kind'], job['boxes'], job['faces'] = subj[r['sha256']]
        jobs.append(job)
    if not jobs:
        return out
    throttle = Throttle(cancelled, status=(lambda m: progress(m, 0, 0)) if progress else None)
    if progress:
        progress('Focus and ranking scores', 0, len(jobs))
    shared = scoring.shared_pool_active()
    parallel = scoring.WORKERS > 1 and len(jobs) >= (2 if shared else scoring.PARALLEL_FROM)
    results = throttled_map(analyze_photo, jobs, throttle, scoring.WORKERS if parallel else 1,
                            scoring.process_pool if parallel else None, chunksize=2)
    for i, (job, res) in enumerate(results):
        if progress:
            progress('Focus and ranking scores', i + 1, len(jobs))
        if res is None:
            if 'quality' in job['need']:
                out['quality']['failed'] += 1
            continue
        sha = job['sha256']
        with conn:
            if 'features' in res:
                sig, sharp = res['features']
                conn.execute('INSERT OR REPLACE INTO visual_features (sha256, sig, sharpness, computed_at) '
                             'VALUES (?, ?, ?, ?)', (sha, sig, sharp, now_iso()))
                out['features_computed'] += 1
            if 'quality' in res:
                q = res['quality']
                conn.execute('INSERT OR REPLACE INTO quality (sha256, region_sharpness, quick_quality, scores_json, '
                             'computed_at) VALUES (?, ?, ?, ?, ?)',
                             (sha, q['region_sharpness'], q['quick_quality'], json.dumps(q['scores']), now_iso()))
                out['quality']['scored'] += 1
        if 'subject' in res:
            subject.store(conn, sha, res['subject'])
            out['subject']['measured'] += 1
        if 'orb' in res:
            visual.PRIMED[job['path']] = res['orb']
    return out


def _orb_job(path: str):
    """ORB keypoints exactly as `visual.orb_features` makes them (same 800 px decode), in a pool worker."""
    try:
        import multiprocessing
        if multiprocessing.parent_process() is not None:
            cv2.setNumThreads(1)
        from app.duplicates import visual
        im = visual._open(path, ORB_LONG, 'L')
        return None if im is None else visual.orb_from_array(np.asarray(im))
    except Exception:
        return None


def prefetch_orb(paths, cancelled=lambda: False, progress=None) -> int:
    """ORB keypoints of many photos at once in the worker pool, at the owner's share (M15: clock matching
    decoded every candidate photo one after another in the engine process). Into `visual.PRIMED`."""
    from app.ai.throttle import Throttle, throttled_map
    from app.duplicates import visual
    from app.quality import scoring
    todo = [p for p in dict.fromkeys(paths) if p not in visual.PRIMED]
    if len(todo) < scoring.PARALLEL_FROM or scoring.WORKERS < 2:
        return 0                                  # few photos: matching decodes them as it goes
    throttle = Throttle(cancelled, status=(lambda m: progress(m, 0, 0)) if progress else None)
    n = 0
    for i, (path, res) in enumerate(throttled_map(_orb_job, todo, throttle, scoring.WORKERS, scoring.process_pool,
                                                  chunksize=4)):
        if progress and i % 20 == 0:
            progress('Matching scenes between devices', i, len(todo))
        if res is not None:
            visual.PRIMED[path] = res
            n += 1
    return n
