#!/bin/bash
# Import one of your own real-Zwift rides (a zoffline ghost recording) as a route/world.
# Usage: tools/import_zwift_ride.sh <ghost.bin> <world-name> [zoffline.db]
#   then: ./run_live.sh --player --world=<world-name>   (with "world": "<world-name>" in bridge/config.json)
set -euo pipefail
DIR="$(cd "$(dirname "$0")/.." && pwd)"
OSM="$(cd "$DIR/../linux-client" && pwd)"
GHOST="$(realpath "$1")"; NAME="$2"; DB="${3:-}"
DBARGS=(); [ -n "$DB" ] && DBARGS=(--db "$(realpath "$DB")")
OUT=$(flatpak run --command=python3.13 --filesystem="$OSM" --filesystem="$DIR" \
  --filesystem="$(dirname "$GHOST")" ${DB:+--filesystem="$(dirname "$(realpath "$DB")")"} \
  --env=PYTHONPATH="$OSM:$OSM/.dev-deps" org.gnome.Platform//49 \
  "$DIR/tools/import_zwift_ride.py" "$GHOST" "$NAME" "${DBARGS[@]}")
echo "$OUT"
LAP_M=$(echo "$OUT" | sed -n 's/^LAP_M=//p')
"$(command -v python3.11 || command -v python3)" "$DIR/tools/build_world.py" --ghost-json "$DIR/worlds/$NAME/src/ghost_xyz.json" \
  --out "$DIR/worlds/$NAME" --lap-m "$LAP_M"
echo "done: ./run.sh --world=$NAME"
