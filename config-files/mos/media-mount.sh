#!/bin/bash
# media-mount.sh — read-only rclone mount of the media library on the MOS host, then start the
# LXCs and Docker containers that bind it (kaywoz/home0ps#197, #174, #320). Idempotent: run it at
# boot and as a watchdog.
#
# Cron: add the lines to /boot/config/system/cron.json, then run /usr/local/bin/mos-cron_update. `crontab` entries are lost on MOS
# (verified 2026-11-16):
#   @reboot      bash /boot/config/home0ps/media-mount.sh
#   */5 * * * *  bash /boot/config/home0ps/media-mount.sh     # watchdog: remounts if the mount died
# (via bash: /boot on MOS doesn't allow executing files directly)
#
#   media-mount.sh            mount (if needed), then start/restart the LXCs and containers (if needed)
#   media-mount.sh --check    report only, change nothing; exit 1 if anything is wrong
#   media-mount.sh --umount   stop the LXCs and containers that use it, then unmount
#
# Settings come from a host-local env file (NOT in git: remote names and paths stay on the host):
#   /boot/config/home0ps/media-mount.env   (override with MEDIA_MOUNT_ENV=<file>)
#     RCLONE_CONFIG=/boot/config/...      rclone.conf with the crypt remote (persistent, 600)
#     REMOTE=<crypt-remote>:<path>        what to mount
#     MNT=/mnt/media                      mount point on the host (created if missing)
#     CACHE_DIR=/mnt/<pool>/...           VFS cache on the pool — never on MOS's RAM rootfs
#     CACHE_MAX_SIZE=100G  CACHE_MAX_AGE=168h  READ_AHEAD=256M  DIR_CACHE_TIME=15m
#     LOG_FILE=/mnt/<pool>/.../media-mount.log
#     LXCS="kr-cxp-media-0101"            LXCs with a bind entry for $MNT, started after the mount.
#                                         Set their autostart off: if one starts before the
#                                         mount, its bind shows the empty directory underneath.
#     CONTAINERS="kr-ccp-jellyfin-0101:/media kr-ccp-komga-0101:/data"
#                                         Docker containers with a bind of $MNT, as name:target.
#                                         They keep MOS autostart on; one that started before the
#                                         mount sees an empty target and is restarted here.
#     RCLONE_BIN=rclone
#     HC_PING_KEY=                        Healthchecks project ping key (a secret: env file only, 600);
#                                         every apply run pings media-mount-<host> (?create=1: the check
#                                         is created on the first ping), /fail when the mount is down
#     HC_URL=                             Healthchecks base URL [https://healthchecks.<tailnet>.ts.net,
#                                         the tailnet read from `tailscale status` at run time]
#     HC_PING_URL=                        optional: a check's own ping URL instead of the key
#
# rclone flags (rclone docs, commands/rclone_mount): --read-only; --allow-other so the LXC's
# remapped uids and the containers' own uids can read (FUSE only checks user_allow_other for
# non-root mounters); --umask 0022 → files 0644, dirs 0755, readable as "others";
# --daemon waits up to --daemon-wait for a ready mount.
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

ENV_FILE="${MEDIA_MOUNT_ENV:-/boot/config/home0ps/media-mount.env}"
MODE=apply
case "${1:-}" in
  --check) MODE=check ;;
  --umount) MODE=umount ;;
  -h|--help) sed -n '2,42p' "$0"; exit 0 ;;
  "") ;;
  *) echo "unknown option: $1" >&2; exit 1 ;;
esac

log() { echo "$(date '+%F %T') media-mount: $*"; command -v logger >/dev/null 2>&1 && logger -t media-mount "$*" || true; }
HC_URL=""; HC_PING_KEY=""; HC_PING_URL=""
hc_base() {   # HC_URL, else from this node's MagicDNS suffix: the tailnet name stays out of git
  [ -z "$HC_URL" ] || return 0
  local dns
  dns=$(tailscale status --json 2>/dev/null \
    | python3 -c 'import sys,json; print(json.load(sys.stdin).get("MagicDNSSuffix") or "")' 2>/dev/null || true)
  [ -z "$dns" ] || HC_URL="https://healthchecks.$dns"
}
hc() {   # hc ""|/fail "message": apply runs only; a check's own URL if set, else by slug (?create=1)
  [ "$MODE" = apply ] || return 0
  local url
  [ -n "$HC_PING_URL" ] || [ -z "$HC_PING_KEY" ] || hc_base
  if [ -n "$HC_PING_URL" ]; then url="${HC_PING_URL%/}$1"
  elif [ -n "$HC_URL" ] && [ -n "$HC_PING_KEY" ]; then
    url="${HC_URL%/}/ping/$HC_PING_KEY/media-mount-${HOSTNAME%%.*}$1?create=1"
  else return 0; fi
  curl -fsS -m 10 --retry 2 --data-raw "$2" "$url" >/dev/null 2>&1 || true
}
die() { log "ABORT: $*"; hc /fail "$*"; exit 1; }

