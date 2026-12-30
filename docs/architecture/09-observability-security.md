# 9. Observability & security

## Telemetry pipeline

```mermaid
flowchart LR
  subgraph sources["Sources"]
    tech["Technitium ns01/ns02<br/>query log exporter"]
    sys["Host / app syslog"]
    ngx["nginx-dmz, nginx-internal<br/>access logs (vl_json)"]
    cs["CrowdSec LAPI<br/>:6060 metrics"]
    nut["nut-upsd :3493"]
    dmet["dockerd :9323 metrics"]
    dock["alloy-docker agents<br/>docker, docker-internal,<br/>docker-secure, ns02"]
  end
  subgraph di["docker-internal 10.37.70.25"]
    alloy["Alloy<br/>:1514 tcp/udp, :1515/udp"]
    vl[("VictoriaLogs :9428<br/>90 d, san tier")]
    vm[("VictoriaMetrics :8428<br/>+ Influx 8089, Graphite 2003, OpenTSDB 4242")]
    influx[("InfluxDB 2 :8086<br/>bucket SensorData")]
    peanut["PeaNUT :8080"]
    graf["Grafana :3002<br/>Keycloak OAuth"]
  end
  kuma["Uptime Kuma<br/>rangernet-vps"]
  dozzle["Dozzle<br/>docker + docker-internal :9999"]

  tech -- syslog --> alloy
  sys -- syslog --> alloy
  ngx -- "syslog RFC3164, UDP :1515" --> alloy
  alloy -- "Loki push API" --> vl
  dock -- "Loki push API<br/>victorialogs.localdomain" --> vl
  cs -- "scrape" --> vm
  cs -- "HTTP notifications (jsonline)" --> vl
  nut --> peanut -- "every 10 s" --> influx
  graf --> vl & vm & influx
  dmet -. "not scraped" .-> vm
```

