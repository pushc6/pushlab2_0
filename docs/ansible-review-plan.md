# Ansible review: urgent and reliability fixes

Execution plan and progress log. Written so an agent with no earlier context can pick up any task.

## Context

A review of `ansible/` in `/Users/push/github/push-lab_2_0` (2026-12-22, commit `6ea827a`) compared the roles with live hosts, read-only. Lint and syntax checks pass, so the problems are in behaviour.

**Decided by the user:** urgent + reliability scope; key-only SSH on all Linux hosts; OS updates come out of `site.yml`.

## Rules for the executing agent

1. Read this file, then `CLAUDE.md` and `docs/architecture/ARCHITECTURE.ai.md` (§9 traps). Line numbers may have moved, so find code by task name.
2. **The tracked copy is `docs/ansible-review-plan.md`** once task 0.1 is done. Use and update it, not the copy in `~/.claude/plans/`. If it is not on `main` yet, it is on branch `docs/ansible-review-plan`: start the phase 1 branch from there.
3. Take the first task that isn't done and whose dependencies are. Set it to `in progress` before starting.
4. **After each task, update this file in the same commit:** its status, plus a Progress log line with date, task, commit/PR, what you verified and any surprises. `done` means its check passed. Use `blocked` with a reason if stuck.
5. One branch and PR per phase, run in order (phases 2 and 3 both edit `site.yml`). Don't merge PRs yourself.
6. **Ask the user before every change to a live host**, including applies through Semaphore and any deletion. Read-only SSH (`push@<ip>`, `sudo -n`) and `--check --diff` are fine.
7. Look up module and library syntax in Context7 (project rule). No secrets in this file.
8. **Check mode skips `command` and `shell`**, returning `rc=0` and empty output, so a `--check` run can pass without testing anything. Before relying on one, add `check_mode: false` to every read-only probe in the roles it covers, and skip asserts about changes that weren't made when `ansible_check_mode` is true.

> **Don't run "Full Site" (Semaphore template 1) until 2.6 is done.** Until 1.6, also don't run `gitea.yml` or `bootstrap_gitea_only.yml` against gitea, apart from the check in 1.5 and the approved apply in 1.6.

## Status

| Task | What | Depends on | Status |
|---|---|---|---|
| 0.1 | Commit this plan to the repo | - | done |
| 1.1 | Gitea: pin version, block downgrades | 0.1 | todo |
| 1.2 | Gitea: consistent backup, space, retention | 1.1 | todo |
| 1.3 | Data disk: safe selection, UUID mount | 0.1 | todo |
| 1.4 | packer_builder variable names | 0.1 | todo |
| 1.5 | Phase 1 live check-mode run | 1.1-1.4 | todo |
| 1.6 | Apply phase 1 to gitea | 1.5, PR merged | todo |
| 2.1 | `ssh_hardening` role | 1.6 | todo |
| 2.2 | Firewall: working lockout check | 1.6 | todo |
| 2.3 | Firewall: correct vars, then purge undeclared ports | 2.2, 2.4 | todo |
| 2.4 | Firewall: restorable backups, false safety claims | 2.2 | todo |
| 2.5 | Make `firewall_test.yml` a real dry run | 1.6 | todo |
| 2.6 | Roll out SSH, then firewall | 2.1-2.5, 3.1, U.1, PR merged | todo |
| 3.1 | Remove updates from `site.yml` (on the phase 2 branch) | 1.6 | todo |
| 3.2 | Disk check before updates | 2.6 | todo |
| 3.3 | Dirty Wrap mitigation in `site.yml` | 2.6 | todo |
| 3.4 | Technitium `no_log` | 2.6 | todo |
| 3.5 | CI and EE on ansible-core 2.20 | 2.6 | todo |
| 3.6 | Documentation | 3.1-3.5 | todo |
| U.1 | **User:** change the VPS root password | - | todo |
| U.2 | **User:** decide on CI auto-apply | 3.6 | todo |

## Phase 0

**0.1** Copy this file to `docs/ansible-review-plan.md` and commit it on branch `docs/ansible-review-plan`. Push and open the PR only with the user's OK.

## Phase 1: Gitea and data disk (`fix/gitea-disk-safety`)

**Live facts, gitea (10.37.80.4):** Gitea 1.27.3; `/` 35 G with 9.6 G free; `/var/lib/gitea` 50 G with 12 G used; fstab `UUID=cb1206c7-2e70-4021-990d-94045912c74f /var/lib/gitea xfs defaults,nofail 0 2`.

