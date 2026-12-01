"""
The custom AES-GCM packet encryption + framing scheme used for zoffline's
TCP telemetry channel and UDP position channel.

Copied/adapted from zoffline's own standalone.py (TCPHandler/UDPHandler) -
the server uses these same functions to decode what we send and encode what
it sends back, so reusing them verbatim for the client side is correct by
construction, not just convenient.
"""
import struct

from Crypto.Cipher import AES


class DeviceType:
    Relay = 1
    Zc = 2


class ChannelType:
    UdpClient = 1
    UdpServer = 2
    TcpClient = 3
    TcpServer = 4


class Packet:
    flags = None
    ri = None
    ci = None
    sn = None
    payload = None


class InitializationVector:
    """12-byte AES-GCM nonce: 2 reserved bytes + device type + channel type
    + connection id + sequence number. The sequence number is what keeps
    each packet's nonce unique - reusing one would be a real GCM break, so
    always pass an incrementing sn for repeated sends on one channel."""

    def __init__(self, dt=0, ct=0, ci=0, sn=0):
        self._dt = struct.pack('!h', dt)
        self._ct = struct.pack('!h', ct)
        self._ci = struct.pack('!h', ci)
        self._sn = struct.pack('!i', sn)

    @property
    def ct(self):
        return self._ct

    @ct.setter
    def ct(self, v):
        self._ct = struct.pack('!h', v)

    @property
    def ci(self):
        return self._ci

    @ci.setter
    def ci(self, v):
        self._ci = struct.pack('!h', v)

    @property
    def sn(self):
        return self._sn

    @sn.setter
    def sn(self, v):
        self._sn = struct.pack('!i', v)

    @property
    def data(self):
        return bytearray(2) + self._dt + self._ct + self._ci + self._sn


def decode_packet(data, key, iv):
    """Decrypt a packet. NOTE: the returned payload has 4 extra garbage
    bytes at the end - that's the truncated 4-byte GCM tag being decrypted
    as if it were more ciphertext (the server's own decode never verifies
    it, it's effectively unauthenticated past the first 4 tag bytes).
    Callers must strip those 4 bytes themselves; how many more bytes to
    strip/skip on the front depends on the message's own inner framing,
    which differs between TCP-hello, TCP-update, and UDP messages."""
    p = Packet()
    s = 1
    p.flags = data[0]
    if p.flags & 4:
        p.ri = int.from_bytes(data[s:s + 4], "big")
        s += 4
    if p.flags & 2:
        p.ci = int.from_bytes(data[s:s + 2], "big")
        iv.ci = p.ci
        s += 2
    if p.flags & 1:
        p.sn = int.from_bytes(data[s:s + 4], "big")
        iv.sn = p.sn
        s += 4
    aesgcm = AES.new(key, AES.MODE_GCM, iv.data)
    p.payload = aesgcm.decrypt(data[s:])
    return p


def encode_packet(payload, key, iv, ri, ci, sn):
    """Encrypt a plaintext payload. `ri` (relay/player id) only needs to be
    included on the first packet to a new (ip,port) pair so the server can
    look up which key to use, but it's harmless to always include. `sn`
    should increment every call on a given channel - it both keeps the GCM
    nonce unique and self-corrects the server's own sequence tracking even
    across UDP packet loss/reordering."""
    flags = 0
    header = b''
    if ri is not None:
        flags |= 4
        header += struct.pack('!i', ri)
    if ci is not None:
        flags |= 2
        header += struct.pack('!h', ci)
    if sn is not None:
        flags |= 1
        header += struct.pack('!i', sn)
    aesgcm = AES.new(key, AES.MODE_GCM, iv.data)
    header = struct.pack('b', flags) + header
    aesgcm.update(header)
    ep, tag = aesgcm.encrypt_and_digest(payload)
    return header + ep + tag[:4]
