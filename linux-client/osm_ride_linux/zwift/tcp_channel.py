"""
The TCP "hello" handshake that opens zoffline's control channel. For a
simulated rider this is mostly a formality the server expects before UDP
telemetry is meaningful - the interesting live position stream is UDP
(see udp_channel.py). This module just opens it, says hello once, and
leaves the socket open (the server will keepalive-ping it; we don't need
to actively read from it for a basic bot).
"""
import socket
import struct

from . import crypto
from .crypto import ChannelType, DeviceType, InitializationVector
from .proto import udp_node_msgs_pb2


def open_tcp_hello(session, connect_port_override=None):
    """Returns the open, hello'd socket. `connect_port_override` exists
    because the server's advertised port doesn't always match what's
    actually listening (see session.py's note)."""
    port = connect_port_override or session.tcp_port
    sock = socket.create_connection((session.tcp_host, port), timeout=10)

    hello = udp_node_msgs_pb2.ClientToServer()
    hello.server_realm = 0  # "0 if not connected yet" per udp-node-msgs.proto
    hello.player_id = session.player_id
    hello.state.SetInParent()  # required field, no required subfields of its own
    hello.last_update = 0
    hello.last_player_update = 0

    # [0x01 constant][0x00 = hello type][protobuf] - no manual trailer; the
    # AES-GCM decrypt already yields 4 extra garbage bytes from the
    # truncated tag, which is what the server's own [2:-4] slice strips.
    inner = bytes([0x01, 0x00]) + hello.SerializeToString()

    iv = InitializationVector(DeviceType.Relay, ChannelType.TcpClient, 0, 0)
    packet = crypto.encode_packet(inner, session.key, iv, session.player_id, None, None)
    sock.sendall(struct.pack('!h', len(packet)) + packet)

    raw = sock.recv(4096)
    if not raw:
        sock.close()
        raise ConnectionError("TCP hello was rejected (connection closed with no response)")

    size = int.from_bytes(raw[0:2], "big")
    resp_packet = raw[2:2 + size]
    iv2 = InitializationVector(DeviceType.Relay, ChannelType.TcpServer, 0, 0)
    decoded = crypto.decode_packet(resp_packet, session.key, iv2)

    stc = udp_node_msgs_pb2.ServerToClient()
    stc.ParseFromString(decoded.payload[:-4])
    return sock, stc
