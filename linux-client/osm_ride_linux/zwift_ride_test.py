"""Standalone test harness for the Three.js ride scene + live zoffline connection - not yet
wired into the main app's navigation (see ui/app.py/main_window.py), just a minimal window to
confirm RideSceneView + RideDriver actually work together before that integration step.

Usage:
    python3 -m osm_ride_linux.zwift_ride_test --base-url https://secure.zwift.com \
        --username you@example.com --password "$ZOFFLINE_PASSWORD" --first-name Mr --last-name E \
        --tcp-port-override 3025 --speed-kmh 28
"""

from __future__ import annotations

import argparse
import sys

import gi

gi.require_version("Gtk", "4.0")
gi.require_version("Adw", "1")
from gi.repository import Adw, GLib, Gtk  # noqa: E402

from .ui.ride_scene_view import RideSceneView  # noqa: E402
from .util.async_bridge import AsyncBridge  # noqa: E402
from .zwift.ride_driver import RideDriver, RideTick  # noqa: E402
from .zwift.xyz_route import XyzRoute  # noqa: E402


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-url", required=True)
    ap.add_argument("--username", required=True)
    ap.add_argument("--password", required=True)
    ap.add_argument("--first-name", default="Rider")
    ap.add_argument("--last-name", default="Test")
    ap.add_argument("--speed-kmh", type=float, default=28.0)
    ap.add_argument("--tcp-port-override", type=int, default=None)
    ap.add_argument("--start-distance-m", type=float, default=0.0)
    args = ap.parse_args()

    app = Adw.Application(application_id="com.ewaldmire.OsmRideLinux.ZwiftRideTest")
    bridge = AsyncBridge()
    route = XyzRoute()
    driver = RideDriver(
        base_url=args.base_url, username=args.username, password=args.password,
        first_name=args.first_name, last_name=args.last_name,
        route=route, speed_kmh=args.speed_kmh, tcp_port_override=args.tcp_port_override,
        start_distance_m=args.start_distance_m,
    )

    def do_activate(_app: Adw.Application) -> None:
        window = Adw.ApplicationWindow(application=app, default_width=1024, default_height=768,
                                        title="Zwift Ride Scene (test)")
        scene = RideSceneView()
        window.set_content(scene)
        window.present()

        scene.set_route(route.all_points())

        def on_tick(tick: RideTick) -> None:
            def apply() -> bool:
                scene.update_self(tick.x, tick.y_altitude, tick.z)
                scene.update_others([
                    {"id": o.rider_id, "x": o.x, "y_altitude": o.y_altitude, "z": o.z}
                    for o in tick.others
                ])
                return False
            GLib.idle_add(apply)

        def on_error(exc: BaseException) -> None:
            print(f"ride driver error: {exc!r}", file=sys.stderr)

        bridge.submit(driver.run(on_tick), on_error=on_error, marshal=GLib.idle_add)

    app.connect("activate", do_activate)

    def do_shutdown(_app: Adw.Application) -> None:
        driver.stop()
        bridge.stop()

    app.connect("shutdown", do_shutdown)
    return app.run(None)


if __name__ == "__main__":
    raise SystemExit(main())
