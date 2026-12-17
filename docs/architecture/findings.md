# Findings register

Risks, drift and discrepancies found while compiling these docs (2026-11-15). The register is for triage only. Rows marked **Closed** or **Updated** were changed later; the date says when.

**Severity:**
- **High** = exposure or single point of failure with real impact
- **Med** = reliability or correctness problem
- **Low** = hygiene / documentation

## A. Security exposure

| # | Sev | Finding | Evidence | Suggested action |
|---|---|---|---|---|
| A1 | High | Host firewall isn't filtering on **docker, docker-internal, prusa3dbawkz**: the firewalld active zone has no interfaces bound. Docker-published ports also bypass firewalld on every host (including raspberrypi-ha :3000/:8080/:8091) | live `firewall-cmd`, `ss` | Bind interfaces to a zone in `firewall_hardened`; use DOCKER-USER chain rules or bind published ports to specific IPs |
| A2 | High | **wolfbawt Postgres published on 0.0.0.0:5432** on docker-internal | docker-stacks `docker-internal/wolfbawt` | Remove the `ports:` entry or bind to 127.0.0.1 |
| A3 | High | **Inline secrets committed** in docker-stacks: teslamate (encryption key, DB, Mailgun), plex claim token, code-server, peanut (Influx token), csadmin (bouncer key), wolfbawt, semaphore (default admin pw), `komodo/config.toml` (renovate-bot Gitea token) | docker-stacks compose files | Rotate, then move to Komodo env / `.env`. HANDOFF.md already lists "vault the credentials" |
| A4 | Med | Docker remote API listening on **:2376** on docker | live `ss` | Confirm TLS client-cert auth and who uses it; restrict to the admin VLAN at OPNsense |
| A5 | Med | Many internal admin apps have **no SSO gate** at the proxy: semaphore, komodo, truenas, synology, git, digx. **Updated 2026-12-12:** sab, zigbee and zwave are now SSO-gated (re-rendered by `enhanced_proxy_nginx`); readarr is retired | nginx-internal live config | Consider the gate for apps without strong auth |
| A6 | Med | Nextcloud AIO, AMP, HAOS and the gameserver update themselves outside Renovate/Komodo | — | Track versions; include in the patch cadence |
| A7 | Low | Unused open firewall ports: nginx-dmz **5202/tcp**, nginx-internal **3002/tcp**, gameserver **15000, 15777** | live firewalld vs `ss` | Remove from host_vars |
| A8 | Low | Synology SSH answered with "Too many authentication failures", and every RHEL/Synology SSH server warns about no post-quantum KEX | live | Cosmetic; consider updating OpenSSH or crypto policy |
| A9 | High | **NGINX2ROOT (CVE-2026-123007, CVE-2026-123633)**: unauthenticated RCE in nginx HTTP/2, affecting all releases 1.9.5–1.31.8. **Fixed in nginx 1.31.9.** A kernel SCTP use-after-free (no fix yet) escalates it to root. nginx-dmz and nginx-internal ran nginx.org 1.30.7 (1.30.9 on 2026-12-12, still affected), and rangernet-vps ran Alma 1.20.1, all with HTTP/2 on. HTTP/3, mail proxy and `mirror` are not used, so the other 3 CVEs don't apply | live `nginx -T` 2026-11-18; https://xint.io/blog/nginx2root-remote-code-execution | **Mitigation:** run `ansible/nginx2root_mitigation.yml`. It sets HTTP/2 off, adds `NGINX2ROOT` comments and blocks SCTP. The role default `enhanced_proxy_nginx_http2_enabled: false` keeps it off. **Revert** once `nginx -v` ≥ 1.31.9 (or a vendor backport) is installed. Scan with `grep -rn NGINX2ROOT /etc/nginx /etc/modprobe.d` |
| A10 | High | **Dirty Wrap (CVE-2026-145930)**: a kTLS (`net/tls`) page-cache write lets any local user, or a process in a default Docker container, overwrite the cached copy of a readable file (e.g. `/bin/su`) and get root on the host. Affects every kernel since 4.20. Fixed upstream in 80a141905909 (v7.4-rc6) and stable 6.1.195 / 6.6.165 / 6.12.122 / 6.18.68 / 7.3.9. On 2026-12-17 all six Ubuntu 24.04 hosts (docker 6.8.0-59, the rest 6.8.0-155) had `tls` **loaded** and no fixed kernel was offered. RHEL 9.9 (nginx-dmz, nginx-internal, rangernet-vps) and Alma 10.3 (gitea, ns02, packer-builder) had `tls` unloaded but loadable, and their changelogs did not list the CVE. The Pis' rpi kernel has no `tls` at all. **docker** was the worst case: it runs the most third-party containers, and it booted 6.8.0-59 (Apr 2025). The cause was that `linux-generic` and `linux-image-generic` were missing, removed before the dpkg logs begin (Dec 2025), so only `linux-headers-generic` updated and DKMS built modules for kernels that were never installed. **Updated 2026-12-17:** `linux-image-generic` reinstalled and docker rebooted into 6.8.0-155. The NVIDIA 570.195.03 holds and `/etc/apt/preferences.d/nvidia-driver-pin` (kept on purpose: newer drivers had Plex problems) were not touched; DKMS rebuilds 570 for each kernel | live `uname -r`, `lsmod`, `/proc/net/tls_stat`, kernel changelogs 2026-12-17; https://agus.red/DirtyWrap | **Mitigation:** run `ansible/dirtywrap_mitigation.yml` against both the `manual` and `prod` inventories. It writes `/etc/modprobe.d/dirtywrap-tls.conf` (`install tls /bin/false`) and unloads idle `tls`. Nothing in the lab uses kTLS or bonding, so there is no side effect. **Revert** once each host runs a kernel with the fix: `-e dirtywrap_state=absent` (with `--limit` per host). Scan with `grep -rn DIRTYWRAP /etc/modprobe.d`. Keep `linux-image-generic` installed on docker, or it stops receiving kernels again |

