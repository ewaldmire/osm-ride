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
import sys
import json
import socket
import time
from pathlib import Path

import requests
import urllib3

from osm_ride_linux.zwift.proto import profile_pb2, segment_result_pb2
from osm_ride_linux.zwift.ride_driver import RideDriver
from osm_ride_linux.zwift.xyz_route import WorldRoute, XyzRoute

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
            # /api/profiles?id=N is what the real client uses to label other riders;
            # /api/profiles/<id> returns the *logged-in* user's own profile regardless of id.
            r = requests.get(f"{self.base_url}/api/profiles", params={"id": rider_id}, verify=False, timeout=5)
            if r.ok:
                profiles = profile_pb2.PlayerProfiles()
                profiles.ParseFromString(r.content)
                for p in profiles.profiles:
                    if p.id == rider_id:
                        first, last = p.first_name, p.last_name
                        name = f"{first[:1]}. {last}".strip(". ") if last else (first or name)
        except Exception:
            pass
        self.cache[rider_id] = name
        return name


def publish_profile(cfg: dict) -> None:
    """Make sure this account has a stored profile with a name (and a sane weight/height),
    so other clients can label us - zoffline serves other riders' names from the profile a
    client uploads, and fresh accounts have none."""
    base = cfg["base_url"]
    tok = requests.post(f"{base}/auth/realms/zwift/protocol/openid-connect/token",
                        data={"username": cfg["player_username"], "password": cfg["player_password"],
                              "grant_type": "password", "client_id": "Game_Launcher"},
                        verify=False, timeout=10).json()["access_token"]
    h = {"Authorization": f"Bearer {tok}"}
    r = requests.get(f"{base}/api/profiles/me", headers=dict(h, Accept="application/x-protobuf-lite"), verify=False, timeout=10)
    prof = profile_pb2.PlayerProfile()
    prof.ParseFromString(r.content)
    changed = False
    if not prof.first_name:
        prof.first_name = cfg.get("player_first", "Player"); changed = True
    if not prof.last_name and cfg.get("player_last"):
        prof.last_name = cfg["player_last"]; changed = True
    if prof.weight_in_grams == 0:
        prof.weight_in_grams = int(cfg.get("player_weight_kg", 75) * 1000); changed = True
    if prof.height_in_millimeters == 0:
        prof.height_in_millimeters = int(cfg.get("player_height_cm", 177) * 10); changed = True
    if changed:
        put = requests.put(f"{base}/api/profiles/{prof.id}", data=prof.SerializeToString(),
                           headers=dict(h, **{"Content-Type": "application/x-protobuf-lite"}), verify=False, timeout=10)
        print(f"profile for {prof.id}: {prof.first_name} {prof.last_name}, "
              f"{prof.weight_in_grams / 1000:.0f} kg -> HTTP {put.status_code}", flush=True)
    else:
        print(f"profile for {prof.id}: {prof.first_name} {prof.last_name}, {prof.weight_in_grams / 1000:.0f} kg", flush=True)


