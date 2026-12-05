"""M15 speed: one decode per photo, one worker pool per analysis, fewer helper launches, subject sharpness from
integral images. The decisions stay those of the separate passes (tests/test_m13_scale.py compares the per-day and
the all-at-once pipelines on the same photos); these tests pin the pieces."""
import numpy as np
from PIL import Image

from app.ai.throttle import Throttle, throttled_map
from app.duplicates import visual
from app.quality import faces, pixels, scoring, subject
from conftest import make_photo, textured_scene


def _sharpness_loop(g):
    """The pre-M15 tile loop, kept here as the reference."""
    import cv2
    gf = g.astype(np.float32)
    lap = cv2.Laplacian(gf, cv2.CV_32F, ksize=3)
    H, W = gf.shape
    T = subject.TILE
    scores = []
    for y in range(0, max(1, H - T // 2), T):
        for x in range(0, max(1, W - T // 2), T):
            tg = gf[y:y + T, x:x + T]
            if tg.size < 64:
                continue
            v = float(tg.var())
            if v < subject.MIN_TILE_STD ** 2:
                continue
            scores.append(float(lap[y:y + T, x:x + T].var()) / v)
    return float(np.percentile(scores, subject.TILE_PCT)) if scores else None


def test_subject_sharpness_equals_the_tile_loop(tmp_path):
    rng = np.random.default_rng(3)
    path = textured_scene(tmp_path / 'scene.jpg', seed=5)
    g = np.asarray(Image.open(path).convert('L'))
    cases = [g, g[:333, :517], rng.integers(0, 255, (100, 130)).astype(np.uint8),
             rng.integers(0, 255, (37, 90)).astype(np.uint8), np.full((300, 300), 128, np.uint8)]
    for c in cases:
        a, b = subject.sharpness(c), _sharpness_loop(c)
        assert (a is None and b is None) or abs(a - b) <= 1e-4 * max(1.0, abs(b))


def test_decode_work_keeps_enough_pixels_and_never_enlarges(tmp_path):
    big = make_photo(tmp_path / 'big.jpg', seed=1, size=(5000, 3000))
    small = make_photo(tmp_path / 'small.jpg', seed=2, size=(800, 600))
    bgr, full = pixels.decode_work(str(big))
    assert full == 5000 and max(bgr.shape[:2]) == pixels.WORK_LONG     # 1/2 decode (2500), then 2048
    bgr, full = pixels.decode_work(str(small))
    assert full == 800 and bgr.shape[:2] == (600, 800)
    q, _ = pixels.quality_pixels(bgr, full)
    assert max(q.shape[:2]) == 400                                      # what the half-size decode gave before
    assert pixels.decode_work(str(tmp_path / 'missing.jpg'))[0] is None


def test_one_decode_gives_the_same_measures_as_the_separate_passes(tmp_path):
    path = str(textured_scene(tmp_path / 'scene.jpg', seed=7))
    box = [0.3, 0.3, 0.3, 0.3]
    res = pixels.analyze_photo({'path': path, 'need': ['features', 'quality', 'subject', 'orb'],
                                'kind': 'salient', 'boxes': [box], 'faces': []})
    sig_old, sharp_old = visual.signature_and_sharpness(path)
    diff = int(np.count_nonzero(visual.unpack(res['features'][0]) != visual.unpack(sig_old)))
    assert diff <= 6                                                    # of 192 bits
    assert abs(res['features'][1] - sharp_old) <= 0.15 * sharp_old
    q_old = scoring.analyze_file(path)
    for k in ('composition', 'technical', 'color'):
        assert abs(res['quality']['scores'][k] - q_old['scores'][k]) <= 5
    s_old = subject.analyze_path(path, 'salient', [box], [])
    assert abs(res['subject']['whole'] - s_old['whole']) <= 0.05 * s_old['whole']
    pts, des = res['orb']
    assert des is not None and len(des) > 50


def test_shared_pool_is_reused_and_closed():
    assert not scoring.shared_pool_active()
    with scoring.shared_pool():
        a = scoring.process_pool(2)
        b = scoring.process_pool(2)
        assert a is b and getattr(a, 'keep_open', False)
        out = [r for _, r in throttled_map(abs, [-1, -2, -3], Throttle(share=100), 2, scoring.process_pool)]
        assert out == [1, 2, 3]
        assert scoring.process_pool(2) is a                             # throttled_map left it open
    assert not scoring.shared_pool_active()


def test_helper_calls_are_fewer_but_still_spread_over_workers():
    assert faces.chunk_size(10) == faces.MIN_BATCH                      # a small day: one call per worker
    assert faces.chunk_size(60) == 20
    assert faces.chunk_size(3000) == faces.MAX_BATCH
    assert -(-3000 // faces.chunk_size(3000)) <= 3000 // 12 // 3        # at least 3x fewer launches than before
