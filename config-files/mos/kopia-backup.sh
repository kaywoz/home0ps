#!/bin/bash
# kopia-backup.sh: daily Kopia snapshots of appdata and the boot stick on the MOS homenas, as the append-only
# client mover@<hostname> of the homenas Kopia server (kaywoz/home0ps#475; replaces the MOS Backup plugin).
#
# Client: a short-lived container per command (`docker run --rm`, named kr-ccp-kopiabackup-0101 as registered in
# docker-compose/CONTAINERS.md), the Kopia server container's own image, so
# client and server always run the same Kopia version and nothing is installed on MOS's RAM root. Root with
# cap_drop ALL + DAC_READ_SEARCH (reads every app's files, writes only its own state folder), read-only root
# FS, sources mounted read-only, network proxy-kopia only (reaches the Kopia server container, nothing else).
# Consistency (kaywoz, 2026-12-02): the apps and media stacks plus Time Machine and RustFS are stopped for the
# appdata snapshot and started again right after it, also on failure; the Kopia server and infra stay up.
# Retention (14 daily, 8 weekly, 12 monthly) is applied by the server; this client can't delete or change it.
#
# Cron: MOS keeps cron jobs in /boot/config/system/cron.json ([{id,name,schedule,command,enabled,scriptPath}];
# the UI writes it, /usr/local/bin/mos-cron_update rebuilds crontab from it). Via bash, because /boot is
# mounted noexec. 03:00 is the MOS Backup plugin's slot, before SnapRAID at 04:30:
#   0 3 * * *    bash /boot/config/home0ps/kopia-backup.sh
#   0 12 * * 4   bash /boot/config/home0ps/kopia-backup.sh --restore-test
#
#   kopia-backup.sh                     stop stacks, snapshot appdata, start stacks, snapshot /boot, ping
#   kopia-backup.sh --setup             state folders, connect as mover@<host>: its password is typed into
#                                       Kopia's own prompt. The user must exist first, made on this host with
#                                       config-files/ubuntu/kopia-backup.sh --server <host>
#   kopia-backup.sh --dry-run           checks, the containers that would stop, the client's docker run line
#   kopia-backup.sh --verify            read-only health report; exit 1 if anything fails (WARN lines don't)
#   kopia-backup.sh --test-append-only  snapshot an empty folder, then try to delete it and to change the
#                                       client's retention: both must be refused
#   kopia-backup.sh --restore-test [DIR]  restore one appdata folder (DIR, else a random one up to
#                                       RESTORE_MAX_MB) from the newest snapshot into a temporary folder on the
#                                       pool, compare sha256 of every file unchanged since, remove it again
# One run at a time: runs wait for offsite-copy.sh and snapraid-run.sh (their locks) up to LOCK_WAIT_MIN.
#
# Lives on the boot stick (MISTAKES.md 2026-11-30), so a missing pool still ends in a /fail ping.
# Settings (host-local, not in git, 600 root): /boot/config/home0ps/kopia-backup.conf
# (override with KOPIA_BACKUP_CONF=<file>; template config-files/mos/kopia-backup.conf.example). Defaults:
#   MOS_DOCKER=/var/mergerfs/merger-nvme/disk1/mos-docker   appdata = $MOS_DOCKER/appdata (disk path)
#   BOOT=/boot                          the boot stick, second source
#   KOPIA_CONTAINER=kr-ccp-kopia-0101   server container: its image runs the client, its name is the URL host
#   KOPIA_PORT=51515  KOPIA_NETWORK=proxy-kopia
#   KOPIA_CERT=$APPDATA/kopia/config/tls.crt   server certificate; --setup pins its SHA256 fingerprint
#   STOP_PROJECTS="apps media"          compose projects (label com.docker.compose.project) stopped for appdata;
#                                       one not deployed yet has nothing to stop (--verify warns)
#   STOP_CONTAINERS="kr-ccp-timemachine-0101 kr-ccp-rustfs-0101 kr-ccp-pocketid-0101 kr-ccp-tinyauth-0101"
#                                       also stopped; empty = none. Pocket ID and Tinyauth keep SQLite databases
#                                       (sign-in unavailable for the snapshot's minutes; kaywoz, 2026-12-03)
#   STOP_TIMEOUT=60  START_WAIT_S=180   docker stop -t; how long started containers may take to run again
#   CLIENT_MEM=1g  CLIENT_CPUS=2        client container limits (G7, G7b: Kopia 2 CPUs)
#   LOCK_WAIT_MIN=120                   wait this long for an off-site copy or SnapRAID run
#   MAX_AGE_H=26                        --verify: newest snapshot of each source at most this old
#   MAX_RESTORE_AGE_D=8                 --verify: newest successful restore test at most this old
#   RESTORE_MAX_MB=256  RESTORE_ROOT=/mnt/merger-nvme   --restore-test: folder size cap; pool path for the
#                                       temporary folder .kopia-restore-test (outside 2.backup)
#   LOG_FILE=/var/log/kopia-backup.log  RAM, capped at LOG_MAX_KB [1024], Kopia's output, live (tail -f)
#   EVENT_FILE=/boot/config/home0ps/kopia-backup.events   persistent, one line per result
#   HC_URL=                             default https://healthchecks.<MagicDNS suffix>, read at run time
#   HC_PING_KEY=                        project ping key (secret, conf only); checks kopia-backup-<host> and
#                                       kopia-restore-<host> are created on the first ping (?create=1)
# Generated (root, 700): $APPDATA/home0ps/kopia-backup/ with config/ (Kopia client config and the persisted
# password of mover@<host>, 600), cache/, logs/ (both carry CACHEDIR.TAG, so Kopia skips them) and
# append-only-test/ (empty).
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
trap 'rc=$?; echo "kopia-backup: failed at line $LINENO (exit $rc)" >&2' ERR

