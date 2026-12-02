#!/usr/bin/env python3.11
"""Precomputes the world data the Godot client loads at startup.

Inputs: data/ghost_seafoam.json - one lap of the real Seafoam Circuit recording, start line to start line (~3492m
loop, native zoffline units: centimetres, x/z horizontal, y_altitude vertical).

Outputs (all in metres, Godot axes, road centroid at the origin, sea level at y=0):
  data/route.json     - first lap, centripetal Catmull-Rom resampled to 1m, elevation smoothed,
                        plus a per-point bridge flag
  data/terrain.f32    - float32 heightmap, row-major [row=z][col=x]
  data/terrain.json   - heightmap origin/cell size/dimensions
  data/scatter.json   - tree/rock instances [x, y, z, yaw, scale, kind]

Everything visual here is procedurally generated - no Zwift assets involved. Only the road's
centreline and elevation come from a real recorded ride.

Terrain model: a smooth "valley floor" that follows the road's own elevation (Gaussian-weighted
average of nearby road heights), rolling hills that grow with distance from the road, a coast
that falls away into the sea (closer to the road where the road itself is low), and one lagoon
carved across the low coastal stretch so the road crosses it on a boardwalk.
"""
import json
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parent.parent
LAP_M = 3492.0   # Seafoam, start/finish line to line (lead-in removed by the importer)
CM = 0.01
WATER_MARGIN = 2.5     # the lowest point of the road sits this far above the sea
CELL = 4.0             # terrain grid spacing, metres
MARGIN = 700.0         # terrain extends this far past the route's bounding box
LAGOON_AT_M = 2600.0   # route distance of the lagoon crossing (low coastal stretch)
rng = np.random.default_rng(7)


def load_lap():
    samples = json.loads(GHOST.read_text())
    pts = [(s["x"] * CM, s["y_altitude"] * CM, s["z"] * CM) for s in samples if s["distance"] <= LAP_M]
    pts = np.array(pts, dtype=np.float64)
    if np.linalg.norm(pts[-1, [0, 2]] - pts[0, [0, 2]]) < 4.0:
        pts = pts[:-1]  # last sample is just the loop closing back onto the first
    return pts


def centripetal_catmull_rom_closed(p, per_seg=24):
    n = len(p)
    out = []
    for i in range(n):
        p0, p1, p2, p3 = p[(i - 1) % n], p[i], p[(i + 1) % n], p[(i + 2) % n]
        t0 = 0.0
        t1 = t0 + max(np.linalg.norm(p1 - p0), 1e-6) ** 0.5
        t2 = t1 + max(np.linalg.norm(p2 - p1), 1e-6) ** 0.5
        t3 = t2 + max(np.linalg.norm(p3 - p2), 1e-6) ** 0.5
        for t in np.linspace(t1, t2, per_seg, endpoint=False):
            a1 = (t1 - t) / (t1 - t0) * p0 + (t - t0) / (t1 - t0) * p1
            a2 = (t2 - t) / (t2 - t1) * p1 + (t - t1) / (t2 - t1) * p2
            a3 = (t3 - t) / (t3 - t2) * p2 + (t - t2) / (t3 - t2) * p3
            b1 = (t2 - t) / (t2 - t0) * a1 + (t - t0) / (t2 - t0) * a2
            b2 = (t3 - t) / (t3 - t1) * a2 + (t - t1) / (t3 - t1) * a3
            out.append((t2 - t) / (t2 - t1) * b1 + (t - t1) / (t2 - t1) * b2)
    return np.array(out)


def resample_closed(curve, step=1.0):
    closed = np.vstack([curve, curve[:1]])
    seg = np.linalg.norm(np.diff(closed[:, [0, 2]], axis=0), axis=1)
    s = np.concatenate([[0.0], np.cumsum(seg)])
    total = s[-1]
    q = np.arange(0.0, total, step)
    return np.stack([np.interp(q, s, closed[:, k]) for k in range(3)], axis=1), total


