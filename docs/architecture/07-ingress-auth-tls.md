# 7. Ingress, authentication & TLS

Sources:
- live `nginx -T` on both proxies and the VPS (proxies re-checked 2026-12-12)
- `ansible/group_vars/{nginx_internal,nginxdmz,reverse_proxies}/`
- `ansible/roles/{enhanced_proxy_nginx,acme_sh}`
- docker-stacks `oauth2proxy/`

## How the proxies are managed (since 2026-12-12)

Both proxies are fully under Ansible: `deploy_proxy_enhanced.yml` → role `enhanced_proxy_nginx` renders `nginx.conf`, every vhost, the shared oauth2 snippets, upstreams and stream forwards. Nothing in `/etc/nginx` is hand-managed any more (the only exception is the MQTTS stream block, written by `deploy_mqtt_proxy.yml`). Both run nginx.org **1.30.9** on RHEL 9.

| | nginx-dmz | nginx-internal |
|---|---|---|
| Inventory host / group | `nginx` / `nginxdmz` | `nginx-internal.localdomain` / `nginx_internal` |
| Vars | `group_vars/nginxdmz/proxy_vars_enhanced.yml` | `group_vars/nginx_internal/proxy_vars_enhanced.yml` |
| Semaphore | template 12 "Deploy Proxy Configs", survey `target_group=nginxdmz` | same template, `target_group=nginx_internal` (default) |
| Local run | `cd ansible && ANSIBLE_PRIVATE_KEY_FILE= ansible-playbook -i inventories/manual deploy_proxy_enhanced.yml -e target_group=nginxdmz -e ansible_user=push` | same with `-e target_group=nginx_internal` |

