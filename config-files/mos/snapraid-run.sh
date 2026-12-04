#!/bin/bash
# snapraid-run.sh: nightly SnapRAID sync and weekly full scrub on the MOS homenas, with Healthchecks
# pings (kaywoz/home0ps#438). Copy 1 of the backup chain (`2.backup`) relies on this parity (#255).
#
# MOS generates the SnapRAID config but schedules nothing (2026-11-28: no SnapRAID schedule in
# /boot/config, no cron line), so this script is the only thing that runs sync and scrub.
# No sync guard on purpose (kaywoz, 2026-11-28): mass changes are expected to be valid; a bad
# change is undone from the backup chain, not from parity.
#
# Cron: one line in /boot/config/system/cron.json, applied by /usr/local/bin/mos-cron_update (`crontab` edits are lost on MOS).
# Via bash, because /boot on MOS doesn't allow executing files directly. 04:30 is after the MOS
# Backup plugin (03:00) and the Scrutiny collector (03:00):
#   30 4 * * *  bash /boot/config/home0ps/snapraid-run.sh
# Weekly restore test (kaywoz, 2026-11-28), Wednesday after the nightly sync:
#   30 5 * * 3  bash /boot/config/home0ps/snapraid-run.sh --restore-test
#
#   snapraid-run.sh                  sync; on SCRUB_DAY also a full scrub after the sync
#   snapraid-run.sh --scrub          sync, then a full scrub, whatever the day
#   snapraid-run.sh --init           first sync of a new array: runs only while no content file
#                                    exists; normal runs refuse a missing parity or content file,
#                                    so a lost disk is never mistaken for a new array
#   snapraid-run.sh --dry-run        checks and `snapraid diff` only; changes nothing, no pings
#   snapraid-run.sh --verify         read-only health report; exit 1 if anything fails
#   snapraid-run.sh --restore-test   writes a test file, syncs, deletes it, restores it with
#                                    `snapraid fix`, compares checksums, cleans up and syncs again;
#                                    waits up to 2 h for a running sync; pings snapraid-restore-<host>
#
# Lives on the boot stick (kaywoz, 2026-11-28), so a missing pool still ends in a /fail ping.
# Settings (host-local, not in git, 600 root): /boot/config/home0ps/snapraid-run.conf
# (override with SNAPRAID_RUN_CONF=<file>). Defaults in brackets:
#   SNAPRAID_CONF=/boot/config/snapraid/merger-nvme.conf
#   SCRUB_DAY=7              day of the week for the full scrub (`scrub -p full`), 1 = Monday ... 7 = Sunday
#   SYNC_OPTS=-h             extra sync options; -h (pre-hash) re-reads new data before it goes into
#                            parity, a guard against RAM errors on a box without ECC
#   STOP_CONTAINERS="kr-ccp-timemachine-0101 kr-ccp-rustfs-0101"
#                            containers that write into the array: stopped (if running) for the
#                            sync and the scrub, started again afterwards, also on failure
#   SYNC_RETRIES=1           sync again when a sync ends with soft errors only (files changed while
#                            it ran: 0 io and 0 data errors); the next pass picks up those files
#   MAX_SYNC_AGE_H=36        --verify: newest successful sync at most this old
#   MAX_SCRUB_AGE_D=8        --verify: newest successful scrub at most this old
#   MAX_RESTORE_AGE_D=8      --verify: newest successful restore test at most this old
#   TEST_DISK=               --restore-test: SnapRAID data disk name for the test file [first one]
#   TEST_MB=64               --restore-test: test file size
#   LOG_FILE=/var/log/snapraid-run.log         RAM, capped at LOG_MAX_KB [1024], full snapraid output, live
#   EVENT_FILE=/boot/config/home0ps/snapraid-run.events   persistent, one line per run result
#   HC_URL=                  Healthchecks base URL [https://healthchecks.<tailnet>.ts.net, the
#                            tailnet read from `tailscale status` at run time]
#   HC_PING_KEY=             project ping key (a secret: conf file only, 600; from 1Password
#                            op://home0ps/healthchecks-ping-key, written once from the admin Mac); checks
#                            snapraid-sync-<host>, snapraid-scrub-<host> and snapraid-restore-<host>
#                            are created on the
#                            first ping (?create=1)
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
trap 'rc=$?; echo "snapraid-run: failed at line $LINENO (exit $rc)" >&2' ERR

