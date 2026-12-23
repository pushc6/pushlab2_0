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

> **Until phase 1 is merged and checked, don't run "Full Site" (Semaphore template 1) or `gitea.yml` against gitea.**

## Status

| Task | What | Depends on | Status |
|---|---|---|---|
| 0.1 | Commit this plan to the repo | - | done |
| 1.1 | Gitea: pin version, block downgrades | 0.1 | todo |
| 1.2 | Gitea: consistent backup, space, retention | 1.1 | todo |
| 1.3 | Data disk: safe selection, UUID mount | 0.1 | todo |
| 1.4 | packer_builder variable names | 0.1 | todo |
| 1.5 | Phase 1 live check-mode run | 1.1-1.4 | todo |
| 2.1 | `ssh_hardening` role | 1.5 | todo |
| 2.2 | Firewall: working lockout check | 1.5 | todo |
| 2.3 | Firewall: purge undeclared ports | 2.2 | todo |
| 2.4 | Firewall: state files, false safety claims | 2.2 | todo |
| 2.5 | Make `firewall_test.yml` a real dry run | 1.5 | todo |
| 2.6 | Roll out SSH, then firewall | 2.1-2.5 | todo |
| 3.1 | Remove updates from `site.yml` | 2.6 | todo |
| 3.2 | Disk check before updates | 3.1 | todo |
| 3.3 | Dirty Wrap mitigation in `site.yml` | 3.1 | todo |
| 3.4 | Technitium `no_log` | 2.6 | todo |
| 3.5 | CI and EE on ansible-core 2.20 | 2.6 | todo |
| 3.6 | Documentation | 3.1-3.5 | todo |
| U.1 | **User:** change the VPS root password | - | todo |
| U.2 | **User:** decide on CI auto-apply | 3.6 | todo |

## Phase 0

**0.1** Copy this file to `docs/ansible-review-plan.md` and commit it on branch `docs/ansible-review-plan`. Push and open the PR only with the user's OK.

## Phase 1: Gitea and data disk (`fix/gitea-disk-safety`)

**Live facts, gitea (10.37.80.4):** Gitea 1.27.3; `/` 35 G with 9.6 G free; `/var/lib/gitea` 50 G with 12 G used; fstab `UUID=cb1206c7-2e70-4021-990d-94045912c74f /var/lib/gitea xfs defaults,nofail 0 2`.

**1.1 Version.** `roles/gitea/defaults/main.yml` pins `1.24.6`, nothing overrides it, and `install.yml` ("Decide if Gitea update is needed") acts on `!=`. So a run would try to **downgrade** 1.27.3. Today the backup space check would probably abort it first, but that is luck.
- Pin `1.27.3`. Update only if the binary is missing or the target is newer (`is version(..., '>')`).
- Fail with a clear message on a downgrade unless `gitea_allow_downgrade: true` (new default `false`).
- Keep the rule that an empty version probe never triggers an upgrade. Update `meta/argument_specs.yml`.
- *Check:* scratch playbook for older, equal, newer, missing binary and empty probe.

**1.2 Backup** (`roles/gitea/tasks/install.yml`). `tar` runs before "Stop Gitea service", so SQLite is copied live. The space check compares about 12 G of source with 9.6 G free on `/`, so real upgrades are probably blocked too.
- Order: space check, download to a temp path with checksum, stop, back up, swap binary, start. Use block/rescue so any failure restores the old binary and restarts Gitea.
- Move `gitea_backup_dir` somewhere with room. The data disk has 39 G free, but then exclude the backup directory from the tar. Ask the user, since a same-disk backup doesn't survive disk loss.
- Keep the newest `gitea_backup_keep: 3` archives and binaries. The first prune deletes files in `/var/backups` and `/usr/local/bin`: **show the user the list first.**
- *Check:* `--check` doesn't stop Gitea; review the rescue path.

**1.3 Data disk** (`roles/mount_data_disk/tasks/main.yml`). It picks a disk by size (last match wins), runs `mkfs` on any `blkid` failure, and mounts by `/dev/sdX`.
- Assert exactly one match. Run `mkfs` only when `blkid -p` returns 2 and the disk has no partitions; fail on other errors.
- Mount by UUID with `defaults,nofail` and passno 2, so the live fstab line is unchanged.
- *Check:* `--check --diff` on gitea shows no fstab change.

**1.4 packer_builder** (`inventories/prod/host_vars/packer_builder.yml`). The role reads `packer_builder_gitea_*`, whose instance URL and token default to `""`; host_vars still set the old names. Rename `gitea_instance_url`, `gitea_runner_name` and `gitea_runner_labels`, and fix the token comment (`packer_builder_gitea_runner_registration_token`).
- *Check:* `ansible-inventory --host packer_builder` shows the new names.

**1.5 Live check.** `gitea.yml --check --diff --limit gitea`. Expect no version or fstab change. Go through the `app.ini` diff with the user: the template may not match what 1.27.3 has live. Record the result here.

## Phase 2: SSH and firewall (`feat/ssh-firewall-hardening`)

**Live facts:** rangernet-vps (192.210.235.136) allows root and password login, set in `/etc/ssh/sshd_config.d/01-permitrootlogin.conf`; 874 failures in 24 h. Ten of the 13 LAN hosts allow passwords; gitea, ns02 and packer_builder don't, but have `PermitRootLogin yes`. No host's journal showed a password login in 30 days. All LAN hosts include `sshd_config.d/*.conf`.