| Component | Host:port | Notes |
|---|---|---|
| Alloy 1.22.1 | .25:1514 tcp/udp (syslog), **.25:1515/udp (nginx access logs, RFC3164, JSON body)**, :12345 (UI) | Forwards to VictoriaLogs through its Loki-compatible endpoint. Config: docker-stacks `docker-internal/alloy/config.alloy` |
| alloy-docker (Alloy 1.22.1) | every Docker host except rangernet-vps; UI 127.0.0.1:12346 | Container stdout/stderr → VictoriaLogs. See [Docker container logs](#docker-container-logs). Config: docker-stacks `shared/alloy-docker/` |
| VictoriaLogs 1.56 | .25:9428, https://logs.push-lab.com (nginx-internal, SSO `admin,devops`) | about 13 GB (2026-12-12), ~460 MB/day, 90-day retention (raised from 30 d on 2026-12-12; ~41 GB when full), san tier. Jobs include `opnsense`, `technitium`, **`docker`**, **`nginx`** (`log_type` `access` = JSON requests, `error` = plain-text nginx warn+) |
| VictoriaMetrics 1.158 + vmalert | .25:8428, vmalert :8880 | **Only scrape target is CrowdSec** (`prometheus.yml`). vmalert evaluates LogsQL recording rules against VictoriaLogs every 5 min (docker-stacks `victoriametrics/rules/security.yml`), e.g. `nginx:requests:count5m`, `fw:events:count5m`, `log:rows:count5m` |
| Grafana 13.2 | .25:3002, grafana.push-lab.com | Datasources: VictoriaMetrics, VictoriaLogs (plugin), InfluxDB |
| InfluxDB 2 | .25:8086 | UPS metrics from PeaNUT |
| TeslaMate Grafana | .7:3001 | Separate; reads TeslaMate Postgres |
| Uptime Kuma | VPS 127.0.0.1:3001 → uptime.push-lab.com | Off-site black-box monitoring. TODO(owner): list monitors |
| Dozzle | docker :9999 (SSO), docker-internal :9999 | Live container logs |
| Smokeping | .7:8281 | Latency |
| Komodo | komodo.push-lab.com | Container state per host; the Apprise alerter stack is defined but not deployed |
| CI alerts | `prod-drift-check` | Discord + PagerDuty on Terraform drift |

Gaps:
- No node-exporter or cAdvisor metrics. dockprom was decommissioned and nothing has replaced it.
- No Alertmanager. Alerts are Grafana-provisioned (Security folder) and go to apprise-api.

## nginx access logs

Since 2026-12-12 both proxies send every request to VictoriaLogs as well as to the on-host files (which CrowdSec reads; unchanged).

- **Sender:** the `enhanced_proxy_nginx` role (`enhanced_proxy_nginx_vlogs_enabled: true`, `enhanced_proxy_nginx_vlogs_server: 10.37.70.25:1515`). The http block defines `log_format vl_json` (JSON) and every server block gets `access_log syslog:server=10.37.70.25:1515,facility=local7,tag=nginx,severity=info vl_json;` next to its file log. A per-service `vlogs: false` leaves a vhost out (unused). Stream (mqtt, git SSH) and error logs are **not** shipped.
- **Fields:** `ts` (nginx finish time; `_time` is Alloy receive time), `server_name` (matched vhost, `_` for the default servers), `vhost` (`$host`, client-supplied), `client_ip`, `method`, `path`, `protocol`, `status`, `bytes_sent`, `request_time`, `upstream_addr`, `upstream_status`, `upstream_response_time`, `ssl_protocol`, `referer`, `user_agent`, `x_forwarded_for`, `cf_connecting_ip`, `cf_ray`. Stream labels: `job="nginx"`, `log_type="access"`, `hostname` (`nginx-dmz` / `nginx-internal`), `app="nginx"`.
- **Privacy:** `path` is `$request_uri` without the query string and `referer` is cut at `?`, because query strings carry Plex tokens. Paths can still contain share/hold tokens (Nextcloud `/s/…`, medianotifier). Client IPs and user agents are kept for 30 days (accepted 2026-12-12).
- **Queries:** `server_name` is a field, not a stream label: `{job="nginx"} server_name:="plex.ryanpampush.com" | stats by (ssl_protocol) count()`. `stats by (server_name)` prints `_` as "0". Query the recording rule with `last_over_time(nginx:requests:count5m[15m])`; it's evaluated every 300 s.
- **Health checks:** `grep -c 'send() failed' /var/log/nginx/error.log` stays 0 on both proxies; `log:rows:count5m{job="nginx"}` > 0. Delivery is UDP, so a lost datagram is a lost row (file and VictoriaLogs counts matched exactly in testing). Port 1515/udp is Docker-published, so anything that can reach docker-internal can forge rows (same as :1514).

## Docker container logs

Since 2026-12-13 every container's stdout/stderr goes to VictoriaLogs (Dozzle and `docker logs` are unchanged).

- **Agent:** one Alloy per Docker host: docker, docker-internal, docker-secure, ns02. One definition in docker-stacks `shared/alloy-docker/`, deployed by Komodo stacks `alloy-docker-internal`, `alloy-docker-docker`, `alloy-docker-ns01`, `alloy-docker-ns02` (same `run_directory`, env `HOST_LABEL`, `--force-recreate`, Gitea hooks 51–54). Runs as root with `docker.sock` (the `docker` GID differs per host). Positions in named volume `alloy-docker-data`.
- **Target:** `http://victorialogs.localdomain:9428/insert/loki/api/v1/push` (CNAME → docker-internal.localdomain, so the planned re-IP needs no change). Params: `_stream_fields=job,hostname,app,log_type`, `message_fields_prefix=log.`, `_msg_field=log.msg,log.message,…`.
- **Streams:** `job="docker"`, `hostname` (host), `app` (container name), `log_type="container"`. **Fields:** `stream` (stdout/stderr), `compose_project`, `compose_service`, and for JSON loggers the unpacked keys under `log.*` (prefixed because pino-style logs carry their own `hostname`).
- **Not shipped:** `komodo-mongo` (noise), the agent itself, and any container labelled `logs.ship: "false"` (currently lidarr: an unknown-`coverType` error loop writes ~3 MB/h). rangernet-vps: no route to :9428 short of a Tailscale grant to an unauthenticated API; if wanted, add an ingest-only basic-auth location on nginx-internal.
- **First start** keeps only the last 24 h (`stage.drop older_than`), because docker-internal's json logs are not rotated. Restarts resume from positions; expect a handful of duplicate lines (~1 % on a redeploy).
- **Queries:** `{job="docker", app="keycloak"}`, `{job="docker", hostname="ns02"}`, `{job="docker"} stream:stderr | stats by (hostname, app) count()`, `{job="docker", app="tracearr"} log.level:>=50`.
- **Health:** `curl 127.0.0.1:12346/-/ready` on each host; `{job="docker"} _time:10m | stats by (hostname) count()` lists the active hosts (docker-secure's two containers are often silent for a day).

## Security controls

```mermaid
flowchart TB
  inet(("Internet")) --> opn["OPNsense<br/>VLAN segmentation, NAT,<br/>CrowdSec bouncer (per diagrams)"]
  opn --> dmz["nginx-dmz<br/>CrowdSec agent + nftables bouncer"]
  vps["rangernet-vps<br/>agent + bouncer"] -- "Tailscale" --> lapi
  dmz -- "decisions" --> lapi["CrowdSec LAPI<br/>crowdsec 10.37.70.26:8080<br/>PostgreSQL"]
  int["nginx-internal<br/>agent + bouncer"] --> lapi
  dk["docker host agent"] --> lapi
  csadmin["csadmin UI<br/>docker-internal :5000"] --> lapi
```

| Layer | Control | Where defined |
|---|---|---|
| Perimeter | OPNsense VLAN rules, NAT | `group_vars/opnsense/vars.yml` (partial); the rest is in the UI |
| Edge IPS | CrowdSec agents + nftables bouncers on nginx-dmz, nginx-internal, docker and rangernet-vps; LAPI on `crowdsec` | role `crowdsec`, host_vars `crowdsec_enabled` |
| Host firewall | firewalld via `firewall_hardened` (allowlists, trusted VLANs, strict mode on VPS) | role defaults + host_vars |
| Docker-published ports | role `docker_port_guard`: own nftables table `inet docker_port_guard`, hook prerouting at raw priority, so it filters **before** Docker's DNAT, which firewalld cannot do. Now: docker-internal :8095 (osint) only from nginx-internal. Unit `docker-port-guard` | host_vars `docker_port_guard_rules`; `ansible/docker_port_guard.yml` (part of `site.yml`) |
| Identity | Keycloak realm `prod`, oauth2-proxy gate on internal admin apps | see [ingress](07-ingress-auth-tls.md) |
| Remote access | WireGuard (VLAN 90), Tailscale ACL tags | OPNsense / Tailscale admin |
| Secrets | Semaphore env, Komodo stack env, `.env` files on hosts, gitignored local files | **Not vaulted.** Some inline secrets are committed in docker-stacks (see findings) |
| Secret scanning | gitleaks pre-commit (this repo); `check-image-pins` (docker-stacks) | `.pre-commit-config.yaml` |
| Supply chain | Images pinned by digest; Renovate `minimumReleaseAge` 3 d; majors need approval | docker-stacks `renovate.json` |
| Patching | `update_all.yml` (Semaphore), ordered so the controller host goes last | `ansible/update_all.yml` |

See [findings](findings.md) for the gaps in these controls.
