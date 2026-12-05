"""Borrow a location for photos without GPS from the album's GPS photos taken at the same time (M15).

Typical case: the camera has no GPS, the phone in the pocket has. After the clock correction both clocks
agree, so a camera photo taken 3 minutes after a phone photo was taken at (nearly) the same spot.

Rule (deliberately strict; a missing location is better than a wrong one):
  - only GPS photos within +-WINDOW_S of the photo count (corrected times, edge inclusive);
  - (0, 0) is "no GPS written as zeros" and never counts;
  - all of those GPS photos must lie within AGREE_KM of their median position, otherwise nothing is filled
    (the owner was moving, or two people were in different places);
  - the location written is the one of the GPS photo nearest in time (ties: the earlier one, then the lower id);
  - a photo whose own time zone is unknown is not filled: its time cannot be compared with the phone's.
Pure functions only: no database, no files. export_plan.py feeds them and records the result per item.
"""
from __future__ import annotations

import bisect
import math
from statistics import median

WINDOW_S = 15 * 60          # how far apart in time (after clock correction) a GPS photo may be
AGREE_KM = 1.0              # every GPS photo in the window must be this close to their median position


def has_gps(lat, lon) -> bool:
    if lat is None or lon is None:
        return False
    try:
        lat, lon = float(lat), float(lon)
    except (TypeError, ValueError):
        return False
    if math.isnan(lat) or math.isnan(lon):
        return False
    if abs(lat) < 1e-6 and abs(lon) < 1e-6:
        return False                                    # 0,0 = missing GPS written as zeros
    return -90.0 <= lat <= 90.0 and -180.0 <= lon <= 180.0


def km(lat1, lon1, lat2, lon2) -> float:
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp, dl = p2 - p1, math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * 6371.0088 * math.asin(min(1.0, math.sqrt(a)))


class Donors:
    """The album's GPS photos, sorted by corrected time. donors: iterable of dicts with id, t, lat, lon."""

    def __init__(self, donors):
        rows = [d for d in donors if d.get('t') is not None and has_gps(d.get('lat'), d.get('lon'))]
        rows.sort(key=lambda d: (d['t'], d['id']))
        self.rows = rows
        self.times = [d['t'] for d in rows]

    def __len__(self):
        return len(self.rows)

    def infer(self, t, window_s: float = WINDOW_S, radius_km: float = AGREE_KM) -> dict:
        """{'ok': True, 'lat', 'lon', 'from_id', 'gap_s', 'nearby', 'spread_km'} or {'ok': False, 'reason'}.
        reason: no_time | no_gps_nearby | gps_disagrees."""
        if t is None:
            return {'ok': False, 'reason': 'no_time'}
        lo = bisect.bisect_left(self.times, t - window_s)
        hi = bisect.bisect_right(self.times, t + window_s)
        near = self.rows[lo:hi]
        if not near:
            return {'ok': False, 'reason': 'no_gps_nearby'}
        mlat = median(d['lat'] for d in near)
        mlon = median(d['lon'] for d in near)
        spread = max(km(mlat, mlon, d['lat'], d['lon']) for d in near)
        if spread > radius_km:
            return {'ok': False, 'reason': 'gps_disagrees', 'nearby': len(near), 'spread_km': round(spread, 3)}
        best = min(near, key=lambda d: (abs(d['t'] - t), d['t'], d['id']))
        return {'ok': True, 'lat': float(best['lat']), 'lon': float(best['lon']), 'from_id': best['id'],
                'gap_s': round(abs(best['t'] - t)), 'nearby': len(near), 'spread_km': round(spread, 3)}


def infer_location(t, donors, window_s: float = WINDOW_S, radius_km: float = AGREE_KM) -> dict:
    """One photo; see Donors.infer. Build Donors once when filling many photos."""
    d = donors if isinstance(donors, Donors) else Donors(donors)
    return d.infer(t, window_s, radius_km)
