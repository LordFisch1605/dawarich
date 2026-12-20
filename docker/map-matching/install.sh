#!/usr/bin/env bash
# Installs the map matching host job (run as root on the Docker host).
set -euo pipefail
cd "$(dirname "$0")"
install -m 755 dawarich-map-matching /usr/local/sbin/dawarich-map-matching
install -m 644 dawarich-map-matching.service dawarich-map-matching.timer dawarich-map-matching.path /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now dawarich-map-matching.timer dawarich-map-matching.path
systemctl list-timers dawarich-map-matching.timer --no-pager
