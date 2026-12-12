#!/bin/bash
# offsite-copy.sh: off-site copies 3 and 4 of the backup chain on the MOS homenas (kaywoz/home0ps#255),
# encrypted with rclone crypt, with Healthchecks pings.
#   --target storagebox  copy 3: daily `rclone sync` of 2.backup to the Hetzner Storage Box
#                        (he-sto-storagebox-0101). Changed and deleted files go to _changed/<date>,
#                        removed after CHANGED_DAYS; the box's daily snapshots are managed in iac/hetzner.
#   --target s3          copy 4: weekly `rclone copy` of 3.archive to Storadera (st-sto-s3-0101). Every
#                        object is uploaded with object lock COMPLIANCE for S3_LOCK_DAYS; the key has no
#                        Delete. Old versions are removed by the weekly GitHub Actions job, not here.
#
#   offsite-copy.sh --target T                  copy (sync or copy, see above)
#   offsite-copy.sh --target T --setup          interactive: crypt remote T over an inline connection
#                                               string in RCLONE_CONFIG; secrets via read -s or 1Password
#   offsite-copy.sh --target T --dry-run        preflight and `rclone --dry-run`; changes nothing, no pings
#   offsite-copy.sh --target T --verify         read-only health report; exit 1 if anything fails
#   offsite-copy.sh --target T --check          `rclone cryptcheck` of source against the copy
#   offsite-copy.sh --target T --restore-test   restores one file into a temporary folder on the pool
#                                               and compares its sha256 with the source
#
# Cron: MOS keeps cron jobs in /boot/config/system/cron.json; /usr/local/bin/mos-cron_update rebuilds
# crontab from it (`crontab` edits are lost). Via bash, because /boot
# on MOS doesn't allow executing files directly:
#   0 6 * * *    bash /boot/config/home0ps/offsite-copy.sh --target storagebox
#   0 6 * * 6    bash /boot/config/home0ps/offsite-copy.sh --target s3
#   0 12 1 * *   bash /boot/config/home0ps/offsite-copy.sh --target storagebox --check
#   0 12 2 * *   bash /boot/config/home0ps/offsite-copy.sh --target s3 --check
#   0 12 8 * *   bash /boot/config/home0ps/offsite-copy.sh --target storagebox --restore-test
#   0 12 9 * *   bash /boot/config/home0ps/offsite-copy.sh --target s3 --restore-test
# One run at a time: runs wait for each other and for snapraid-run.sh (its lock) up to LOCK_WAIT_MIN.
#
# Lives on the boot stick, so a missing pool still ends in a /fail ping (MISTAKES.md 2026-11-30).
# Settings (host-local, not in git, 600 root): /boot/config/home0ps/offsite-copy.conf
# (override with OFFSITE_COPY_CONF=<file>). Defaults in brackets:
#   RCLONE_CONFIG=/boot/optional/plugins/rclone/rclone.conf   the MOS rclone plugin's config (600)
#   RCLONE_BIN=rclone
#   SB_SRC=/mnt/merger-nvme/2.backup      S3_SRC=/mnt/merger-nvme/3.archive
#   SB_REMOTE=he-sto-storagebox-0101       S3_REMOTE=st-sto-s3-0101       crypt remote names
#   SB_DEST=2.backup  S3_DEST=3.archive    folder inside the crypt remote
#   CHANGED_DAYS=7                         storagebox: keep _changed/<date> folders this many days
#   S3_LOCK_DAYS=7                         s3: object lock (COMPLIANCE) on every uploaded object
#   S3_ENDPOINT=https://eu-east-1.s3.storadera.com  S3_REGION=eu-east-1
#   MAX_DURATION=4h                        rclone --max-duration; 0 = no limit (first seeding)
#   STOP_CONTAINERS="kr-ccp-timemachine-0101 kr-ccp-rustfs-0101"
#                                          storagebox only: containers that write into 2.backup are
#                                          stopped (if running) for the copy and --check, started after
#   LOCK_WAIT_MIN=300                      wait this long for another run or snapraid-run.sh
#   RESTORE_MAX_MB=256                     --restore-test: largest file it picks
#   MAX_RUN_AGE_D=2 (storagebox) / 8 (s3)  --verify: newest complete run at most this old
#   SB_OP_PASSWORD= SB_OP_PASSWORD2= S3_OP_PASSWORD= S3_OP_PASSWORD2=
#                                          --setup: 1Password references (op://…) for the two crypt
#                                          passwords, read with `op read` when `op` is installed;
#                                          otherwise --setup asks (read -s)
#   LOG_FILE=/var/log/offsite-copy-<target>.log   RAM, capped at LOG_MAX_KB [1024], live (tail -f)
#   EVENT_FILE=/boot/config/home0ps/offsite-copy.events   persistent, one line per run result
#   HC_URL=                  Healthchecks base URL [https://healthchecks.<tailnet>.ts.net, the tailnet
#                            read from `tailscale status` at run time]
#   HC_PING_KEY=             project ping key (secret: conf file only, 600); checks
#                            offsite-<target>-<host>, offsite-<target>-check-<host> and
#                            offsite-<target>-restore-<host> are created on the first ping (?create=1)
# Generated (by --setup, don't edit): /boot/config/home0ps/offsite-copy/ (Storage Box SSH key and
# known_hosts). Every rclone call that moves, checks or deletes data carries -P --stats 2s.
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
trap 'rc=$?; echo "offsite-copy: failed at line $LINENO (exit $rc)" >&2' ERR