CONF_FILE="${KOPIA_BACKUP_CONF:-/boot/config/home0ps/kopia-backup.conf}"
MODE=run; RESTORE_DIR=""
case "${1:-}" in
  "") ;;
  --setup) MODE=setup ;;
  --dry-run) MODE=dry ;;
  --verify) MODE=verify ;;
  --test-append-only) MODE=append ;;
  --restore-test) MODE=restore; RESTORE_DIR="${2:-}" ;;
  -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d'; exit 0 ;;
  *) echo "unknown option: $1" >&2; exit 1 ;;
esac

[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
if [ -r "$CONF_FILE" ]; then
  [ "$(stat -c %a "$CONF_FILE")" = 600 ] || echo "WARN $CONF_FILE is not mode 600 (it holds HC_PING_KEY)" >&2
  # shellcheck disable=SC1090
  . "$CONF_FILE"
fi
MOS_DOCKER="${MOS_DOCKER:-/var/mergerfs/merger-nvme/disk1/mos-docker}"
case "$MOS_DOCKER" in /mnt/merger*) echo "MOS_DOCKER is the mergerfs mount: use the disk path" >&2; exit 1 ;; esac
APPDATA="$MOS_DOCKER/appdata"; BOOT="${BOOT:-/boot}"
KOPIA_CONTAINER="${KOPIA_CONTAINER:-kr-ccp-kopia-0101}"; KOPIA_PORT="${KOPIA_PORT:-51515}"
KOPIA_NETWORK="${KOPIA_NETWORK:-proxy-kopia}"; KOPIA_CERT="${KOPIA_CERT:-$APPDATA/kopia/config/tls.crt}"
STOP_PROJECTS="${STOP_PROJECTS-apps media}"
STOP_CONTAINERS="${STOP_CONTAINERS-kr-ccp-timemachine-0101 kr-ccp-rustfs-0101 kr-ccp-pocketid-0101 kr-ccp-tinyauth-0101}"
STOP_TIMEOUT="${STOP_TIMEOUT:-60}"; START_WAIT_S="${START_WAIT_S:-180}"
CLIENT_MEM="${CLIENT_MEM:-1g}"; CLIENT_CPUS="${CLIENT_CPUS:-2}"
LOCK_WAIT_MIN="${LOCK_WAIT_MIN:-120}"; MAX_AGE_H="${MAX_AGE_H:-26}"; MAX_RESTORE_AGE_D="${MAX_RESTORE_AGE_D:-8}"
RESTORE_MAX_MB="${RESTORE_MAX_MB:-256}"; RESTORE_ROOT="${RESTORE_ROOT:-/mnt/merger-nvme}"
LOG_FILE="${LOG_FILE:-/var/log/kopia-backup.log}"; LOG_MAX_KB="${LOG_MAX_KB:-1024}"
EVENT_FILE="${EVENT_FILE:-/boot/config/home0ps/kopia-backup.events}"
HC_URL="${HC_URL:-}"; HC_PING_KEY="${HC_PING_KEY:-}"
if [ -z "$HC_URL" ]; then   # the tailnet name stays out of git: read it from this node
  dns=$(tailscale status --json 2>/dev/null \
    | python3 -c 'import sys,json; print(json.load(sys.stdin).get("MagicDNSSuffix") or "")' 2>/dev/null || true)
  [ -n "$dns" ] && HC_URL="https://healthchecks.$dns"
