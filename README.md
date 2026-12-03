# homelab-observability

Configuration for the monitoring stack that runs my homelab: Prometheus, Alertmanager, blackbox/JSON/SNMP/node exporters, Loki with Alloy for logs, and a second Prometheus + Alertmanager on a Raspberry Pi that watches the main server from outside the house.

This is a sanitized copy of a private repository. Domains, IPs, chat IDs, credentials and internal ticket references were replaced with placeholders (`example.com`, `192.0.2.x`, `.env.example`), and every encrypted secret file was left out. Hostnames such as `homeserver`, `homenas` and `raspi3` are the real role names of the machines.

## What it covers

- **Metrics**: one Prometheus on the main server (`homeserver`) scrapes Linux, Windows, Docker, a Synology NAS (via SNMP), HTTP/ICMP probes and a handful of application endpoints.
- **Alerting**: a single rule file with a severity contract (only `critical` pages a human), routed by Alertmanager to Telegram, ntfy, an Uptime Kuma heartbeat monitor and an internal automation webhook.
- **Logs**: Loki (single binary, filesystem storage) fed by Grafana Alloy.
- **Redundancy**: a Raspberry Pi (`raspi3`) at a different location runs its own Prometheus and Alertmanager, pulls the same alert rules from git, probes the main server from outside, and is federated back into the main Prometheus.

## Architecture

```mermaid
flowchart LR
    subgraph home["Main site"]
        T["Targets<br/>node / windows / docker exporters<br/>blackbox (HTTP, ICMP)<br/>SNMP exporter (Synology NAS)<br/>JSON exporter, Jellyfin, Paperless, ..."]
        FSD[("file_sd target files<br/>prometheus/targets/*.yaml")]
        P["Prometheus<br/>(homeserver)"]
        AM["Alertmanager<br/>(homeserver)"]
        G["Grafana"]
        ALLOY["Alloy<br/>(/var/log tail)"]
        LOKI["Loki"]
        KUMA["Uptime Kuma push monitor<br/>(on the NAS)"]
        FSD -. discovery .-> P
        T -->|scrape| P
        P -->|rules fire| AM
        P --> G
        ALLOY --> LOKI
        LOKI -. ruler .-> AM
    end

    subgraph away["Off-site"]
        P3["Prometheus<br/>(raspi3)"]
        AM3["Alertmanager<br/>(raspi3)"]
        SYNC["rules-sync<br/>systemd timer, 15 min"]
        P3 --> AM3
        SYNC -->|git pull + promtool check| P3
    end

    GIT[("this git repo<br/>prometheus/rules/")]
    GIT --> SYNC
    P3 -->|ping homeserver over VPN| home
    P3 -->|"/federate {prometheus=raspi3}"| P
    P --> AM3

    AM -->|critical| TG["Telegram"]
    AM -->|"Alertmanager Notifications Failing"| NTFY["ntfy"]
    AM -->|"Watchdog every 5 min"| KUMA
    AM -->|critical / high| WH["Internal automation webhook"]
    AM -->|warning / info| DASH["Dashboard adapter<br/>(polls the Alertmanager API)"]
    KUMA -->|heartbeat missing| TG
    AM3 --> TG
```

Prometheus sends every alert to both Alertmanagers (`homeserver:9093` and `raspi3:9093`), see `prometheus/prometheus.yml`.

## Directory map

| Path | Contents |
|---|---|
| `prometheus/prometheus.yml` | Global config: 1 m scrape/evaluation interval, `prometheus` external label, rule and `scrape_config_files` globs, both Alertmanagers |
| `prometheus/scrape_configs/` | One file per job type; each job selects its targets by the `jobname` label |
| `prometheus/targets/` | `file_sd` target files: the only place to edit when a host is added or removed. `*.yaml_disabled` is the convention for a parked target file |
| `prometheus/rules/server_alerts.yml` | The alert rules (31 rules in 4 groups: heartbeat, critical, monitoring-health, minor) |
| `prometheus/rules/host_records.yml` | Recording rules that normalise Linux, Windows and Synology metrics to one `homelab_*` naming |
| `prometheus/web-config*.yml` | Prometheus web configs: basic auth only, or TLS + basic auth (bcrypt hashes are placeholders) |
| `alertmanager/alertmanager.yml` | Routing tree, inhibit rules and receivers |
| `alertmanager/templates/` | `telegram.tmpl` (HTML message used by the Telegram receiver) and `email.tmpl` (HTML mail template derived from the Mailgun transactional templates, MIT) |
| `exporters/blackbox-exporter/` | Probe modules: `http_test`, `http_401_test`, `icmp` |
| `exporters/json-exporter/` | Module that turns the Jellyfin `/Sessions` JSON into metrics |
| `exporters/synology-dsm-exporter/` | Small Python exporter that publishes the DSM version, decoded from an SNMP exporter response |
| `loki/` | Loki config (native and compose variants), Alloy pipeline, and a Promtail sample |
| `raspi3/` | Off-site node: its blackbox targets and the `rules-sync` service, timer and installer |
| `scripts/deploy-alerting.sh` | Copies rules, Alertmanager config and template to both nodes, validates them with `promtool` / `amtool` before reloading, and can roll back |
| `.env.example` | Placeholder variables and the secret-file paths the configs expect |

## Design choices

