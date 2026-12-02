"""Drives one live zoffline ride: connects, opens the TCP/UDP channels, then on every tick
advances along an XyzRoute by real distance (so the position is on the actual recorded road),
sends it as this rider's live PlayerState, and reports back both our own position and any nearby
riders' positions - the live data a 3D ride view needs.

All the networking here is blocking (requests/socket), not asyncio-native, so it's meant to be
run as a single long-lived coroutine via osm_ride_linux.util.async_bridge.AsyncBridge, with each
blocking step wrapped in asyncio.to_thread. `on_tick` is called after every tick - including from
the background thread - so GTK callers must marshal it themselves (e.g. via GLib.idle_add), the
same pattern AsyncBridge.submit()'s own on_done/on_error use.
"""

from __future__ import annotations

import asyncio
import math
import socket
import threading
import time

import requests
from collections.abc import Callable
from dataclasses import dataclass, field

from . import crypto
from .crypto import ChannelType, DeviceType, InitializationVector
from .proto import udp_node_msgs_pb2
from .session import ZofflineSession
from .tcp_channel import open_tcp_hello
from .udp_channel import UdpChannel
from .xyz_route import XyzRoute

# zoffline's own clock is NOT unix epoch - it's ms since 2014-10-22T15:34:35Z
# (int((time.time()-1414016075)*1000), baked into zoffline's own world_time()). Sending real
# unix-epoch ms here would satisfy the online-registration check by accident but defeat the
# server's 30s staleness sweep forever (see zoffline-client/README.md "Fixed bugs worth
# knowing about" for how that was found and confirmed live).
ZOFFLINE_EPOCH_OFFSET = 1414016075


@dataclass
class OtherRider:
    rider_id: int
    x: float
    y_altitude: float
    z: float
    distance_m: float = 0.0
    power: int = 0
    speed_kmh: float = 0.0


@dataclass
class RideTick:
    distance_m: float
    x: float
    y_altitude: float
    z: float
    speed_kmh: float
    others: list[OtherRider] = field(default_factory=list)
    rideons: list[tuple[int, str]] = field(default_factory=list)   # (from player id, "First Last")


