#!/usr/bin/env python3.11
"""Build a Godot world from a GPX route + OpenStreetMap data + public elevation tiles.

Inputs (in <world>/src/): route.gpx (e.g. from tools/osm_route.py), osm.json (tools/osm_fetch.py).
Elevation: AWS Terrain Tiles (terrarium encoding), cached in <world>/src/dem/.

Outputs (in <world>/), in metres, local projection (x = east, z = south, y = up):
  route.json      ride line resampled to 1 m, height draped on the final terrain
  terrain.f32/json heightmap (roads flattened in, ponds/rivers carved)
  ground.png      land-use colour map for the terrain shader
  scatter.json    trees/bushes/rocks [x, y, z, yaw, scale, kind]
  osm_world.json  buildings, roads, water, grass clumps for Godot to build meshes from

Map data © OpenStreetMap contributors (ODbL). Usage: tools/build_osm_world.py worlds/<name>
"""
import io
import json
import math
import re
import sys
import urllib.request
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

CELL = 4.0          # terrain grid, metres
GPX_PX = 2.0        # ground texture, metres per pixel
UA = "osm-ride-worldbuilder/0.1"
rng = np.random.default_rng(11)

ROAD_W = {"motorway": 11.0, "motorway_link": 6.0, "trunk": 10.0, "primary": 9.0, "primary_link": 6.0,
          "secondary": 8.5, "secondary_link": 6.0, "tertiary": 8.0, "residential": 7.5,
          "unclassified": 7.0, "living_street": 6.0, "service": 4.0, "track": 3.0, "cycleway": 3.0,
          "road": 6.0}
PAINTED_PATHS = {"footway": 1.8, "path": 1.5, "pedestrian": 3.0, "steps": 1.5, "bridleway": 2.0}
MARKINGS = {"motorway": 1, "trunk": 1, "primary": 1, "secondary": 1, "tertiary": 1}
RIVER_W = {"river": 22.0, "stream": 4.0, "canal": 10.0, "drain": 2.5, "ditch": 2.0}

GROUND = {  # land use -> RGB (painted in this order, later wins)
    ("landuse", "farmland"): (138, 118, 78), ("landuse", "meadow"): (110, 128, 62),
    ("natural", "grassland"): (110, 128, 62), ("landuse", "grass"): (82, 112, 46),
    ("landuse", "residential"): (78, 108, 44), ("landuse", "commercial"): (96, 106, 70),
    ("landuse", "retail"): (96, 106, 70), ("landuse", "industrial"): (104, 104, 88),
    ("landuse", "cemetery"): (74, 106, 44), ("leisure", "park"): (72, 112, 40),
    ("leisure", "nature_reserve"): (66, 86, 40), ("leisure", "golf_course"): (70, 120, 42),
    ("leisure", "pitch"): (64, 122, 46), ("leisure", "playground"): (150, 128, 100),
    ("landuse", "forest"): (48, 62, 30), ("natural", "wood"): (48, 62, 30),
    ("natural", "scrub"): (70, 84, 40), ("natural", "sand"): (190, 170, 130),
    ("amenity", "parking"): (62, 62, 64), ("leisure", "swimming_pool"): (60, 150, 190),
    ("natural", "water"): (40, 60, 70),
}
BASE_GROUND = (88, 110, 52)


# --------------------------------------------------------------------- projection/geometry ---

class Proj:
    def __init__(self, lat0, lon0):
        self.lat0, self.lon0 = lat0, lon0
        self.kx = 111_320.0 * math.cos(math.radians(lat0))
        self.ky = 111_320.0

    def xz(self, lat, lon):
        return ((lon - self.lon0) * self.kx, -(lat - self.lat0) * self.ky)

    def latlon(self, x, z):
        return (self.lat0 - z / self.ky, self.lon0 + x / self.kx)


def ring_area(pts):
    a = 0.0
    for i in range(len(pts)):
        x1, z1 = pts[i]
        x2, z2 = pts[(i + 1) % len(pts)]
        a += x1 * z2 - x2 * z1
    return a / 2.0


def convex_hull(pts):
    pts = sorted(set(pts))
    if len(pts) < 3:
        return pts
    def cross(o, a, b):
        return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])
    lo, hi = [], []
    for p in pts:
        while len(lo) >= 2 and cross(lo[-2], lo[-1], p) <= 0:
            lo.pop()
        lo.append(p)
    for p in reversed(pts):
        while len(hi) >= 2 and cross(hi[-2], hi[-1], p) <= 0:
            hi.pop()
        hi.append(p)
    return lo[:-1] + hi[:-1]


