"""Headless launcher for a pack of RideDriver-based riders - no GTK/scene, just real connections
riding the real route so they show up as "others" in a live RideSceneView elsewhere. Unlike
zoffline-client/bot.py's rider_sim.py (which never sets real x/y/z), these use the same XyzRoute
+ roadTime fix as ride_driver.py, so they're genuinely positioned on the road, not just "online."

Usage:
    python3 -m osm_ride_linux.zwift_bot_pack --base-url https://secure.zwift.com \
        --tcp-port-override 3025 --duration 120
"""

from __future__ import annotations

import argparse
from pathlib import Path
import os
import json
import asyncio
import sys

from .zwift.ride_driver import RideDriver
from .zwift.xyz_route import WorldRoute, XyzRoute

# The 12 existing characters from zoffline-client's avengers_setup.py/phase2_avengers_setup.py -
# same accounts, reused here so they ride with real x/z instead of rider_sim.py's (0,0,0).
def _load_roster() -> list[tuple[str, str, str, str, float]]:
    """Bot accounts come from a local, untracked config file - never from the repo.
    Format: see linux-client/zwift_bots.example.json. Override the path with OSM_RIDE_BOTS."""
    path = Path(os.environ.get("OSM_RIDE_BOTS", Path.home() / ".config/osm-ride/zwift_bots.json"))
    if not path.exists():
        return []
    return [(b["username"], b["password"], b["first_name"], b.get("last_name", ""), float(b["speed_kmh"]))
            for b in json.loads(path.read_text())]


# The simulated riders (zoffline accounts created by zoffline-client's avengers_setup.py /
# phase2_avengers_setup.py), loaded from ~/.config/osm-ride/zwift_bots.json.
ROSTER = _load_roster()

# Spread riders out a bit along the route (not all stacked at distance 0) rather than evenly
# around the whole 12.18km loop, so they cluster into a visible pack near the start instead of
# scattering to where only one or two are ever "nearby" at once.
START_SPACING_M = 15.0


async def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-url", required=True)
    ap.add_argument("--tcp-port-override", type=int, default=None)
    ap.add_argument("--duration", type=int, default=120)
    ap.add_argument("--base-start-distance-m", type=float, default=0.0)
    ap.add_argument("--spacing-m", type=float, default=START_SPACING_M,
                     help="distance between each rider's start - 0 stacks everyone at the same spot")
    ap.add_argument("--speed-multiplier", type=float, default=1.0)
    ap.add_argument("--reverse", action="store_true",
                     help="our recorded route was captured riding forward - pass this when the "
                          "live course is set to Reverse")
    ap.add_argument("--route-json", default=None,
                    help="ride a ride3d world's route.json (e.g. ride3d/worlds/central_park/route.json) "
                         "instead of the recorded Seafoam route")
    ap.add_argument("--course", type=int, default=None,
                    help="course id to send (0-255); use one Zwift doesn't have, e.g. 250, for our own worlds")
    ap.add_argument("--count", type=int, default=0, help="only start the first N bots (0 = all)")
    args = ap.parse_args()

    route = WorldRoute(args.route_json) if args.route_json else XyzRoute()
    drivers = []
    tasks = []
    roster = ROSTER[:args.count] if args.count else ROSTER
    for i, (username, password, first, last, speed) in enumerate(roster):
        driver = RideDriver(
            base_url=args.base_url, username=username, password=password,
            first_name=first, last_name=last, route=route, speed_kmh=speed * args.speed_multiplier,
            tcp_port_override=args.tcp_port_override,
            start_distance_m=args.base_start_distance_m + i * args.spacing_m,
            reverse=args.reverse,
            course=args.course,
            # Keep the real-world distance covered per tick roughly constant regardless of
            # speed multiplier - at the default 1s tick, 4x speed means 4x the distance per
            # update, which quadruples how coarse linear interpolation's already-known "cuts
            # the corner on sharp bends" artifact looks (confirmed: it's exactly the known bad
            # bend the user kept seeing bots snap/reset at while watching B.Banner).
            tick_seconds=1.0 / args.speed_multiplier,
        )
        drivers.append(driver)

        def on_tick(tick, _first=first):
            print(f"{_first:10s} dist={tick.distance_m:7.1f}m others={len(tick.others)}", flush=True)

        tasks.append(asyncio.create_task(driver.run(on_tick)))

    await asyncio.sleep(args.duration)
    for driver in drivers:
        driver.stop()
    await asyncio.gather(*tasks, return_exceptions=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(asyncio.run(main()))