CONF_FILE="${SNAPRAID_RUN_CONF:-/boot/config/home0ps/snapraid-run.conf}"
MODE=run; FORCE_SCRUB=0; INIT=0
case "${1:-}" in
  "") ;;
  --scrub) FORCE_SCRUB=1 ;;
  --init) INIT=1 ;;
  --dry-run) MODE=dry ;;
  --verify) MODE=verify ;;
  --restore-test) MODE=restore ;;
  -h|--help) sed -n '2,53p' "$0"; exit 0 ;;
  *) echo "unknown option: $1" >&2; exit 1 ;;
esac

[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
if [ -r "$CONF_FILE" ]; then
  [ "$(stat -c %a "$CONF_FILE")" = 600 ] || echo "WARN $CONF_FILE is not mode 600 (it holds HC_PING_KEY)" >&2
  # shellcheck disable=SC1090
  . "$CONF_FILE"
fi
SNAPRAID_CONF="${SNAPRAID_CONF:-/boot/config/snapraid/merger-nvme.conf}"
SCRUB_DAY="${SCRUB_DAY:-7}"; SYNC_OPTS="${SYNC_OPTS:--h}"
STOP_CONTAINERS="${STOP_CONTAINERS-kr-ccp-timemachine-0101 kr-ccp-rustfs-0101}"; SYNC_RETRIES="${SYNC_RETRIES:-1}"
MAX_SYNC_AGE_H="${MAX_SYNC_AGE_H:-36}"; MAX_SCRUB_AGE_D="${MAX_SCRUB_AGE_D:-8}"
MAX_RESTORE_AGE_D="${MAX_RESTORE_AGE_D:-8}"
TEST_DISK="${TEST_DISK:-}"; TEST_MB="${TEST_MB:-64}"
LOG_FILE="${LOG_FILE:-/var/log/snapraid-run.log}"; LOG_MAX_KB="${LOG_MAX_KB:-1024}"
EVENT_FILE="${EVENT_FILE:-/boot/config/home0ps/snapraid-run.events}"
HC_URL="${HC_URL:-}"; HC_PING_KEY="${HC_PING_KEY:-}"
if [ -z "$HC_URL" ]; then   # the tailnet name stays out of git: read it from this node
  dns=$(tailscale status --json 2>/dev/null \
    | python3 -c 'import sys,json; print(json.load(sys.stdin).get("MagicDNSSuffix") or "")' 2>/dev/null || true)
  [ -n "$dns" ] && HC_URL="https://healthchecks.$dns"
fi
STATE_DIR=/run/snapraid-run
HOST="${HOSTNAME%%.*}"

log() {
  local line; line="$(date '+%F %T') snapraid-run: $*"
  echo "$line"
  echo "$line" >> "$LOG_FILE" 2>/dev/null || true
  command -v logger >/dev/null 2>&1 && logger -t snapraid-run "$*" || true
}
cap_log() {   # /var/log is RAM on MOS: keep the newest half once the cap is hit
  local size; size=$(stat -c %s "$LOG_FILE" 2>/dev/null || echo 0)
  if [ "$size" -gt $((LOG_MAX_KB * 1024)) ]; then
    tail -c $((LOG_MAX_KB * 512)) "$LOG_FILE" | sed 1d > "$LOG_FILE.tmp" && mv "$LOG_FILE.tmp" "$LOG_FILE"
  fi
}
event() {   # persistent: "<epoch> <date> <what> <result> ...", read back by --verify
  echo "$(date +%s) $(date '+%F %T') $*" >> "$EVENT_FILE" 2>/dev/null || true
  if [ "$(wc -l < "$EVENT_FILE" 2>/dev/null || echo 0)" -gt 500 ]; then
    tail -n 400 "$EVENT_FILE" > "$EVENT_FILE.tmp" && mv "$EVENT_FILE.tmp" "$EVENT_FILE"
  fi
}
hc() {   # hc sync|scrub ""|/start|/fail "message"
  [ "$MODE" = run ] || [ "$MODE" = restore ] || return 0
  [ -n "$HC_URL" ] && [ -n "$HC_PING_KEY" ] || return 0
  curl -fsS -m 10 --retry 2 --data-raw "${3:-}" \
    "${HC_URL%/}/ping/$HC_PING_KEY/snapraid-$1-$HOST$2?create=1" >/dev/null 2>&1 || true
}

# disks from the config: "name path" for data lines, path for parity and content lines
conf_lines() { grep -E "^[[:space:]]*($1)[[:space:]]" "$SNAPRAID_CONF" | sed -E "s/^[[:space:]]*($1)[[:space:]]+//" || true; }
data_disks() { conf_lines data; }
parity_files() { conf_lines 'parity|[2-6]-parity|z-parity'; }
content_files() { conf_lines content; }

# a folder sits on a real disk, not on MOS's RAM root (an unmounted disk leaves an empty folder there)
on_disk() { case "$(df --output=fstype "$1" 2>/dev/null | tail -n 1)" in ""|tmpfs|ramfs|rootfs|overlay) return 1 ;; esac; }