**File-based service discovery.** Every scrape job uses `file_sd_configs` with `refresh_interval: 1m` and filters targets with a `keep` relabel on the `jobname` label. Adding a host means editing a YAML file under `prometheus/targets/`; no Prometheus restart. The relabel rules derive `host`, `port` and `instance` from `__address__`, so every series carries the same labels and alert rules can be written once.

**Secrets are never in the config.** Receivers and scrape jobs use `*_file` options (`bot_token_file`, `url_file`, `password_file`, `credentials_file`) pointing at paths such as `/run/secrets/telegram_bot_token`. In the private repository those values are committed only as SOPS-encrypted files (age recipient, `.*\.sops` creation rule); the public copy has none of them. Prometheus' own web config holds bcrypt hashes with one read-only user per consumer (Grafana, a dashboard adapter, automation agents, the Pi), so each can be revoked alone.

**Severity contract and alert routing.** Documented at the top of `server_alerts.yml` and implemented in `alertmanager.yml`:

- `critical` goes to Telegram. Critical alerts are grouped per alert, host and Prometheus with a 15-minute `group_interval`, so an alert that disappears for less than 15 minutes does not send a false "resolved".
- `warning` and `info` have no notification integration; they stay in Alertmanager's API where a dashboard adapter reads them.
- `Alertmanager Notifications Failing` also goes to ntfy, because Telegram may be the thing that is failing.
- `critical` and `high` are additionally posted to an internal automation webhook (`continue: true`).
- Inhibit rules suppress lower severities for the same alert/service/instance, everything else for a host that is unreachable, and the Pi's copy of an alert when the main server reports it.

**Off-site dead man's switch.** The `Watchdog` alert (`vector(1)`) always fires. Alertmanager posts it every 5 minutes to an Uptime Kuma push monitor running on the NAS. If the server, Prometheus or Alertmanager stops, the beats stop and Kuma raises the alarm from a different machine. On top of that, `raspi3` is in another location, pings the main server over the VPN and runs its own Prometheus/Alertmanager pair (`Host Unreachable` explicitly uses the Pi's view of the VPN ping).

**Alert rules are synced, config is per host.** `raspi3/rules-sync/sync.sh` runs from a systemd timer every 15 minutes: `git pull --ff-only`, copy only if a rule file changed, and only after `promtool check rules` passes. A rejected file fails the unit and the old rules stay in place. The service reloads Prometheus only when the script left a change flag. The sync script leaves targets and `prometheus.yml` per host; `scripts/deploy-alerting.sh` pushes the Alertmanager config and template.

**Watching the watchers.** The `monitoring-health` group alerts on failed notifications, a failed config reload and failing rule evaluations. Backup alerts fire when the metric is stale and also when it is absent (`or absent(...)`), because no proof of a backup is treated as no backup. Rules for NAS RAID/disk status, bad-sector growth and `predict_linear` disk-fill detection sit in the `critical` group.

**One naming layer for mixed hosts.** `host_records.yml` uses `or` chains so Linux (`node_*`), Windows (`windows_*`, legacy `wmi_*`) and Synology (SNMP) targets all produce the same `homelab_*` series, and the alert rules reference only those.

## Not included

- No Grafana configuration or dashboards. Grafana appears here only as a read-only Prometheus consumer and as a link in the alert messages.
- No Thanos. The configs here are a plain Prometheus pair with federation.
- `snmp.yml` (about 900 KB, generated by the snmp_exporter generator) and the stock `telegraf.conf` were left out. The scrape job expects a module named `synology` and an auth named `public_v2`.
- Helper scripts referenced in comments (restic backup and restore test, the Ollama GPU probe, the Hyper Backup mail exporter) are not part of this copy; the alert rules only show which metrics they are expected to export.
- The email template is included, but `alertmanager.yml` currently has no email receiver.
- `loki/alloy/config.alloy`: the metrics scrape in the sample has no `forward_to` target; only the log pipeline is wired.

## Adapting it

1. Replace the placeholders: `example.com`, `192.0.2.10`, hostnames in `prometheus/targets/*.yaml`, and the Telegram `chat_id` in `alertmanager/alertmanager.yml` (Alertmanager does not expand environment variables, so set it inline or render the file with `envsubst`).
2. Create the secret files listed in `.env.example` at the paths the configs reference (or change the paths), and generate the bcrypt hashes for the `web-config*.yml` files with `htpasswd -nBC 10 ""`.
3. Edit `prometheus/targets/` for your hosts. Start from `node-exporter.yaml` and `blackbox-exporter.yaml`; to park a target file, rename it to `.yaml_disabled`.
4. Adjust thresholds in `server_alerts.yml`. Check the file with `promtool check rules prometheus/rules/*.yml`, and the Alertmanager file with `amtool check-config`.
5. If you do not want a second site, drop `raspi3/`, the `raspi3:` entries in `prometheus.yml` and `targets/alertmanager.yaml`, the federation job in `scrape_configs/prometheus.yml`, and the inhibit rules that mention `prometheus="raspi3"`.
6. `scripts/deploy-alerting.sh` assumes `/opt/monitoring`, an SSH alias `raspi3` and systemd units named `prometheus` and `alertmanager`; edit the variables at the top.

Verified in this copy: `promtool check rules` passes for both rule files and all YAML files parse.
