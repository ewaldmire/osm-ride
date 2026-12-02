"""A route's real in-world (x, y_altitude, z) path, keyed by distance along it.

Unlike a GPS lat/lon trace, this needs no world-transform at all: the samples come straight
from a zoffline "ghost" recording (zwift-offline's own per-ride replay file, which stores the
full raw PlayerState stream - see data/seafoam_xyz_route.json's own provenance note) of an
actual completed ride, so the x/y_altitude/z values are already in the same native coordinate
space the live UDP protocol itself uses. That makes this route directly usable both to draw a
3D path and to drive a live PlayerState.
"""

from __future__ import annotations

import bisect
import json
from pathlib import Path

_DEFAULT_SEAFOAM_PATH = Path(__file__).parent / "data" / "seafoam_xyz_route.json"


def _nonuniform_catmull_rom(p0, p1, p2, p3, t0, t1, t2, t3, t):
    """Barry-Goldman non-uniform Catmull-Rom, parameterized by the REAL recorded distance at
    each point (t0..t3), not by uniform index spacing. This is what actually avoids the
    overshoot a uniform/index-parameterized Catmull-Rom produces on unevenly-spaced real-world
    GPS-derived points (confirmed: that overshoot made bots visibly swing into open water across
    much of the route, worse than plain linear interpolation's single known bad spot) - using
    the true chord distances as knots keeps the curve from overcorrecting through tightly spaced
    points the way a naive implementation does."""
    a1 = p0 * (t1 - t) / (t1 - t0) + p1 * (t - t0) / (t1 - t0)
    a2 = p1 * (t2 - t) / (t2 - t1) + p2 * (t - t1) / (t2 - t1)
    a3 = p2 * (t3 - t) / (t3 - t2) + p3 * (t - t2) / (t3 - t2)
    b1 = a1 * (t2 - t) / (t2 - t0) + a2 * (t - t0) / (t2 - t0)
    b2 = a2 * (t3 - t) / (t3 - t1) + a3 * (t - t1) / (t3 - t1)
    return b1 * (t2 - t) / (t2 - t1) + b2 * (t - t1) / (t2 - t1)


