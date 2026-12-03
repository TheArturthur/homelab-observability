#!/bin/sh
# Pull the Prometheus alert rules from the monitoring git repo and install them on raspi3,
# only if promtool accepts them. Runs as the service user from monitoring-rules-sync.service; the
# service reloads Prometheus (as root) when this script leaves the .rules-changed flag.
# Only prometheus/rules/*.yml is synced: prometheus.yml, targets and alertmanager.yml stay per host.
set -eu
REPO=/home/monitoring/monitoring-repo
DEST=/opt/monitoring/prometheus/rules
PROMTOOL=/opt/monitoring/bin/prometheus/latest/promtool
FLAG="$REPO/.rules-changed"
export GIT_SSH_COMMAND="ssh -i $HOME/.ssh/monitoring_deploy -o IdentitiesOnly=yes -o BatchMode=yes"

git -C "$REPO" pull --ff-only --quiet

changed=0
for f in "$REPO"/prometheus/rules/*.yml; do
  cmp -s "$f" "$DEST/$(basename "$f")" || changed=1
done
[ "$changed" = 1 ] || exit 0

# A rule file promtool rejects never reaches Prometheus; the unit fails and the old rules stay.
"$PROMTOOL" check rules "$REPO"/prometheus/rules/*.yml >/dev/null
for f in "$REPO"/prometheus/rules/*.yml; do
  install -m 644 "$f" "$DEST/"
done
touch "$FLAG"
echo "rules updated to $(git -C "$REPO" rev-parse --short HEAD)"
