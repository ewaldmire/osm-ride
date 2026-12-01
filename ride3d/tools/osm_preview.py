#!/usr/bin/env python3.11
"""Top-down preview of OSM data + GPX route. Usage: tools/osm_preview.py <osm.json> <route.gpx> <out.png>"""
import json
import math
import re
import sys

from PIL import Image, ImageDraw, ImageFont

osm = json.load(open(sys.argv[1]))
g = open(sys.argv[2]).read()
route = [(float(lat), float(lon)) for lon, lat in re.findall(r'lon="([-0-9.]+)" lat="([-0-9.]+)"', g)]
s, w, n, e = osm["bbox"]
lat0 = (s + n) / 2
kx = 111_320 * math.cos(math.radians(lat0))
ky = 111_320
W = 1400
scale = W / ((e - w) * kx)
H = int((n - s) * ky * scale)


def px(lat, lon):
    return ((lon - w) * kx * scale, (n - lat) * ky * scale)


img = Image.new("RGB", (W, H), (226, 232, 210))
d = ImageDraw.Draw(img)
fill = {
    ("landuse", "farmland"): (238, 226, 180), ("landuse", "residential"): (222, 222, 216),
    ("landuse", "commercial"): (232, 212, 212), ("landuse", "cemetery"): (190, 214, 180),
    ("natural", "wood"): (150, 190, 120), ("landuse", "forest"): (150, 190, 120),
    ("leisure", "park"): (190, 228, 170), ("leisure", "nature_reserve"): (170, 210, 150),
    ("natural", "grassland"): (205, 230, 170), ("leisure", "pitch"): (170, 220, 170),
    ("amenity", "parking"): (200, 200, 200), ("natural", "water"): (150, 190, 230),
    ("leisure", "swimming_pool"): (150, 210, 240),
}
order = list(fill.keys())


def polys(el):
    if "geometry" in el:
        yield [px(p["lat"], p["lon"]) for p in el["geometry"]]
    for m in el.get("members", []):
        if m.get("role") == "outer" and "geometry" in m:
            yield [px(p["lat"], p["lon"]) for p in m["geometry"]]


els = osm["elements"]
for key in order:
    for el in els:
        t = el.get("tags", {})
        if t.get(key[0]) == key[1]:
            for p in polys(el):
                if len(p) > 2:
                    d.polygon(p, fill=fill[key])
for el in els:
    t = el.get("tags", {})
    if "waterway" in t and "geometry" in el:
        d.line([px(p["lat"], p["lon"]) for p in el["geometry"]], fill=(110, 160, 220), width=6 if t["waterway"] == "river" else 3)
widths = {"motorway": 9, "motorway_link": 5, "primary": 7, "secondary": 6, "tertiary": 5, "residential": 4,
          "unclassified": 4, "service": 2, "cycleway": 2, "footway": 1, "path": 1, "track": 2}
for el in els:
    t = el.get("tags", {})
    if "highway" in t and "geometry" in el and t["highway"] in widths:
        col = (250, 200, 120) if t["highway"].startswith("motorway") else (255, 255, 255) if widths[t["highway"]] >= 4 else (180, 170, 160)
        d.line([px(p["lat"], p["lon"]) for p in el["geometry"]], fill=col, width=widths[t["highway"]])
    if "railway" in t and "geometry" in el:
        d.line([px(p["lat"], p["lon"]) for p in el["geometry"]], fill=(90, 90, 90), width=3)
for el in els:
    if "building" in el.get("tags", {}):
        for p in polys(el):
            if len(p) > 2:
                d.polygon(p, fill=(170, 150, 140), outline=(120, 105, 98))
for el in els:
    if el.get("tags", {}).get("natural") == "tree" and "lat" in el:
        x, y = px(el["lat"], el["lon"])
        d.ellipse((x - 3, y - 3, x + 3, y + 3), fill=(60, 130, 60))
rp = [px(*p) for p in route]
d.line(rp, fill=(230, 40, 40), width=4)
for k in range(0, len(rp) - 1, 12):  # direction ticks
    (x1, y1), (x2, y2) = rp[k], rp[k + 1]
    d.ellipse((x1 - 4, y1 - 4, x1 + 4, y1 + 4), fill=(150, 0, 0))
d.ellipse((rp[0][0] - 9, rp[0][1] - 9, rp[0][0] + 9, rp[0][1] + 9), outline=(0, 0, 0), width=3)
try:
    font = ImageFont.truetype("/usr/share/fonts/dejavu-sans-fonts/DejaVuSans-Bold.ttf", 16)
except OSError:
    font = ImageFont.load_default()
for el in els:
    t = el.get("tags", {})
    name = t.get("name", "")
    # label named streets the route actually uses
    if "highway" in t and "geometry" in el and name:
        mid = el["geometry"][len(el["geometry"]) // 2]
        x, y = px(mid["lat"], mid["lon"])
        if min((x - rx_) ** 2 + (y - ry_) ** 2 for rx_, ry_ in rp) > 15 ** 2:
            continue
        d.text((x + 4, y - 8), name.replace("Drive", "Dr").replace("Street", "St"), fill=(20, 20, 120), font=font)
d.text((10, H - 24), "© OpenStreetMap contributors", fill=(60, 60, 60), font=font)
img.save(sys.argv[3])
print("saved", sys.argv[3], img.size)