class XyzRoute:
    def __init__(self, json_path: str | Path = _DEFAULT_SEAFOAM_PATH) -> None:
        with open(json_path) as f:
            data = json.load(f)
        # Either a bare list of samples (older files) or {"route_id", "lap_segment_id",
        # "samples"} as written by tools/export_ghost_route.py / ride3d's importer.
        if isinstance(data, dict):
            samples = data["samples"]
            self.route_id = data.get("route_id")
            self.lap_segment_id = data.get("lap_segment_id")
        else:
            samples = data
            self.route_id = None
            self.lap_segment_id = None
        points = []
        road = []
        last_d = -1
        for s in samples:
            d = s["distance"]
            if d <= last_d:
                continue  # skip non-monotonic jitter, bisect needs strictly increasing keys
            points.append((d, s["x"], s["y_altitude"], s["z"], s.get("roadPosition", 0)))
            road.append((s.get("roadTime"), s.get("roadPosition"), s.get("f19"), s.get("aux3"),
                         s.get("heading", 0)))
            last_d = d
        if not points:
            raise ValueError(f"{json_path} has no usable samples")
        self.distances = [p[0] for p in points]
        self.points = points
        self.road = road
        self.has_road_fields = all(r[0] is not None for r in road)
        self.total_distance = self.distances[-1]

    def road_state_at(self, distance_m: float) -> tuple[int, int, int, int, int]:
        """(roadTime, roadPosition, f19, aux3, heading) from the real recording at this distance.

        roadTime is the rider's position along Zwift's road (road 201 is a closed loop; in this
        recording it DECREASES as the rider goes forward and wraps from ~0 back to ~1,000,000
        once per lap), so it's interpolated between neighbouring samples except across that
        wrap, where the nearer sample is used. f19/aux3 carry flags (direction bit, road id)
        that can change along the lap, so they come from the nearer sample."""
        n = len(self.points)
        d = distance_m % self.total_distance
        i = bisect.bisect_left(self.distances, d)
        i = min(max(i, 1), n - 1)
        d1, d2 = self.distances[i - 1], self.distances[i]
        t = 0.0 if d2 == d1 else (d - d1) / (d2 - d1)
        a, b = self.road[i - 1], self.road[i]
        near = a if t < 0.5 else b
        if abs(b[0] - a[0]) < 100_000:
            road_time = round(a[0] + (b[0] - a[0]) * t)
        else:
            road_time = near[0]
        road_pos = round(a[1] + (b[1] - a[1]) * t)
        heading = round(a[4] + (b[4] - a[4]) * t) if abs(b[4] - a[4]) < 3_000_000 else near[4]
        return road_time, road_pos, near[2], near[3], heading

    def at(self, distance_m: float) -> tuple[float, float, float]:
        """Returns (x, y_altitude, z) for a given distance along the route, via a non-uniform
        (chord/distance-parameterized) Catmull-Rom spline through the four nearest recorded
        points. Distances beyond the recorded trace wrap around (loop the route).

        History: plain linear interpolation cut across the inside of sharp bends (confirmed
        live - a bot landed in open water). A first spline attempt used UNIFORM Catmull-Rom
        (index-based parameterization) and made things worse - it overshot outside the chord on
        these unevenly-spaced real-world points, causing visible oscillation across much of the
        route, confirmed via rapid-fire screenshots. This version parameterizes by the actual
        recorded distance at each point instead of by index, which is the real fix for that
        overshoot (a well-known failure mode of uniform Catmull-Rom on uneven data)."""
        x, y, z, _rp = self._at_full(distance_m)
        return x, y, z

    def road_position_at(self, distance_m: float) -> int:
        """Returns the real recorded roadPosition for a given distance - a field that does NOT
        move cleanly with distance (confirmed against the real ghost recording: it stays in a
        narrow ~9.5-9.8M band for this whole 12km route, not proportional to distance at all),
        so it has to be looked up/interpolated from the real recording like x/y/z, not computed.
        We'd never set this before - it defaulted to 0 for every tick regardless of position,
        which may be why riders always rendered in the same spot on the in-game minimap (as
        opposed to the 3D world view, which uses raw x/z directly and did move correctly)."""
        _x, _y, _z, rp = self._at_full(distance_m)
        return rp

    def _at_full(self, distance_m: float) -> tuple[float, float, float, int]:
        n = len(self.points)
        d = distance_m % self.total_distance
        i = bisect.bisect_left(self.distances, d)
        if i == 0:
            i = 1
        elif i >= n:
            i = n - 1

        d1, x1, y1, z1, rp1 = self.points[i - 1]
        d2, x2, y2, z2, rp2 = self.points[i]
        if d2 == d1:
            return x1, y1, z1, rp1

        # Neighbors, with their knot distances adjusted by +/- total_distance across the wrap
        # seam so t0 < t1 < t2 < t3 stays strictly increasing for the formula below.
        d0, x0, y0, z0, rp0 = self.points[(i - 2) % n]
        if i - 2 < 0:
            d0 -= self.total_distance
        d3, x3, y3, z3, rp3 = self.points[(i + 1) % n]
        if i + 1 >= n:
            d3 += self.total_distance

        # Degenerate knot spans happen right at the loop's seam: total_distance is defined as
        # the LAST point's own recorded distance, so that point and the wrapped-around "point
        # before index 0" land on the exact same parameter value (both 0) - a divide-by-zero for
        # the spline. Falls back to plain linear interpolation for just this narrow edge case.
        if d1 == d0 or d3 == d2:
            t = (d - d1) / (d2 - d1) if d2 != d1 else 0.0
            x = x1 + (x2 - x1) * t
            y = y1 + (y2 - y1) * t
            z = z1 + (z2 - z1) * t
            rp = int(rp1 + (rp2 - rp1) * t)
            return x, y, z, rp

        x = _nonuniform_catmull_rom(x0, x1, x2, x3, d0, d1, d2, d3, d)
        y = _nonuniform_catmull_rom(y0, y1, y2, y3, d0, d1, d2, d3, d)
        z = _nonuniform_catmull_rom(z0, z1, z2, z3, d0, d1, d2, d3, d)
        rp = int(_nonuniform_catmull_rom(rp0, rp1, rp2, rp3, d0, d1, d2, d3, d))
        return x, y, z, rp

    def all_points(self) -> list[tuple[float, float, float]]:
        """The raw (x, y_altitude, z) points, in order - for drawing the full path mesh
        once rather than sampling it point by point."""
        return [(x, y, z) for _d, x, y, z, _rp in self.points]


class WorldRoute:
    """A ride3d world's route (ride3d/worlds/<name>/route.json: points in metres, 1 m apart)
    presented with the same interface RideDriver uses for XyzRoute. Positions go to zoffline
    in centimetres of the world's own local frame, so a Godot client on the same world maps
    them straight back. No real-Zwift road fields: these worlds don't exist in Zwift."""

    has_road_fields = False

    def __init__(self, json_path: str | Path) -> None:
        data = json.loads(Path(json_path).read_text())
        self.points = data["points"]
        self.total_distance = float(data["lap_length"])

    def at(self, distance_m: float) -> tuple[float, float, float]:
        n = len(self.points)
        d = distance_m % self.total_distance
        i = int(d) % n
        t = d - int(d)
        a, b = self.points[i], self.points[(i + 1) % n]
        return tuple((a[k] + (b[k] - a[k]) * t) * 100.0 for k in range(3))

    def road_position_at(self, distance_m: float) -> int:
        return 0

    def road_state_at(self, distance_m: float):
        raise NotImplementedError
