#!/usr/bin/env python3.11
"""Plan a bike route through waypoints with BRouter (the routing service osm-ride's route
builder uses) and save it as GPX with elevation.

Usage: tools/osm_route.py <out.gpx> lat,lon lat,lon ... [--profile trekking]
"""
import argparse
import sys
import urllib.parse
import urllib.request

UA = "osm-ride-worldbuilder/0.1"


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("out")
    ap.add_argument("points", nargs="+", help="lat,lon waypoints in order")
    ap.add_argument("--profile", default="trekking")
    args = ap.parse_args()
    lonlats = "|".join(f"{p.split(',')[1]},{p.split(',')[0]}" for p in args.points)
    q = urllib.parse.urlencode({"lonlats": lonlats, "profile": args.profile,
                                "alternativeidx": 0, "format": "gpx"})
    req = urllib.request.Request(f"https://brouter.de/brouter?{q}", headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=60) as r:
        gpx = r.read().decode()
    if "<trkpt" not in gpx:
        print(gpx[:500], file=sys.stderr)
        return 1
    open(args.out, "w").write(gpx)
    print(f"wrote {args.out} ({gpx.count('<trkpt')} points)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
