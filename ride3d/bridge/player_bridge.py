"""Two-way bridge: the Godot player rides on zoffline, on one of our own worlds.

- Logs into zoffline as the configured player account and opens a live session
  (the same RideDriver the bots use), on the world's own course id (e.g. 250).
- Godot sends its position to this bridge (UDP JSON on `godot_in_port`):
      {"d": distance_m, "v": speed_kmh, "p": power_w, "c": cadence_rpm}
- Every rider zoffline reports on the same course is forwarded to Godot (UDP JSON on
  `udp_port`) in the same shape live_bridge.py uses, so Godot's live mode just works.

Config (bridge/config.json, git-ignored):
    base_url, tcp_port_override, udp_port, godot_in_port,
    player_username, player_password, player_first, player_last,
    world (e.g. "central_park"), course (e.g. 250)

Run via ../run_live.sh --player.
"""
from __future__ import annotations

import asyncio
import json
import socket
import time
from pathlib import Path

import requests
import urllib3

from osm_ride_linux.zwift.ride_driver import RideDriver
from osm_ride_linux.zwift.xyz_route import WorldRoute

urllib3.disable_warnings(urllib3.exceptions.InsecureRequestWarning)
HERE = Path(__file__).resolve().parent


class Names:
    """Resolves rider ids to "F. Last" via zoffline's profile API, cached."""

    def __init__(self, base_url: str, username: str, password: str) -> None:
        self.base_url, self.username, self.password = base_url, username, password
        self.token = ""
        self.cache: dict[int, str] = {}

    def get(self, rider_id: int) -> str:
        if rider_id in self.cache:
            return self.cache[rider_id]
        name = f"Rider {rider_id}"
        try:
            if not self.token:
                self.token = requests.post(
                    f"{self.base_url}/auth/realms/zwift/protocol/openid-connect/token",
                    data={"username": self.username, "password": self.password,
                          "grant_type": "password", "client_id": "Game_Launcher"},
                    verify=False, timeout=10).json()["access_token"]
            r = requests.get(f"{self.base_url}/api/profiles/{rider_id}",
                             headers={"Authorization": f"Bearer {self.token}", "Accept": "application/json"},
                             verify=False, timeout=5)
            if r.ok and r.headers.get("content-type", "").startswith("application/json"):
                j = r.json()
                first, last = j.get("firstName", ""), j.get("lastName", "")
                name = f"{first[:1]}. {last}".strip(". ") if last else (first or name)
        except Exception:
            pass
        self.cache[rider_id] = name
        return name


async def main() -> int:
    cfg = json.loads((HERE / "config.json").read_text())
    world = cfg.get("world", "central_park")
    route = WorldRoute(HERE.parent / "worlds" / world / "route.json")
    names = Names(cfg["base_url"], cfg["player_username"], cfg["player_password"])

    inbox = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    inbox.bind(("127.0.0.1", int(cfg.get("godot_in_port", 47002))))
    inbox.setblocking(False)
    out = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    dest = ("127.0.0.1", int(cfg["udp_port"]))
    latest = {"d": 0.0, "v": 0.0, "p": 0, "c": 0.0, "t": 0.0}

    def position() -> tuple[float, float, int, float]:
        while True:
            try:
                msg = json.loads(inbox.recv(4096))
                latest.update(msg)
                latest["t"] = time.time()
            except (BlockingIOError, ValueError):
                break
        return float(latest["d"]), float(latest["v"]), int(latest["p"]), float(latest["c"])

    last_report = 0.0

    def on_tick(tick) -> None:
        nonlocal last_report
        riders = [{"id": o.rider_id, "name": names.get(o.rider_id), "x": o.x, "y": o.y_altitude, "z": o.z,
                   "distance": o.distance_m, "power": o.power} for o in tick.others]
        out.sendto(json.dumps({"t": time.time(), "riders": riders}).encode(), dest)
        if time.time() - last_report > 10:
            last_report = time.time()
            print(f"{time.strftime('%H:%M:%S')} player at {tick.distance_m:.0f} m, "
                  f"{len(riders)} riders: {', '.join(r['name'] for r in riders) or 'nobody'}", flush=True)

    driver = RideDriver(
        base_url=cfg["base_url"], username=cfg["player_username"], password=cfg["player_password"],
        first_name=cfg.get("player_first", "Player"), last_name=cfg.get("player_last", ""),
        route=route, tcp_port_override=cfg.get("tcp_port_override"), tick_seconds=0.5,
        course=int(cfg.get("course", 250)), position_source=position,
    )
    print(f"riding {world} on course {cfg.get('course', 250)} as {cfg['player_username']}", flush=True)
    await driver.run(on_tick)
    return 0


if __name__ == "__main__":
    raise SystemExit(asyncio.run(main()))