fi
HOST=$(printf '%s' "${HOSTNAME%%.*}" | tr '[:upper:]' '[:lower:]')   # read at run time, never in git
[[ "$HOST" =~ ^[a-z][a-z0-9-]{0,30}$ ]] || { echo "host name '$HOST' is not usable for mover@<host>" >&2; exit 1; }
KUSER=mover                         # data-moving accounts are always mover@<hostname> (CLAUDE.md §8 Names)
STATE="$APPDATA/home0ps/kopia-backup"
CLIENT_NAME=kr-ccp-kopiabackup-0101   # the client container (docker-compose/CONTAINERS.md); one at a time
WORK="$RESTORE_ROOT/.kopia-restore-test"
IMAGE=""; EXTRA_MOUNTS=()

log() {
  local line; line="$(date '+%F %T') kopia-backup: $*"
  echo "$line"
  echo "$line" >> "$LOG_FILE" 2>/dev/null || true
  command -v logger >/dev/null 2>&1 && logger -t kopia-backup "$*" || true
}
die() { echo "kopia-backup: $*" >&2; exit 1; }
cap_log() {   # /var/log is RAM on MOS: keep the newest half once the cap is hit
  local size; size=$(stat -c %s "$LOG_FILE" 2>/dev/null || echo 0)
  if [ "$size" -gt $((LOG_MAX_KB * 1024)) ]; then
    tail -c $((LOG_MAX_KB * 512)) "$LOG_FILE" | sed 1d > "$LOG_FILE.tmp" && mv "$LOG_FILE.tmp" "$LOG_FILE"
  fi
}
event() {   # persistent: "<epoch> <date> <time> <what> <result> ...", read back by --verify
  echo "$(date +%s) $(date '+%F %T') $*" >> "$EVENT_FILE" 2>/dev/null || true
  if [ "$(wc -l < "$EVENT_FILE" 2>/dev/null || echo 0)" -gt 500 ]; then
    tail -n 400 "$EVENT_FILE" > "$EVENT_FILE.tmp" && mv "$EVENT_FILE.tmp" "$EVENT_FILE"
  fi
}
hc() {   # hc backup|restore ""|/start|/fail "message"
  [ "$MODE" = run ] || [ "$MODE" = restore ] || return 0
  [ -n "$HC_URL" ] && [ -n "$HC_PING_KEY" ] || return 0
  curl -fsS -m 10 --retry 2 --data-raw "${3:-}" \
    "${HC_URL%/}/ping/$HC_PING_KEY/kopia-$1-$HOST$2?create=1" >/dev/null 2>&1 || true
}

# a folder sits on a real disk, not on MOS's RAM root (an unmounted disk leaves an empty folder there)
on_disk() { case "$(df --output=fstype "$1" 2>/dev/null | tail -n 1)" in ""|tmpfs|ramfs|rootfs|overlay) return 1 ;; esac; }
# SHA256 of the server certificate (DER), lowercase hex, as Kopia's --server-cert-fingerprint wants it
cert_fp() {
  local out; out=$(openssl x509 -in "$KOPIA_CERT" -noout -fingerprint -sha256 2>/dev/null) || return 0
  printf '%s' "${out#*=}" | tr -d ':' | tr 'A-F' 'a-f'
}

# the client runs the server container's image (same Kopia version); set here, not in preflight's subshell
if command -v docker >/dev/null 2>&1; then IMAGE=$(docker inspect -f '{{.Image}}' "$KOPIA_CONTAINER" 2>/dev/null || true); fi

# preflight: everything a run needs. Prints one line per problem; returns their count.
preflight() {
  local n=0
  command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 || { echo "FAIL docker not running"; return 1; }
  [ -d "$APPDATA" ] && on_disk "$APPDATA" || { echo "FAIL $APPDATA is not on a mounted disk"; n=$((n + 1)); }
  [ -d "$BOOT" ] || { echo "FAIL $BOOT missing"; n=$((n + 1)); }
  if [ "$(docker inspect -f '{{.State.Running}}' "$KOPIA_CONTAINER" 2>/dev/null || true)" = true ]; then
    [ -n "$IMAGE" ] || { echo "FAIL no image ID for $KOPIA_CONTAINER"; n=$((n + 1)); }
  else echo "FAIL Kopia server $KOPIA_CONTAINER is not running"; n=$((n + 1)); fi
  docker network inspect "$KOPIA_NETWORK" >/dev/null 2>&1 || { echo "FAIL Docker network $KOPIA_NETWORK missing"; n=$((n + 1)); }
  if [ "$MODE" != setup ]; then
    [ -s "$STATE/config/repository.config" ] || { echo "FAIL not connected: no $STATE/config/repository.config (--setup)"; n=$((n + 1)); }
  fi
  return "$n"
}