async def main() -> int:
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    cfg_path = Path(args[0]) if args else HERE / "config.json"
    cfg = json.loads(cfg_path.read_text())
    world = cfg.get("world", "central_park")
    imported = HERE.parent / "worlds" / world / "zwift_route.json"
    if world == "seafoam" or imported.exists():
        # A Zwift world (e.g. Watopia, course 6): ride a recording of a real-Zwift ride with its
        # real road fields so real Zwift clients draw us on the road. "seafoam" is the bundled
        # one; others come from tools/import_zwift_ride.sh.
        route, course = (XyzRoute(imported) if imported.exists() else XyzRoute()), None
    else:
        route, course = WorldRoute(HERE.parent / "worlds" / world / "route.json"), int(cfg.get("course", 250))
    if "--publish-profile" in sys.argv:
        # One-time setup per account (profiles persist on the server). Not done on every
        # start: a separate login right before the live session left zoffline ignoring the
        # session's packets.
        publish_profile(cfg)
        return 0
    names = Names(cfg["base_url"], cfg["player_username"], cfg["player_password"])

    inbox = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    inbox.bind(("127.0.0.1", int(cfg.get("godot_in_port", 47002))))
    inbox.setblocking(False)
    out = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    dest = ("127.0.0.1", int(cfg["udp_port"]))
    latest = {"d": 0.0, "v": 0.0, "p": 0, "c": 0.0, "t": 0.0}
    rideon_out: list[int] = []

    def position() -> tuple[float, float, int, float]:
        while True:
            try:
                msg = json.loads(inbox.recv(4096))
                if "rideon_to" in msg:          # Godot asked us to give a ride-on
                    rideon_out.append(int(msg["rideon_to"]))
                    continue
                latest.update(msg)
                latest["t"] = time.time()
            except (BlockingIOError, ValueError):
                break
        return float(latest["d"]), float(latest["v"]), int(latest["p"]), float(latest["c"])

    last_report = 0.0
    lap = {"start": None, "prev_d": None, "energy": 0.0, "prev_t": None}
    lap_segment_id = cfg.get("lap_segment_id_override") or getattr(route, "lap_segment_id", None)
    first, last = cfg.get("player_first", ""), cfg.get("player_last", "")

    def lap_bookkeeping(d: float) -> None:
        """Post a lap time (like the real client does) each time we cross the start line."""
        now = time.time()
        if lap["prev_t"] is not None:
            lap["energy"] += float(latest["p"]) * (now - lap["prev_t"])
        lap["prev_t"] = now
        total = route.total_distance
        crossed = lap["prev_d"] is not None and lap["prev_d"] > 0.8 * total and d < 0.2 * total
        lap["prev_d"] = d
        if not crossed:
            return
        if lap["start"] is not None and lap_segment_id is not None:
            elapsed = now - lap["start"]
            res = segment_result_pb2.SegmentResult(
                player_id=driver.session.player_id, server_realm=1, course_id=1, segment_id=lap_segment_id,
                first_name=(first[:1] or "?"), last_name=last or first, elapsed_ms=int(elapsed * 1000),
                power_source_model=1, weight_in_grams=int(cfg.get("player_weight_kg", 75) * 1000),
                avg_power=int(lap["energy"] / max(elapsed, 1)), is_male=True,
                time="1970-01-13T14:15:16Z", activity_id=-1)
            r = driver.api_post("/api/segment-results", res.SerializeToString())
            print(f"{time.strftime('%H:%M:%S')} lap {elapsed / 60:.1f} min, {res.avg_power} W avg -> "
                  f"{'posted' if r is not None and r.ok else 'FAILED'}", flush=True)
        lap["start"] = now
        lap["energy"] = 0.0
    my_name = f"{first} {last}".strip() or cfg["player_username"].split("@")[0]

    def on_tick(tick) -> None:
        nonlocal last_report
        lap_bookkeeping(tick.distance_m)
        for to_id in rideon_out:
            ok = driver.give_rideon(to_id)
            print(f"{time.strftime('%H:%M:%S')} gave ride-on to {names.get(to_id)}: {'ok' if ok else 'FAILED'}", flush=True)
        rideon_out.clear()
        got = [{"from_id": rid, "from": name or names.get(rid)} for rid, name in tick.rideons]
        for g in got:
            print(f"{time.strftime('%H:%M:%S')} received ride-on from {g['from']}", flush=True)
        riders = [{"id": o.rider_id, "name": names.get(o.rider_id), "x": o.x, "y": o.y_altitude, "z": o.z,
                   "distance": o.distance_m, "power": o.power} for o in tick.others]
        out.sendto(json.dumps({"t": time.time(), "me": my_name, "riders": riders, "rideons": got}).encode(), dest)
        if time.time() - last_report > 10:
            last_report = time.time()
            print(f"{time.strftime('%H:%M:%S')} player at {tick.distance_m:.0f} m, "
                  f"{len(riders)} riders: {', '.join(r['name'] for r in riders) or 'nobody'}", flush=True)

    driver = RideDriver(
        base_url=cfg["base_url"], username=cfg["player_username"], password=cfg["player_password"],
        first_name=cfg.get("player_first", "Player"), last_name=cfg.get("player_last", ""),
        route=route, tcp_port_override=cfg.get("tcp_port_override"), tick_seconds=0.5,
        course=course, position_source=position,
    )
    print(f"riding {world} on course {course if course is not None else '6 (Watopia)'} as {cfg['player_username']}", flush=True)
    await driver.run(on_tick)
    return 0


if __name__ == "__main__":
    raise SystemExit(asyncio.run(main()))