CONF_FILE="${OFFSITE_COPY_CONF:-/boot/config/home0ps/offsite-copy.conf}"
MODE=run; TARGET=
while [ $# -gt 0 ]; do
  case "$1" in
    --target) TARGET="${2:-}"; shift 2 || shift ;;
    --target=*) TARGET="${1#*=}"; shift ;;
    --setup) MODE=setup; shift ;;
    --dry-run) MODE=dry; shift ;;
    --verify) MODE=verify; shift ;;
    --check) MODE=check; shift ;;
    --restore-test) MODE=restore; shift ;;
    -h|--help) sed -n '2,60p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 1 ;;
  esac
done
case "$TARGET" in storagebox|s3) ;; *) echo "--target storagebox|s3 is required" >&2; exit 1 ;; esac

[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
if [ -r "$CONF_FILE" ]; then
  [ "$(stat -c %a "$CONF_FILE")" = 600 ] || echo "WARN $CONF_FILE is not mode 600 (it holds HC_PING_KEY)" >&2
  # shellcheck disable=SC1090
  . "$CONF_FILE"
fi
RCLONE_CONFIG="${RCLONE_CONFIG:-/boot/optional/plugins/rclone/rclone.conf}"; RCLONE_BIN="${RCLONE_BIN:-rclone}"
SB_SRC="${SB_SRC:-/mnt/merger-nvme/2.backup}"; S3_SRC="${S3_SRC:-/mnt/merger-nvme/3.archive}"
SB_REMOTE="${SB_REMOTE:-he-sto-storagebox-0101}"; S3_REMOTE="${S3_REMOTE:-st-sto-s3-0101}"
SB_DEST="${SB_DEST:-2.backup}"; S3_DEST="${S3_DEST:-3.archive}"
CHANGED_DAYS="${CHANGED_DAYS:-7}"; S3_LOCK_DAYS="${S3_LOCK_DAYS:-7}"
S3_ENDPOINT="${S3_ENDPOINT:-https://eu-east-1.s3.storadera.com}"; S3_REGION="${S3_REGION:-eu-east-1}"
MAX_DURATION="${MAX_DURATION:-4h}"
STOP_CONTAINERS="${STOP_CONTAINERS-kr-ccp-timemachine-0101 kr-ccp-rustfs-0101}"
LOCK_WAIT_MIN="${LOCK_WAIT_MIN:-300}"; RESTORE_MAX_MB="${RESTORE_MAX_MB:-256}"
LOG_FILE="${LOG_FILE:-/var/log/offsite-copy-$TARGET.log}"; LOG_MAX_KB="${LOG_MAX_KB:-1024}"
EVENT_FILE="${EVENT_FILE:-/boot/config/home0ps/offsite-copy.events}"
GEN_DIR=/boot/config/home0ps/offsite-copy
HC_URL="${HC_URL:-}"; HC_PING_KEY="${HC_PING_KEY:-}"
if [ -z "$HC_URL" ]; then   # the tailnet name stays out of git: read it from this node
  dns=$(tailscale status --json 2>/dev/null \
    | python3 -c 'import sys,json; print(json.load(sys.stdin).get("MagicDNSSuffix") or "")' 2>/dev/null || true)
  [ -n "$dns" ] && HC_URL="https://healthchecks.$dns"
fi
HOST="${HOSTNAME%%.*}"
if [ "$TARGET" = storagebox ]; then
  SRC="$SB_SRC"; REMOTE="$SB_REMOTE"; DEST="$SB_DEST"; MAX_RUN_AGE_D="${MAX_RUN_AGE_D:-2}"
else
  SRC="$S3_SRC"; REMOTE="$S3_REMOTE"; DEST="$S3_DEST"; MAX_RUN_AGE_D="${MAX_RUN_AGE_D:-8}"; STOP_CONTAINERS=""
fi
export RCLONE_CONFIG
RC=("$RCLONE_BIN" --config "$RCLONE_CONFIG")
PROGRESS=(-P --stats 2s)
[ -t 1 ] || PROGRESS+=(--stats-one-line)   # cron: one stats line every 2 s instead of a redrawn block

log() {
  local line; line="$(date '+%F %T') offsite-copy[$TARGET]: $*"
  echo "$line"
  echo "$line" >> "$LOG_FILE" 2>/dev/null || true
  command -v logger >/dev/null 2>&1 && logger -t offsite-copy "[$TARGET] $*" || true
}
die() { echo "offsite-copy: $*" >&2; exit 1; }
cap_log() {   # /var/log is RAM on MOS: keep the newest half once the cap is hit
  local size; size=$(stat -c %s "$LOG_FILE" 2>/dev/null || echo 0)
  if [ "$size" -gt $((LOG_MAX_KB * 1024)) ]; then
    tail -c $((LOG_MAX_KB * 512)) "$LOG_FILE" | sed 1d > "$LOG_FILE.tmp" && mv "$LOG_FILE.tmp" "$LOG_FILE"
  fi
}
event() {   # persistent: "<epoch> <date> <time> <target> <what> <result> ...", read back by --verify
  echo "$(date +%s) $(date '+%F %T') $TARGET $*" >> "$EVENT_FILE" 2>/dev/null || true
  if [ "$(wc -l < "$EVENT_FILE" 2>/dev/null || echo 0)" -gt 500 ]; then
    tail -n 400 "$EVENT_FILE" > "$EVENT_FILE.tmp" && mv "$EVENT_FILE.tmp" "$EVENT_FILE"
  fi
}
hc() {   # hc ""|-check|-restore ""|/start|/fail|/log "message"
  case "$MODE" in run|check|restore) ;; *) return 0 ;; esac
  [ -n "$HC_URL" ] && [ -n "$HC_PING_KEY" ] || return 0
  curl -fsS -m 10 --retry 2 --data-raw "${3:-}" \
    "${HC_URL%/}/ping/$HC_PING_KEY/offsite-$TARGET$1-$HOST$2?create=1" >/dev/null 2>&1 || true
}