- **Service kinds.** Each `oauth2_services` entry has a `kind` (default `proxy`, the unified template). Others: `upstream_proxy` (named upstream from `enhanced_proxy_nginx_upstreams`), `plex`, `nextcloud`, `direct`, `static_root` (apex landing pages → caddy), `default_server` (port 80), `raw` (verbatim `server_config`). `enhanced_proxy_nginx_blank_default_443: true` adds `default-443.conf`.
- **Blank HTTPS default server.** An unknown hostname, bare IP or unknown SNI on :443 gets `200` with an empty body (`default-443.conf`, logs to `default-443.access.log`). Before 2026-12-12 it got the first vhost loaded (amp on dmz, code on internal).
- **Safe apply.** The role runs `nginx -t` before writing, tars `/etc/nginx` to `/root/nginx-pre-role-<epoch>.tgz` (keeps 5; dropped if nothing changed), restores and reloads it if validation or the reload fails, and proves the reload by comparing worker PIDs. `--check --diff` should report `changed=0` on both groups; anything else is drift.
- **Render without touching the host:** add `-e enhanced_proxy_nginx_render_dir=/tmp/render` and compare the tree.
- **Retiring a vhost:** remove it from `oauth2_services` **and** add the name to `enhanced_proxy_nginx_retired_domains`; the role then deletes the symlink and the `sites-available` file. Delete its DNS records separately.
- **Access logs** go to VictoriaLogs as well as the on-host files; see [observability](09-observability-security.md#nginx-access-logs).

## Entry points

| Path | Front door | Who uses it | Auth |
|---|---|---|---|
| Public web | Cloudflare DNS → OPNsense WAN NAT → **nginx-dmz 10.37.70.5** :443 | Internet | App-native (Plex, Keycloak, Nextcloud, …) |
| Public MQTT | → nginx-dmz :8883 (TLS stream) → Mosquitto .25:1883 | IoT/clients outside | Mosquitto auth |
| Internal web | split DNS → **nginx-internal 10.37.70.24** :443 | VLAN 20 admins, WireGuard | **Keycloak SSO via oauth2-proxy** (oauth2 mode) or app-native (traditional mode) |
| Internal git SSH | nginx-internal :2222 stream → gitea :2222 | devs, Komodo, runners | SSH keys |
| Off-site status | rangernet-vps nginx :443 → uptime-kuma | public | — |
| Remote admin | WireGuard (OPNsense, VLAN 90) / Tailscale | admin | keys |

## Public request flow

```mermaid
sequenceDiagram
  autonumber
  participant U as Internet client
  participant CF as Cloudflare DNS
  participant O as OPNsense (WAN NAT)
  participant D as nginx-dmz .5
  participant CS as CrowdSec bouncer
  participant B as Backend (e.g. Plex .7:32400)
  U->>CF: resolve plex.ryanpampush.com
  CF-->>U: home WAN IP (DNS-only record; proxied names get a Cloudflare IP instead)
  U->>O: TCP 443
  O->>D: DNAT → 10.37.70.5:443
  D->>CS: nftables bouncer drops banned IPs
  D->>B: proxy_pass (plain HTTP on LAN)
  B-->>U: response (TLS terminated at nginx-dmz)
```

### Cloudflare proxied status (public DNS, checked 2026-12-12)

| Status | Names |
|---|---|
| **Proxied** (orange cloud; clients connect to Cloudflare, nginx-dmz sees Cloudflare source IPs plus `CF-Connecting-IP` / `CF-Ray`) | auth, invite, request, amp, cargame-dev, wolfbawt (`.push-lab.com`); apex `push-lab.com`, `ryanpampush.com` |
| **DNS-only** (home WAN IP; clients connect directly) | plex.push-lab.com, plex.ryanpampush.com, request.ryanpampush.com, cloud.ryanpampush.com, nc.patreons7.club, mqtt.rangernet.dev; n8n, speedtest, medianotifier and any other `*.push-lab.com` name through the **wildcard** `*.push-lab.com` → WAN IP |
| No public A record | bigfile.patreons7.club, rangernet.dev apex |

Every made-up `*.push-lab.com` name resolves to the WAN IP and lands on the blank 443 default server. Spoofed-source SYN floods "from Cloudflare" (2026-12-12) show up at the firewall, not in nginx logs; compare `nginx:requests:count5m` against the firewall counters.

### nginx-dmz vhosts (live = Ansible)

| Hostname | Upstream | Kind |
|---|---|---|
| auth.push-lab.com | Keycloak 10.37.70.7:8082 | `upstream_proxy` |
| invite.push-lab.com | wizarr .7:5690 | `upstream_proxy` |
| n8n.push-lab.com | .7:5678 | `upstream_proxy` |
| plex.push-lab.com, plex.ryanpampush.com | .7:32400 (`plex_backend`) | `plex` (TLS 1.2/1.3 only since 2026-12-12) |
| request.push-lab.com | seerr .7:5055 (`request_backend`) | `upstream_proxy` |
| request.ryanpampush.com | seerr .7:5055 | `upstream_proxy` (direct `backend_host`) |
| speedtest.push-lab.com | .7:3006 | `raw` |
| amp.push-lab.com | linuxgameserver .19:8080 | `upstream_proxy` |
| nc.patreons7.club, bigfile.patreons7.club | Nextcloud AIO .28:11000 | `nextcloud` |
| cargame-dev.push-lab.com | .25:3000 | `proxy` |
| medianotifier.push-lab.com | .7:8088 | `proxy` |
| wolfbawt.push-lab.com | .25:8000 | `upstream_proxy` |
| push-lab.com, ryanpampush.com, rangernet.dev (+www) | caddy .25:8180 | `static_root` |
| `_` :80 / :443 | redirect to https / blank page; :80 also `/stub_status` | `default_server` / `default-443.conf` |
| **retired 2026-12-12** | sso.push-lab.com (nothing listened on .7:4180) | `enhanced_proxy_nginx_retired_domains` |

`conf.d/upstreams.conf` is rendered from `enhanced_proxy_nginx_upstreams`; `bigfile_backend` and `zerotier_backend` (→ .7:3000) are defined but unused. dmz keeps `enhanced_proxy_nginx_conf_d: oauth2.d` because its `nginx.conf` includes `conf.d/*.conf`; `conf.d/default.conf` is the unmodified package file and stays.
| :8883 stream | mosquitto .25:1883 | yes (`reverse_proxies/mqtt.yml`) |

## Internal request flow with SSO

```mermaid
sequenceDiagram
  autonumber
  participant A as Admin browser (VLAN 20)
  participant N as ns01/ns02
  participant I as nginx-internal .24
  participant P as oauth2-proxy .25:4180
  participant K as Keycloak .7:8082 (auth.push-lab.com)
  participant S as App (e.g. sonarr .7:8989)
  A->>N: sonarr.push-lab.com?
  N-->>A: 10.37.70.24 (split horizon)
  A->>I: GET https://sonarr.push-lab.com
  I->>P: auth_request /oauth2/auth (allowed_groups)
  P-->>I: 401 (no cookie)
  I-->>A: redirect → /oauth2/start
  A->>K: OIDC login (realm prod, client oauth2-proxy)
  K-->>A: code → callback
  A->>P: callback, cookie set for .push-lab.com
  A->>I: retry with cookie
  I->>P: auth_request → 202 + X-Auth-Request headers
  I->>S: proxy_pass
  S-->>A: page
```

### nginx-internal vhosts (live = Ansible)

Every entry declares its own `proxy_mode`. Whether a vhost is SSO-gated depends on `proxy_mode: oauth2` **and** `auth_type` other than `none` (git is `oauth2` + `none`: it gets the `/oauth2/` locations but `/` is not gated).

| Gate | Hostname → upstream |
|---|---|
| **Keycloak SSO** (`auth_request` → oauth2-proxy) | sonarr → .7:8989 · radarr → .7:7878 · lidarr → .7:8686 · code → .7:8443 · dozzle → .7:9999 (groups admin, devops) · osint → .25:8095 (group osint) · sab → .7:8085 · zigbee → 10.37.50.12:8080 · zwave → 10.37.50.12:8091 |
| **none at the proxy** (app auth) | dashboard → .7:3002 · grafana → .25:3002 · semaphore → .25:3004 · komodo → .25:9120 (`client_max_body_size 100M`) · switchboard → .25:8081 (Bifrost; per-vhost `proxy_timeout: 600s`) · tracearr → .25:3005 · medianotifier → .7:8088 · git → 10.37.80.4:3000 (+ `/v2/` registry, unlimited body) · truenas → .22:80 · synology → 10.37.20.4:5000 · zero → .25:3000 (`direct`) · digx → .25:2283 (`raw`) |
| apex landing (`static_root`) | push-lab.com, ryanpampush.com, rangernet.dev → caddy .25:8180 |
| default servers | `_` :80 → https redirect; `_` :443 → blank page (`default-443.conf`) |
| **retired** | 2026-11-15: aap, esxi, vsphere. Reach vCenter/ESXi directly at 10.37.10.35 / .17 / .18 from VLAN 20 or WireGuard; Management is unreachable from the DMZ proxy by design. 2026-12-12: readarr, prusabawt, scrypted (all returned 502). All via `enhanced_proxy_nginx_retired_domains` |
| streams | :2222 → gitea:2222 (`enhanced_proxy_nginx_stream_forwards`) · :8883 → mosquitto .25:1883 (`deploy_mqtt_proxy.yml`) |

> **Trap:** `enhanced_proxy_nginx` adds a `/health` → "OK" stub to every vhost that uses the unified template, which hides an app's own `/health`. The shared oauth2 snippets (`oauth2-locations.conf`, `oauth2-logout.conf`) are deleted only when **no** service in the whole list uses oauth2, so a filtered or `-e proxy_mode=traditional` run no longer breaks the gated vhosts. Still: don't pass `-e proxy_mode=…`; set the mode per service.

> **osint trusts the proxy:** the app has no login of its own and takes the user from the `X-Email` header that this vhost sets after SSO. So keep the group gate, and keep port 8095 closed to everything except nginx-internal (`docker_port_guard`, see [security](09-observability-security.md#security-controls)). Group membership is read at login: after adding somebody to the group, they have to sign out and in again, or they keep getting 403.

## Identity

- **Keycloak** 26.8 on docker (:8082, Postgres 18). Public hostname `auth.push-lab.com` (`KC_PROXY=edge`). Realm `prod`.
- **Clients:**
  - `oauth2-proxy` / `oauth2-proxy-multi-domain` (nginx-internal gate)
  - Grafana (generic OAuth; `groups` claim maps to Admin/Viewer)
  - media_notifier (OIDC)
- **oauth2-proxy** on docker-internal :4180: provider `keycloak-oidc`, cookie domain `.push-lab.com`. Secrets in the Komodo stack env.
- Not federated: Gitea, Semaphore, Komodo, TrueNAS and Synology use local accounts. TODO(owner): confirm.

## TLS

```mermaid
flowchart LR
  sem["Semaphore<br/>(ACME_CF_* env)"] --> role["acme_sh role"]
  role -- "DNS-01 TXT" --> cf["Cloudflare API"]
  le["Let's Encrypt"] -- validates --> cf
  role -- "wildcard cert" --> certs["/etc/nginx/ssl/&lt;domain&gt;/"]
  certs --> dmz["nginx-dmz"] & int["nginx-internal"]
```

| Domain | Cert | Managed by |
|---|---|---|
| `*.rangernet.dev` | wildcard, ec-256 | Ansible `acme_sh` (`group_vars/*/acme.yml`) |
| `*.push-lab.com` | wildcard (RSA-4096 on nginx-internal) | acme.sh on the host, **hand-issued** |
| `*.ryanpampush.com`, `*.patreons7.club` | wildcard | hand-issued on nginx-dmz; renewed by host-local acme.sh crons |

The role only **references** certificate paths (`ssl_certificates` in each group's vars); it doesn't issue or renew. Let's Encrypt certs carry no OCSP URL, so `ssl_stapling` on git/zero/digx produces 3 harmless `nginx -T` warnings on nginx-internal.
| uptime.push-lab.com (VPS) | TODO(owner) | VPS nginx |

Backends speak plain HTTP on the LAN. TLS terminates at the proxies, and Caddy runs with `auto_https off`.
