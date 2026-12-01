"""Live bridge: zoffline -> Godot client.

Polls zoffline's /relay/worlds (the same world list the real client uses for "Zwifters
nearby") and streams every rider's position to the Godot client as JSON over localhost UDP.
Optionally starts the RideDriver bot pack from osm-ride so there's someone to watch.

The watcher logs in as the configured account (the Godot player's own identity); that
rider is left out of the stream because Godot draws the local player itself.

Run via ../run_live.sh, which sets up the flatpak Python environment.
"""
from __future__ import annotations

import argparse
import json
import socket
import subprocess
import sys
import time
from pathlib import Path

import requests
import urllib3

from osm_ride_linux.zwift.proto import world_pb2

urllib3.disable_warnings(urllib3.exceptions.InsecureRequestWarning)
HERE = Path(__file__).resolve().parent


class Watcher:
    def __init__(self, base_url: str, username: str, password: str) -> None:
        self.base_url = base_url
        self.username = username
        self.password = password
        self.token = ""
        self.player_id = None

    def _auth(self) -> None:
        r = requests.post(
            f"{self.base_url}/auth/realms/zwift/protocol/openid-connect/token",
            data={"username": self.username, "password": self.password,
                  "grant_type": "password", "client_id": "Game_Launcher"},
            verify=False, timeout=10)
        r.raise_for_status()
        self.token = r.json()["access_token"]
        p = requests.get(f"{self.base_url}/api/profiles/me",
                         headers={"Authorization": f"Bearer {self.token}", "Accept": "application/json"},
                         verify=False, timeout=10)
        if p.ok:
            self.player_id = p.json().get("id")

    def riders(self) -> list[dict]:
        if not self.token:
            self._auth()
        r = requests.get(f"{self.base_url}/relay/worlds",
                         headers={"Authorization": f"Bearer {self.token}"}, verify=False, timeout=5)
        if r.status_code == 401:
            self.token = ""
            return self.riders()
        r.raise_for_status()
        wl = world_pb2.DropInWorldList()
        wl.ParseFromString(r.content)
        seen = {}
        for w in wl.worlds:
            for p in list(w.followees) + list(w.others) + list(w.pro_players):
                # ids >= 9,000,000 are zoffline markers (e.g. the "last ride" bookmark), not riders
                if p.id == self.player_id or p.id in seen or p.id >= 9_000_000:
                    continue
                seen[p.id] = {
                    "id": p.id,
                    "name": f"{p.firstName[:1]}. {p.lastName}".strip(". ") if p.lastName else p.firstName,
                    "x": p.x, "y": p.y_altitude, "z": p.z,
                    "distance": p.distance, "power": p.power,
                }
        return list(seen.values())


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", default=str(HERE / "config.json"))
    ap.add_argument("--bots", action="store_true", help="also start the osm-ride bot pack")
    ap.add_argument("--bot-duration", type=int, default=3600)
    ap.add_argument("--bot-spacing-m", type=float, default=15.0)
    args = ap.parse_args()
    cfg = json.loads(Path(args.config).read_text())

    bot_proc = None
    if args.bots:
        bot_proc = subprocess.Popen(
            [sys.executable, "-m", "osm_ride_linux.zwift_bot_pack",
             "--base-url", cfg["base_url"], "--tcp-port-override", str(cfg["tcp_port_override"]),
             "--duration", str(args.bot_duration), "--spacing-m", str(args.bot_spacing_m)],
            stdout=open(HERE / "bots.log", "w"), stderr=subprocess.STDOUT)
        print(f"bot pack started (pid {bot_proc.pid}), log: {HERE / 'bots.log'}", flush=True)

    watcher = Watcher(cfg["base_url"], cfg["watch_username"], cfg["watch_password"])
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    dest = ("127.0.0.1", int(cfg["udp_port"]))
    period = 1.0 / float(cfg["poll_hz"])
    last_report = 0.0
    try:
        while True:
            t0 = time.time()
            try:
                riders = watcher.riders()
                sock.sendto(json.dumps({"t": t0, "riders": riders}).encode(), dest)
                if t0 - last_report > 10:
                    names = ", ".join(r["name"] for r in riders) or "nobody"
                    print(f"{time.strftime('%H:%M:%S')} streaming {len(riders)} riders: {names}", flush=True)
                    last_report = t0
            except Exception as e:  # keep streaming through transient server hiccups
                print(f"poll failed: {e}", flush=True)
                time.sleep(1.0)
            time.sleep(max(0.0, period - (time.time() - t0)))
    except KeyboardInterrupt:
        pass
    finally:
        if bot_proc:
            bot_proc.terminate()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
