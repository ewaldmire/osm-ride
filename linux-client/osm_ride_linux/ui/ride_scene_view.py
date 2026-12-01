"""Embeds the Three.js ride scene (scene_assets/zwift_ride.html) in a WebKit WebView, the same
recipe RideMapView uses for the MapLibre map: one shared HTML/JS file does the actual rendering,
this class just pushes JS calls into it. See zwift_ride.html's own comment for what this
deliberately does and doesn't show.
"""

from __future__ import annotations

import json
from pathlib import Path

import gi

gi.require_version("Gtk", "4.0")
gi.require_version("WebKit", "6.0")
from gi.repository import Gtk, WebKit  # noqa: E402

_SCENE_HTML_PATH = Path(__file__).parent / "scene_assets" / "zwift_ride.html"


class RideSceneView(Gtk.Box):
    def __init__(self) -> None:
        super().__init__(hexpand=True, vexpand=True)

        self._content_manager = WebKit.UserContentManager()
        self._content_manager.register_script_message_handler("pageReady")
        self._content_manager.connect("script-message-received::pageReady", self._on_page_ready)

        self.webview = WebKit.WebView(user_content_manager=self._content_manager, hexpand=True, vexpand=True)
        self.append(self.webview)

        self._page_loaded = False
        self._pending_scripts: list[str] = []
        self.webview.load_uri(f"file://{_SCENE_HTML_PATH}")

    def _on_page_ready(self, _manager: WebKit.UserContentManager, _js_value) -> None:  # noqa: ANN001
        self._page_loaded = True
        pending, self._pending_scripts = self._pending_scripts, []
        for script in pending:
            self.webview.evaluate_javascript(script, -1)

    def _run_js(self, script: str) -> None:
        if not self._page_loaded:
            self._pending_scripts.append(script)
            return
        self.webview.evaluate_javascript(script, -1)

    def set_route(self, points: list[tuple[float, float, float]]) -> None:
        self._run_js(f"window.setRoute({json.dumps(points)});")

    def update_self(self, x: float, y_altitude: float, z: float) -> None:
        self._run_js(f"window.updateSelf({x}, {y_altitude}, {z});")

    def update_others(self, riders: list[dict]) -> None:
        self._run_js(f"window.updateOthers({json.dumps(riders)});")