# preflight: everything SnapRAID needs is there. Prints one line per problem; returns their count.
preflight() {
  local n=0 name dir f
  command -v snapraid >/dev/null 2>&1 || { echo "FAIL snapraid not installed"; return 1; }
  [ -r "$SNAPRAID_CONF" ] || { echo "FAIL config $SNAPRAID_CONF missing"; return 1; }
  while read -r name dir; do
    on_disk "$dir" || { echo "FAIL data disk $name: $dir is not on a mounted disk"; n=$((n + 1)); }
  done < <(data_disks)
  while read -r f; do
    on_disk "$(dirname "$f")" || { echo "FAIL parity folder $(dirname "$f") is not on a mounted disk"; n=$((n + 1)); }
    [ "$INIT" = 1 ] || [ -s "$f" ] || { echo "FAIL parity file $f missing or empty (new array: --init)"; n=$((n + 1)); }
  done < <(parity_files)
  while read -r f; do
    if [ "$INIT" = 1 ]; then
      [ ! -s "$f" ] || { echo "FAIL --init refused: content file $f exists, this array was synced before"; n=$((n + 1)); }
    else
      [ -s "$f" ] || { echo "FAIL content file $f missing or empty (new array: --init)"; n=$((n + 1)); }
    fi
  done < <(content_files)
  # 2.backup is copy 1 of the backup chain: it must never be excluded (#255, #438)
  if grep -E '^[[:space:]]*exclude[[:space:]]+/?2\.backup' "$SNAPRAID_CONF" >/dev/null; then
    echo "FAIL $SNAPRAID_CONF excludes 2.backup"; n=$((n + 1))
  fi
  return "$n"
}

# run one snapraid command, output to the log; returns snapraid's exit code
sr() { snapraid -c "$SNAPRAID_CONF" "$@" >> "$LOG_FILE" 2>&1; }

