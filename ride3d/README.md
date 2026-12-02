# Open Ride 3D (ride3d)

A Godot 4 ride view for osm-ride: a 3D world built from a real route plus OpenStreetMap
data, procedurally modelled riders and bikes, and a simulated "test trainer". Runs on
Linux (Forward+ renderer) and Android (Mobile renderer, tuned for a Pixel 6a).

## Run (Linux)

    ./run.sh                          # Seafoam island demo
    ./run.sh --world=central_park     # Central Park loop (OpenStreetMap demo world)
    ./run.sh --world=central_park --trainer   # start with the test trainer connected

Keys: W/S speed, C camera, T trainer, right-drag orbit, wheel zoom.
On Android it opens straight into Central Park with touch buttons.

## Build a world from your own route

    python3 tools/osm_route.py worlds/<name>/src/route.gpx lat,lon lat,lon ...   # or bring a GPX
    python3 tools/osm_fetch.py worlds/<name>/src/route.gpx worlds/<name>/src/osm.json
    python3 tools/build_osm_world.py worlds/<name>
    ./run.sh --world=<name>

Worlds you build stay on your machine: `worlds/` is git-ignored except for the public
Central Park demo. Needs Python 3 with numpy and pillow.

## Ride a real-Zwift route (import your own ride)

Every ride you do in the real Zwift client is saved by zoffline as a recording. Turn one
into a route for this client - it must cover at least one full lap of a loop:

    tools/import_zwift_ride.sh <zoffline storage>/<player>/ghosts/<course>/<route>/<ride>.bin <name> [zwift-offline.db]

This writes `worlds/<name>/` (git-ignored): the Godot world plus `zwift_route.json`, the
real road positions the bridge sends so real Zwift clients draw you on the road. Given the
zoffline database, it also finds the lap segment id your real client posted lap times
under, and the bridge then posts your lap times to the same leaderboard.

## Live zoffline mode

`run_live.sh` streams riders from a zoffline server into the client (see
`bridge/config.example.json`; copy it to `bridge/config.json`, which is git-ignored).

## Android builds

`.github/workflows/ride3d-android.yml` exports a signed APK on pushes to the
`godot-ride-view` branch and publishes it as a GitHub pre-release
(`ride3d-<date>`, `osm-ride-3d-<date>.apk`, app id `com.ewaldmire.osmride3d`).
It is signed with the repo's committed debug keystore, like osm-ride itself, so
updates install over each other.

## Credits

Map data © OpenStreetMap contributors, available under the Open Database License
(https://www.openstreetmap.org/copyright). Elevation: AWS Terrain Tiles.
Routing for the bundled demo route: BRouter.