# a folder sits on a real disk, not on MOS's RAM root (an unmounted pool leaves an empty folder there)
on_disk() { case "$(df --output=fstype "$1" 2>/dev/null | tail -n 1)" in ""|tmpfs|ramfs|rootfs|overlay) return 1 ;; esac; }
has_remote() { "${RC[@]}" listremotes 2>/dev/null | grep -x "$REMOTE:" >/dev/null; }
section() {   # the remote's config section (holds secrets: never printed in full)
  awk -v s="[$REMOTE]" '$0 == s { on = 1; next } /^\[/ { on = 0 } on' "$RCLONE_CONFIG" 2>/dev/null || true
}
rclone_ok() {   # rclone >= 1.75 (object lock options for s3)
  local maj min
  read -r maj min < <("$RCLONE_BIN" version 2>/dev/null | sed -n '1s/^rclone v\([0-9]*\)\.\([0-9]*\).*/\1 \2/p') || true
  [ -n "${min:-}" ] && { [ "$maj" -gt 1 ] || [ "$min" -ge 75 ]; }
}

# preflight: everything a copy needs. Prints one line per problem; returns their count.
preflight() {
  local n=0
  command -v "$RCLONE_BIN" >/dev/null 2>&1 || { echo "FAIL rclone not installed"; return 1; }
  rclone_ok || { echo "FAIL rclone older than 1.75: $("$RCLONE_BIN" version 2>/dev/null | head -1)"; n=$((n + 1)); }
  [ -r "$RCLONE_CONFIG" ] || { echo "FAIL rclone config $RCLONE_CONFIG missing"; return $((n + 1)); }
  has_remote || { echo "FAIL no remote $REMOTE in $RCLONE_CONFIG (--setup)"; n=$((n + 1)); }
  on_disk "$SRC" || { echo "FAIL source $SRC is not on a mounted disk"; n=$((n + 1)); }
  [ -d "$SRC" ] && [ -n "$(ls -A "$SRC" 2>/dev/null)" ] || { echo "FAIL source $SRC missing or empty"; n=$((n + 1)); }
  if [ "$TARGET" = s3 ]; then   # copy 4 is only safe with the lock options in the remote
    section | grep -E "object_lock_mode=COMPLIANCE" >/dev/null || { echo "FAIL $REMOTE: no object_lock_mode=COMPLIANCE"; n=$((n + 1)); }
    section | grep -E "object_lock_retain_until_date=${S3_LOCK_DAYS}d" >/dev/null || { echo "FAIL $REMOTE: no object_lock_retain_until_date=${S3_LOCK_DAYS}d"; n=$((n + 1)); }
  fi
  return "$n"
}

