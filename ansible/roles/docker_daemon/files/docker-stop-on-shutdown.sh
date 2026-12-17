#!/bin/bash
# Managed by Ansible (roles/docker_daemon). Called by docker-stop-on-shutdown.service.
#
# Why: daemon.json has live-restore: true, so dockerd exits at shutdown WITHOUT
# stopping containers. They are then killed in systemd's final phase, after
# NFS is unmounted (no clean shutdown, ~90 s hang). This stops them first.
#
#   stop   (system shutdown)  record running containers whose restart policy is
#                             not "no", then `docker stop` all running containers.
#   start  (boot)             `docker start` the recorded containers. `docker stop`
#                             marks them manually stopped, so unless-stopped ones
#                             would otherwise stay down after the reboot.
set -u
STATE_DIR=/var/lib/docker-stop-on-shutdown
STATE="$STATE_DIR/running"
TIMEOUT="${DOCKER_STOP_TIMEOUT:-30}"
log() { echo "docker-stop-on-shutdown: $*"; }

case "${1:-}" in
  stop)
    mkdir -p "$STATE_DIR"
    mapfile -t ids < <(docker ps -q)
    if [ "${#ids[@]}" -eq 0 ]; then
      log "no running containers"
      exit 0
    fi
    docker inspect -f '{{.Id}} {{.HostConfig.RestartPolicy.Name}}' "${ids[@]}" \
      | awk '$2 != "no" {print $1}' > "$STATE.tmp" && mv -f "$STATE.tmp" "$STATE"
    sync "$STATE" 2>/dev/null || sync
    log "stopping ${#ids[@]} containers (timeout ${TIMEOUT}s), $(wc -l < "$STATE") to restart on boot"
    docker stop -t "$TIMEOUT" "${ids[@]}" > /dev/null || log "some containers failed to stop cleanly"
    ;;
  start)
    if [ ! -s "$STATE" ]; then
      exit 0
    fi
    n=0
    while read -r id; do
      [ -n "$id" ] || continue
      if docker start "$id" > /dev/null 2>&1; then n=$((n + 1)); else log "could not start ${id:0:12} (removed?)"; fi
    done < "$STATE"
    log "started $n containers stopped at last shutdown"
    rm -f "$STATE"
    ;;
  *)
    echo "usage: $0 start|stop" >&2
    exit 2
    ;;
esac
exit 0