def min_area_rect(pts):
    """(cx, cz, length_along_angle, width, angle) of the minimum-area enclosing rectangle."""
    hull = convex_hull(pts)
    best = None
    for i in range(len(hull)):
        x1, z1 = hull[i]
        x2, z2 = hull[(i + 1) % len(hull)]
        ang = math.atan2(z2 - z1, x2 - x1)
        c, s = math.cos(-ang), math.sin(-ang)
        rx = [p[0] * c - p[1] * s for p in hull]
        rz = [p[0] * s + p[1] * c for p in hull]
        area = (max(rx) - min(rx)) * (max(rz) - min(rz))
        if best is None or area < best[0]:
            mx, mz = (max(rx) + min(rx)) / 2, (max(rz) + min(rz)) / 2
            cx = mx * math.cos(ang) - mz * math.sin(ang)
            cz = mx * math.sin(ang) + mz * math.cos(ang)
            best = (area, cx, cz, max(rx) - min(rx), max(rz) - min(rz), ang)
    _, cx, cz, l, w, ang = best
    if w > l:
        l, w, ang = w, l, ang + math.pi / 2
    return cx, cz, l, w, ang


def join_rings(segments):
    """Join open member ways of a multipolygon into closed rings."""
    segs = [list(s) for s in segments if len(s) >= 2]
    rings = []
    while segs:
        ring = segs.pop(0)
        changed = True
        while ring[0] != ring[-1] and changed:
            changed = False
            for k, s in enumerate(segs):
                if s[0] == ring[-1]:
                    ring += s[1:]
                elif s[-1] == ring[-1]:
                    ring += s[::-1][1:]
                elif s[-1] == ring[0]:
                    ring = s[:-1] + ring
                elif s[0] == ring[0]:
                    ring = s[::-1][:-1] + ring
                else:
                    continue
                segs.pop(k)
                changed = True
                break
        if len(ring) >= 4:
            rings.append(ring)
    return rings


def smoothstep(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3 - 2 * t)


def moving_avg(v, win):
    if len(v) < 3 or win < 2:
        return v
    win = min(win, len(v))
    k = np.ones(win) / win
    pad = np.concatenate([np.full(win, v[0]), v, np.full(win, v[-1])])
    return np.convolve(pad, k, mode="same")[win:-win]


def densify(pts, step):
    out = [pts[0]]
    for a, b in zip(pts, pts[1:]):
        d = math.dist(a[:2], b[:2])
        n = max(1, int(d / step))
        for k in range(1, n + 1):
            t = k / n
            out.append(tuple(a[i] + (b[i] - a[i]) * t for i in range(len(a))))
    return out


def box_blur(a, r):
    if r <= 0:
        return a
    out = a.copy()
    for axis in (0, 1):
        c = np.cumsum(np.pad(out, [(r + 1, r) if i == axis else (0, 0) for i in range(2)], mode="edge"), axis=axis)
        if axis == 0:
            out = (c[2 * r + 1:] - c[:-2 * r - 1]) / (2 * r + 1)
        else:
            out = (c[:, 2 * r + 1:] - c[:, :-2 * r - 1]) / (2 * r + 1)
    return out


# ----------------------------------------------------------------------------- elevation ---

def tile_xy(lat, lon, z):
    n = 2 ** z
    x = (np.asarray(lon) + 180) / 360 * n
    y = (1 - np.arcsinh(np.tan(np.radians(lat))) / math.pi) / 2 * n
    return x, y


def load_dem(src: Path, s, w, n, e, z=14):
    cache = src / "dem"
    cache.mkdir(exist_ok=True)
    x0, y0 = tile_xy(n, w, z)
    x1, y1 = tile_xy(s, e, z)
    tx0, ty0, tx1, ty1 = int(float(x0)), int(float(y0)), int(float(x1)), int(float(y1))
    mosaic = np.zeros(((ty1 - ty0 + 1) * 256, (tx1 - tx0 + 1) * 256), dtype=np.float64)
    for ty in range(ty0, ty1 + 1):
        for tx in range(tx0, tx1 + 1):
            f = cache / f"{z}_{tx}_{ty}.png"
            if not f.exists():
                url = f"https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{tx}/{ty}.png"
                with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": UA}), timeout=60) as r:
                    f.write_bytes(r.read())
            im = np.asarray(Image.open(f).convert("RGB"), dtype=np.float64)
            h = im[:, :, 0] * 256 + im[:, :, 1] + im[:, :, 2] / 256 - 32768
            mosaic[(ty - ty0) * 256:(ty - ty0 + 1) * 256, (tx - tx0) * 256:(tx - tx0 + 1) * 256] = h

    def sample(lat, lon):
        fx, fy = tile_xy(lat, lon, z)
        px = (fx - tx0) * 256 - 0.5
        py = (fy - ty0) * 256 - 0.5
        i = np.clip(np.floor(px).astype(int), 0, mosaic.shape[1] - 2)
        j = np.clip(np.floor(py).astype(int), 0, mosaic.shape[0] - 2)
        u = np.clip(px - i, 0, 1)
        v = np.clip(py - j, 0, 1)
        return (mosaic[j, i] * (1 - u) * (1 - v) + mosaic[j, i + 1] * u * (1 - v)
                + mosaic[j + 1, i] * (1 - u) * v + mosaic[j + 1, i + 1] * u * v)
    return sample