# writers: containers that change files in 2.backup are stopped while it is read
STOPPED=""
stop_writers() {
  [ -n "$STOP_CONTAINERS" ] || return 0
  command -v docker >/dev/null 2>&1 || { log "docker not found: writers not stopped"; return 0; }
  local c
  for c in $STOP_CONTAINERS; do
    [ "$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null || true)" = true ] || continue
    if docker stop -t 60 "$c" >/dev/null 2>&1; then STOPPED="$STOPPED $c"; log "stopped $c"
    else log "could not stop $c: copying anyway"; fi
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

# ---------------------------------------------------------------- --setup
if [ "$MODE" = setup ]; then
  [ -t 0 ] || die "--setup is interactive: run it in a terminal"
  command -v "$RCLONE_BIN" >/dev/null 2>&1 || die "rclone not installed"
  rclone_ok || die "rclone older than 1.75"
  [ -f "$RCLONE_CONFIG" ] || { (umask 077; : > "$RCLONE_CONFIG"); }
  ! grep -m1 '^# Encrypted rclone configuration' "$RCLONE_CONFIG" >/dev/null || die "$RCLONE_CONFIG is encrypted: not supported"
  if has_remote; then
    echo "$REMOTE already exists in $RCLONE_CONFIG. New crypt passwords make the existing copy unreadable."
    read -r -p "Type $REMOTE to replace it: " a; [ "$a" = "$REMOTE" ] || die "not replaced"
  fi
  secret() {   # secret VAR OP_REF PROMPT: from 1Password if a reference and `op` exist, else read -s twice
    local v w
    if [ -n "$2" ] && command -v op >/dev/null 2>&1; then
      v=$(op read "$2") || die "op read $2 failed"
    else
      read -r -s -p "$3: " v; echo; read -r -s -p "$3 (again): " w; echo
      [ "$v" = "$w" ] || die "the two entries differ"
    fi
    [ "${#v}" -ge 16 ] || die "$3: at least 16 characters"
    printf -v "$1" '%s' "$v"
  }
  mkdir -p "$GEN_DIR"; chmod 700 "$GEN_DIR"
  if [ "$TARGET" = storagebox ]; then
    read -r -p "Storage Box subaccount username (Hetzner Console, uNNNNNN-subN): " user
    [[ "$user" =~ ^u[0-9]+-sub[0-9]+$ ]] || die "not a subaccount username: $user"
    host="$user.your-storagebox.de"
    key="$GEN_DIR/storagebox_ed25519"; kh="$GEN_DIR/storagebox_known_hosts"
    [ -s "$key" ] || ssh-keygen -q -t ed25519 -N '' -C "offsite-copy@$HOST" -f "$key"
    T=$(mktemp); ssh-keyscan -p 23 -t ed25519 "$host" > "$T" 2>/dev/null || true
    [ -s "$T" ] || { rm -f "$T"; die "ssh-keyscan $host:23 returned nothing"; }
    mv "$T" "$kh"; chmod 600 "$key" "$kh"
    echo "Host key of $host (compare with Hetzner's published Storage Box fingerprints):"
    ssh-keygen -l -E sha256 -f "$kh"
    read -r -p "Fingerprint matches? [y/N] " a; [ "$a" = y ] || die "host key not confirmed"
    echo "Installing the key: enter the subaccount password (HETZNER_STORAGEBOX_SUBACCOUNT_PASSWORD) once."
    ssh -p 23 -o UserKnownHostsFile="$kh" -o StrictHostKeyChecking=yes -o PubkeyAuthentication=no \
      "$user@$host" install-ssh-key < "$key.pub" || die "install-ssh-key failed"
    # rclone doesn't narrow host-key algorithms to known_hosts (backend/sftp/sftp.go): pin the type too
    backend=":sftp,host=$host,user=$user,port=23,host_key_algorithms=ssh-ed25519,key_file=$key,known_hosts_file=$kh:"
    p1ref="${SB_OP_PASSWORD:-}"; p2ref="${SB_OP_PASSWORD2:-}"
  else
    read -r -p "Storadera bucket (versioning and object lock on): " bucket
    [[ "$bucket" =~ ^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$ ]] || die "not a bucket name: $bucket"
    read -r -p "Access key ID (role: List, Read, Write on this bucket, no Delete): " ak
    [[ "$ak" =~ ^[A-Za-z0-9]{8,128}$ ]] || die "unexpected access key ID format"
    read -r -s -p "Secret access key: " sk; echo
    [ -n "$sk" ] || die "empty secret access key"
    sk="${sk//\'/\'\'}"   # connection string quoting: a quote inside quotes is doubled
    backend=":s3,provider=Other,endpoint='$S3_ENDPOINT',region=$S3_REGION,access_key_id=$ak"
    backend+=",secret_access_key='$sk',no_check_bucket=true"
    backend+=",object_lock_mode=COMPLIANCE,object_lock_retain_until_date=${S3_LOCK_DAYS}d:$bucket"
    p1ref="${S3_OP_PASSWORD:-}"; p2ref="${S3_OP_PASSWORD2:-}"
  fi
  p1=; p2=
  secret p1 "$p1ref" "crypt password for $REMOTE"
  secret p2 "$p2ref" "crypt salt (password2) for $REMOTE"
  o1=$(printf '%s\n' "$p1" | "$RCLONE_BIN" obscure -); o2=$(printf '%s\n' "$p2" | "$RCLONE_BIN" obscure -)
  unset p1 p2 sk
  # full rebuild of this one section, every other remote kept as it is
  cp -p "$RCLONE_CONFIG" "$RCLONE_CONFIG.bak-$(date +%Y%m%d%H%M%S)"
  T=$(mktemp)
  { awk -v s="[$REMOTE]" '$0 == s { skip = 1; next } /^\[/ { skip = 0 } !skip' "$RCLONE_CONFIG"
    printf '\n[%s]\ntype = crypt\nremote = %s\nfilename_encryption = standard\ndirectory_name_encryption = true\npassword = %s\npassword2 = %s\n' \
      "$REMOTE" "$backend" "$o1" "$o2"
  } | cat -s > "$T"
  [ -s "$T" ] || { rm -f "$T"; die "rebuilt config is empty"; }
  install -m 600 "$T" "$RCLONE_CONFIG"; rm -f "$T"
  unset o1 o2 backend
  echo "Testing $REMOTE:"
  quick=(--contimeout 15s --timeout 30s --retries 1 --low-level-retries 2)
  "${RC[@]}" mkdir "${quick[@]}" "$REMOTE:$DEST" && "${RC[@]}" lsf "${quick[@]}" --max-depth 1 "$REMOTE:" >/dev/null \
    && echo "OK   $REMOTE reachable, $DEST present" || die "$REMOTE not reachable (see the error above)"
  echo "Store both crypt passwords in 1Password (vault home0ps) if they aren't there yet: without them the copy can't be read."
  exit 0
fi

# ---------------------------------------------------------------- locks
# one off-site run at a time, and never next to snapraid-run.sh (it stops the same containers).
# rclone and docker run in the foreground and never outlive this script.
case "$MODE" in
  run|check|restore)
    mkdir -p /run/offsite-copy /run/snapraid-run
    exec 8>/run/offsite-copy/lock 9>/run/snapraid-run/lock
    if ! flock -w $((LOCK_WAIT_MIN * 60)) 8 || ! flock -w $((LOCK_WAIT_MIN * 60)) 9; then
      log "another off-site or SnapRAID run still holds its lock after $LOCK_WAIT_MIN min, giving up"
      event "$MODE" fail lock
      case "$MODE" in run) hc "" /fail "lock held for $LOCK_WAIT_MIN min" ;; check) hc -check /fail "lock held" ;;
                      restore) hc -restore /fail "lock held" ;; esac
      exit 1
    fi ;;
