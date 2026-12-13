# 4. DNS & DHCP

Sources:
- `ansible/inventories/prod/host_vars/ns02.yml`
- `ansible/technitium.yml`
- `ansible/group_vars/all/hosts_registry.yml`
- `docs/ns-names.md`
- `docs/dns01-config-snapshot/`
- docker-stacks `docker-secure/technitium`, `ns02/technitium`

## Roles

| | ns01 | ns02 |
|---|---|---|
| Runs on | docker-secure VM (Ubuntu 24.04) | VM `dns02` (AlmaLinux 10.2, Terraform-managed) |
| Software | Technitium DNS Server (`technitium/dns-server:latest@sha256`), host network | same |
| Deployed by | Komodo stack `technitium-ns01` | Komodo stack `technitium-ns02` (Ansible role `technitium` handles host prep and config via API) |
| Addresses | `.2` on VLANs 10,20,30,40,50,60,70,80,100 | `.254` on the same VLANs |
| DNS role | **Primary** (SOA) for `localdomain` + reverse zones | **Secondary** (zone transfer from ns01) |
| DHCP | **Active** for 8 scopes | Mirror scopes **disabled**. Warm standby with a 5000 ms offer delay; a reservation-sync timer pulls reservations from ns01 |
| Web console | :5380 | :5380 on all IPs |
| Storage | named volume `technitium_config` | `/opt/technitium/config` (bind) |

## Resolution flow

```mermaid
flowchart LR
  client["Client on any VLAN<br/>DHCP gives DNS .2 + .254"]
  ns01["ns01 .2<br/>primary"]
  ns02["ns02 .254<br/>secondary"]
  cd["ControlD<br/>76.76.2.198<br/>76.76.10.198"]
  alloy["Alloy :1514<br/>→ VictoriaLogs"]

  client --> ns01
  client -. fallback .-> ns02
  ns01 -- "AXFR / IXFR localdomain + reverse" --> ns02
  ns01 -- "recursion / forward" --> cd
  ns02 -- forward --> cd
  ns01 -- "query logs (syslog)" --> alloy
  ns02 -- "query logs (syslog)" --> alloy
```

## Zones

| Zone | Type | Records come from |
|---|---|---|
| `localdomain` | Primary on ns01, secondary on ns02 | Hand-managed on ns01, replicated to ns02 by zone transfer. `hosts_registry.yml` declares hosts and aliases but **no playbook applies it** (findings D14) |
| `push-lab.com`, `ryanpampush.com`, `patreons7.club`, `rangernet.dev` | Forwarder zones with internal overrides (split horizon) | Hand-maintained in Technitium. `public_dns_records` in `hosts_registry.yml` documents them, but **no playbook applies it** |
| `10.37.X.in-addr.arpa` | Reverse, one per VLAN | Technitium |

Split horizon: internal clients resolve app hostnames straight to the LAN proxy IP and don't hairpin through the WAN.

| Target | Hostnames |
|---|---|
| nginx-internal 10.37.70.24 | code, dashboard, digx, dozzle, git, grafana, lidarr, logs, radarr, sab, semaphore, sonarr, switchboard, syno, truenas, zigbee, zwave (`.push-lab.com`), `mqtt.rangernet.dev`. Stale: `readarr` (vhost retired 2026-12-12; the record is still in Technitium and now gets the blank page) |
| nginx-dmz 10.37.70.5 | auth, cargame-dev, invite, n8n, plex (`.push-lab.com`), cloud / plex / request (`.ryanpampush.com`), `nc.patreons7.club` |
| Direct | `ha.push-lab.com` → 10.37.70.20, `satisfactory` → .19, `sso` → .7, `teslamate.ryanpampush.com` → .7, `logs.rangernet.dev` → .25 (plain http :9428 only; nothing on :443, so use `logs.push-lab.com`) |

Public (internet-facing) records are in Cloudflare; `*.push-lab.com` is a wildcard to the WAN IP. Which names are proxied (orange cloud) and which are DNS-only is in [ingress](07-ingress-auth-tls.md#cloudflare-proxied-status-public-dns-checked-2026-12-12) (checked 2026-12-12). `scrypted.push-lab.com` still has a proxied public record although its vhost is retired.

## DHCP failover

```mermaid
sequenceDiagram
  participant C as Client
  participant N1 as ns01 (active)
  participant N2 as ns02 (standby, scopes disabled)
  C->>N1: DHCPDISCOVER (broadcast on its VLAN)
  C->>N2: DHCPDISCOVER
  N1-->>C: DHCPOFFER (immediate)
  Note over N2: scopes disabled → no offer.<br/>If enabled during an outage, a 5 s offer delay<br/>lets ns01 win whenever it is alive
  N2->>N1: reservation sync (systemd timer, API)
```

Failover is manual: enable the ns02 scopes in Technitium. TODO(owner): confirm the runbook. `docs/dns02-secondary-and-dhcp-sync.md` has the design.

## Operations

- **Change a record:** add it on ns01 (web UI :5380 or the API); `localdomain` reaches ns02 by zone transfer, but split-horizon overrides (push-lab.com etc.) must be added on **both** servers. Then mirror it in `hosts_registry.yml` by hand: the Technitium template in Semaphore (project 1, template 13) deploys the server and secondary zones but does not apply records (findings D14). API tokens are Semaphore env `TECHNITIUM_API_TOKEN_NS01` / `_NS02`.
- **Upgrade Technitium:** Renovate bumps the digest in docker-stacks, then Komodo redeploys. Snapshots are at `/var/backups/technitium-*` on ns02.
- **Naming history:** dns01/dns02 were renamed to ns01/ns02 on 2026-09-07. The Terraform key is still `dns02` and the vCenter VM name is `dns02` (`docs/ns-names.md`).