class RideDriver:
    def __init__(
        self,
        base_url: str,
        username: str,
        password: str,
        first_name: str,
        last_name: str,
        route: XyzRoute | None = None,
        speed_kmh: float = 28.0,
        tcp_port_override: int | None = None,
        tick_seconds: float = 1.0,
        start_distance_m: float = 0.0,
        reverse: bool = False,
        course: int | None = None,
        position_source: Callable[[], tuple[float, float, int, float]] | None = None,
    ) -> None:
        """course: override the course id sent to zoffline (0-255; e.g. 250 for our own
        Central Park world - riders only see others on the same course).
        position_source: if given, called every tick for (distance_m, speed_kmh, power_w,
        cadence_rpm) instead of riding at a fixed speed - used by the Godot bridge to send
        the real player's position."""
        self.base_url = base_url
        self.username = username
        self.password = password
        self.first_name = first_name
        self.last_name = last_name
        self.route = route or XyzRoute()
        self.speed_kmh = speed_kmh
        self.tcp_port_override = tcp_port_override
        self.tick_seconds = tick_seconds
        self.start_distance_m = start_distance_m
        # The ghost recording our route data comes from was captured riding forward (no
        # "/reverse" subfolder in zoffline's own storage path for it - save_ghost() only adds
        # that when is_forward(state) is false) - but every screenshot tonight has shown "Seafoam
        # Circuit REVERSE" on the minimap. Negating distance before the route lookup (Python's
        # modulo wraps a negative dividend into [0, total_distance) automatically) walks our
        # forward-recorded points backward, matching the direction actually being ridden.
        self.reverse = reverse
        self.course = course
        self.position_source = position_source
        self._stop = False
        self.session: ZofflineSession | None = None
        self._rideons: list[tuple[int, str]] = []
        self._rideons_lock = threading.Lock()

    def stop(self) -> None:
        self._stop = True

    def give_rideon(self, to_player_id: int) -> bool:
        """Send a ride-on to another rider, using this session's own login token (a second
        login during the session makes zoffline ignore the session's packets)."""
        if self.session is None or not self.session.access_token:
            return False
        r = requests.post(f"{self.session.base_url}/api/profiles/{to_player_id}/activities/0/rideon",
                          json={"profileId": self.session.player_id},
                          headers={"Authorization": f"Bearer {self.session.access_token}"},
                          verify=False, timeout=10)
        return r.ok

    def api_post(self, path: str, data: bytes, content_type: str = "application/x-protobuf-lite"):
        """POST to zoffline as this session's player (its own token - see give_rideon)."""
        if self.session is None or not self.session.access_token:
            return None
        return requests.post(f"{self.session.base_url}{path}", data=data,
                             headers={"Authorization": f"Bearer {self.session.access_token}",
                                      "Content-Type": content_type},
                             verify=False, timeout=10)

    def _tcp_reader(self, sock, session) -> None:
        """zoffline pushes world updates (ride-ons, messages, keepalives) down the TCP
        connection. Each frame is [2-byte length][packet]; the packets carry no sequence
        number, so we count frames ourselves - the hello ack was 0."""
        sock.settimeout(1.0)
        buf = b""
        sn = 1
        while not self._stop:
            try:
                chunk = sock.recv(65536)
            except socket.timeout:
                continue
            except OSError:
                return
            if not chunk:
                return
            buf += chunk
            while len(buf) >= 2:
                size = int.from_bytes(buf[0:2], "big")
                if len(buf) < 2 + size:
                    break
                frame, buf = buf[2:2 + size], buf[2 + size:]
                iv = InitializationVector(DeviceType.Relay, ChannelType.TcpServer, 0, sn)
                sn += 1
                try:
                    stc = udp_node_msgs_pb2.ServerToClient()
                    stc.ParseFromString(crypto.decode_packet(frame, session.key, iv).payload[:-4])
                except Exception:
                    continue
                for upd in stc.updates:
                    if upd.wa_type == udp_node_msgs_pb2.WA_TYPE.WAT_RIDE_ON:
                        ro = udp_node_msgs_pb2.RideOn()
                        try:
                            ro.ParseFromString(upd.payload)
                        except Exception:
                            continue
                        with self._rideons_lock:
                            self._rideons.append((ro.player_id, f"{ro.firstName} {ro.lastName}".strip()))

    async def run(self, on_tick: Callable[[RideTick], None]) -> None:
        session = ZofflineSession(self.base_url, self.username, self.password)
        await asyncio.to_thread(session.signup, self.first_name, self.last_name)
        await asyncio.to_thread(session.connect)

        self.session = session
        tcp_sock, hello_ack = await asyncio.to_thread(open_tcp_hello, session, self.tcp_port_override)
        threading.Thread(target=self._tcp_reader, args=(tcp_sock, session), daemon=True).start()
        udp_port = 3024 if self.tcp_port_override else hello_ack.udp_config.relay_addresses[0].port
        udp = UdpChannel(session, session.tcp_host, udp_port)

        try:
            distance_m = self.start_distance_m
            seen: dict[int, tuple[float, OtherRider]] = {}
            # The server's UDP handler gates its *entire* online-registration block on
            # `if state.roadTime:` - leaving this at its protobuf default of 0 means every
            # packet is silently accepted (a valid ServerToClient reply still comes back) but
            # never added to `online{}`, so the rider never appears anywhere live. Found by
            # confirming the same send/recv round-trip standalone worked (got a reply) while
            # the live aggregate playerCount stayed 0 - the packet was fine, just never
            # registered.
            #
            # roadTime encodes POSITION along the road (a time-equivalent of distance, used by
            # the real client to compute "+X:XX ahead/behind" gaps between riders - is_ahead()
            # in zoffline's own source compares two riders' roadTime directly), not elapsed
            # wall-clock time since the ride started. The original approach incremented it by a
            # fixed amount per tick regardless of speed - fine for just registering online, but
            # it meant every bot (started at the same moment, ticking at the same rate) had
            # nearly identical roadTime no matter how far they'd actually ridden, so the real
            # client showed a static, near-identical gap for all twelve instead of one that
            # diverged with their very different speeds. Tying it directly to actual distance
            # (via an arbitrary but consistent 10 m/s reference pace) makes the gap reflect real
            # position instead of time-since-connected.
            ROAD_TIME_REFERENCE_MPS = 10.0
            while not self._stop:
                ext = self.position_source() if self.position_source else None
                if ext is not None:
                    distance_m, self.speed_kmh = ext[0], ext[1]
                lookup_distance = -distance_m if self.reverse else distance_m
                x, y_altitude, z = self.route.at(lookup_distance)

                state = udp_node_msgs_pb2.PlayerState()
                state.id = session.player_id
                state.distance = int(distance_m)
                state.roadTime = int(distance_m / ROAD_TIME_REFERENCE_MPS * 100)
                road_fields = None
                if self.route.has_road_fields and not self.reverse:
                    # The real client's own road-relative values from the user's recording, at
                    # this distance. Before this, bots sent a made-up roadTime starting at 0 and
                    # INCREASING, while the real ride's roadTime starts ~560,000 and DECREASES
                    # (wrapping once per lap) - i.e. bots claimed to be at a different spot on
                    # road 201, moving the opposite way - plus roadPosition=0 and heading=0.
                    road_fields = self.route.road_state_at(lookup_distance)
                    state.roadTime = road_fields[0]
                # The server computes "nearby riders" relative to whichever state
                # `state.watchingRiderId` points at (standalone.py's `watching_state`), not this
                # rider's own position - a spectator/follow-camera feature. Left unset (0), it
                # resolves to no state at all, and nearby_distance(None, ...) always returns
                # False - so nobody is ever "nearby" to a client that never sets this. Setting it
                # to our own id is "watching myself", i.e. normal riding.
                state.watchingRiderId = session.player_id
                # These four fields (f19, world, route, aux3) are copied VERBATIM from a real
                # PlayerState sample in the Seafoam Circuit ghost recording (the actual Zwift
                # client's own values for this exact road), not reconstructed by guessing bit
                # layouts - found by reading zoffline-client/storage/1/ghosts/.../*.bin directly.
                # get_course(state) = (f19 & 0xff0000) >> 16 must be 6 (Watopia) for
                # nearby_distance() to even consider two riders before checking distance - our
                # bots previously left f19 at 0, so they could never be "nearby" to a real client
                # on Watopia (course 6), even though bots matched each other by the coincidence
                # of 0 == 0. `world` and `route`/`aux3` (road_id) also didn't match the real
                # client's own values, which may matter for the real client's own 3D rendering
                # even though the server's broadcast-inclusion check doesn't care about them.
                state.f19 = 393299
                state.world = 6
                state.route = getattr(self.route, "route_id", None) or -249285615
                state.aux3 = 16828703
                if self.course is not None:
                    # course id lives in bits 16-23 of f19; bit 2 = riding forward
                    state.f19 = (393299 & ~0xFF0000) | ((self.course & 0xFF) << 16) | 0x4
                    state.world = self.course
                    state.route = 0
                    state.roadTime = max(1, state.roadTime)   # 0 means "not riding" to zoffline
                if road_fields is not None:
                    state.f19 = road_fields[2]
                    state.aux3 = road_fields[3]
                    state.heading = road_fields[4]
                # Units are mm per hour - checked against the user's recording, where the
                # field is ~3.6M per m/s of real progress. The old km/h*1e6/3.6 was 3.6x low.
                state.speed = int(self.speed_kmh * 1_000_000)
                state.x = x
                state.y_altitude = y_altitude
                state.z = z
                # Interpolated from the real recording (see XyzRoute.road_position_at). Tried
                # scaling this dramatically with distance instead (a test, since the real
                # recorded values only vary ~2.6% across the whole 12km route) - confirmed worse
                # (user's own words: "that was regressive") - reverted back to the real values.
                state.roadPosition = self.route.road_position_at(lookup_distance)
                if road_fields is not None:
                    state.roadPosition = road_fields[1]
                # Never set before - defaults to 0, which is exactly what drives both the
                # w/kg readout AND the leg-pedaling animation in the real client, so bots
                # looked like they were coasting motionless. Rough, not physically precise,
                # but enough for both to read as "someone is actually riding this."
                cadence_rpm = 85 + math.sin(distance_m / 20.0) * 5
                state.cadenceUHz = int((cadence_rpm / 60) * 1_000_000)
                state.power = int(self.speed_kmh * 6 + math.sin(distance_m / 15.0) * 10)
                if ext is not None:
                    state.power = int(ext[2])
                    state.cadenceUHz = int((ext[3] / 60) * 1_000_000)

                world_time_ms = int((time.time() - ZOFFLINE_EPOCH_OFFSET) * 1000)
                await asyncio.to_thread(udp.send_state, state, world_time_ms)
                # Each server packet carries only some riders, so drain everything waiting and
                # remember riders for a few seconds - reading one packet per tick made the
                # visible set flicker (bots reported 1-3 of 3 others, the player sometimes 0).
                prev_timeout = udp.sock.gettimeout()
                udp.sock.settimeout(min(prev_timeout or 0.3, 0.3))
                resp = await asyncio.to_thread(udp.try_recv)
                udp.sock.settimeout(0.005)
                now = time.time()
                try:
                    for _ in range(32):
                        if resp is None:
                            break
                        for s in resp.states:
                            if s.id != session.player_id:
                                seen[s.id] = (now, OtherRider(rider_id=s.id, x=s.x, y_altitude=s.y_altitude, z=s.z,
                                                              distance_m=float(s.distance), power=int(s.power),
                                                              speed_kmh=s.speed / 1_000_000))
                        resp = await asyncio.to_thread(udp.try_recv)
                finally:
                    udp.sock.settimeout(prev_timeout)
                for rid in [k for k, (t, _o) in seen.items() if now - t > 4.0]:
                    del seen[rid]
                others = [o for _t, o in seen.values()]

                with self._rideons_lock:
                    rideons, self._rideons = self._rideons, []
                on_tick(RideTick(distance_m=distance_m, x=x, y_altitude=y_altitude, z=z,
                                  speed_kmh=self.speed_kmh, others=others, rideons=rideons))

                await asyncio.sleep(self.tick_seconds)
                if ext is None:
                    distance_m += self.speed_kmh * 1000 / 3600 * self.tick_seconds
        finally:
            udp.close()
            tcp_sock.close()
