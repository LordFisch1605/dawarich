# Map matching host job

Map matching (`Tracks::MapMatcher`) needs the routing engines Valhalla and OpenRailRouting,
which together take about 3 GB of RAM. They need not run all day: this host job starts them,
lets Dawarich match every pending Track, and stops them again.

- `dawarich-map-matching`: the run. Starts the engine containers, waits until they answer,
  runs `bin/rails map_matching:run[15]` in `dawarich_app` (matches every pending Track, then
  keeps matching Tracks that settle meanwhile until none came for 15 minutes), stops the
  engines. They are stopped even when the run fails or is killed.
- `dawarich-map-matching.timer`: every night at 02:00.
- `dawarich-map-matching.path`: starts a run when the app writes
  `storage/map_matching/request`, i.e. when an admin presses **Run now** in
  Settings > Background jobs. The card there shows the state from `host.json` and
  `progress.json` in the same folder.

Install or update (as root, from a checkout of this branch):

    sudo docker/map-matching/install.sh

The engines are ordinary containers with `restart: unless-stopped`: once stopped by the run
they stay stopped across reboots. Run by hand: `sudo systemctl start dawarich-map-matching`
(waits until the run ends); its log: `journalctl -u dawarich-map-matching`.

Settings, as environment variables of the service (`systemctl edit dawarich-map-matching`):
`APP_CONTAINER`, `ENGINE_CONTAINERS`, `RUN_DIR` (the request/state folder in the storage
volume; the path unit names it too), `IDLE_MINUTES`, `READY_TIMEOUT`, `READY_URLS`.