esac

# ---------------------------------------------------------------- --verify
if [ "$MODE" = verify ]; then
  fails=0
  ok() { echo "OK   $*"; }
  bad() { echo "FAIL $*"; fails=$((fails + 1)); }
  ok "$("$RCLONE_BIN" version 2>/dev/null | head -1)"
  out=$(preflight) || fails=$((fails + $?))
  [ -n "$out" ] && echo "$out" || ok "rclone >= 1.75, remote $REMOTE configured, source $SRC on the pool"
  [ "$(stat -c %a "$RCLONE_CONFIG" 2>/dev/null)" = 600 ] && ok "$RCLONE_CONFIG mode 600" || bad "$RCLONE_CONFIG not mode 600"
  section | grep -E '^remote = :(sftp|s3),' >/dev/null && ok "$REMOTE wraps an inline connection string" \
    || bad "$REMOTE: remote is not an inline :sftp/:s3 connection string"
  if [ "$TARGET" = storagebox ]; then
    section | grep -E '^remote = :sftp,.*host_key_algorithms=ssh-ed25519' >/dev/null && ok "host key type pinned (ssh-ed25519)" \
      || bad "$REMOTE: no host_key_algorithms=ssh-ed25519 (knownhosts: key mismatch)"
    for f in storagebox_ed25519 storagebox_known_hosts; do
      [ -s "$GEN_DIR/$f" ] && ok "$GEN_DIR/$f present" || bad "$GEN_DIR/$f missing (--setup)"
    done
  fi
  if has_remote && "${RC[@]}" lsf --max-depth 1 "$REMOTE:$DEST" >/dev/null 2>&1; then
    ok "$REMOTE:$DEST readable"
    if [ "$TARGET" = s3 ]; then   # one object's lock, read back from the bucket
      f=$("${RC[@]}" lsf -R --files-only "$REMOTE:$DEST" 2>/dev/null | head -n 1 || true)
      if [ -z "$f" ]; then echo "INFO no object yet to read a lock from"
      else
        meta=$("${RC[@]}" lsjson --stat -M "$REMOTE:$DEST/$f" 2>/dev/null || true)
        echo "$meta" | grep -i '"object-lock-mode": *"COMPLIANCE"' >/dev/null \
          && ok "object lock COMPLIANCE on a sample object (until $(echo "$meta" | sed -n 's/.*"object-lock-retain-until-date": *"\([^"]*\)".*/\1/p'))" \
          || bad "sample object shows no COMPLIANCE lock (or the provider doesn't report it)"
      fi
    fi
  else bad "$REMOTE:$DEST not readable"; fi
  now=$(date +%s)
  last() { awk -v t="$TARGET" -v w="$1" '$4 == t && $5 == w && $6 == "ok" { s = $1 } END { print s + 0 }' "$EVENT_FILE" 2>/dev/null || echo 0; }
  r=$(last run)
  [ "$r" -gt 0 ] && [ $((now - r)) -le $((MAX_RUN_AGE_D * 86400)) ] \
    && ok "last complete run $(( (now - r) / 3600 )) h ago" || bad "no complete run in the last $MAX_RUN_AGE_D d ($EVENT_FILE)"
  for w in check restore-test; do
    t=$(last "$w")
    [ "$t" -gt 0 ] && [ $((now - t)) -le $((32 * 86400)) ] && ok "last $w $(( (now - t) / 86400 )) d ago" \
      || bad "no successful $w in the last 32 d"
  done
  cron=$(crontab -l 2>/dev/null | grep -v '^[[:space:]]*#' || true)
  for m in "" " --check" " --restore-test"; do
    echo "$cron" | grep -E -- "offsite-copy\.sh --target $TARGET$m( |\$)" >/dev/null \
      && ok "cron line: --target $TARGET$m" || bad "no cron line for offsite-copy.sh --target $TARGET$m (MOS UI cron jobs)"
  done
  for c in $STOP_CONTAINERS; do
    docker inspect "$c" >/dev/null 2>&1 && ok "STOP_CONTAINERS: $c exists" || bad "STOP_CONTAINERS: no container $c"
  done
  [ -n "$HC_URL" ] && ok "Healthchecks URL $HC_URL" || bad "no HC_URL: not set in $CONF_FILE and tailscale gave no MagicDNS suffix"
  [ -n "$HC_PING_KEY" ] && ok "HC_PING_KEY present" || bad "HC_PING_KEY not set in $CONF_FILE"
  if [ -n "$HC_URL" ]; then
    code=$(curl -sS -o /dev/null -m 10 -w '%{http_code}' "${HC_URL%/}/" 2>/dev/null || true)
    case "$code" in 2??|3??) ok "Healthchecks reachable (HTTP $code)" ;; *) bad "Healthchecks not reachable (HTTP ${code:-none})" ;; esac
  fi
  [ "$fails" = 0 ] && { echo "all ok"; exit 0; }
  echo "$fails check(s) failed"; exit 1
