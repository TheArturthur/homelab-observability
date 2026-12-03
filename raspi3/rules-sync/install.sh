#!/bin/sh
# One-time install on raspi3, run with sudo from the clone: sudo ./install.sh
set -eu
cd "$(dirname "$0")"
install -m 644 monitoring-rules-sync.service monitoring-rules-sync.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now monitoring-rules-sync.timer
systemctl start monitoring-rules-sync.service
systemctl --no-pager status monitoring-rules-sync.service | tail -5