**1.1 Version.** `roles/gitea/defaults/main.yml` pins `1.24.6`, and `install.yml` ("Decide if Gitea update is needed") acts on `!=`. The regex in "Parse installed Gitea version" is over-escaped (`\\.` in single-quoted YAML), so it never matches and the installed version is always empty. That is why backups are named `gitea.bak--<epoch>`. An empty version never triggers an update, so today the role neither upgrades nor downgrades an existing install.
- **Fix the regex and the pin in the same commit.** With only the regex fixed, a run would try to downgrade 1.27.3 to 1.24.6. Use `[0-9]+[.][0-9]+[.][0-9]+`, which needs no escaping.
- Pin `1.27.3`. Update only if the binary is missing or the target is newer (`is version(..., '>')`).
- Fail with a clear message on a downgrade unless `gitea_allow_downgrade: true` (new default `false`). Document that a downgrade also needs a database restore.
- An empty version probe must never trigger an upgrade. If the binary exists but its version can't be read, fail before changing anything, so a broken parser can't stay hidden. Update `meta/argument_specs.yml`.
- **Unexplained:** Gitea went to 1.27.3 on 2026-09-19 with this role's backup naming, though the repo has pinned 1.24.6 since 2025-11-04. Ask the user to check Semaphore's extra vars, environments and surveys for `gitea_version` or `gitea_auto_update`.
- *Check:* scratch playbook, **not** in check mode, using the real `gitea --version` output `gitea version 1.27.3 built with go1.26.7-X:jsonv2 : bindata`. Cover older, equal, newer, missing binary and empty probe.

**1.2 Backup** (`roles/gitea/tasks/install.yml`). `tar` runs before "Stop Gitea service", so SQLite is copied live. The space check compares about 12 G of source with 9.6 G free on `/`, so real upgrades would be blocked too once 1.1 fixes the version check.
- Order: space check, download to a temp path with checksum, stop, back up, swap binary, start. Use block/rescue, with two cases:
  - Failure **before** the new binary first starts: restore the old binary and restart Gitea.
  - Failure **after** it starts: the database may already be migrated, and the old binary won't run against it. Restore data and `app.ini` from the backup just taken along with the binary, or stop and fail loudly. Never restore only the binary.
- Write a manual rollback runbook that works over SSH. Semaphore clones from Gitea, so it can't be used to fix a Gitea outage.
- Fresh install: skip stop, backup and binary restore when the binary doesn't exist. Stopping a unit that isn't installed fails.
- Move `gitea_backup_dir` somewhere with room. The data disk has 39 G free, but then exclude the backup directory from the tar. Ask the user, since a same-disk backup doesn't survive disk loss.
- Size it first: `data/packages` alone is 9.9 GB, so three full archives plus one in progress may not fit. Measure the compressed size, then keep fewer, exclude `data/packages`, or use NFS. The space check must also exclude the backup directory.
- Keep the newest `gitea_backup_keep` archives and binaries (3 if they fit). The first prune deletes files in `/var/backups` and `/usr/local/bin`: **show the user the list first.**
- *Check:* on a scratch VM, a fresh install, an upgrade, and a forced failure before and after the first start. Nothing else exercises this path, because the pin equals the live version.

**1.3 Data disk** (`roles/mount_data_disk/tasks/main.yml`). It picks a disk by size (last match wins), runs `mkfs` on any `blkid` failure, and mounts by `/dev/sdX`.
- Assert exactly one match. Run `mkfs` only when `blkid -p` returns 2 and the disk has no partitions; fail on other errors.
- Mount by UUID with `defaults,nofail` and passno 2, so the live fstab line is unchanged.
- *Check:* with `check_mode: false` on the `blkid` probe, `--check --diff` on gitea finds the live UUID and shows no fstab change.

**1.4 packer_builder** (`inventories/prod/host_vars/packer_builder.yml`). The role reads `packer_builder_gitea_*`, whose instance URL and token default to `""`; host_vars still set the old names. Rename `gitea_instance_url`, `gitea_runner_name` and `gitea_runner_labels`, and fix the token comment (`packer_builder_gitea_runner_registration_token`).
- *Check:* `ansible-inventory --host packer_builder` shows the new names.

**1.5 Live check.** `gitea.yml --check --diff --limit gitea`. Expect the installed version to read `1.27.3` (not empty), no update and no fstab change.
- Set `diff: false` on "Render Gitea config" first: the diff context would print `INTERNAL_TOKEN` and `JWT_SECRET`. Go through a redacted diff with the user instead.
- Known difference: `ALLOWED_HOST_LIST` is under `[security]` live, and the template puts it under `[webhook]`. Applying it restarts Gitea.
- Record the result here.

