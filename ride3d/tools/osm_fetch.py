#!/usr/bin/env python3.11
"""Download the OpenStreetMap features around a GPX route (via Overpass) for the world builder.

Tries several public Overpass endpoints with backoff - the main one is often at capacity.
Data © OpenStreetMap contributors, ODbL.

Usage: tools/osm_fetch.py <route.gpx> <out.json> [--margin-m 700]
"""
import argparse
import json
import math
import re
import sys
import time
import urllib.parse
import urllib.request

UA = "osm-ride-worldbuilder/0.1"
ENDPOINTS = [
    "https://overpass-api.de/api/interpreter",
    "https://maps.mail.ru/osm/tools/overpass/api/interpreter",
    "https://overpass.kumi.systems/api/interpreter",
]

QUERY = """[out:json][timeout:120];
(
  way["building"]({bb});
  relation["building"]({bb});
  way["highway"]({bb});
  way["railway"]({bb});
  way["landuse"]({bb});
  relation["landuse"]({bb});
  way["natural"]({bb});
  relation["natural"]({bb});
  way["leisure"]({bb});
  relation["leisure"]({bb});
  way["waterway"]({bb});
  way["amenity"="parking"]({bb});
  node["natural"="tree"]({bb});
);
out geom;"""


def gpx_points(path):
    g = open(path).read()
    return [(float(lat), float(lon)) for lon, lat in re.findall(r'lon="([-0-9.]+)" lat="([-0-9.]+)"', g)] or \
           [(float(lat), float(lon)) for lat, lon in re.findall(r'lat="([-0-9.]+)" lon="([-0-9.]+)"', g)]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("gpx")
    ap.add_argument("out")
    ap.add_argument("--margin-m", type=float, default=700.0)
    args = ap.parse_args()
    pts = gpx_points(args.gpx)
    lat0 = sum(p[0] for p in pts) / len(pts)
    dlat = args.margin_m / 111_320.0
    dlon = args.margin_m / (111_320.0 * math.cos(math.radians(lat0)))
    s, n = min(p[0] for p in pts) - dlat, max(p[0] for p in pts) + dlat
    w, e = min(p[1] for p in pts) - dlon, max(p[1] for p in pts) + dlon
    bb = f"{s:.6f},{w:.6f},{n:.6f},{e:.6f}"
    body = urllib.parse.urlencode({"data": QUERY.format(bb=bb)}).encode()
    wait = 5
    for attempt in range(6):
        for ep in ENDPOINTS:
            try:
                req = urllib.request.Request(ep, data=body, headers={"User-Agent": UA})
                with urllib.request.urlopen(req, timeout=180) as r:
                    raw = r.read()
                data = json.loads(raw)
                data["bbox"] = [s, w, n, e]
                json.dump(data, open(args.out, "w"))
                print(f"{len(data['elements'])} elements from {ep} (bbox {bb})")
                return 0
            except Exception as ex:  # busy server, HTML error page, timeout...
                print(f"  {ep}: {str(ex)[:80]}", file=sys.stderr)
        time.sleep(wait)
        wait *= 2
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