def smooth_closed(v, window):
    k = np.ones(window) / window
    padded = np.concatenate([v[-window:], v, v[:window]])
    return np.convolve(padded, k, mode="same")[window:-window]


def hash2(ix, iy, seed):
    return np.modf(np.sin(ix * 127.1 + iy * 311.7 + seed * 74.7) * 43758.5453)[0] % 1.0


def value_noise(x, y, scale, seed):
    gx, gy = x / scale, y / scale
    ix, iy = np.floor(gx), np.floor(gy)
    fx, fy = gx - ix, gy - iy
    ux, uy = fx * fx * (3 - 2 * fx), fy * fy * (3 - 2 * fy)
    a, b = hash2(ix, iy, seed), hash2(ix + 1, iy, seed)
    c, d = hash2(ix, iy + 1, seed), hash2(ix + 1, iy + 1, seed)
    return (a + (b - a) * ux) + ((c + (d - c) * ux) - (a + (b - a) * ux)) * uy


def fbm(x, y, scale, octaves, seed):
    total, amp, norm = 0.0, 1.0, 0.0
    for o in range(octaves):
        total = total + amp * value_noise(x, y, scale / (2 ** o), seed + o)
        norm += amp
        amp *= 0.5
    return total / norm  # 0..1


def smoothstep(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3 - 2 * t)


def road_fields(qx, qz, road, sigma=110.0, sigma_near=14.0, exclude=None):
    """For query points: distance to nearest road sample, that sample's index, a broad
    Gaussian-weighted road elevation, and a tight one (used to blend the road corridor smoothly
    where two road sections at different heights pass close to each other)."""
    dist = np.empty(len(qx))
    idx = np.empty(len(qx), dtype=np.int64)
    smooth_h = np.empty(len(qx))
    near_h = np.empty(len(qx))
    rx, rz, ry = road[:, 0].astype(np.float32), road[:, 2].astype(np.float32), road[:, 1].astype(np.float32)
    for lo in range(0, len(qx), 6000):
        cx = qx[lo:lo + 6000].astype(np.float32)[:, None]
        cz = qz[lo:lo + 6000].astype(np.float32)[:, None]
        d2 = (cx - rx[None, :]) ** 2 + (cz - rz[None, :]) ** 2
        i = d2.argmin(axis=1)
        idx[lo:lo + 6000] = i
        dist[lo:lo + 6000] = np.sqrt(d2[np.arange(len(i)), i])
        w = np.exp(-d2 / (2 * sigma * sigma)) + 1e-12
        smooth_h[lo:lo + 6000] = (w * ry[None, :]).sum(axis=1) / w.sum(axis=1)
        d2n = d2 if exclude is None else np.where(exclude[None, :], np.float32(1e12), d2)
        dmin = d2n.min(axis=1, keepdims=True)
        wn = np.exp(-(d2n - dmin) / (2 * sigma_near * sigma_near))
        near_h[lo:lo + 6000] = (wn * ry[None, :]).sum(axis=1) / wn.sum(axis=1)
    return dist, idx, smooth_h, near_h


def natural_ground(x, z, dist, base_h, lagoon_c, sea_dir):
    """Terrain before the road corridor is flattened in."""
    hills = (fbm(x, z, 420.0, 5, 11) - 0.45) * 30.0 + (fbm(x, z, 70.0, 3, 23) - 0.5) * 4.0
    g = base_h + hills * smoothstep(15.0, 180.0, dist) + smoothstep(30.0, 260.0, dist) * 6.0
    # Coast: the sea comes in closer where the road is low.
    coast_r = 85.0 + np.clip(base_h - 3.0, 0.0, 30.0) * 10.0 + (fbm(x, z, 300.0, 3, 5) - 0.5) * 140.0
    over = np.maximum(dist - coast_r, 0.0)
    g -= (over / 110.0) ** 1.6 * 12.0
    # Lagoon: an irregular inlet across the low stretch, opening out toward the sea.
    lx, lz = lagoon_c
    ox, oz = x - lx, z - lz
    along = ox * sea_dir[0] + oz * sea_dir[1]
    across = -ox * sea_dir[1] + oz * sea_dir[0]
    warp = (fbm(x, z, 90.0, 3, 61) - 0.5) * 70.0
    width = 55.0 + np.clip(along, 0, None) * 0.35
    inlet = np.exp(-((across + warp) / width) ** 2) * smoothstep(-110.0, -40.0, along)
    g -= 16.0 * inlet
    return g