fi

# ---------------------------------------------------------------- --dry-run
op_name=copy; [ "$TARGET" = storagebox ] && op_name=sync
day=$(date +%F)
copy_args=("$op_name" "$SRC" "$REMOTE:$DEST" --max-duration "$MAX_DURATION" -v "${PROGRESS[@]}")
[ "$TARGET" = storagebox ] && copy_args+=(--backup-dir "$REMOTE:_changed/$day")
if [ "$MODE" = dry ]; then
  if out=$(preflight); then echo "OK   preflight"; else echo "$out"; fi
  echo "would stop while copying (if running): ${STOP_CONTAINERS:-none}"
  echo "would run: rclone ${copy_args[*]}"
  [ "$TARGET" = storagebox ] && echo "would remove $REMOTE:_changed/<date> folders older than $CHANGED_DAYS days"
  has_remote || exit 0
  "${RC[@]}" "${copy_args[@]}" --dry-run 2>&1 | tail -n 25 | sed 's/^/     /' || true
  exit 0
fi

CLEANUP=:
trap '$CLEANUP; start_writers' EXIT   # containers come back whatever happens
trap 'exit 143' TERM; trap 'exit 130' INT

# ---------------------------------------------------------------- run
if [ "$MODE" = run ]; then
  hc "" /start
  if ! out=$(preflight); then
    log "preflight failed, no copy: $(echo "$out" | tr '\n' ';')"; event run fail preflight
    hc "" /fail "$out"; exit 1
  fi
  stop_writers
  log "$op_name $SRC -> $REMOTE:$DEST started (max $MAX_DURATION)"
  rc=0; "${RC[@]}" "${copy_args[@]}" 2>&1 | tee -a "$LOG_FILE" || rc=${PIPESTATUS[0]}
  start_writers
  summary=$(grep -E 'Transferred:|Errors:|Checks:|Deleted:|Elapsed time:' "$LOG_FILE" | tail -n 6 || true)
  purge_msg=""
  if [ "$TARGET" = storagebox ] && { [ "$rc" = 0 ] || [ "$rc" = 10 ]; }; then
    cut=$(date -d "-$CHANGED_DAYS days" +%F); n=0
    while read -r d; do
      d="${d%/}"
      [[ "$d" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && [[ "$d" < "$cut" ]] || continue
      if "${RC[@]}" purge "${PROGRESS[@]}" "$REMOTE:_changed/$d" 2>&1 | tee -a "$LOG_FILE"; then n=$((n + 1))
      else log "could not remove _changed/$d"; rc=1; fi
    done < <("${RC[@]}" lsf --dirs-only "$REMOTE:_changed" 2>/dev/null || true)
    purge_msg="; removed $n _changed folder(s) older than $cut"
  fi
  cap_log
  case "$rc" in
    0)  log "$op_name ok$purge_msg"; event run ok; hc "" "" "ok$purge_msg
$summary" ;;
    10) log "$op_name stopped at the $MAX_DURATION limit: partial, the next run continues$purge_msg"; event run partial
        hc "" /log "partial: stopped at $MAX_DURATION$purge_msg
