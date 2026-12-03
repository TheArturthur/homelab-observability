#!/usr/bin/env bash
# Alerting deploy: homeserver + raspi3. Run from homeserver as the admin user: ./scripts/deploy-alerting.sh
# Asks for your sudo password once per node (Prometheus and Alertmanager run as root; reload = SIGHUP).
# Rollback: ./scripts/deploy-alerting.sh --rollback   (restores the .pre-deploy copies on both nodes and reloads)
set -euo pipefail
SRC="$(cd "$(dirname "$0")/.." && pwd)"
M=/opt/monitoring
FILES=(prometheus/rules/server_alerts.yml prometheus/rules/host_records.yml alertmanager/alertmanager.yml alertmanager/templates/telegram.tmpl)
PROMTOOL=$M/bin/prometheus/latest/promtool
AMTOOL=$M/bin/alertmanager/latest/amtool

if [[ "${1:-}" == "--rollback" ]]; then
  for f in "${FILES[@]}"; do cp -p "$M/$f.pre-deploy" "$M/$f"; done
  sudo systemctl reload prometheus alertmanager
  ssh -t raspi3 "for f in ${FILES[*]} prometheus/targets/blackbox-exporter.yaml; do cp -p $M/\$f.pre-deploy $M/\$f; done; sudo systemctl reload prometheus alertmanager"
  echo "Rolled back on both nodes."; exit 0
fi

echo "== homeserver"
for f in "${FILES[@]}"; do cp -p "$M/$f" "$M/$f.pre-deploy"; cp "$SRC/$f" "$M/$f"; done
$PROMTOOL check rules $M/prometheus/rules/*.yml >/dev/null
$AMTOOL check-config $M/alertmanager/alertmanager.yml >/dev/null
sudo systemctl reload prometheus alertmanager

echo "== raspi3"
ssh raspi3 "for f in ${FILES[*]} prometheus/targets/blackbox-exporter.yaml; do cp -p $M/\$f $M/\$f.pre-deploy; done"
for f in "${FILES[@]}"; do scp -q "$SRC/$f" "raspi3:$M/$f"; done
scp -q "$SRC/raspi3/targets/blackbox-exporter.yaml" "raspi3:$M/prometheus/targets/blackbox-exporter.yaml"
ssh -t raspi3 "$PROMTOOL check rules $M/prometheus/rules/*.yml >/dev/null && $AMTOOL check-config $M/alertmanager/alertmanager.yml >/dev/null && sudo systemctl reload prometheus alertmanager"

sleep 5
echo "== check"
for h in 127.0.0.1 raspi3; do
  curl -s "http://$h:9090/api/v1/status/runtimeinfo" | grep -o '"reloadConfigSuccess":[a-z]*' | sed "s/^/$h prometheus /"
done
curl -s http://127.0.0.1:9090/api/v1/rules | grep -o '"name":"\(critical\|minor\|digest\|monitoring-health\)"' | sort -u
echo "Done. Rollback: $0 --rollback"