**1.6 Apply.** After the merge and with the user's approval, run `gitea.yml` against gitea only. Then check the version, web and SSH access, a webhook to Komodo, and that the runner is online.

## Phase 2: SSH and firewall (`feat/ssh-firewall-hardening`)

**Ship it switched off.** Otherwise the next Full Site run after the merge applies it to every host at once. Add `ssh_hardening_enabled: false` and `firewall_hardened_purge_ports: false`; don't reuse `firewall_hardened_purge_stale_rules`, which is already `true` for all hosts. Turn them on per host in 2.6 and flip the defaults last. Do 3.1 on this branch too, so the rollout can't also patch hosts.

**Live facts:** rangernet-vps (192.210.235.136) allows root and password login, set in `/etc/ssh/sshd_config.d/01-permitrootlogin.conf`; 874 failures in 24 h. Ten of the 13 LAN hosts allow passwords; gitea, ns02 and packer_builder don't, but have `PermitRootLogin yes`. No host's journal showed a password login in 30 days. All LAN hosts include `sshd_config.d/*.conf`.

**2.1 New role `ssh_hardening`**, in `site.yml` right after `common_setup.yml`, hosts `all:!opnsense`, with its own tag.
- Write `/etc/ssh/sshd_config.d/00-push-lab.conf` with `PasswordAuthentication no`, `KbdInteractiveAuthentication no`, `PermitRootLogin prohibit-password`. sshd uses the first value it reads, so the `00-` prefix matters.
- First assert that `push` and `ansible` have non-empty `authorized_keys`.
- Then `sshd -t`, reload (`ssh` on Debian, `sshd` on EL), and confirm with `sshd -T`. On failure, remove the file and reload.
- `onboard_terraform_hosts.yml` logs in as root by key, so don't set `PermitRootLogin no`.

**2.2 Lockout check** (`roles/firewall_hardened/tasks/ssh_hardening.yml`). It never runs, because `sudo` strips `SSH_CLIENT`. If it did, `select('ansible.utils.ipaddr', …)` would crash: "No test named".
- **Run the check before the blocks in both `tasks/main.yml` and `ssh_hardening.yml`.** Both rescues re-enable the `ssh` service for every source, and the inner one also deletes the restrictive SSH rules, so a failed check inside them would loosen the firewall.
- Add `10.37.70.25/32` to `firewall_hardened_ssh_allowed_subnets` for docker-internal. Semaphore connects to it from that address, which isn't listed.
- Test it through Semaphore as well as from the laptop. The laptop is on VLAN 20, which hides this problem.
- Read `SSH_CLIENT` in a task with `become: false` and `check_mode: false`. Test it with `ip is ansible.utils.in_any_network(subnets)`, which I confirmed works. Include the IPv6 subnets. Fail if the IP is unknown.
- In `validate.yml`, rewrite asserts that put `{{ }}` inside string literals. This stops working by default in ansible-core 2.23.

**2.3 Purge ports** (`purge_stale_rules.yml`). It only removes rich rules, so undeclared zone ports stay open: 5202/tcp on nginx-dmz, 3002/tcp on nginx-internal. Reuse the port logic in `strict_allowlist.yml`; leave firewalld services alone. Do 2.4 first, so there is a backup to restore.
- **Correct the vars before any purge.** That logic keeps only ports declared `access: public`, and these hosts rely on open ports their vars don't cover:
  - nginx-internal: 80, 443, 2222 and 8883 are declared for VLAN 20 only. Purging them cuts off internal sites, SSO and MQTT for other VLANs, and probably Semaphore's own repo clone.
  - docker-secure (ns01): 5380 is declared for VLAN 20 only, but ns02's reservation sync uses it.
  - gitea: 3000 and 2222 are declared for a few sources only. Check who else connects.
- Agree the intended access for each with the user.
- **Trap:** other roles or people may have opened ports the vars don't declare. List every port to be removed, per host, for the user before applying, with its current clients and the declared rule that still covers them. The reads need `check_mode: false`, or the list comes back empty.

**2.4 State files and claims.**
- `validate.yml` writes a new `/var/log/firewall_config_<epoch>.txt` each run (77-89 per host checked). Use one fixed name.
- The current backup is only `firewall-cmd --list-all` text and can't be restored. Back up `/etc/firewalld` as files, and document the restore: copy back, then `firewall-cmd --reload`. Correct the "EMERGENCY ROLLBACK COMPLETE" message, which only re-enables `ssh`.
- Move backups from `/tmp` to `/var/backups/firewall`, keep 5, and update the rescue in `tasks/main.yml` and `rollback_firewall.yml`. Deleting the old files needs the user's OK.
- Remove `firewall_hardened_rollback_timer` (defaults, `group_vars/all/main.yml`, argument_specs): nothing implements it.