# --------------------------------------------------------------------------------- main ---

def main() -> int:
    world = Path(sys.argv[1]).resolve()
    src = world / "src"
    osm = json.loads((src / "osm.json").read_text())
    s, w, n, e = osm["bbox"]
    proj = Proj((s + n) / 2, (w + e) / 2)
    gpx = (src / "route.gpx").read_text()
    route_ll = [(float(lat), float(lon)) for lon, lat in re.findall(r'lon="([-0-9.]+)" lat="([-0-9.]+)"', gpx)]

    # Grid.
    xmin, zmin = proj.xz(n, w)
    xmax, zmax = proj.xz(s, e)
    nx, nz = int((xmax - xmin) / CELL) + 1, int((zmax - zmin) / CELL) + 1
    gx, gz = np.meshgrid(xmin + np.arange(nx) * CELL, zmin + np.arange(nz) * CELL)
    dem_ll = load_dem(src, s, w, n, e)

    def dem_xz(x, z):
        lat, lon = proj.latlon(np.asarray(x, dtype=np.float64), np.asarray(z, dtype=np.float64))
        return dem_ll(lat, lon)

    h_raw = dem_xz(gx, gz)
    # elevation tiles include sea-floor depths (e.g. the Hudson) - clamp those outliers so the
    # map edge doesn't drop into a pit
    h_raw = np.maximum(h_raw, np.percentile(h_raw, 2) - 2.0)
    h_raw = box_blur(h_raw, 1)          # tiles are ~7 m/px; soften the stair-steps
    base = float(np.percentile(h_raw, 1)) - 2.0
    h = h_raw - base
    print(f"grid {nx}x{nz} @ {CELL} m, elevation {h_raw.min():.0f}..{h_raw.max():.0f} m (base {base:.1f})")

    def h_at(x, z, field=None):
        field = h if field is None else field
        fx = (np.asarray(x) - xmin) / CELL
        fz = (np.asarray(z) - zmin) / CELL
        i = np.clip(np.floor(fx).astype(int), 0, nx - 2)
        j = np.clip(np.floor(fz).astype(int), 0, nz - 2)
        u = np.clip(fx - i, 0, 1)
        v = np.clip(fz - j, 0, 1)
        return (field[j, i] * (1 - u) * (1 - v) + field[j, i + 1] * u * (1 - v)
                + field[j + 1, i] * (1 - u) * v + field[j + 1, i + 1] * u * v)

    # ---- collect features
    def way_xz(el):
        return [proj.xz(p["lat"], p["lon"]) for p in el.get("geometry", [])]

    def area_rings(el):
        if el["type"] == "way":
            g = way_xz(el)
            return [g] if len(g) >= 4 and math.dist(g[0], g[-1]) < 0.5 else []
        outers = [[(round(p["lat"], 7), round(p["lon"], 7)) for p in m["geometry"]]
                  for m in el.get("members", []) if m.get("role") == "outer" and "geometry" in m]
        return [[proj.xz(*p) for p in ring] for ring in join_rings(outers)]

    roads, painted, rivers, ponds, buildings, areas, trees_pt = [], [], [], [], [], [], []
    for el in osm["elements"]:
        t = el.get("tags", {})
        if el["type"] == "node":
            if t.get("natural") == "tree":
                trees_pt.append(proj.xz(el["lat"], el["lon"]))
            continue
        hw = t.get("highway")
        if hw in ROAD_W and "geometry" in el and t.get("area") != "yes":
            roads.append({"pts": way_xz(el), "w": float(t.get("width", ROAD_W[hw])) if str(t.get("width", "")).replace(".", "", 1).isdigit() else ROAD_W[hw],
                          "kind": hw, "bridge": t.get("bridge") in ("yes", "viaduct"),
                          "tunnel": t.get("tunnel") in ("yes", "culvert"), "layer": int(t.get("layer", "0") or 0) if str(t.get("layer", "0")).lstrip("-").isdigit() else 0})
        elif hw in PAINTED_PATHS and "geometry" in el:
            painted.append((way_xz(el), PAINTED_PATHS[hw]))
        elif t.get("waterway") in RIVER_W and "geometry" in el and t.get("tunnel") is None:
            rivers.append({"pts": way_xz(el), "w": RIVER_W[t["waterway"]]})
        if "building" in t:
            for ring in area_rings(el):
                buildings.append((ring, t))
        elif t.get("natural") == "water" or t.get("leisure") == "swimming_pool":
            for ring in area_rings(el):
                ponds.append((ring, t.get("leisure") == "swimming_pool"))
        for key in GROUND:
            if t.get(key[0]) == key[1]:
                for ring in area_rings(el):
                    areas.append((key, ring))

    # ---- paths the route actually rides on (e.g. Central Park's drives, tagged as pedestrian
    #      ways) become proper roads at a realistic width instead of narrow concrete paths
    rxz = np.array([proj.xz(*p) for p in route_ll])
    keep_painted = []
    for pts_, wdt in painted:
        dense_ = np.array(densify(pts_, 4.0))
        d2 = ((dense_[:, None, 0] - rxz[None, :, 0]) ** 2 + (dense_[:, None, 1] - rxz[None, :, 1]) ** 2).min(axis=1)
        if (d2 < 6.0 ** 2).mean() > 0.6 and len(pts_) >= 2:
            roads.append({"pts": pts_, "w": 8.0, "kind": "park_drive", "bridge": False, "tunnel": False, "layer": 0})
        else:
            keep_painted.append((pts_, wdt))
    painted = keep_painted

    # ---- raster helpers in grid space
    def to_px(pts, res, x0=xmin, z0=zmin):
        return [((x - x0) / res, (z - z0) / res) for x, z in pts]

    def poly_mask(rings, res=CELL, shape=(nz, nx)):
        im = Image.new("L", (shape[1], shape[0]), 0)
        d = ImageDraw.Draw(im)
        for r in rings:
            if len(r) >= 3:
                d.polygon(to_px(r, res), fill=255)
        return np.asarray(im, dtype=np.float64) / 255.0

    # ---- ponds: carve below a level taken from their shoreline
    water_out = []
    for ring, pool in ponds:
        if pool:
            continue
        shore = h_at(np.array([p[0] for p in ring]), np.array([p[1] for p in ring]))
        level = float(np.percentile(shore, 15)) - 0.35
        m = box_blur(poly_mask([ring]), 2)
        h = np.where(m > 0.02, np.minimum(h, level + 0.6 - m * 3.0), h)
        water_out.append({"pts": [[round(x, 2), round(z, 2)] for x, z in ring[:-1]], "level": round(level, 3)})

    # ---- linear features: rivers carve, roads flatten. Heights per vertex, smoothed.
    def profile(pts, win):
        d = densify(pts, 4.0)
        xs = np.array([p[0] for p in d])
        zs = np.array([p[1] for p in d])
        ys = moving_avg(h_at(xs, zs), win)
        return xs, zs, ys

    def apply_linear(xs, zs, ys, half_w, falloff, mode):
        """mode 'flatten' blends terrain toward ys-0.12 near the line; 'carve' digs below ys."""
        nonlocal h
        best_d = np.full(h.shape, np.inf)
        best_y = np.zeros(h.shape)
        reach = half_w + falloff
        for k in range(len(xs) - 1):
            ax, az, bx, bz = xs[k], zs[k], xs[k + 1], zs[k + 1]
            i0 = max(int((min(ax, bx) - reach - xmin) / CELL), 0)
            i1 = min(int((max(ax, bx) + reach - xmin) / CELL) + 2, nx)
            j0 = max(int((min(az, bz) - reach - zmin) / CELL), 0)
            j1 = min(int((max(az, bz) + reach - zmin) / CELL) + 2, nz)
            if i0 >= i1 or j0 >= j1:
                continue
            px = gx[j0:j1, i0:i1]
            pz = gz[j0:j1, i0:i1]
            dx, dz = bx - ax, bz - az
            L2 = dx * dx + dz * dz or 1e-9
            t = np.clip(((px - ax) * dx + (pz - az) * dz) / L2, 0, 1)
            dist = np.hypot(px - (ax + t * dx), pz - (az + t * dz))
            yy = ys[k] + (ys[k + 1] - ys[k]) * t
            sub_d = best_d[j0:j1, i0:i1]
            better = dist < sub_d
            sub_d[better] = dist[better]
            best_y[j0:j1, i0:i1][better] = yy[better]
        near = np.isfinite(best_d)
        if mode == "flatten":
            wgt = 1.0 - smoothstep(half_w + 0.5, half_w + falloff, best_d)
            target = best_y - 0.12
            h = np.where(near, h * (1 - wgt) + target * wgt, h)
        else:
            depth = (1.0 - smoothstep(half_w * 0.6, half_w + falloff, best_d)) * (1.2 + half_w * 0.08)
            h = np.where(near, np.minimum(h, best_y + 0.5 - depth * 1.8), h)

    rivers_out = []
    for rv in rivers:
        xs, zs, ys = profile(rv["pts"], 15)
        # water level: low envelope of the banks so it doesn't float over dips
        lvl = ys.copy()
        for k in range(len(lvl)):
            lvl[k] = ys[max(0, k - 6):k + 7].min() - 0.6
        apply_linear(xs, zs, lvl, rv["w"] / 2, 6.0, "carve")
        rivers_out.append({"pts": [[round(float(a), 2), round(float(b), 3), round(float(c), 2)] for a, b, c in zip(xs, lvl, zs)], "w": rv["w"]})

    roads_out = []
    for rd in sorted(roads, key=lambda r: r["w"]):
        if rd["tunnel"] or len(rd["pts"]) < 2:
            continue
        xs, zs, ys = profile(rd["pts"], 9)
        if rd["bridge"]:
            ys = np.linspace(ys[0], ys[-1], len(ys)) + 0.0
            # keep a deck at least 2.5 m over whatever is under it
            under = h_at(xs, zs)
            ys = np.maximum(ys, moving_avg(under, 5) + 2.5) if (ys - under).min() < 2.5 and len(ys) > 2 else ys
        else:
            apply_linear(xs, zs, ys, rd["w"] / 2, 6.0, "flatten")
        rd["ys"] = ys
        roads_out.append({"pts": [[round(float(a), 2), round(float(b), 3), round(float(c), 2)] for a, b, c in zip(xs, ys, zs)],
                          "w": rd["w"], "kind": rd["kind"], "bridge": rd["bridge"],
                          "markings": MARKINGS.get(rd["kind"], 0)})

    # ---- wherever the route has no vehicle road under it (park drives, trails mapped as
    #      paths), lay an asphalt drive along the route itself
    road_xz = np.array([[p[0], p[2]] for rd in roads_out for p in rd["pts"]]) if roads_out else np.zeros((0, 2))
    rpts_ = np.array([proj.xz(*p) for p in route_ll])
    rdense = np.array(densify([tuple(p) for p in rpts_], 3.0))
    covered = np.zeros(len(rdense), dtype=bool)
    for lo in range(0, len(rdense), 400):
        chunk = rdense[lo:lo + 400]
        if len(road_xz):
            d2 = ((chunk[:, None, 0] - road_xz[None, :, 0]) ** 2 + (chunk[:, None, 1] - road_xz[None, :, 1]) ** 2).min(axis=1)
            covered[lo:lo + 400] = d2 < 3.5 ** 2
    runs, cur = [], []
    for k, c in enumerate(covered):
        if not c:
            cur.append(rdense[k])
        elif cur:
            runs.append(cur); cur = []
    if cur:
        runs.append(cur)
    added = 0
    for run in runs:
        if len(run) < 3:
            continue
        xs, zs, ys = profile([tuple(p) for p in run], 9)
        apply_linear(xs, zs, ys, 4.0, 6.0, "flatten")
        roads_out.append({"pts": [[round(float(a), 2), round(float(b), 3), round(float(c), 2)] for a, b, c in zip(xs, ys, zs)],
                          "w": 8.0, "kind": "route", "bridge": False, "markings": 0})
        added += len(run) * 3
    print(f"route surface added where no road was mapped: ~{added} m")

    # ---- route: 1 m resample, height from final terrain (or bridge decks)
    rpts = [proj.xz(*p) for p in route_ll]
    seg = [math.dist(a, b) for a, b in zip(rpts, rpts[1:])]
    cum = np.concatenate([[0], np.cumsum(seg)])
    total = float(cum[-1])
    q = np.arange(0, total, 1.0)
    rx = np.interp(q, cum, [p[0] for p in rpts])
    rz = np.interp(q, cum, [p[1] for p in rpts])
    rx, rz = moving_avg(rx, 3), moving_avg(rz, 3)
    ry = h_at(rx, rz) + 0.12
    on_bridge = np.zeros(len(rx), dtype=bool)
    for rd in roads:
        if not rd["bridge"] or "ys" not in rd:
            continue
        bx, bz = np.array(rd["pts"])[:, 0], np.array(rd["pts"])[:, 1]
        dense = densify([(a, b, c) for a, b, c in zip(*profile(rd["pts"], 1)[:2], rd["ys"])], 1.0) if False else None
        xs, zs, _ = profile(rd["pts"], 1)
        ys = rd["ys"]
        for k in range(len(rx)):
            d2 = (xs - rx[k]) ** 2 + (zs - rz[k]) ** 2
            j = int(d2.argmin())
            if d2[j] < 5.0 ** 2:
                on_bridge[k] = True
                ry[k] = ys[j] + 0.06
    ry = moving_avg(ry, 5)
    route_out = {"lap_length": total, "closed": math.dist(rpts[0], rpts[-1]) < 30,
                 "points": [[round(float(a), 3), round(float(b), 3), round(float(c), 3)] for a, b, c in zip(rx, ry, rz)],
                 "bridge": [0] * len(rx),  # OSM bridges are drawn by the road builder, not the route
                 "origin_latlon": [proj.lat0, proj.lon0]}
    print(f"route {total:.0f} m, {int(on_bridge.sum())} m on bridges, closed={route_out['closed']}")

    # ---- buildings
    PALETTE = 8
    bout = []
    for ring, t in buildings:
        pts = ring[:-1] if math.dist(ring[0], ring[-1]) < 0.5 else ring
        if len(pts) < 3:
            continue
        area = abs(ring_area(pts))
        if area < 6:
            continue
        xs = np.array([p[0] for p in pts]); zs = np.array([p[1] for p in pts])
        base_y = float(h_at(xs, zs).min())
        btype = t.get("building", "yes")
        levels = t.get("building:levels")
        lv = float(levels) if levels and levels.replace(".", "", 1).isdigit() else None
        hsh = abs(hash((round(xs.mean(), 1), round(zs.mean(), 1)))) % 1000 / 1000.0
        housey = btype in ("house", "detached", "residential", "garage", "garages", "shed", "semidetached_house", "yes") and area < 650
        if btype in ("garage", "shed", "carport"):
            wall = 2.8
        elif housey:
            wall = (lv or (1 if hsh < 0.78 else 2)) * 2.8 + 0.2   # mostly one-storey ranch homes
        else:
            wall = (lv or (2 if area < 2500 else 1)) * 4.0 + 0.5
        if t.get("height", "").replace(".", "", 1).isdigit():
            wall = float(t["height"])
        color = int(hsh * PALETTE) if housey else PALETTE + int(hsh * 4)
        cx, cz, L, W, ang = min_area_rect(pts)
        if housey and area / max(L * W, 1e-6) > 0.72:
            bout.append({"type": "gable", "c": [round(cx, 2), round(cz, 2)], "size": [round(L, 2), round(W, 2)],
                         "angle": round(ang, 4), "base": round(base_y, 2), "wall": round(wall, 2),
                         "roof": round(W * 0.5 * math.tan(math.radians(26 if W > 7 else 22)), 2), "color": color,
                         "windows": 0 if btype in ("garage", "shed") else 1})
        else:
            if ring_area(pts) < 0:
                pts = pts[::-1]
            bout.append({"type": "flat", "pts": [[round(x, 2), round(z, 2)] for x, z in pts],
                         "base": round(base_y, 2), "wall": round(wall, 2), "color": color,
                         "windows": 2 if not housey else 1})
    print(f"buildings: {len(bout)} ({sum(b['type'] == 'gable' for b in bout)} pitched)")

    # ---- driveways: house front to the nearest street (OSM rarely maps them)
    street_pts = np.array([[p[0], p[2], rd["w"]] for rd in roads_out if rd["kind"] in ("residential", "unclassified", "living_street", "tertiary", "secondary") and not rd["bridge"] for p in rd["pts"]])
    drives = []
    for b in bout:
        if b["type"] != "gable" or not b["windows"] or len(street_pts) == 0:
            continue
        cx, cz = b["c"]
        d2 = (street_pts[:, 0] - cx) ** 2 + (street_pts[:, 1] - cz) ** 2
        j = int(d2.argmin())
        dist = math.sqrt(d2[j])
        if dist > 40:
            continue
        dx, dz = (street_pts[j, 0] - cx) / dist, (street_pts[j, 1] - cz) / dist
        # house half-extent along that direction
        ca, sa = math.cos(b["angle"]), math.sin(b["angle"])
        ext = abs(dx * ca + dz * sa) * b["size"][0] / 2 + abs(-dx * sa + dz * ca) * b["size"][1] / 2
        # offset sideways toward one end of the house, like an attached garage
        side = b["size"][0] * 0.28 * (1 if (hash((round(cx), round(cz))) % 2) else -1)
        ox, oz = ca * side, sa * side
        x1, z1 = cx + ox + dx * ext * 0.9, cz + oz + dz * ext * 0.9
        x2, z2 = cx + ox + dx * (dist - street_pts[j, 2] / 2 + 0.3), cz + oz + dz * (dist - street_pts[j, 2] / 2 + 0.3)
        if math.dist((x1, z1), (x2, z2)) > 1.0:
            drives.append([round(x1, 2), round(z1, 2), round(x2, 2), round(z2, 2), 5.5 if b["size"][0] > 14 else 4.0])

    # ---- occupancy (roads, buildings, water, parking) at ground-texture resolution
    gw, gh = int((xmax - xmin) / GPX_PX) + 1, int((zmax - zmin) / GPX_PX) + 1
    occ = Image.new("L", (gw, gh), 0)
    od = ImageDraw.Draw(occ)
    for rd in roads_out:
        od.line(to_px([(p[0], p[2]) for p in rd["pts"]], GPX_PX), fill=255, width=max(1, int((rd["w"] + 2.0) / GPX_PX)))
    for pts_, wdt in painted:
        od.line(to_px(pts_, GPX_PX), fill=200, width=max(1, int((wdt + 0.6) / GPX_PX)))
    for ring, _t in buildings:
        od.polygon(to_px(ring, GPX_PX), fill=255)
    for x1, z1, x2, z2, dw in drives:
        od.line(to_px([(x1, z1), (x2, z2)], GPX_PX), fill=255, width=max(1, int((dw + 1.0) / GPX_PX)))
    for ring, _p in ponds:
        od.polygon(to_px(ring, GPX_PX), fill=255)
    for (k, ring) in areas:
        if k == ("amenity", "parking"):
            od.polygon(to_px(ring, GPX_PX), fill=255)
    for rv in rivers_out:
        od.line(to_px([(p[0], p[2]) for p in rv["pts"]], GPX_PX), fill=255, width=max(1, int((rv["w"] + 3) / GPX_PX)))
    occ_a = np.asarray(occ)

    # ---- ground colour texture
    tex = Image.new("RGB", (gw, gh), BASE_GROUND)
    td = ImageDraw.Draw(tex)
    for key in GROUND:
        for k, ring in areas:
            if k == key:
                td.polygon(to_px(ring, GPX_PX), fill=GROUND[key])
    paths_out = []
    for pts_, wdt in painted:
        xs_, zs_, _ys = profile(pts_, 1)
        ys_ = h_at(xs_, zs_)
        paths_out.append({"pts": [[round(float(a), 2), round(float(c) + 0.03, 3), round(float(d), 2)] for a, c, d in zip(xs_, ys_, zs_)], "w": wdt})
    for ring, _t in buildings:  # driveway-ish grey apron + contact shadow under walls
        td.polygon(to_px(ring, GPX_PX), fill=(70, 70, 66))
    tex.save(world / "ground.img", format="PNG")   # .img so Godot's exporter ships the bytes untouched

    # land-use lookup for scatter decisions
    lu = Image.new("L", (gw, gh), 0)
    ld = ImageDraw.Draw(lu)
    codes = {"wood": 1, "park": 2, "residential": 3, "farmland": 4, "grass": 5}
    for k, ring in areas:
        c = 1 if k in (("natural", "wood"), ("landuse", "forest")) else 2 if k[0] == "leisure" and k[1] in ("park", "nature_reserve") \
            else 3 if k == ("landuse", "residential") else 4 if k == ("landuse", "farmland") else 5 if k[1] in ("grass", "meadow", "grassland", "cemetery") else 0
        if c:
            ld.polygon(to_px(ring, GPX_PX), fill=c)
    lu_a = np.asarray(lu)

    def lookup(a, x, z):
        i = np.clip(((np.asarray(x) - xmin) / GPX_PX).astype(int), 0, gw - 1)
        j = np.clip(((np.asarray(z) - zmin) / GPX_PX).astype(int), 0, gh - 1)
        return a[j, i]

    # ---- scatter
    items = []
    def add(x, z, kind, sc=None):
        y = float(h_at(x, z))
        items.append([round(float(x), 2), round(y, 2), round(float(z), 2), round(float(rng.uniform(0, 6.283)), 3),
                      round(float(sc if sc is not None else rng.uniform(0.75, 1.3)), 3), int(kind)])

    sx, sz = np.meshgrid(np.arange(xmin, xmax, 6.0), np.arange(zmin, zmax, 6.0))
    sx = sx.ravel() + rng.uniform(-2.8, 2.8, sx.size)
    sz = sz.ravel() + rng.uniform(-2.8, 2.8, sz.size)
    luv = lookup(lu_a, sx, sz)
    free = lookup(occ_a, sx, sz) == 0
    r = rng.random(sx.size)
    wood = free & (luv == 1) & (r < 0.85)
    park = free & (luv == 2) & (r < 0.10)
    yard = free & (luv == 3) & (r < 0.07)
    grass = free & (luv == 5) & (r < 0.02)
    edge = free & (luv == 0) & (r < 0.03)
    for m in (wood, park, yard, grass, edge):
        for i in np.nonzero(m)[0]:
            add(sx[i], sz[i], 0 if rng.random() < (0.15 if m is wood else 0.25) else 1)
    for x, z in trees_pt:
        add(x, z, 1, rng.uniform(0.9, 1.3))
    for ring, t in buildings:  # foundation shrubs
        pts = ring[:-1]
        if len(pts) < 3 or abs(ring_area(pts)) > 650:
            continue
        cxm = sum(p[0] for p in pts) / len(pts); czm = sum(p[1] for p in pts) / len(pts)
        for _ in range(int(rng.integers(1, 4))):
            a, b = pts[int(rng.integers(0, len(pts)))], pts[int(rng.integers(0, len(pts)))]
            t_ = rng.uniform(0.2, 0.8)
            px_, pz_ = a[0] + (b[0] - a[0]) * t_, a[1] + (b[1] - a[1]) * t_
            dx, dz = px_ - cxm, pz_ - czm
            dl = math.hypot(dx, dz) or 1
            px_, pz_ = px_ + dx / dl * 1.2, pz_ + dz / dl * 1.2
            if lookup(occ_a, px_, pz_) == 0:
                add(px_, pz_, 3, rng.uniform(0.45, 0.8))
    print(f"scatter: {len(items)} instances")

    # ---- grass clumps along the ride
    gl = []
    k = 0
    while len(gl) < 26000 and k < 400000:
        k += 1
        i = int(rng.integers(0, len(rx)))
        side = 1 if rng.random() < 0.5 else -1
        tx_, tz_ = rx[min(i + 1, len(rx) - 1)] - rx[max(i - 1, 0)], rz[min(i + 1, len(rx) - 1)] - rz[max(i - 1, 0)]
        tl = math.hypot(tx_, tz_) or 1
        nxn, nzn = -tz_ / tl, tx_ / tl
        lat_ = 4.0 + rng.random() ** 1.7 * 45.0
        px_, pz_ = rx[i] + nxn * lat_ * side + rng.uniform(-1, 1), rz[i] + nzn * lat_ * side + rng.uniform(-1, 1)
        if lookup(occ_a, px_, pz_) != 0 or lookup(lu_a, px_, pz_) == 4:
            continue
        gl.append([round(px_, 2), round(float(h_at(px_, pz_)) - 0.02, 2), round(pz_, 2), round(float(rng.uniform(0.6, 1.3)), 2)])

    # ---- write
    edge_y = float(np.median(np.concatenate([h[0], h[-1], h[:, 0], h[:, -1]])))
    (world / "terrain.f32").write_bytes(h.astype(np.float32).tobytes())
    (world / "terrain.json").write_text(json.dumps({"x0": xmin, "z0": zmin, "cell": CELL, "nx": nx, "nz": nz}))
    (world / "route.json").write_text(json.dumps(route_out))
    (world / "scatter.json").write_text(json.dumps(items))
    (world / "osm_world.json").write_text(json.dumps({
        "buildings": bout, "roads": roads_out, "drives": drives, "paths": paths_out, "water": water_out, "rivers": rivers_out, "grass": gl,
        "ground": {"file": "ground.img", "x0": xmin, "z0": zmin, "w": gw * GPX_PX, "h": gh * GPX_PX},
        "skirt_y": round(edge_y - 0.3, 2), "attribution": "Map data © OpenStreetMap contributors",
    }))
    print(f"roads {len(roads_out)}, rivers {len(rivers_out)}, ponds {len(water_out)}, grass {len(gl)} -> {world}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