$summary" ;;
    *)  log "$op_name failed (exit $rc), output in $LOG_FILE"; event run fail "exit=$rc"
        hc "" /fail "exit $rc; see $LOG_FILE
$summary$(echo; grep -E ' ERROR ' "$LOG_FILE" | tail -n 20 || true)" ;;
  esac
  [ "$rc" = 0 ] || [ "$rc" = 10 ]; exit $?
fi

# ---------------------------------------------------------------- --check
if [ "$MODE" = check ]; then
  hc -check /start
  if ! out=$(preflight); then event check fail preflight; hc -check /fail "$out"; exit 1; fi
  stop_writers
  oneway=(); [ "$TARGET" = s3 ] && oneway=(--one-way)   # copy 4 keeps files that left 3.archive
  log "cryptcheck $SRC against $REMOTE:$DEST started"
  rc=0; "${RC[@]}" cryptcheck "$SRC" "$REMOTE:$DEST" "${oneway[@]}" "${PROGRESS[@]}" 2>&1 | tee -a "$LOG_FILE" || rc=${PIPESTATUS[0]}
  start_writers; cap_log
  summary=$(grep -E 'differences found|matching files|hashes could not be checked|files missing' "$LOG_FILE" | tail -n 5 || true)
  if [ "$rc" = 0 ]; then log "cryptcheck ok"; event check ok; hc -check "" "ok