# writers: containers that change files in the array are stopped while SnapRAID runs
STOPPED=""
stop_writers() {
  [ -n "$STOP_CONTAINERS" ] || return 0
  command -v docker >/dev/null 2>&1 || { log "docker not found: writers not stopped"; return 0; }
  local c
  for c in $STOP_CONTAINERS; do
    [ "$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null || true)" = true ] || continue
    if docker stop -t 60 "$c" >/dev/null 2>&1; then STOPPED="$STOPPED $c"; log "stopped $c"
    else log "could not stop $c: running SnapRAID anyway (a retry covers changed files)"; fi
  done
}
start_writers() {
  local c
  for c in $STOPPED; do
    if docker start "$c" >/dev/null 2>&1; then log "started $c"
    else log "could not start $c"; event writer fail "start=$c"; fi
  done
  STOPPED=""
}
# a sync that failed only because files changed while it ran: soft errors, 0 io, 0 data errors
soft_only() {
  grep -E '^[[:space:]]*[1-9][0-9]* soft errors' "$1" >/dev/null \
    && grep -E '^[[:space:]]*0 io errors' "$1" >/dev/null && grep -E '^[[:space:]]*0 data errors' "$1" >/dev/null
}

# `snapraid status` has to report no errors (wording from the SnapRAID manual; --verify prints the
# line it found, so a change in a later release shows up there)
status_ok() {
  local out; out=$(snapraid -c "$SNAPRAID_CONF" status 2>&1 || true)
  echo "$out" >> "$LOG_FILE"
  echo "$out" | grep -i -E 'no error detected' >/dev/null
}

mkdir -p "$STATE_DIR"
exec 9>"$STATE_DIR/lock"   # one run at a time; snapraid runs in the foreground and never outlives us
if [ "$MODE" = restore ]; then   # scheduled after the nightly sync: wait for it instead of skipping
  flock -w 7200 9 || { log "restore test: lock still held after 2 h, giving up"; event restore-test fail lock
                       hc restore /fail "lock held for 2 h"; exit 1; }
elif ! flock -n 9; then
  [ "$MODE" = verify ] || [ "$MODE" = dry ] || { log "another run holds the lock, skipping"; exit 0; }
fi

# ---------------------------------------------------------------- --verify
if [ "$MODE" = verify ]; then
  fails=0
  ok() { echo "OK   $*"; }
  bad() { echo "FAIL $*"; fails=$((fails + 1)); }
  ok "$(snapraid --version 2>/dev/null | head -1)"
  out=$(preflight) || fails=$((fails + $?))
  [ -n "$out" ] && echo "$out" || ok "pool and parity mounted, parity and content files present, 2.backup not excluded"
  help=$(snapraid --help 2>&1 || true)
  for opt in --plan --pre-hash --filter --log; do
    echo "$help" | grep -- "$opt" >/dev/null && ok "snapraid supports $opt" || bad "snapraid --help lists no $opt"
  done
  if status_ok; then ok "snapraid status: no error detected"
  else bad "snapraid status reports errors or an unexpected summary (last lines below)"
       snapraid -c "$SNAPRAID_CONF" status 2>&1 | tail -n 8 | sed 's/^/     /'; fi
  now=$(date +%s)
  last() { awk -v w="$1" '$4 == w && $5 == "ok" { t = $1 } END { print t + 0 }' "$EVENT_FILE" 2>/dev/null || echo 0; }
  s=$(last sync); c=$(last scrub); t=$(last restore-test)
  [ "$s" -gt 0 ] && [ $((now - s)) -le $((MAX_SYNC_AGE_H * 3600)) ] \
    && ok "last sync $(( (now - s) / 3600 )) h ago" || bad "no successful sync in the last $MAX_SYNC_AGE_H h ($EVENT_FILE)"
  [ "$c" -gt 0 ] && [ $((now - c)) -le $((MAX_SCRUB_AGE_D * 86400)) ] \
    && ok "last scrub $(( (now - c) / 86400 )) d ago" || bad "no successful scrub in the last $MAX_SCRUB_AGE_D d ($EVENT_FILE)"
  [ "$t" -gt 0 ] && [ $((now - t)) -le $((MAX_RESTORE_AGE_D * 86400)) ] \
    && ok "last restore test $(( (now - t) / 86400 )) d ago" || bad "no successful restore test in the last $MAX_RESTORE_AGE_D d ($EVENT_FILE)"
  crontab -l 2>/dev/null | grep -v '^#' | grep 'snapraid-run.sh --restore-test' >/dev/null \
    && ok "restore-test cron line present" || bad "no cron line for snapraid-run.sh --restore-test (MOS UI cron jobs)"
  crontab -l 2>/dev/null | grep -v '^#' | grep 'snapraid-run.sh' >/dev/null \
    && ok "cron line present" || bad "no cron line for snapraid-run.sh (MOS UI cron jobs)"
  crontab -l 2>/dev/null | grep -v '^#' | grep -v 'snapraid-run.sh' | grep -w snapraid >/dev/null \
    && bad "another cron line runs snapraid directly" || true
  for c in $STOP_CONTAINERS; do
    docker inspect "$c" >/dev/null 2>&1 && ok "STOP_CONTAINERS: $c exists" || bad "STOP_CONTAINERS: no container $c"
  done
  [ -n "$HC_URL" ] && ok "Healthchecks URL $HC_URL" || bad "no HC_URL: not set in $CONF_FILE and tailscale gave no MagicDNS suffix"
  [ -n "$HC_PING_KEY" ] && ok "HC_PING_KEY present" || bad "HC_PING_KEY not set in $CONF_FILE"
  if [ -n "$HC_URL" ]; then
    code=$(curl -sS -o /dev/null -m 10 -w '%{http_code}' "${HC_URL%/}/" 2>/dev/null || true)
    case "$code" in 2??|3??) ok "Healthchecks reachable (HTTP $code)" ;; *) bad "Healthchecks not reachable (HTTP ${code:-none}): tag:observed grant? (#225)" ;; esac
  fi
  [ "$fails" = 0 ] && { echo "all ok"; exit 0; }
  echo "$fails check(s) failed"; exit 1