**2.1 New role `ssh_hardening`**, in `site.yml` right after `common_setup.yml`, hosts `all:!opnsense`.
- Write `/etc/ssh/sshd_config.d/00-push-lab.conf` with `PasswordAuthentication no`, `KbdInteractiveAuthentication no`, `PermitRootLogin prohibit-password`. sshd uses the first value it reads, so the `00-` prefix matters.
- First assert that `push` and `ansible` have non-empty `authorized_keys`.
- Then `sshd -t`, reload (`ssh` on Debian, `sshd` on EL), and confirm with `sshd -T`. On failure, remove the file and reload.
- `onboard_terraform_hosts.yml` logs in as root by key, so don't set `PermitRootLogin no`.

**2.2 Lockout check** (`roles/firewall_hardened/tasks/ssh_hardening.yml`). It never runs, because `sudo` strips `SSH_CLIENT`. If it did, `select('ansible.utils.ipaddr', …)` would crash: "No test named".
- Read `SSH_CLIENT` in a task with `become: false`. Test it with `ip is ansible.utils.in_any_network(subnets)`, which I confirmed works. Include the IPv6 subnets. Fail if the IP is unknown.
- In `validate.yml`, rewrite asserts that put `{{ }}` inside string literals. This stops working by default in ansible-core 2.23.

**2.3 Purge ports** (`purge_stale_rules.yml`). It only removes rich rules, so undeclared zone ports stay open: 5202/tcp on nginx-dmz, 3002/tcp on nginx-internal. Reuse the port logic in `strict_allowlist.yml`; leave firewalld services alone.
- **Trap:** other roles or people may have opened ports the vars don't declare. List every port to be removed, per host, for the user before applying.

**2.4 State files and claims.**
- `validate.yml` writes a new `/var/log/firewall_config_<epoch>.txt` each run (77-89 per host checked). Use one fixed name.
- Move backups from `/tmp` to `/var/backups/firewall`, keep 5, and update the rescue in `tasks/main.yml` and `rollback_firewall.yml`. Deleting the old files needs the user's OK.
- Remove `firewall_hardened_rollback_timer` (defaults, `group_vars/all/main.yml`, argument_specs): nothing implements it.

**2.5 `firewall_test.yml`** prints "DRY RUN" but applies the role to every host. Require `target_host`, and require `--check` unless `-e firewall_test_apply=true`.

**2.6 Rollout, with user approval at each step.** SSH: VPS first, keeping a second session open; confirm key login works and `ssh -o PubkeyAuthentication=no` is refused; then one LAN host; then the rest, docker-internal last. Firewall: `--check --diff` per host, then the same order.

## Phase 3: Updates, CI, secrets (`fix/updates-ci`)

**3.1** Remove the `update_all.yml` import from `site.yml`. docker-internal's Docker upgrade fires 120 s after its update play, which can kill Semaphore during later plays. Patching stays in Semaphore template 4. *Check:* `--list-tasks` shows no update tasks.

**3.2** The 85% disk check is in `roles/common`, which `update_all.yml` never uses. Split it into its own task file and include it first in `system_updates`. Highest usage seen was 73% (gitea).

**3.3** Import `dirtywrap_mitigation.yml` in `site.yml` so rebuilt VMs get it. `dirtywrap_state` is a play var, which beats inventory: change it so host_vars can set `absent` on patched hosts. Keep `-e dirtywrap_state=absent` working.

**3.4** In `roles/technitium/tasks/{apps,dhcp_scopes,dhcp_offer_delay,settings,zones}.yml`, add `no_log: true` to every `uri` task that sends the token. Only the reads have it now.

**3.5** Semaphore runs ansible-core **2.20.12**; CI and the EE pin `<2.19`.
- Use `ansible-core>=2.20,<2.21` in `ansible-lint.yaml`, `orchestrate-push.yaml` and `execution-environment.yml`. Use `ansible-lint` 26.4.0 in both workflows and pre-commit (passes locally).
- Allow `community.docker` 5.x in `ansible/requirements.yml` and `execution-environment/requirements.yml` (Semaphore has 5.1.0).
- Syntax-check all top-level playbooks in CI, with `-i inventories`; `opnsense.yml` uses its own inventory.

**3.6** Docs:
- `findings.md` A1 is wrong about unbound interfaces. Live nftables on docker, docker-internal and prusa3dbawkz sends them to `public`, then rejects. Only Docker-published ports bypass the host firewall. Fix the same claim in `ARCHITECTURE.ai.md` §2 and any numbered doc.
- Add the SSH finding and its status. Update `docs/ansible.md` (Gitea version, site.yml no longer patches) and close A7 where fixed.

## Checks for every phase

- `ansible-lint ansible/` from the repo root. One jinja spacing warning in `gitea/tasks/runner.yml` was there before.
- Syntax-check all playbooks, in parallel.
- For local runs, set `ANSIBLE_PRIVATE_KEY_FILE=` and use `-e ansible_user=push`.

## User tasks

- **U.1** `sudo passwd root` on rangernet-vps, and store the password. It is the console fallback, and the current hash is MD5.
- **U.2** The CI workflow is meant to start Semaphore on each Ansible merge, but template 5 last ran 2026-02-04, so merges aren't being applied automatically. Leave it off until these phases are in.

## Out of scope

Dead playbooks (`update_debian.yml`, `truenas_proxy.yml`, `debug_ee.yml`, `applyfix.sh`), unused variables, and collapsing repeated firewall tasks.

## Progress log

| Date | Task | Commit / PR | Result |
|---|---|---|---|
| 2026-12-22 | Review | - | Plan written. Nothing changed in the repo or on hosts |
| 2026-12-22 | 0.1 | branch `docs/ansible-review-plan` | Plan committed locally. Not pushed; needs the user's OK |
