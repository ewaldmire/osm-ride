"""Turn one of your own real-Zwift rides into a route for this client.

zoffline saves every ride you do in the real Zwift client as a "ghost" recording
(storage/<player>/ghosts/<course>/<route>/*.bin) - your own data, with real positions and
the road fields Zwift needs. This finds one lap in it and writes:

  worlds/<name>/zwift_route.json   samples + route id (+ lap segment id) for the bridge,
                                   so you appear on the road in real Zwift clients
  worlds/<name>/src/ghost_xyz.json positions for tools/build_world.py (the Godot world)

The lap segment id is looked up in zoffline's database from results your real client
posted during that same ride, so our lap times land on the same leaderboard.

Run through tools/import_zwift_ride.sh (needs the zoffline protobufs on PYTHONPATH).
"""
from __future__ import annotations

import argparse
import collections
import json
import math
import sqlite3
import sys
from pathlib import Path

from osm_ride_linux.zwift.proto import udp_node_msgs_pb2

HERE = Path(__file__).resolve().parent.parent


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("ghost", help="a zoffline ghost .bin of one of your real-Zwift rides")
    ap.add_argument("name", help="world name, e.g. seafoam_reverse")
    ap.add_argument("--db", default=None, help="zoffline database, to find the lap segment id")
    args = ap.parse_args()

    g = udp_node_msgs_pb2.Ghost()
    g.ParseFromString(Path(args.ghost).read_bytes())
    st = list(g.states)
    if len(st) < 20:
        print("That recording is too short to use.", file=sys.stderr)
        return 2
    s0 = st[0]
    lap_end = None
    for i, s in enumerate(st):
        if s.distance - s0.distance > 500 and math.hypot(s.x - s0.x, s.z - s0.z) < 2000:  # within 20 m
            # keep going while we're still getting closer to the start: the lap closes at the
            # nearest approach, not the first sample inside 20 m
            lap_end = i
            while lap_end + 1 < len(st) and math.hypot(st[lap_end + 1].x - s0.x, st[lap_end + 1].z - s0.z) < \
                    math.hypot(st[lap_end].x - s0.x, st[lap_end].z - s0.z):
                lap_end += 1
            break
    if lap_end is None:
        gap = math.hypot(st[-1].x - s0.x, st[-1].z - s0.z) / 100
        print(f"This recording doesn't come back to where it started: it covers "
              f"{st[-1].distance - s0.distance} m and ends {gap:.0f} m from the start. Ride the full "
              f"route once in Zwift and import that recording.", file=sys.stderr)
        return 2
    lap = st[:lap_end + 1]
    lap_m = lap[-1].distance - s0.distance
    lap_s = (lap[-1].worldTime - s0.worldTime) / 1000
    print(f"lap found: {lap_m} m in {lap_s / 60:.1f} min, route {s0.route}, course {(s0.f19 >> 16) & 255}")

    lap_segment_id = None
    if args.db and Path(args.db).exists():
        c = sqlite3.connect(f"file:{args.db}?mode=ro", uri=True)
        rows = c.execute(
            "SELECT segment_id, elapsed_ms FROM segment_result WHERE player_id = ? AND world_time BETWEEN ? AND ?",
            (g.player_id or s0.id, st[0].worldTime - 3_600_000, st[-1].worldTime + 3_600_000)).fetchall()
        laps = [sid for sid, ms in rows if 0.6 * lap_s * 1000 < ms < 1.6 * lap_s * 1000]
        if laps:
            lap_segment_id = collections.Counter(laps).most_common(1)[0][0]
            print(f"lap segment id from your real results: {lap_segment_id}")
        else:
            print("no lap results from the real client around this ride; lap times won't be posted")

    out = HERE / "worlds" / args.name
    (out / "src").mkdir(parents=True, exist_ok=True)
    samples = [{"distance": s.distance - s0.distance, "x": s.x, "y_altitude": s.y_altitude, "z": s.z,
                "roadTime": s.roadTime, "roadPosition": s.roadPosition, "f19": s.f19, "aux3": s.aux3,
                "heading": s.heading} for s in lap]
    (out / "zwift_route.json").write_text(json.dumps(
        {"route_id": s0.route, "lap_segment_id": lap_segment_id, "samples": samples}))
    (out / "src" / "ghost_xyz.json").write_text(json.dumps(
        [{"distance": s["distance"], "x": s["x"], "y_altitude": s["y_altitude"], "z": s["z"]} for s in samples]))
    print(f"LAP_M={lap_m}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
