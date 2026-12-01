#!/bin/bash
# Live mode: start the zoffline bridge (and the bot pack with --bots), then the Godot client.
#   ./run_live.sh                      ride locally, live riders from zoffline around you
#   ./run_live.sh --bots               ...and start the osm-ride bot pack too
#   ./run_live.sh --follow=Rogers      spectate a live rider (name match, case-insensitive)
# Closing the Godot window stops the bridge (and the bots it started).
DIR="$(cd "$(dirname "$0")" && pwd)"
OSM="$(cd "$DIR/../linux-client" && pwd)"
BRIDGE_ARGS=()
GODOT_ARGS=(--live)
WINDOW_ARGS=()
for a in "$@"; do
  case "$a" in
    --bots) BRIDGE_ARGS+=(--bots) ;;
    --follow=*) GODOT_ARGS+=("$a") ;;
    --left-half) WINDOW_ARGS=(--position 0,60 --resolution 950x534) ;;   # beside Zwift on the right
  esac
done

flatpak run --command=python3.13 --share=network \
  --filesystem="$OSM" --filesystem="$DIR" \
  --env=PYTHONPATH="$OSM:$OSM/.dev-deps" \
  org.gnome.Platform//49 -u "$DIR/bridge/live_bridge.py" "${BRIDGE_ARGS[@]}" \
  > "$DIR/bridge/bridge.log" 2>&1 &
BRIDGE_PID=$!
trap 'kill $BRIDGE_PID 2>/dev/null' EXIT

flatpak run --filesystem="$DIR" org.godotengine.Godot --path "$DIR" "${WINDOW_ARGS[@]}" -- "${GODOT_ARGS[@]}"