## B. Availability / single points of failure

| # | Sev | Finding | Evidence | Suggested action |
|---|---|---|---|---|
| B1 | High | **OPNsense, ns01 (docker-secure), HAOS and Veeam boot from TrueNAS iSCSI.** A TrueNAS outage takes out routing, primary DNS/DHCP and backups at the same time | vCenter datastores | Move OPNsense + ns01 to local datastores. **Progress 2026-11-15:** ns02 moved to chonkyboi/`ssd_local1`, so DNS now survives one host or NAS failure (PR #28 pins it in Terraform). Still open: ns01 and OPNsense; consider an OPNsense CARP pair on local disks, HA restart priorities (OPNsense highest), and an ns01/ns02 anti-affinity rule |
| B2 | High | OPNsense is a single VM on chonkyboi. If that host goes down, all routing goes down. DHCP failover to ns02 is manual | vCenter | Document recovery; consider HA/DRS affinity or a CARP pair |
| B3 | Med | docker-internal is the control plane (Komodo, Semaphore, oauth2-proxy, MQTT, logs) **and** docker hosts Keycloak. If either is lost, SSO and automation are lost | services | Document break-glass access (local admin accounts) |
| B4 | Med | ns02 was down or rebooting during the first survey (rebooted 15:01). From VLAN 20 only 10.37.20.254 answers SSH; .70.254 and .80.254 time out (asymmetric path) | live | Check why it rebooted; this is expected behaviour per the NIC/rp_filter design |
| B5 | Med | Terraform B2 backend has **no state locking** | `backend.hcl` | The concurrency group mitigates CI races; local runs can still collide |
| B6 | Low | crowdsec VM has **2 GB RAM** running Postgres + LAPI | vCenter / live | Bump to 4 GB |

## C. Operational issues / drift

| # | Sev | Finding | Evidence | Suggested action |
|---|---|---|---|---|
| C1 | Med | docker-internal has **two default routes** (VLAN 70 metric 100, VLAN 10 metric 200), and `systemd-resolved.service` has failed | live | Drop the gateway on the mgmt NIC; fix resolved |
| C2 | Med | docker host is on kernel **6.8.0-59** while the other Ubuntu hosts are on -149, so a reboot is pending. Failed unit `snap-core20-2769.mount` | live | Schedule a reboot (GPU host) |
| C3 | Med | Disk pressure: gitea `/` **70%** (it has filled up before), prusa3dbawkz `/` 65%, docker `/` 64% | live `df` | Clean up; alert on disk usage |
| C4 | Med | **VM sizing drift vs Terraform:** gitea is 8 vCPU / 12 GB in vCenter vs 4 / 6 GB in `prod.tfvars`; packer_builder is 12 / 18 GB vs 4 / 8 GB | vCenter vs tfvars | Update tfvars or confirm `ignore_changes`; check the drift-check output |
| C5 | Med | nginx-internal had **stale upstreams**: aap → 10.37.70.27, esxi → 10.37.70.17, vsphere → 10.37.70.14 (none exist; mgmt VLAN 10 isn't reachable from the proxy anyway). **Closed 2026-12-12:** aap/esxi/vsphere retired 2026-11-15; readarr, prusabawt and scrypted (all 502) retired 2026-12-12 via `enhanced_proxy_nginx_retired_domains`. Leftover DNS: internal `readarr.push-lab.com` → .24 still in Technitium; public `scrypted.push-lab.com` still a proxied Cloudflare record | live `nginx -T`, vCenter | Delete the leftover records |
| C6 | Low | ~~nginx-dmz `sso.push-lab.com` → .7:4180 (nothing listens), `request.ryanpampush.com` also references .7:3579~~. **Closed 2026-12-12:** sso retired, the 3579 reference is gone. Still there: unused upstreams `zerotier_backend`/`bigfile_backend` → .7:3000 in `enhanced_proxy_nginx_upstreams` (kept to match live) | live | Drop the two upstreams from `group_vars/nginxdmz/proxy_vars_enhanced.yml` |
| C7 | Med | ~~**nginx-dmz vhosts are mostly hand-managed.**~~ **Closed 2026-12-12 for nginx:** both proxies are fully rendered by `enhanced_proxy_nginx` (push-lab_2_0 PRs #35, #36); `--check --diff` reports `changed=0`. Still open: most certificates outside rangernet.dev are hand-issued (host-local acme.sh), and **OPNsense NAT is not in IaC** | repo vs live | Bring certificate issuance and NAT into IaC |
| C8 | Low | The only VictoriaMetrics scrape target is CrowdSec. **Updated 2026-12-12:** vmalert now exists (LogsQL recording rules, incl. `nginx:requests:count5m`) and Grafana alerts are provisioned | docker-stacks | Add node-exporter |
| C9 | Low | Port 3000 is the default for both cargame and tracearr on docker-internal (tracearr is overridden to 3005 through env) | docker-stacks | Make it explicit in compose |
| C10 | Low | Periphery gets deployed to **gitea and packer_builder** because they're in `docker_hosts` | `komodo-periphery.yml` | Intended? |
| C11 | Low | prusa3dbawkz has a `copyparty_default` Docker network with no container | live | Prune |
| C12 | Low | NFS exports reference unknown hosts **10.37.70.10** (Synology `/volume1/ESXi`) and **10.37.70.11** (`/volume1/Backup`). `/nfs/docker` is mounted on docker but unused | showmount | Prune exports and the mount |
| C13 | Low | Gitea SSH host key for name `gitea` doesn't match (`~/.ssh/known_hosts` line 193); the IP entry does match | SSH survey | Verify the new key out-of-band, then refresh known_hosts |
| C14 | Med | **No json-file log rotation on docker-internal**: `daemon.json` sets DNS only. 809 MB of container logs (2026-12-12), 611 MB of it `komodo-mongo`, back to 2026-06 | live `du /var/lib/docker/containers/*/*-json.log` | Add `"log-opts": {"max-size": "20m", "max-file": "3"}` via Ansible (applies to containers created afterwards); docker host too. Container logs are in VictoriaLogs since 2026-12-13 |
| C15 | Low | **`logs.push-lab.com` doesn't resolve on ns02** (ns01 → 10.37.70.24). push-lab.com split-horizon records are kept by hand per server and don't replicate; the public wildcard means a missing internal record silently resolves to the WAN IP | `dig @10.37.20.254 logs.push-lab.com` (2026-12-13) | Add the record on ns02; diff the internal overrides between ns01 and ns02 |

## D. Documentation & inventory drift

| # | Finding | Where |
|---|---|---|
| D1 | `docs/README.md`, `overview.md`, `bootstrapping.md` describe a Gitea-only project | docs/ |
| D2 | `docs/diagrams/*.drawio` are stale: old dns02 name, missing VLANs and hosts, AWX/watchtower era. Superseded by this folder | docs/diagrams |
| D3 | `docs/ansible.md` references a `caddy_proxy` role that doesn't exist | docs/ansible.md |
| D4 | `docs/ci-cd.md` says orchestrate-* branches trigger the pipeline; only `main` does | docs/ci-cd.md |
| D5 | `docs/dns02-komodo.md` (both repos) uses the `dns02/` path; the real path is `ns02/technitium/` | docs |
| D6 | Wrong comments in host_vars: 10.37.70.5 labelled "nginx-internal", .24 labelled "nginx-external", .7 labelled "nginx dmz", .21 labelled "Ansible controller" (it's Veeam) | `ansible/inventories/*/host_vars/` |
| D7 | Broken symlink `inventories/manual/group_vars/all.yml` → `../../../group_vars/all.yml` (that path is a directory named `all/`) | inventories/manual |
| D8 | `debian` group_vars exist, but no inventory defines a `debian` group, so `update_debian.yml` targets nothing | ansible/ |
| D9 | `hosts_registry.yml`: docker_secure is 10.37.70.2 (canonical mgmt is 10.37.10.2, admin is 10.37.20.2); ns02 and HAOS (10.37.70.20) are missing; "Prusa 3D Printer" description is wrong (it's a Nextcloud/SFTP host) | registry |
| D10 | Hostnames differ from inventory names: nginx → `nginx-dmz`, raspberrypi-ha → `ai`, vCenter VM `dns02` → ns02 | live |
| D11 | docker-stacks `ENVIRONMENT.md` versions are stale (komodo 2.2.0 → 2.3.4, renovate 43 → 44, …); it still mentions Loki and dead ports 3010/3600 | docker-stacks |
| D12 | `truenas_proxy.yml` targets a host `truenas-proxy` that is in no inventory | ansible/ |
| D13 | The vDS has unused "Stage" port groups (VLAN 120–170, 1100) | vCenter |
| D14 | Docs said `localdomain` records are "records-as-code via `hosts_registry.yml` → technitium.yml", but no playbook reads `aliases` or `dns_record` (the technitium role only creates secondary zones). None of docker-internal's 11 aliases existed; `victorialogs.localdomain` was added by hand 2026-12-13. Docs corrected; either write a sync or drop the `aliases` lists | `ansible/group_vars/all/hosts_registry.yml`, `roles/technitium/` |