# kc [-it] ARGS...: one kopia command in a throwaway client container. The lock fds stay with this script.
# A leftover stopped container of that name is removed; a running one means another command is in progress.
SWAP_WARN="^WARNING: Your kernel does not support swap limit capabilities"   # docker run notice when --memory is set; noise
kc() {
  local tty=() st; [ "${1:-}" = -it ] && { tty=(-it); shift; }
  st=$(docker inspect -f '{{.State.Running}}' "$CLIENT_NAME" 2>/dev/null || true)
  [ "$st" != true ] || { echo "kopia-backup: $CLIENT_NAME is running: another kopia-backup command is in progress" >&2; return 1; }
  [ -z "$st" ] || docker rm -f "$CLIENT_NAME" >/dev/null 2>&1 || true
  docker run --rm ${tty[@]+"${tty[@]}"} --name "$CLIENT_NAME" \
    --user 0:0 --cap-drop ALL --cap-add DAC_READ_SEARCH --security-opt no-new-privileges:true \
    --read-only --tmpfs /tmp:size=256m --pids-limit 300 --memory "$CLIENT_MEM" --cpus "$CLIENT_CPUS" \
    --network "$KOPIA_NETWORK" \
    -e HOME=/tmp -e KOPIA_CONFIG_PATH=/app/config/repository.config -e KOPIA_CACHE_DIRECTORY=/app/cache \
    -e KOPIA_LOG_DIR=/app/logs -e KOPIA_PERSIST_CREDENTIALS_ON_CONNECT=true -e KOPIA_CHECK_FOR_UPDATES=false \
    -v "$STATE/config:/app/config" -v "$STATE/cache:/app/cache" -v "$STATE/logs:/app/logs" \
    -v "$APPDATA:$APPDATA:ro" -v "$BOOT:$BOOT:ro" ${EXTRA_MOUNTS[@]+"${EXTRA_MOUNTS[@]}"} \
    "$IMAGE" "$@" 8>&- 9>&- 2> >(exec 8>&- 9>&-; grep -v --line-buffered "$SWAP_WARN" >&2)
}
stop_clients() {   # an interrupted run: its client container would otherwise keep running
  [ "$(docker inspect -f '{{.State.Running}}' "$CLIENT_NAME" 2>/dev/null || true)" = true ] || return 0
  log "stopping the running client container $CLIENT_NAME"; docker stop -t 30 "$CLIENT_NAME" >/dev/null 2>&1 || true
}
# newest snapshot of a source: prints "<id> <age in hours>", nothing when there is none
newest() {
  local f; f=$(mktemp)
  kc snapshot list "$1" --json > "$f" 2>/dev/null || true
  python3 -I - "$f" <<'EOF' || true
import sys, json, datetime, re
try:
    l = json.load(open(sys.argv[1]))
except Exception:
    sys.exit()
if not l:
    sys.exit()
t = re.sub(r"\.(\d{1,6})\d*", lambda m: "." + m.group(1).ljust(6, "0"), l[-1]["endTime"]).replace("Z", "+00:00")
age = datetime.datetime.now(datetime.timezone.utc) - datetime.datetime.fromisoformat(t)
print(l[-1]["id"], int(age.total_seconds() // 3600))
EOF
  rm -f "$f"
}

# ---------------------------------------------------------------- stacks
# running containers of STOP_PROJECTS and STOP_CONTAINERS, never the Kopia server: one ID per line
writers() {
  local p c
  {
    for p in $STOP_PROJECTS; do docker ps -q --no-trunc --filter "label=com.docker.compose.project=$p" 2>/dev/null || true; done
    for c in $STOP_CONTAINERS; do docker ps -q --no-trunc --filter "name=^$c\$" 2>/dev/null || true; done
  } | sort -u | grep -v -x -F "$(docker inspect -f '{{.Id}}' "$KOPIA_CONTAINER" 2>/dev/null || echo none)" || true
}
names() { docker inspect -f '{{.Name}}' "$@" 2>/dev/null | sed 's#^/##' | tr '\n' ' ' || true; }
STOPPED=(); START_FAIL=""
stop_stacks() {
  local ids=() id
  while read -r id; do [ -n "$id" ] && ids+=("$id"); done < <(writers)
  [ "${#ids[@]}" -gt 0 ] || { log "nothing to stop"; return 0; }
  STOPPED=("${ids[@]}")   # recorded first: the EXIT trap starts whatever was stopped
  local n; n=$(names "${ids[@]}")
  if docker stop -t "$STOP_TIMEOUT" "${ids[@]}" >/dev/null 2>&1; then log "stopped: $n"; return 0; fi
  log "could not stop all of: $n (snapshot taken anyway)"; return 1
}
# start dependencies first: containers without a compose depends_on label, then the rest; a deeper chain
# relies on the restart policy. Then poll until every one runs again.
start_stacks() {
  [ "${#STOPPED[@]}" -gt 0 ] || return 0
  local ids=("${STOPPED[@]}") first=() rest=() id dep t=0 down
  STOPPED=()
  for id in "${ids[@]}"; do
    dep=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.depends_on"}}' "$id" 2>/dev/null || true)
    if [ -z "$dep" ]; then first+=("$id"); else rest+=("$id"); fi
  done
  [ "${#first[@]}" -eq 0 ] || docker start "${first[@]}" >/dev/null 2>&1 || log "docker start reported an error"
  [ "${#rest[@]}" -eq 0 ] || docker start "${rest[@]}" >/dev/null 2>&1 || log "docker start reported an error"
  while :; do
    down=$(docker inspect -f '{{.Name}} {{.State.Running}}' "${ids[@]}" 2>/dev/null \
      | awk '$2 != "true" { sub("^/", "", $1); printf "%s ", $1 }' || true)
    [ -n "$down" ] || { log "started ${#ids[@]} container(s)"; return 0; }
    [ "$t" -lt "$START_WAIT_S" ] || break
    sleep 5; t=$((t + 5))
  done
  START_FAIL="$down"; log "not running $START_WAIT_S s after start: $down"; event start fail "$down"; return 1
}

# ---------------------------------------------------------------- locks
# never next to offsite-copy.sh or snapraid-run.sh: same order as offsite-copy.sh (8, then 9), so no deadlock.
# Note: snapraid-run.sh skips its night when this run still holds lock 9 at 04:30.
# lock_holders FILE: "PID command" of the other processes holding FILE open (MOS ships no lsof); called in a
# subshell that closed fds 8 and 9 first, so it doesn't list itself
lock_holders() {
  local d pid
  for d in /proc/[0-9]*/fd/*; do
    [ "$(readlink "$d" 2>/dev/null)" = "$1" ] || continue
    pid=${d#/proc/}; pid=${pid%%/*}
    [ "$pid" = "$$" ] && continue
    printf '%s %s\n' "$pid" "$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | cut -c1-100)"
  done | sort -u
}
take_lock() {   # take_lock FD FILE: at once, or say who holds it and wait up to LOCK_WAIT_MIN
  flock -n "$1" && return 0
  log "waiting up to $LOCK_WAIT_MIN min for $2, held by: $(exec 8>&- 9>&-; lock_holders "$2" | tr '\n' ';')"
  flock -w $((LOCK_WAIT_MIN * 60)) "$1" || return 1
  log "got $2, continuing"
}
take_locks() {
  mkdir -p /run/offsite-copy /run/snapraid-run
  exec 8>/run/offsite-copy/lock 9>/run/snapraid-run/lock
  take_lock 8 /run/offsite-copy/lock && take_lock 9 /run/snapraid-run/lock
}

CLEANUP=:; PINGED=0   # PINGED=1 once the final ping went out; an interrupted run still ends in /fail
on_exit() {
  local rc=$?
  $CLEANUP; stop_clients; start_stacks || true
  if [ "$PINGED" = 0 ] && [ "$rc" != 0 ]; then
    log "interrupted (exit $rc)"; event "$MODE" fail "exit=$rc"
    if [ "$MODE" = run ]; then hc backup /fail "interrupted (exit $rc)"; else hc restore /fail "interrupted (exit $rc)"; fi
  fi
}

# ---------------------------------------------------------------- --setup
if [ "$MODE" = setup ]; then
  [ -t 0 ] || die "--setup is interactive: run it in a terminal"
  if ! out=$(preflight); then echo "$out"; die "fix the above first"; fi
  install -d -m 700 -o 0 -g 0 "$APPDATA/home0ps" "$STATE" "$STATE/config" "$STATE/cache" "$STATE/logs" "$STATE/append-only-test"
  echo "OK   state folders in $STATE (root, 700)"
  if [ -s "$STATE/config/repository.config" ] && kc repository status >/dev/null 2>&1; then
    echo "OK   already connected as $KUSER@$HOST"
  else
    fp=$(cert_fp)
    [ "${#fp}" = 64 ] || die "no SHA256 fingerprint from $KOPIA_CERT"
    echo "connecting as $KUSER@$HOST to https://$KOPIA_CONTAINER:$KOPIA_PORT (certificate pinned: ${fp:0:16}...)"
    echo "the user must exist: config-files/ubuntu/kopia-backup.sh --server $HOST on this host"
    echo "at Kopia's prompt, type the password of $KUSER@$HOST (1Password: kopia-mover-$HOST), not the repository's"
    kc -it repository connect server --url="https://$KOPIA_CONTAINER:$KOPIA_PORT" --server-cert-fingerprint="$fp" \
      --override-username="$KUSER" --override-hostname="$HOST"
  fi
  chmod 600 "$STATE"/config/* 2>/dev/null || true
  kc repository status >/dev/null 2>&1 && echo "OK   connected; config and password file in $STATE/config (600)" \
    || die "not connected (see Kopia's message above)"
  cat <<MSG

Next:
  bash $0 --test-append-only     must show both "refused" lines
  bash $0                        first snapshot (stops the apps and media stacks, Time Machine, RustFS)
  bash $0 --restore-test         restore one appdata folder and compare
  bash $0 --verify
MSG
  exit 0
fi

# ---------------------------------------------------------------- --dry-run
if [ "$MODE" = dry ]; then
  if out=$(preflight); then echo "OK   preflight (client image ${IMAGE:7:12})"; else echo "$out"; fi
  ids=(); while read -r id; do [ -n "$id" ] && ids+=("$id"); done < <(writers)
  echo "would stop for the appdata snapshot: ${ids[*]+$(names "${ids[@]}")}"
  [ "${#ids[@]}" -gt 0 ] || echo "     (none running)"
  echo "would run per source ($APPDATA, then $BOOT after the start):"
  echo "     docker run --rm --name $CLIENT_NAME --user 0:0 --cap-drop ALL --cap-add DAC_READ_SEARCH"
  echo "       --security-opt no-new-privileges:true --read-only --network $KOPIA_NETWORK --memory $CLIENT_MEM --cpus $CLIENT_CPUS"
  echo "       -v $STATE/{config,cache,logs}:/app/... -v $APPDATA:$APPDATA:ro -v $BOOT:$BOOT:ro"
  echo "       ${IMAGE:-IMAGE} snapshot create SOURCE"
  echo "would wait up to $LOCK_WAIT_MIN min for offsite-copy.sh and snapraid-run.sh"
  exit 0
fi

# ---------------------------------------------------------------- --verify
if [ "$MODE" = verify ]; then
  fails=0 warns=0
  ok() { echo "OK   $*"; }
  warn() { echo "WARN $*"; warns=$((warns + 1)); }
  bad() { echo "FAIL $*"; fails=$((fails + 1)); }
  if out=$(preflight); then ok "Docker, $APPDATA on disk, $KOPIA_CONTAINER running, $KOPIA_NETWORK, client config present"
  else echo "$out"; fails=$((fails + $(printf '%s\n' "$out" | grep -c '^FAIL' || true))); fi
  [ -f "$CONF_FILE" ] && [ "$(stat -c %a "$CONF_FILE")" = 600 ] && ok "$CONF_FILE mode 600" || bad "$CONF_FILE missing or not mode 600"
  [ "$(stat -c '%u %a' "$STATE" 2>/dev/null)" = "0 700" ] && ok "$STATE root, 700" || bad "$STATE missing or not root 700 (--setup)"
  if [ -n "$IMAGE" ] && [ -s "$STATE/config/repository.config" ]; then
    kc repository status >/dev/null 2>&1 && ok "connected as $KUSER@$HOST" || bad "repository status fails (password or server; --setup)"
    pinned=$(python3 -I -c 'import sys,json; print((json.load(open(sys.argv[1])).get("apiServer") or {}).get("serverCertFingerprint",""))' \
      "$STATE/config/repository.config" 2>/dev/null || true)
    [ -n "$pinned" ] && [ "$(printf '%s' "$pinned" | tr 'A-F' 'a-f')" = "$(cert_fp)" ] \
      && ok "pinned fingerprint matches $KOPIA_CERT" || bad "pinned fingerprint differs from $KOPIA_CERT (new server certificate? --setup)"
    for src in "$APPDATA" "$BOOT"; do
      read -r sid age < <(newest "$src"; echo) || true
      if [ -z "${sid:-}" ]; then bad "$src: no snapshot yet"
      elif [ "$age" -le "$MAX_AGE_H" ]; then ok "$src: newest snapshot $age h ago"
      else bad "$src: newest snapshot $age h ago (over $MAX_AGE_H h)"; fi
    done
  fi
  now=$(date +%s)
  t=$(awk '$4 == "restore-test" && $5 == "ok" { t = $1 } END { print t + 0 }' "$EVENT_FILE" 2>/dev/null || echo 0)
  [ "$t" -gt 0 ] && [ $((now - t)) -le $((MAX_RESTORE_AGE_D * 86400)) ] \
    && ok "last restore test $(( (now - t) / 86400 )) d ago" || bad "no successful restore test in the last $MAX_RESTORE_AGE_D d ($EVENT_FILE)"
  cron=$(crontab -l 2>/dev/null | grep -v '^[[:space:]]*#' || true)
  echo "$cron" | grep -E 'kopia-backup\.sh[[:space:]]*$' >/dev/null && ok "cron line present" || bad "no cron line for kopia-backup.sh (/boot/config/system/cron.json)"
  echo "$cron" | grep -E 'kopia-backup\.sh --restore-test' >/dev/null && ok "restore-test cron line present" \
    || bad "no cron line for kopia-backup.sh --restore-test (/boot/config/system/cron.json)"
  for p in $STOP_PROJECTS; do
    [ -n "$(docker ps -a -q --filter "label=com.docker.compose.project=$p" 2>/dev/null || true)" ] \
      && ok "STOP_PROJECTS: project $p has containers" || warn "STOP_PROJECTS: project $p has no containers (not deployed, or misspelled)"
  done
  for c in $STOP_CONTAINERS; do
    docker inspect "$c" >/dev/null 2>&1 && ok "STOP_CONTAINERS: $c exists" || bad "STOP_CONTAINERS: no container $c"
  done
  [ -n "$HC_URL" ] && ok "Healthchecks URL $HC_URL" || bad "no HC_URL: not set in $CONF_FILE and tailscale gave no MagicDNS suffix"
  [ -n "$HC_PING_KEY" ] && ok "HC_PING_KEY present" || bad "HC_PING_KEY not set in $CONF_FILE"
  [ "$fails" = 0 ] && { [ "$warns" = 0 ] && echo "all ok" || echo "ok, $warns warning(s)"; exit 0; }
  echo "$fails check(s) failed"; exit 1
fi

# ---------------------------------------------------------------- --test-append-only
if [ "$MODE" = append ]; then
  if ! out=$(preflight); then echo "$out"; exit 1; fi
  install -d -m 700 -o 0 -g 0 "$STATE/append-only-test"
  EXTRA_MOUNTS=(-v "$STATE/append-only-test:/append-only-test:ro")
  fails=0
  kc snapshot create /append-only-test --description="append-only test" >/dev/null || die "test snapshot failed"
  read -r sid _ < <(newest /append-only-test; echo) || true
  [ -n "${sid:-}" ] || die "test snapshot not found"
  if kc snapshot delete "$sid" --delete >/dev/null 2>&1; then
    echo "FAIL DELETE WAS ALLOWED: the server ACL isn't append-only for $KUSER@$HOST (ubuntu/kopia-backup.sh --server $HOST)"; fails=1
  else echo "OK   delete refused: append-only works"; fi
  if kc policy set /append-only-test --keep-latest 1 >/dev/null 2>&1; then
    echo "FAIL POLICY CHANGE WAS ALLOWED: $KUSER@$HOST could shorten its retention (ubuntu/kopia-backup.sh --server $HOST)"; fails=1
  else echo "OK   policy change refused: retention is server-controlled"; fi
  exit "$fails"
fi

# ---------------------------------------------------------------- run
trap on_exit EXIT
trap 'exit 143' TERM; trap 'exit 130' INT

if [ "$MODE" = run ]; then
  hc backup /start
  if ! out=$(preflight); then
    log "preflight failed, no snapshot: $(echo "$out" | tr '\n' ';')"; event run fail preflight
    hc backup /fail "$out"; PINGED=1; exit 1
  fi
  if ! take_locks; then
    log "an off-site or SnapRAID run still holds its lock after $LOCK_WAIT_MIN min, giving up"; event run fail lock
    hc backup /fail "lock held for $LOCK_WAIT_MIN min"; PINGED=1; exit 1
  fi
  rc=0; msg=""
  snap() {   # snapshot one source, Kopia's output live into the log
    local r=0
    log "snapshot $1 started"
    kc snapshot create "$1" --description="kopia-backup $(date -u +%F)" 2>&1 | tee -a "$LOG_FILE" || r=${PIPESTATUS[0]}
    if [ "$r" = 0 ]; then log "snapshot $1 ok"; return 0; fi
    log "snapshot $1 failed (exit $r)"; return 1
  }
  stop_stacks || { rc=1; msg="$msg; some containers did not stop"; }
  snap "$APPDATA" || { rc=1; msg="$msg; appdata snapshot failed"; }
  start_stacks || { rc=1; msg="$msg; not running after start: $START_FAIL"; }
  snap "$BOOT" || { rc=1; msg="$msg; $BOOT snapshot failed"; }
  cap_log
  PINGED=1
  if [ "$rc" = 0 ]; then log "run ok"; event run ok; hc backup "" "ok: $APPDATA and $BOOT"; exit 0; fi
  log "run failed${msg}"; event run fail "${msg#; }"
  hc backup /fail "${msg#; }; see $LOG_FILE
$(grep -E 'ERROR|error' "$LOG_FILE" | tail -n 10 || true)"
  exit 1
fi

# ---------------------------------------------------------------- --restore-test
[ "$MODE" = restore ] || exit 1
rfail() { echo "FAIL $1"; log "restore test: FAILED: $1"; event restore-test fail "$2"; hc restore /fail "$1"; PINGED=1; exit 1; }
hc restore /start
if ! out=$(preflight); then rfail "$(echo "$out" | tr '\n' ';')" preflight; fi
take_locks || rfail "an off-site or SnapRAID run still holds its lock after $LOCK_WAIT_MIN min" lock
on_disk "$RESTORE_ROOT" || rfail "$RESTORE_ROOT is not on a mounted disk" no-pool
read -r sid _ < <(newest "$APPDATA"; echo) || true
[ -n "${sid:-}" ] || rfail "no snapshot of $APPDATA yet" no-snapshot
cand=$(mktemp)
CLEANUP="rm -rf $WORK $cand"
if [ -n "$RESTORE_DIR" ]; then
  [[ "$RESTORE_DIR" =~ ^[A-Za-z0-9._-]+$ ]] && [ -d "$APPDATA/$RESTORE_DIR" ] || rfail "no folder $APPDATA/$RESTORE_DIR" no-dir
  name="$RESTORE_DIR"
else   # a random top-level folder with at least one file, up to RESTORE_MAX_MB; not Kopia's own state
  find "$APPDATA" -mindepth 1 -maxdepth 1 -type d ! -name home0ps ! -name kopia -printf '%f\n' | shuf > "$cand"
  name=""
  while read -r d; do
    [ -n "$(find "$APPDATA/$d" -type f -print -quit 2>/dev/null)" ] || continue
    [ "$(du -sm "$APPDATA/$d" 2>/dev/null | cut -f1)" -le "$RESTORE_MAX_MB" ] 2>/dev/null || continue
    name="$d"; break
  done < "$cand"
  [ -n "$name" ] || rfail "no appdata folder with files up to $RESTORE_MAX_MB MiB" no-candidate
fi
rm -rf "$WORK"; install -d -m 700 -o 0 -g 0 "$WORK"
EXTRA_MOUNTS=(-v "$WORK:/restore")
log "restore test: $name from snapshot $sid into $WORK"
r=0; kc snapshot restore "$sid/$name" "/restore/$name" --skip-owners --skip-permissions 2>&1 | tee -a "$LOG_FILE" || r=${PIPESTATUS[0]}
[ "$r" = 0 ] || rfail "kopia snapshot restore failed (exit $r)" "exit=$r"
# compare every restored file whose source still has the snapshot's mtime (Kopia restores it; others changed
# since): a different size or sha256 is a failed restore
read -r total compared differ < <(python3 -I - "$APPDATA/$name" "$WORK/$name" <<'EOF'
import hashlib, os, stat, sys
src, dst = sys.argv[1], sys.argv[2]
def sha(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()
total = compared = differ = 0
for root, _, files in os.walk(dst):
    for f in files:
        p = os.path.join(root, f)
        if os.path.islink(p) or not os.path.isfile(p):
            continue
        total += 1
        try:
            s = os.lstat(os.path.join(src, os.path.relpath(p, dst)))
        except OSError:
            continue
        r = os.stat(p)
        if not stat.S_ISREG(s.st_mode) or int(s.st_mtime) != int(r.st_mtime):
            continue
        compared += 1
        if s.st_size != r.st_size or sha(p) != sha(os.path.join(src, os.path.relpath(p, dst))):
            differ += 1
print(total, compared, differ)
EOF
)
[ "${total:-0}" -gt 0 ] || rfail "nothing restored for $name" empty
[ "${compared:-0}" -gt 0 ] || rfail "$total file(s) restored, none unchanged since the snapshot to compare" none-compared
[ "${differ:-1}" = 0 ] || rfail "$differ of $compared unchanged file(s) differ after restore ($name)" checksum
$CLEANUP; CLEANUP=:; cap_log
echo "OK   restore test: $name, $total file(s) restored, $compared unchanged ones match by sha256"
log "restore test: ok, $name, $total restored, $compared compared"; event restore-test ok "dir=$name files=$total"
hc restore "" "ok: $name, $total file(s) restored, $compared compared by sha256"; PINGED=1
exit 0