fi

# ---------------------------------------------------------------- --dry-run
if [ "$MODE" = dry ]; then
  if out=$(preflight); then echo "OK   preflight"; else echo "$out"; fi
  scrub=no; { [ "$FORCE_SCRUB" = 1 ] || [ "$(date +%u)" = "$SCRUB_DAY" ]; } && scrub=yes
  echo "would stop while SnapRAID runs (if running): ${STOP_CONTAINERS:-none}"
  echo "would run: snapraid -c $SNAPRAID_CONF sync $SYNC_OPTS (again up to $SYNC_RETRIES time(s) on soft errors only)"
  echo "would run a full scrub today: $scrub (SCRUB_DAY=$SCRUB_DAY): snapraid -c $SNAPRAID_CONF scrub -p full"
  echo "changes since the last sync (snapraid diff, read-only):"
  snapraid -c "$SNAPRAID_CONF" diff 2>&1 | tail -n 12 | sed 's/^/     /' || true   # diff exits non-zero when a sync is due
  exit 0
fi

# ---------------------------------------------------------------- run / restore-test
do_sync() {
  hc sync /start
  if out=$(preflight); then :; else
    log "preflight failed, no sync: $(echo "$out" | tr '\n' ';')"; event sync fail preflight
    hc sync /fail "$out"; return 1
  fi
  log "sync started"
  local try=0 out_f="$STATE_DIR/sync.out"
  while :; do
    rc=0
    # shellcheck disable=SC2086
    # live into the log (follow with tail -f) and into out_f for the soft-error check
    snapraid -c "$SNAPRAID_CONF" sync $SYNC_OPTS 2>&1 | tee -a "$LOG_FILE" > "$out_f" || rc=${PIPESTATUS[0]}
    [ "$rc" = 0 ] && break
    soft_only "$out_f" && [ "$try" -lt "$SYNC_RETRIES" ] || break
    try=$((try + 1)); log "sync ended with soft errors only (files changed while it ran): syncing again ($try/$SYNC_RETRIES)"
  done
  if [ "$rc" = 0 ]; then log "sync ok"; event sync ok "retries=$try"; hc sync "" "ok, retries $try"; return 0; fi
  log "sync failed (exit $rc), output in $LOG_FILE"; event sync fail "exit=$rc"
  hc sync /fail "sync exit $rc; see $LOG_FILE"; return 1
}
do_scrub() {
  hc scrub /start
  log "full scrub started"
  rc=0; sr scrub -p full || rc=$?
  if [ "$rc" = 0 ] && status_ok; then log "scrub ok"; event scrub ok; hc scrub "" "ok"; return 0; fi
  log "scrub failed or found errors (exit $rc), output in $LOG_FILE"; event scrub fail "exit=$rc"
  hc scrub /fail "scrub exit $rc or status reports errors; see $LOG_FILE"; return 1
}