[ "$(id -u)" = 0 ] || die "run as root"
[ -r "$ENV_FILE" ] || die "settings file $ENV_FILE missing (see --help)"
# shellcheck disable=SC1090
. "$ENV_FILE"
RCLONE_BIN="${RCLONE_BIN:-rclone}"; MNT="${MNT:-/mnt/media}"
CACHE_MAX_SIZE="${CACHE_MAX_SIZE:-100G}"; CACHE_MAX_AGE="${CACHE_MAX_AGE:-168h}"
READ_AHEAD="${READ_AHEAD:-256M}"; DIR_CACHE_TIME="${DIR_CACHE_TIME:-15m}"; LXCS="${LXCS:-}"
CONTAINERS="${CONTAINERS:-}"
HC_URL="${HC_URL:-}"; HC_PING_KEY="${HC_PING_KEY:-}"; HC_PING_URL="${HC_PING_URL:-}"
for v in RCLONE_CONFIG REMOTE CACHE_DIR LOG_FILE; do [ -n "${!v:-}" ] || die "$v not set in $ENV_FILE"; done
[ -r "$RCLONE_CONFIG" ] || die "rclone config $RCLONE_CONFIG not readable"
command -v "$RCLONE_BIN" >/dev/null || die "$RCLONE_BIN not found"

# one run at a time (the watchdog can overlap a slow boot mount). Long-lived children (the rclone
# daemon, the LXC monitor) get fd 9 closed (9>&-), or they'd hold the lock for as long as they run.
exec 9>/run/media-mount.lock
command -v flock >/dev/null 2>&1 && { flock -n 9 || { log "another run is active, skipping"; exit 0; }; }

is_mounted() { grep " ${MNT} fuse.rclone " /proc/mounts >/dev/null; }
is_healthy() { is_mounted && timeout 20 ls "$MNT" >/dev/null 2>&1; }
fuse_umount() { fusermount3 -uz "$MNT" 2>/dev/null || fusermount -uz "$MNT" 2>/dev/null || umount -l "$MNT"; }
lxc_running() { lxc-info -n "$1" -s 2>/dev/null | grep RUNNING >/dev/null; }
# the LXC sees the media when its bind target is non-empty
lxc_sees_media() { [ -n "$(lxc-attach -n "$1" -- ls -A /mnt/media 2>/dev/null | head -1)" ]; }
# containers: entries are name:target (where the container binds $MNT)
ct_exists() { docker inspect "$1" >/dev/null 2>&1; }   # a stack not deployed yet has no containers
ct_running() { [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = true ]; }
ct_sees_media() { [ -n "$(docker exec "$1" ls -A "$2" 2>/dev/null | head -1)" ]; }

if [ "$MODE" = check ]; then
  rc=0
  is_healthy && echo "OK   $MNT mounted and readable" || { echo "FAIL $MNT not mounted or not readable"; rc=1; }
  grep " ${MNT} fuse.rclone ro," /proc/mounts >/dev/null && echo "OK   mounted read-only" || { echo "FAIL not mounted read-only"; rc=1; }
  for c in $LXCS; do
    if ! lxc_running "$c"; then echo "FAIL LXC $c not running"; rc=1
    elif lxc_sees_media "$c"; then echo "OK   LXC $c sees the media"
    else echo "FAIL LXC $c runs but /mnt/media is empty (started before the mount?)"; rc=1; fi
  done
  for e in $CONTAINERS; do
    c="${e%%:*}"; t="${e#*:}"
    if ! ct_exists "$c"; then echo "SKIP container $c doesn't exist (its stack isn't deployed)"
    elif ! ct_running "$c"; then echo "FAIL container $c not running"; rc=1
    elif ct_sees_media "$c" "$t"; then echo "OK   container $c sees the media"
    else echo "FAIL container $c runs but $t is empty (started before the mount?)"; rc=1; fi
  done
  hc_base   # where pings go; never prints the ping key
  if [ -n "$HC_PING_URL" ]; then echo "OK   Healthchecks: own ping URL (HC_PING_URL)"
  elif [ -n "$HC_URL" ] && [ -n "$HC_PING_KEY" ]; then echo "OK   Healthchecks: $HC_URL, check media-mount-${HOSTNAME%%.*}"
  else echo "WARN no Healthchecks pings: HC_PING_KEY unset, or no HC_URL and no MagicDNS suffix from tailscale"; fi
  exit "$rc"
