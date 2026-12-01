"""
The live position/telemetry UDP channel. This is what actually makes a
rider show up as "online" and visible to Companion/other clients - the TCP
channel is mostly control-plane.
"""
import socket

from . import crypto
from .crypto import ChannelType, DeviceType, InitializationVector
from .proto import udp_node_msgs_pb2


class UdpChannel:
    def __init__(self, session, host, port):
        self.session = session
        self.host = host
        self.port = port
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.settimeout(2)
        self.send_sn = 0

    def send_state(self, state: udp_node_msgs_pb2.PlayerState, world_time_ms: int):
        msg = udp_node_msgs_pb2.ClientToServer()
        msg.server_realm = 1  # RealmID, per ZofflineConstants - "connected" value
        msg.player_id = self.session.player_id
        msg.world_time = world_time_ms
        msg.seqno = self.send_sn
        msg.state.CopyFrom(state)
        # Critical: the server's online-registration check compares
        # zo.world_time() (real server epoch ms) against THIS field, not
        # the outer message's world_time - if left unset (defaults to 0)
        # the check always fails silently, with no error anywhere.
        msg.state.worldTime = world_time_ms
        msg.last_update = world_time_ms
        msg.last_player_update = world_time_ms

        # UDP inner framing is simpler than TCP's hello: just one leading
        # byte (unchecked by the server, unlike TCP's type-discriminator
        # byte) then the protobuf. decode side strips it via payload[1:-4].
        inner = bytes([0x00]) + msg.SerializeToString()

        iv = InitializationVector(DeviceType.Relay, ChannelType.UdpClient, 0, self.send_sn)
        packet = crypto.encode_packet(inner, self.session.key, iv, self.session.player_id, None, self.send_sn)
        self.sock.sendto(packet, (self.host, self.port))
        self.send_sn += 1

    def try_recv(self):
        """Non-blocking-ish receive of the server's broadcast (nearby
        riders / keepalive). Returns a ServerToClient or None on timeout."""
        try:
            data, _ = self.sock.recvfrom(4096)
        except socket.timeout:
            return None
        iv = InitializationVector(DeviceType.Relay, ChannelType.UdpServer, 0, 0)
        decoded = crypto.decode_packet(data, self.session.key, iv)
        stc = udp_node_msgs_pb2.ServerToClient()
        stc.ParseFromString(decoded.payload[:-4])
        return stc

    def close(self):
        self.sock.close()
