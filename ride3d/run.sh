#!/bin/bash
# Run the Godot client.
#   ./run.sh                       Seafoam island
#   ./run.sh --world=<name>        an OpenStreetMap-built world from worlds/<name>/
#   ./run.sh --shots [...]         capture the preset screenshots into shots/ and quit
DIR="$(cd "$(dirname "$0")" && pwd)"
ARGS=()
for a in "$@"; do
  if [ "$a" = "--shots" ]; then ARGS+=("--shots=$DIR/shots"); else ARGS+=("$a"); fi
done
exec flatpak run --filesystem="$DIR" org.godotengine.Godot --path "$DIR" -- "${ARGS[@]}"