**2.5 `firewall_test.yml`** prints "DRY RUN" but applies the role to every host. Keep `hosts:` static and assert in the first task that a limit is set; `hosts: "{{ target_host }}"` fails the syntax check. Require `--check` unless `-e firewall_test_apply=true`. The firewall role needs rule 8 first: its asserts fail on empty output in check mode.

**2.6 Rollout, with user approval at each step.** Enable the switches one host at a time. SSH: VPS first (after U.1, its console fallback), keeping a second session open; confirm key login works and `ssh -o PubkeyAuthentication=no` is refused; then one LAN host; then the rest, docker-internal last. Firewall: `--check --diff` per host, then the same order.

## Phase 3: Updates, CI, secrets (`fix/updates-ci`)

**3.1** (on the phase 2 branch, before 2.6) Remove the `update_all.yml` import from `site.yml`. docker-internal's Docker upgrade fires 120 s after its update play, which can kill Semaphore during later plays. Patching stays in Semaphore template 4. *Check:* `--list-tasks` shows no update tasks.

**3.2** The 85% disk check is in `roles/common`, which `update_all.yml` never uses. Split it into its own task file and include it first in `system_updates`. Highest usage seen was 73% (gitea).

**3.3** Import `dirtywrap_mitigation.yml` in `site.yml` so rebuilt VMs get it. `dirtywrap_state` is a play var, which beats inventory: change it so host_vars can set `absent` on patched hosts. Keep `-e dirtywrap_state=absent` working.

**3.4** In `roles/technitium/tasks/{apps,dhcp_scopes,dhcp_offer_delay,settings,zones}.yml`, add `no_log: true` to every `uri` task that sends the token. Only the reads have it now.

**3.5** Semaphore runs ansible-core **2.20.12**; CI and the EE pin `<2.19`.
- Use `ansible-core>=2.20,<2.21` in `ansible-lint.yaml`, `orchestrate-push.yaml` and `execution-environment.yml`. Use `ansible-lint` 26.4.0 in both workflows and pre-commit (passes locally).
- Allow `community.docker` 5.x in `ansible/requirements.yml` and `execution-environment/requirements.yml` (Semaphore has 5.1.0).
- Syntax-check all top-level playbooks in CI, with `-i inventories`; `opnsense.yml` uses its own inventory. Pass `-e target_host=localhost` for `add_ansible_user_prompt_debian.yml`, which fails without it.
- **Don't touch the change detection in `orchestrate-push.yaml`.** Repairing it turns auto-apply back on; that is U.2.

**3.6** Docs:
- `findings.md` A1 is wrong about unbound interfaces. Live nftables on docker, docker-internal and prusa3dbawkz sends them to `public`, then rejects. Only Docker-published ports bypass the host firewall. Fix the same claim in `ARCHITECTURE.ai.md` §2 and any numbered doc.
- Add the SSH finding and its status. Update `docs/ansible.md` (Gitea version, site.yml no longer patches) and close A7 where fixed.

## Checks for every phase

- `ansible-lint ansible/` from the repo root. One jinja spacing warning in `gitea/tasks/runner.yml` was there before.
- Syntax-check all playbooks, in parallel.
- For local runs, set `ANSIBLE_PRIVATE_KEY_FILE=` and use `-e ansible_user=push`.

## User tasks

- **U.1** `sudo passwd root` on rangernet-vps, and store the password. It is the console fallback, and the current hash is MD5.
- **U.2** The CI workflow is meant to start Semaphore on each Ansible merge, but template 5 last ran 2026-02-04, so merges aren't being applied automatically. Likely cause: `git fetch --depth=0` is invalid, so on a shallow checkout the workflow sees no Ansible changes. The lint gate in that workflow then passes without linting. Fixing the fetch turns auto-apply on. Leave it off until these phases are in.

## Out of scope

Dead playbooks (`update_debian.yml`, `truenas_proxy.yml`, `debug_ee.yml`, `applyfix.sh`), unused variables, and collapsing repeated firewall tasks.

## Progress log

| Date | Task | Commit / PR | Result |
|---|---|---|---|
| 2026-12-22 | Review | - | Plan written. Nothing changed in the repo or on hosts |
| 2026-12-22 | 0.1 | branch `docs/ansible-review-plan` | Plan committed locally. Not pushed; needs the user's OK |
| 2026-12-22 | Plan review | this commit | Reviewed with Fable; main findings checked against code and live hosts. Changed 1.1-1.5, 2.1-2.6, 3.1, 3.5, U.2; added 1.6 and rule 8. Semaphore settings not checked (no API access) |
