"""Rebuild osm_ride_linux/zwift/data/seafoam_xyz_route.json from one of the user's own zoffline
ghost recordings (their own ride data, stored by zoffline - nothing from Zwift's client).

Keeps the first lap and, besides x/y_altitude/z, the road-relative fields the real client sends:
roadTime (position along the road - decreasing in this ride's direction, wrapping around the
loop), roadPosition, f19 (course + flags incl. the forward bit) and aux3 (road id + flags).
Earlier versions kept only x/y/z, so bots sent a made-up roadTime and roadPosition=0.

Usage (inside the flatpak env, see README/run notes):
    python3 tools/export_ghost_route.py <ghost.bin> [--lap-m 3494]
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
from osm_ride_linux.zwift.proto import udp_node_msgs_pb2  # noqa: E402

OUT = ROOT / "osm_ride_linux/zwift/data/seafoam_xyz_route.json"


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("ghost")
    ap.add_argument("--lap-m", type=float, default=3494.0)
    args = ap.parse_args()
    g = udp_node_msgs_pb2.Ghost()
    g.ParseFromString(Path(args.ghost).read_bytes())
    out = []
    for s in g.states:
        if s.distance > args.lap_m:
            break
        out.append({
            "distance": s.distance, "x": s.x, "y_altitude": s.y_altitude, "z": s.z,
            "roadTime": s.roadTime, "roadPosition": s.roadPosition, "f19": s.f19, "aux3": s.aux3,
            "heading": s.heading,
        })
    OUT.write_text(json.dumps(out))
    print(f"wrote {len(out)} samples (0..{out[-1]['distance']} m) to {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