$summary"; exit 0; fi
  log "cryptcheck found differences or failed (exit $rc)"; event check fail "exit=$rc"
  hc -check /fail "exit $rc
$summary"; exit 1
fi

# ---------------------------------------------------------------- --restore-test
[ "$MODE" = restore ] || exit 1
rfail() { echo "FAIL $1"; log "restore test: FAILED: $1"; event restore-test fail "$2"; hc -restore /fail "$1"; exit 1; }
hc -restore /start
if ! out=$(preflight); then rfail "$(echo "$out" | tr '\n' ';')" preflight; fi
work="$(dirname "$SRC")/.offsite-restore-test"   # on the pool, outside the source: never copied
cleanup() { rm -rf "$work"; }
CLEANUP=cleanup
mkdir -p "$work"
# candidates: files in the copy up to RESTORE_MAX_MB whose size and mtime still match the source
"${RC[@]}" lsjson -R --files-only --max-size "${RESTORE_MAX_MB}M" "$REMOTE:$DEST" > "$work/list.json" 2>/dev/null \
  || rfail "cannot list $REMOTE:$DEST" list
pick=$(python3 - "$SRC" "$work/list.json" <<'EOF'
import json, os, random, sys, datetime
src, items = sys.argv[1], json.load(open(sys.argv[2]))
random.shuffle(items)
for it in items:
    p = os.path.join(src, it["Path"])
    try:
        st = os.stat(p)
    except OSError:
        continue
    mt = datetime.datetime.fromisoformat(it["ModTime"].replace("Z", "+00:00")).timestamp()
    if st.st_size == it["Size"] and abs(st.st_mtime - mt) < 1 and it["Size"] > 0:
        print(it["Path"]); break
EOF
)
[ -n "$pick" ] || rfail "no file up to $RESTORE_MAX_MB MiB unchanged since the last copy" no-candidate
log "restore test: restoring $pick"
rc=0; "${RC[@]}" copyto "${PROGRESS[@]}" "$REMOTE:$DEST/$pick" "$work/restored" 2>&1 | tee -a "$LOG_FILE" || rc=${PIPESTATUS[0]}
[ "$rc" = 0 ] || rfail "rclone copyto failed (exit $rc)" "exit=$rc"
a=$(sha256sum "$work/restored" | cut -d' ' -f1); b=$(sha256sum "$SRC/$pick" | cut -d' ' -f1)
[ "$a" = "$b" ] || rfail "sha256 differs for one restored file" checksum
size=$(stat -c %s "$work/restored")
cleanup; CLEANUP=:; cap_log
echo "OK   restore test: $size bytes restored from $REMOTE, sha256 matches the source"
log "restore test: ok, $size bytes, sha256 matches"; event restore-test ok "bytes=$size"
hc -restore "" "ok: $size bytes restored, sha256 matches"
exit 0