CLEANUP=:
trap '$CLEANUP; start_writers' EXIT   # containers come back whatever happens
trap 'exit 143' TERM; trap 'exit 130' INT

if [ "$MODE" = run ]; then
  rc=0
  stop_writers
  do_sync || rc=1
  if [ "$INIT" = 0 ] && { [ "$FORCE_SCRUB" = 1 ] || [ "$(date +%u)" = "$SCRUB_DAY" ]; }; then
    if [ "$rc" = 0 ]; then do_scrub || rc=1
    else log "scrub skipped: the sync failed"; event scrub fail "sync-failed"; hc scrub /fail "skipped: sync failed"; fi
  fi
  start_writers; cap_log; exit "$rc"
fi

# restore test: the lock is held throughout, so the nightly run can't sync the deletion away
[ "$MODE" = restore ] || exit 1
rfail() { echo "FAIL $1"; log "restore test: FAILED: $1"; event restore-test fail "$2"; hc restore /fail "$1"; exit 1; }
hc restore /start
if out=$(preflight); then :; else rfail "$(echo "$out" | tr '\n' ';')" preflight; fi
name=; dir=
if [ -n "$TEST_DISK" ]; then read -r name dir < <(data_disks | awk -v d="$TEST_DISK" '$1 == d') || true
else read -r name dir < <(data_disks | head -1) || true; fi
[ -n "${dir:-}" ] || rfail "data disk ${TEST_DISK:-?} not in $SNAPRAID_CONF" no-disk
rel=".home0ps-restore-test/test-$(date +%Y%m%d%H%M%S).bin"
f="$dir/$rel"
cleanup() { rm -f "$f"; rmdir "$dir/.home0ps-restore-test" 2>/dev/null || true; }
CLEANUP=cleanup
stop_writers
mkdir -p "$(dirname "$f")"
head -c $((TEST_MB * 1024 * 1024)) /dev/urandom > "$f"
sum=$(sha256sum "$f" | cut -d' ' -f1)
log "restore test: wrote $TEST_MB MiB to disk $name ($rel), syncing"
do_sync || rfail "sync before the test failed" sync
snapraid -c "$SNAPRAID_CONF" list 2>/dev/null | grep -F "$rel" >/dev/null \
  || rfail "the test file is not in the array after the sync (excluded?)" not-listed
rm -f "$f"
log "restore test: file deleted, running snapraid fix"
rc=0; sr fix -f "/$rel" || rc=$?
if [ -s "$f" ] && [ "$(sha256sum "$f" | cut -d' ' -f1)" = "$sum" ]; then
  log "restore test: ok, file restored from parity with the same sha256"; event restore-test ok "disk=$name"
  result=0; echo "OK   restore test: $TEST_MB MiB restored from parity on disk $name, sha256 matches"
else
  log "restore test: FAILED (fix exit $rc)"; event restore-test fail "disk=$name exit=$rc"
  result=1; echo "FAIL restore test: file not restored or checksum differs (fix exit $rc, see $LOG_FILE)"
fi
cleanup; CLEANUP=:
log "restore test: removed the test file, syncing it out of parity"
do_sync || result=1
if [ "$result" = 0 ]; then hc restore "" "ok: $TEST_MB MiB restored from parity on disk $name"
else hc restore /fail "restore failed or the clean-up sync failed; see $LOG_FILE"; fi
start_writers; cap_log
exit "$result"