def main():
    global GHOST, OUT, LAP_M, LAGOON_AT_M
    import argparse
    ap = argparse.ArgumentParser(description="Build a Godot island world around a recorded Zwift ride")
    ap.add_argument("--ghost-json", default=str(ROOT / "data/ghost_seafoam.json"),
                    help="samples [{distance, x, y_altitude, z}] in zoffline units (cm)")
    ap.add_argument("--out", default=str(ROOT / "data"))
    ap.add_argument("--lap-m", type=float, default=LAP_M)
    ap.add_argument("--lagoon-at", type=float, default=None,
                    help="route distance (m) of the boardwalk lagoon; default: the lowest point")
    args = ap.parse_args()
    GHOST, OUT, LAP_M = Path(args.ghost_json), Path(args.out), args.lap_m
    OUT.mkdir(parents=True, exist_ok=True)
    LAGOON_AT_M = args.lagoon_at
    raw = load_lap()
    centre = raw[:, [0, 2]].mean(axis=0)
    raw[:, 0] -= centre[0]
    raw[:, 2] -= centre[1]
    dense, lap_len = resample_closed(centripetal_catmull_rom_closed(raw), step=1.0)
    dense[:, 1] = smooth_closed(dense[:, 1], 25)
    dense[:, 1] += -dense[:, 1].min() + WATER_MARGIN
    print(f"lap length after smoothing: {lap_len:.1f} m, {len(dense)} points, "
          f"elevation {dense[:,1].min():.1f}..{dense[:,1].max():.1f} m")
    if LAGOON_AT_M is None:
        LAGOON_AT_M = float(np.argmin(dense[:, 1])) if "seafoam" not in str(GHOST) else 2550.0
    li = int(LAGOON_AT_M) % len(dense)
    lagoon_c = (dense[li, 0], dense[li, 2])
    # Direction from the island's middle out through the lagoon point = toward the open sea.
    sea_dir = np.array(lagoon_c) / np.linalg.norm(lagoon_c)

    n = len(dense)
    over = np.zeros(n, dtype=bool)
    for i in range(0, n):
        d_along = np.abs(np.arange(n) - i)
        d_along = np.minimum(d_along, n - d_along)
        far_along = d_along > 60
        dxz = np.hypot(dense[:, 0] - dense[i, 0], dense[:, 2] - dense[i, 2])
        below = dense[:, 1] < dense[i, 1] - 3.0
        if np.any(far_along & below & (dxz < 14.0)):
            over[i] = True
    print(f"overpass: {over.sum()} m")
    over_wide = smooth_closed(over.astype(float), 41) > 0.01

    xmin, xmax = dense[:, 0].min() - MARGIN, dense[:, 0].max() + MARGIN
    zmin, zmax = dense[:, 2].min() - MARGIN, dense[:, 2].max() + MARGIN
    nx, nz = int((xmax - xmin) / CELL) + 1, int((zmax - zmin) / CELL) + 1
    gx, gz = np.meshgrid(xmin + np.arange(nx) * CELL, zmin + np.arange(nz) * CELL)

    road_sub = dense[::3]
    dist, idx, base_h, near_h = (a.reshape(gx.shape) for a in road_fields(gx.ravel(), gz.ravel(), road_sub, exclude=over_wide[::3]))
    nat = natural_ground(gx, gz, dist, base_h, lagoon_c, sea_dir)

    # Bridge wherever the natural ground under the road would be at/below the sea.
    rd, _ri, rb, _rn = road_fields(dense[:, 0], dense[:, 2], road_sub)
    under = natural_ground(dense[:, 0], dense[:, 2], rd, rb, lagoon_c, sea_dir)
    bridge_f = smooth_closed(smooth_closed(((under < 0.8) | over).astype(float), 15), 15)
    bridge = bridge_f > 0.3
    water_bridge = smooth_closed(smooth_closed((under < 0.8).astype(float), 15), 15)
    bridge_grid = smooth_closed(water_bridge, 21)[::3][idx]

    # Flatten the road corridor into the ground (embankments/cuttings), except under bridges.
    w = smoothstep(6.0, 45.0, dist)
    corridor = near_h - 0.3
    h = corridor * (1 - w) + nat * w
    soft = np.clip(bridge_grid * 1.6, 0, 1) * (1 - smoothstep(14.0, 50.0, dist))
    h = h * (1 - soft) + np.minimum(nat, near_h - 2.0) * soft
    h = h.astype(np.float32)
    print(f"terrain {nx}x{nz} cells, height {h.min():.1f}..{h.max():.1f} m, {bridge.sum()} m of bridge")

    (OUT / "terrain.f32").write_bytes(h.tobytes())
    (OUT / "terrain.json").write_text(json.dumps(
        {"x0": xmin, "z0": zmin, "cell": CELL, "nx": nx, "nz": nz}))
    (OUT / "route.json").write_text(json.dumps({
        "lap_length": lap_len,
        # Live positions from zoffline (centimetres) map into this world as
        # godot_x = x_cm * 0.01 - origin_m[0], godot_z = z_cm * 0.01 - origin_m[1].
        "origin_m": [float(centre[0]), float(centre[1])],
        "points": [[round(p[0], 3), round(p[1], 3), round(p[2], 3)] for p in dense],
        "bridge": [int(b) for b in bridge],
    }))

    # Scatter: jittered grid, density from noise, species by height above the sea.
    sx, sz = np.meshgrid(np.arange(xmin, xmax, 6.5), np.arange(zmin, zmax, 6.5))
    sx = sx.ravel() + rng.uniform(-3, 3, sx.size)
    sz = sz.ravel() + rng.uniform(-3, 3, sz.size)
    ci = np.clip(((sx - xmin) / CELL).astype(int), 0, nx - 1)
    cj = np.clip(((sz - zmin) / CELL).astype(int), 0, nz - 1)
    sy = h[cj, ci]
    sd = dist[cj, ci]
    slope = np.hypot(np.gradient(h, axis=1), np.gradient(h, axis=0))[cj, ci] / CELL
    dens = fbm(sx, sz, 150.0, 3, 41)
    clearing = smoothstep(0.40, 0.55, dens)
    keep = (sy > 2.0) & (sd > 10.0) & (slope < 0.5) & (rng.random(sx.size) < clearing * 0.85)
    kind = np.where(sy < 6.0, 2, np.where(fbm(sx, sz, 260.0, 2, 77) > 0.52, 0, 1))  # 2 palm, 0 pine, 1 broadleaf
    keep &= ~((kind == 2) & (rng.random(sx.size) < 0.55))   # palms sparser
    rock = (sy > 0.2) & (sd > 6.0) & ((slope > 0.35) | (sy < 2.5)) & (rng.random(sx.size) < 0.08)
    bush = (sy > 1.5) & (sd > 5.0) & (sd < 40) & (rng.random(sx.size) < 0.22) & ~keep
    items = []
    for m, k in ((keep, None), (rock, 4), (bush, 3)):
        for i in np.nonzero(m)[0]:
            items.append([round(float(sx[i]), 2), round(float(sy[i]), 2), round(float(sz[i]), 2),
                          round(float(rng.uniform(0, 6.283)), 3),
                          round(float(rng.uniform(0.75, 1.35)), 3),
                          int(kind[i]) if k is None else k])
    (OUT / "scatter.json").write_text(json.dumps(items))
    print(f"scatter: {len(items)} instances")


if __name__ == "__main__":
    main()