fi

if [ "$MODE" = umount ]; then
  for c in $LXCS; do lxc_running "$c" && { log "stopping LXC $c"; lxc-stop -n "$c"; }; done
  for e in $CONTAINERS; do c="${e%%:*}"; ct_running "$c" && { log "stopping container $c"; docker stop "$c" >/dev/null; }; done
  is_mounted && { log "unmounting $MNT"; fuse_umount; }
  exit 0
fi

# ---- mount ---------------------------------------------------------------------
MOUNTED_NOW=0
if ! is_healthy; then
  if is_mounted; then log "$MNT is mounted but not readable: lazy unmount"; fuse_umount || true; fi
  mkdir -p "$MNT" "$CACHE_DIR" "$(dirname "$LOG_FILE")"
  # MOS's rootfs is RAM: a cache or log there fills it and libvirt can't start VMs any more
  for d in "$CACHE_DIR" "$(dirname "$LOG_FILE")"; do
    [ "$(stat -c %d "$d")" != "$(stat -c %d /)" ] || die "$d is on the root filesystem (RAM) — put it on the pool"
  done
  [ -z "$(ls -A "$MNT" 2>/dev/null)" ] || die "$MNT is not empty — refusing to mount over files"
  # wait for the network / remote (boot): up to ~5 minutes
  for i in $(seq 30); do
    timeout 30 "$RCLONE_BIN" --config "$RCLONE_CONFIG" lsf --max-depth 1 "$REMOTE" >/dev/null 2>&1 && break
    [ "$i" = 30 ] && die "remote not reachable after 30 tries"
    sleep 10
  done
  log "mounting (read-only) on $MNT"
  "$RCLONE_BIN" mount "$REMOTE" "$MNT" \
    --config "$RCLONE_CONFIG" \
    --read-only --allow-other --uid 0 --gid 0 --umask 0022 \
    --vfs-cache-mode full --cache-dir "$CACHE_DIR" \
    --vfs-cache-max-size "$CACHE_MAX_SIZE" --vfs-cache-max-age "$CACHE_MAX_AGE" \
    --vfs-read-ahead "$READ_AHEAD" --dir-cache-time "$DIR_CACHE_TIME" \
    --log-file "$LOG_FILE" --log-level NOTICE \
    --daemon --daemon-wait 60s 9>&-
  is_healthy || die "mount did not come up — see $LOG_FILE"
  log "mounted"; MOUNTED_NOW=1
fi

# ---- LXCs: start after a (re)mount; restart one that started before it -----------
# A stopped LXC is only started when this run mounted: the watchdog leaves a stopped LXC alone.
for c in $LXCS; do
  if ! lxc_running "$c"; then
    if [ "$MOUNTED_NOW" = 1 ]; then log "starting LXC $c"; lxc-start -n "$c" 9>&-; fi
  elif ! lxc_sees_media "$c"; then
    log "LXC $c started before the mount: restarting it"; lxc-stop -n "$c"; lxc-start -n "$c" 9>&-
  fi
done

# ---- containers: same rule as the LXCs -------------------------------------------
for e in $CONTAINERS; do
  c="${e%%:*}"; t="${e#*:}"
  ct_exists "$c" || continue
  if ! ct_running "$c"; then
    if [ "$MOUNTED_NOW" = 1 ]; then log "starting container $c"; docker start "$c" >/dev/null 9>&- || log "container $c didn't start"; fi
  elif ! ct_sees_media "$c" "$t"; then
    log "container $c started before the mount: restarting it"; docker restart "$c" >/dev/null 9>&- || log "container $c didn't restart"
  fi
done

# ---- heartbeat: the mount is up (a failed mount ended in die -> /fail) -------------
hc "" "$MNT mounted and readable$([ "$MOUNTED_NOW" = 1 ] && echo ', mounted by this run')"
