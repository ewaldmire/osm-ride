"""
Auth + login handshake against a zoffline server's REST API. This is the
part proven working against both a disposable local zoffline clone and a
real deployment earlier in this project - nothing here is guesswork.
"""
import os

import requests
import urllib3

from . import crypto
from .proto import login_pb2

urllib3.disable_warnings(urllib3.exceptions.InsecureRequestWarning)


class ZofflineSession:
    """One authenticated rider identity. Call `connect()` once, then use
    `.player_id`, `.key`, `.tcp_host`/`.tcp_port`."""

    def __init__(self, base_url, username, password):
        self.base_url = base_url.rstrip('/')
        self.username = username
        self.password = password
        self.access_token = None
        self.player_id = None
        self.key = None
        self.tcp_host = None
        self.tcp_port = None

    def signup(self, first_name, last_name, confirm_password=None):
        """Create a new zoffline account. Each simulated rider needs its
        own account/player_id to show up as a distinct profile - they
        can't all share one identity."""
        r = requests.post(
            f"{self.base_url}/signup/",
            data={
                "username": self.username,
                "password": self.password,
                "confirm_password": confirm_password or self.password,
                "first_name": first_name,
                "last_name": last_name,
            },
            verify=False,
            timeout=10,
            allow_redirects=False,
        )
        # 302 -> /login/ means success; a 302 back to /signup/ means it
        # already exists or validation failed - treat both as "proceed to
        # auth", since an existing account is fine for our purposes.
        return r.status_code == 302

    def authenticate(self):
        r = requests.post(
            f"{self.base_url}/auth/realms/zwift/protocol/openid-connect/token",
            data={
                "username": self.username,
                "password": self.password,
                "grant_type": "password",
                "client_id": "Game_Launcher",
            },
            verify=False,
            timeout=10,
        )
        r.raise_for_status()
        self.access_token = r.json()["access_token"]
        return self.access_token

    def login(self):
        """Generates our own AES key and hands it to the server - this is
        what sets up the encrypted relay channel for the TCP/UDP steps."""
        if not self.access_token:
            self.authenticate()
        self.key = os.urandom(32)
        req = login_pb2.LoginRequest()
        req.key = self.key
        r = requests.post(
            f"{self.base_url}/api/users/login",
            data=req.SerializeToString(),
            headers={
                "Authorization": f"Bearer {self.access_token}",
                "Content-Type": "application/x-protobuf",
            },
            verify=False,
            timeout=10,
        )
        r.raise_for_status()
        resp = login_pb2.LoginResponse()
        resp.ParseFromString(r.content)
        self.player_id = resp.relay_session_id
        node = resp.info.nodes.nodes[0]
        self.tcp_host = node.ip
        # NOTE: the advertised port may not match what's actually open on a
        # given deployment (seen in practice: advertises 3023, actual
        # listener is 3025, matching that server's docker-compose mapping).
        # Callers that hit a connection failure on the advertised port
        # should try the docker-compose default (3025) as a fallback.
        self.tcp_port = node.port
        return resp

    def get_profile(self):
        r = requests.get(
            f"{self.base_url}/api/profiles/me",
            headers={"Authorization": f"Bearer {self.access_token}", "Accept": "application/json"},
            verify=False,
            timeout=10,
        )
        r.raise_for_status()
        return r.json()

    def connect(self):
        self.authenticate()
        self.login()
        return self
