#!/bin/bash
# kopia-backup.sh: append-only backups of a host to the homenas Kopia server, set up end to end by one script.
# Clients: any Ubuntu/Debian host or VM, with or without Docker. Server: the homenas Kopia container.
# The Kopia identity is always mover@<hostname> (CLAUDE.md §8 Names); the host name is read at run time.
#
# On the homenas, once per client (root; the Kopia repository must exist):
#   ./kopia-backup.sh --server [HOST]   adds or resets user mover@<HOST> (password from 1Password, else asked),
#                                       enables ACLs, removes the default FULL snapshot and own-policy rules, adds
#                                       mover@* APPEND on snapshots (no delete) and READ on own policies, sets the
#                                       client's retention (KEEP_DAILY/WEEKLY/MONTHLY), restarts and checks.
#                                       Retention is applied by the server on the client's behalf after each
#                                       snapshot (Kopia: snapshot/policy/expire.go); clients can't change it.
# On each client (root):
#   ./kopia-backup.sh --setup           creates /etc/home0ps and the state folders, writes the .conf from prompts
#                                       (defaults read from the host), installs kopia, connects (asks mover's
#                                       password), installs the daily systemd timer, then offers the append-only
#                                       test and a first backup
#   ./kopia-backup.sh                   one backup now: pause the stack, snapshot each source, resume, ping
#   ./kopia-backup.sh --test-append-only   snapshot an empty test folder, try to delete it: must be refused
#   ./kopia-backup.sh --verify          config, timer, each source's last snapshot under 26 h; exit 1 on a failure
#   ./kopia-backup.sh --dry-run         show what --setup and a run would do, change nothing
# Retention runs on the server, never here: an append-only client can't delete.
#
# File names (CLAUDE.md §8): settings /etc/home0ps/kopia-backup.conf (root, 600; written by --setup, edit freely):
#   SOURCES="/srv/docker /etc/home0ps /home"       absolute paths, space-separated; default: those that exist
#   STOP_COMPOSE=/srv/docker                       compose project stopped during the snapshot; empty = none
#   HC_PING_KEY=                                   project ping key (secret: from 1Password, else asked hidden);
#                                                  pings go to HC_URL/ping/<key>/kopia-backup-<host>?create=1
#   HC_PING_URL=                                   optional override: a check's own ping URL (replaces the two above)
#   ON_CALENDAR="*-*-* 02:MM"                      systemd OnCalendar; MM derived from the host name (spreads hosts)
# Tailnet URLs are derived at run time from this node's MagicDNS suffix (CLAUDE.md §8, kaywoz/home0ps#456);
# set only to override (--setup writes them only when a different value is entered):
#   KOPIA_URL=      default https://kopia.<MagicDNS suffix>:443 (svc:kopia; Kopia's gRPC client needs the port)
#   HC_URL=         default https://healthchecks.<MagicDNS suffix> (svc:healthchecks)
#
# 1Password (kaywoz/home0ps#421): with `op` and a sealed zone token (baseline.sh --only op), secrets are read
# instead of asked: op://home0ps/healthchecks-ping-key/password and op://home0ps/kopia-mover-<host>/password.
# Items are created on the admin Mac (hosts are read-only), e.g.:
#   op item create --vault home0ps --category password --title kopia-mover-HOST --generate-password=32,letters,digits
#   KOPIA_HOST=                                    optional override of the host name in mover@<host>
#   KOPIA_FINGERPRINT=                             only if svc:kopia is TCP passthrough (Kopia's own TLS)
# Generated: /var/lib/home0ps/kopia-backup/ (Kopia config, cache, logs; root 700) and the systemd units
# home0ps-kopia-backup.{service,timer} (first line: GENERATED). The timer is the scheduler (no cron entry).
# Server mode setting: KOPIA_CONTAINER=kr-ccp-kopia-0101. 1Password: OP_VAULT=home0ps, OP_TOKEN_CRED.
set -Eeuo pipefail
trap 'echo "kopia-backup.sh: failed on line $LINENO" >&2' ERR
export LC_ALL=C

MODE=run
case "${1:-}" in
  --setup) MODE=setup ;;
  --server) MODE=server; SERVER_HOST="${2:-}" ;;
  --test-append-only) MODE=test ;;
  --verify) MODE=verify ;;
  --dry-run) MODE=dry ;;
  -h|--help) sed -n '2,44p' "$0"; exit 0 ;;
  "") ;;
  *) echo "unknown option: $1" >&2; exit 1 ;;
esac
[ "$(id -u)" -eq 0 ] || { echo "Run as root." >&2; exit 1; }

CONF=/etc/home0ps/kopia-backup.conf
STATE=/var/lib/home0ps/kopia-backup
KEYRING=/etc/apt/keyrings/kopia-keyring.gpg
APT_LIST=/etc/apt/sources.list.d/kopia.list
KUSER=mover                             # data-moving accounts are always mover@<hostname> (kaywoz, 2026-11-26)
UNIT=home0ps-kopia-backup
TEST=/var/lib/home0ps/kopia-backup-test    # empty folder for --test-append-only
KOPIA_CONTAINER="${KOPIA_CONTAINER:-kr-ccp-kopia-0101}"
# Retention per client (kaywoz, 2026-11-27): 14 daily, 8 weekly, 12 monthly; set on mover@<host> by --server
KEEP_DAILY="${KEEP_DAILY:-14}"; KEEP_WEEKLY="${KEEP_WEEKLY:-8}"; KEEP_MONTHLY="${KEEP_MONTHLY:-12}"
KOPIA_URL=""; KOPIA_HOST=""; SOURCES=""; STOP_COMPOSE=""; KOPIA_FINGERPRINT=""; HC_PING_URL=""
HC_URL=""; HC_PING_KEY=""; ON_CALENDAR=""; SERVER_HOST="${SERVER_HOST:-}"
OP_VAULT="${OP_VAULT:-home0ps}"; OP_TOKEN_CRED="${OP_TOKEN_CRED:-/etc/home0ps/op-token.cred}"
TS_DNS=""; D_KOPIA_URL=""; D_HC_URL=""; C_KOPIA_URL=""; C_HC_URL=""
# magic_dns: this node's MagicDNS suffix; empty without tailscale or MagicDNS
magic_dns() {
  tailscale status --json 2>/dev/null \
    | python3 -c 'import sys,json; print(json.load(sys.stdin).get("MagicDNSSuffix") or "")' 2>/dev/null || true
}
load_conf() {
  KOPIA_URL=""; HC_URL=""   # re-read: a conf value overrides, an absent or empty one falls back to the derived URL
  # shellcheck disable=SC1090
  if [ -r "$CONF" ]; then . "$CONF"; fi
  C_KOPIA_URL=$KOPIA_URL; C_HC_URL=$HC_URL
  if [ "$MODE" != server ]; then   # tailnet URLs at run time, never in git or the conf (CLAUDE.md §8)
    [ -n "$TS_DNS" ] || TS_DNS=$(magic_dns)
    if [ -n "$TS_DNS" ]; then D_KOPIA_URL="https://kopia.$TS_DNS:443"; D_HC_URL="https://healthchecks.$TS_DNS"; fi
    [ -n "$KOPIA_URL" ] || KOPIA_URL=$D_KOPIA_URL
    [ -n "$HC_URL" ] || HC_URL=$D_HC_URL
  fi
  [ -n "$KOPIA_HOST" ] || KOPIA_HOST=$(hostname -s | tr '[:upper:]' '[:lower:]')   # read at run time, never in git
  # per-host minute so several clients don't hit the server at once (stable: derived from the host name)
  [ -n "$ON_CALENDAR" ] || ON_CALENDAR=$(printf '*-*-* 02:%02d' "$(( $(printf '%s' "$KOPIA_HOST" | cksum | cut -d' ' -f1) % 60 ))")
}
load_conf

FAIL=0
step() { echo; echo "== $*"; }
ok()   { echo "  ok    $*"; }
bad()  { echo "  FAIL  $*"; FAIL=1; }
note() { echo "  ..    $*"; }
run()  { if [ "$MODE" = dry ]; then echo "  + $*"; else "$@"; fi; }
have_tty() { { : </dev/tty; } 2>/dev/null; }
# ask VAR "question" "default": "-" answers "none"
ask() {
  local __v=""
  read -r -p "  $2 [${3:--}]: " __v </dev/tty || true
  [ -n "$__v" ] || __v=$3
  [ "$__v" = "-" ] && __v=""
  printf -v "$1" '%s' "$__v"
}
ask_secret() { local __v=""; read -rs -p "  $2: " __v </dev/tty || true; echo; printf -v "$1" '%s' "$__v"; }
yesno() { local __a=""; read -r -p "  $1 [${2}]: " __a </dev/tty || true; [[ "${__a:-$2}" =~ ^[Yy] ]]; }
safe() { [[ "$1" != *[\"\$\`\\]* ]] || { echo "Not allowed in a value: \" \$ \` \\ ($1)" >&2; exit 1; }; }
# op_get REF: a secret from 1Password with this zone's sealed token; prints nothing when op or the token is absent
op_get() {
  type -P op >/dev/null || return 0
  local tok="${OP_SERVICE_ACCOUNT_TOKEN:-${OP_RUN_TOKEN:-}}"
  if [ -z "$tok" ] && [ -f "$OP_TOKEN_CRED" ]; then
    tok=$(systemd-creds decrypt --name=op-token "$OP_TOKEN_CRED" - 2>/dev/null || true)
  fi
  [ -n "$tok" ] || return 0
  OP_SERVICE_ACCOUNT_TOKEN="$tok" command op read "$1" 2>/dev/null || true
}
# op_run_token: no stored token (a VM without TPM: baseline.sh doesn't store it there) -> ask it once,
# hidden, for this run only; it is never written anywhere. Called once, outside $(...), by --setup/--server.
OP_RUN_TOKEN=""
op_run_token() {
  type -P op >/dev/null || return 0
  [ -z "${OP_SERVICE_ACCOUNT_TOKEN:-}" ] && [ ! -f "$OP_TOKEN_CRED" ] || return 0
  [ "$MODE" != dry ] && have_tty || return 0
  read -rs -p "  1Password service-account token for this run only (hidden, not stored; Enter = ask instead): " OP_RUN_TOKEN </dev/tty || true
  echo
  [ -n "$OP_RUN_TOKEN" ] && note "1Password token held in memory for this run"
  return 0
}
# ping_hc SUFFIX (""|/start|/fail): a check's own URL if set, else auto-provisioned by slug (?create=1)
ping_hc() {
  local url=""
  if [ -n "$HC_PING_URL" ]; then url="$HC_PING_URL$1"
  elif [ -n "$HC_URL" ] && [ -n "$HC_PING_KEY" ]; then url="${HC_URL%/}/ping/$HC_PING_KEY/kopia-backup-$KOPIA_HOST$1?create=1"
  fi
  [ -n "$url" ] && curl -fsS -m 10 --retry 3 -o /dev/null "$url" || true
}
# kopia ARGS...: the installed binary, as root, with config, cache and logs under $STATE
kopia() {
  KOPIA_CONFIG_PATH="$STATE/config/repository.config" KOPIA_CACHE_DIRECTORY="$STATE/cache" \
  KOPIA_LOG_DIR="$STATE/logs" KOPIA_PERSIST_CREDENTIALS_ON_CONNECT=true KOPIA_CHECK_FOR_UPDATES=false \
    command kopia "$@"
}

# ==== client: settings ===============================================================================
write_conf() {
  step "settings: $CONF (root, 600)"
  run install -d -m 700 "$(dirname "$CONF")"
  if [ -f "$CONF" ]; then
    run chmod 600 "$CONF"; ok "$CONF present: kept (edit it, or delete it to be asked again)"; return
  fi
  local url="$D_KOPIA_URL" src stop hc="" hcurl="$D_HC_URL" cal="$ON_CALENDAR" d
  [ -n "$TS_DNS" ] || note "no MagicDNS suffix from tailscale: enter the Kopia and Healthchecks URLs"
  src=""; for d in /srv/docker /etc/home0ps /home; do [ -d "$d" ] && src="${src:+$src }$d"; done
  hc=$(op_get "op://$OP_VAULT/healthchecks-ping-key/password")
  [ -n "$hc" ] && note "Healthchecks ping key: from 1Password (op://$OP_VAULT/healthchecks-ping-key)"
  stop=""; [ -f /srv/docker/compose.yaml ] && command -v docker >/dev/null 2>&1 && stop=/srv/docker
  if have_tty && [ "$MODE" != dry ]; then
    note "Enter keeps the [default]; - means none"
    ask url "Kopia server URL" "$url"
    ask src "Folders to back up (absolute, space-separated)" "$src"
    ask stop "Compose project to stop during the snapshot" "$stop"
    ask hcurl "Healthchecks URL (checks are auto-provisioned)" "$hcurl"
    [ -n "$hc" ] || ask_secret hc "Healthchecks project ping key (hidden; Enter = no pings)"
    ask cal "Schedule (systemd OnCalendar)" "$cal"
  else
    note "no terminal: writing the defaults; check $CONF before the first run"
  fi
  local v; for v in "$url" "$src" "$stop" "$hc" "$hcurl" "$cal"; do safe "$v"; done
  # tailnet URLs go into the conf only as overrides: equal to the derived value (or empty) -> not written
  local ku="" hu=""
  [ "$url" = "$D_KOPIA_URL" ] || ku=$url
  [ "$hcurl" = "$D_HC_URL" ] || hu=$hcurl
  if [ "$MODE" = dry ]; then echo "  + write $CONF: SOURCES=\"$src\" STOP_COMPOSE=$stop ON_CALENDAR=\"$cal\"${ku:+ KOPIA_URL=$ku}${hu:+ HC_URL=$hu}"; return; fi
  ( umask 077
    cat > "$CONF" <<EOF
# kopia-backup.conf: written by kopia-backup.sh --setup on $(date -u +%F); edit freely (root, 600).
# Settings are explained in the script's header (config-files/ubuntu/kopia-backup.sh).
SOURCES="$src"
STOP_COMPOSE=$stop
HC_PING_KEY=$hc
ON_CALENDAR="$cal"
${ku:+KOPIA_URL=$ku
}${hu:+HC_URL=$hu
}#KOPIA_URL=            default: https://kopia.<MagicDNS suffix>:443, derived at run time
#HC_URL=               default: https://healthchecks.<MagicDNS suffix>, derived at run time
#HC_PING_URL=          optional: a check's own ping URL instead of the auto-provisioned slug
#KOPIA_HOST=           default: this host's short name -> identity mover@<hostname>
#KOPIA_FINGERPRINT=    only if svc:kopia is served as TCP passthrough
EOF
  )
  ok "$CONF written (600)"
  load_conf
}
need_conf() {
  [ -r "$CONF" ] || { echo "Missing $CONF: run --setup." >&2; exit 1; }
  [ "$(stat -c %a "$CONF")" = 600 ] || { echo "$CONF must be mode 600." >&2; exit 1; }
  [ -n "$KOPIA_URL" ] || { echo "No KOPIA_URL: tailscale gave no MagicDNS suffix and $CONF sets none" >&2; exit 1; }
  [[ "$KOPIA_URL" =~ ^https://[a-z0-9.-]+(:[0-9]+)?$ ]] || { echo "KOPIA_URL must be https://HOST[:PORT] (in $CONF)" >&2; exit 1; }
  [[ "$KOPIA_URL" != *TAILNET* ]] || { echo "KOPIA_URL still has the TAILNET placeholder (in $CONF)" >&2; exit 1; }
  # Kopia's gRPC client builds "host:port" and fails on an empty port ("missing port after port-separator")
  [[ "$KOPIA_URL" =~ :[0-9]+$ ]] || KOPIA_URL="$KOPIA_URL:443"
  [[ "$KOPIA_HOST" =~ ^[a-z][a-z0-9-]{0,30}$ ]] || { echo "KOPIA_HOST must be a lowercase host name" >&2; exit 1; }
  [ -n "$SOURCES" ] || { echo "SOURCES is empty (in $CONF)" >&2; exit 1; }
  local p; for p in $SOURCES; do
    [[ "$p" == /* && "$p" != / ]] || { echo "SOURCES: absolute paths only, not /: $p" >&2; exit 1; }
    [ -d "$p" ] || { echo "SOURCES: $p doesn't exist" >&2; exit 1; }
  done
  [ -z "$STOP_COMPOSE" ] || [ -f "$STOP_COMPOSE/compose.yaml" ] || { echo "STOP_COMPOSE: no compose.yaml in $STOP_COMPOSE" >&2; exit 1; }
  [ -z "$STOP_COMPOSE" ] || command -v docker >/dev/null 2>&1 || { echo "STOP_COMPOSE set but Docker isn't installed" >&2; exit 1; }
}

# ==== client: install, connect, schedule ==============================================================
# install: Kopia's APT repository (Installation docs), key downloaded to a temp file, checked, then dearmored
install_kopia() {
  step "install: kopia from Kopia's signed APT repository"
  if type -P kopia >/dev/null; then ok "kopia installed ($(command kopia --version 2>/dev/null | head -1))"; return; fi
  if [ "$MODE" = dry ]; then echo "  + key https://kopia.io/signing-key -> $KEYRING; $APT_LIST; apt-get install kopia"; return; fi
  local T; T=$(mktemp)
  curl -fsSL -m 30 https://kopia.io/signing-key -o "$T" && [ -s "$T" ] || { rm -f "$T"; bad "signing key download failed"; exit 1; }
  install -d -m 755 /etc/apt/keyrings
  gpg --dearmor < "$T" > "$T.gpg" && [ -s "$T.gpg" ] && install -m 644 "$T.gpg" "$KEYRING"; rm -f "$T" "$T.gpg"
  echo "  ..    key fingerprint (compare with Kopia's published key):"
  gpg --show-keys --with-fingerprint "$KEYRING" 2>/dev/null | sed -n 's/^ *\([0-9A-F ]\{40,\}\)$/        \1/p'
  echo "deb [signed-by=$KEYRING] http://packages.kopia.io/apt/ stable main" > "$APT_LIST"
  apt-get update -q -o Dir::Etc::sourcelist="$APT_LIST" -o Dir::Etc::sourceparts=- >/dev/null
  DEBIAN_FRONTEND=noninteractive apt-get install -y -q kopia >/dev/null
  type -P kopia >/dev/null && ok "kopia installed ($(command kopia --version | head -1))" || { bad "kopia install failed"; exit 1; }
}

setup() {
  op_run_token
  write_conf
  [ "$MODE" = dry ] && [ ! -f "$CONF" ] || need_conf
  step "state: $STATE, $TEST (root, 700)"
  run install -d -m 700 "$(dirname "$STATE")" "$STATE" "$STATE/config" "$STATE/cache" "$STATE/logs" "$TEST"
  install_kopia
  step "connect: $KUSER@$KOPIA_HOST -> ${KOPIA_URL:-?} (the password of $KUSER@$KOPIA_HOST, not the repository's)"
  local fp=(); [ -n "$KOPIA_FINGERPRINT" ] && fp=(--server-cert-fingerprint="$KOPIA_FINGERPRINT")
  if [ "$MODE" != dry ] && kopia repository status >/dev/null 2>&1; then ok "already connected"
  else
    if [ "$MODE" != dry ]; then
      local code; code=$(curl -s -o /dev/null -w '%{http_code}' -m 10 "$KOPIA_URL/" || true)
      [ "${code:-000}" != 000 ] || { bad "$KOPIA_URL doesn't answer (svc:kopia served? tailnet grant?)"; exit 1; }
      ok "$KOPIA_URL answers (HTTP $code)"
    fi
    note "the user must exist on the server first: ./kopia-backup.sh --server $KOPIA_HOST on the homenas"
    local pw; pw=$(op_get "op://$OP_VAULT/kopia-mover-$KOPIA_HOST/password")
    if [ -n "$pw" ]; then
      note "password: from 1Password (op://$OP_VAULT/kopia-mover-$KOPIA_HOST)"
      if [ "$MODE" = dry ]; then echo "  + KOPIA_PASSWORD=*** kopia repository connect server --url=$KOPIA_URL"
      else KOPIA_PASSWORD="$pw" kopia repository connect server --url="$KOPIA_URL" "${fp[@]}" \
             --override-username="$KUSER" --override-hostname="$KOPIA_HOST"; fi
    else
      run kopia repository connect server --url="$KOPIA_URL" "${fp[@]}" \
        --override-username="$KUSER" --override-hostname="$KOPIA_HOST"
    fi
    unset pw
  fi
  step "schedule: $UNIT.service + .timer ($ON_CALENDAR, catches up after downtime)"
  local self; self=$(readlink -f "$0")
  if [ "$MODE" = dry ]; then echo "  + write /etc/systemd/system/$UNIT.{service,timer}; enable --now $UNIT.timer"; return; fi
  cat > "/etc/systemd/system/$UNIT.service" <<EOF
# GENERATED by $self: don't edit
[Unit]
Description=Back up this host to the homenas Kopia server (kopia-backup.sh)
Wants=network-online.target
After=network-online.target tailscaled.service docker.service
[Service]
Type=oneshot
ExecStart=$self
EOF
  cat > "/etc/systemd/system/$UNIT.timer" <<EOF
# GENERATED by $self: don't edit
[Unit]
Description=Daily Kopia backup
[Timer]
OnCalendar=$ON_CALENDAR
RandomizedDelaySec=15m
Persistent=true
[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload && systemctl enable --now "$UNIT.timer" >/dev/null
  ok "timer enabled: next run $(systemctl show -p NextElapseUSecRealtime --value "$UNIT.timer" 2>/dev/null)"
  if have_tty; then
    if yesno "Run the append-only test now? (leaves one empty test snapshot)" Y; then test_append_only; fi
    if yesno "Run the first backup now?" Y; then backup; fi
  fi
}

backup() {
  [ "$MODE" = dry ] && [ ! -f "$CONF" ] || need_conf
  step "backup: $SOURCES"
  ping_hc /start
  if [ "$MODE" = dry ]; then
    [ -n "$STOP_COMPOSE" ] && echo "  + docker compose stop ($STOP_COMPOSE)"
    echo "  + kopia snapshot create $SOURCES"
    [ -n "$STOP_COMPOSE" ] && echo "  + docker compose start ($STOP_COMPOSE)"
    return
  fi
  local rc=0 p
  # Databases (SQLite and the like) are only consistent with the stack stopped: seconds a night.
  if [ -n "$STOP_COMPOSE" ]; then (cd "$STOP_COMPOSE" && docker compose stop >/dev/null) || rc=$?; fi
  if [ "$rc" -eq 0 ]; then
    for p in $SOURCES; do kopia snapshot create "$p" --description="kopia-backup $(date -u +%F)" || rc=$?; done
  fi
  if [ -n "$STOP_COMPOSE" ]; then (cd "$STOP_COMPOSE" && docker compose start >/dev/null) || rc=$?; fi
  if [ "$rc" -eq 0 ]; then ok "snapshots done${STOP_COMPOSE:+, stack started}"; ping_hc ""
  else bad "backup failed (exit $rc)${STOP_COMPOSE:+; stack start attempted}"; ping_hc /fail; exit 1; fi
}

test_append_only() {
  need_conf
  step "append-only test: snapshot an empty folder, try to delete it, try to change own retention"
  install -d -m 700 "$TEST"
  kopia snapshot create "$TEST" --description="append-only test" >/dev/null
  local id
  id=$(kopia snapshot list "$TEST" --json | python3 -c 'import sys,json;l=json.load(sys.stdin);print(l[-1]["id"] if l else "")')
  [ -n "$id" ] || { bad "test snapshot not found"; return; }
  if kopia snapshot delete "$id" --delete >/dev/null 2>&1; then
    bad "DELETE WAS ALLOWED: the server ACL isn't append-only for $KUSER@$KOPIA_HOST (run --server on the homenas)"
  else ok "delete refused: append-only works"; fi
  if kopia policy set "$TEST" --keep-latest 1 >/dev/null 2>&1; then
    bad "POLICY CHANGE WAS ALLOWED: $KUSER@$KOPIA_HOST could shorten its retention (run --server on the homenas)"
  else ok "policy change refused: retention is server-controlled"; fi
}

verify() {
  step "verify"
  [ -r "$CONF" ] && [ "$(stat -c %a "$CONF")" = 600 ] && ok "$CONF present, 600" || bad "$CONF missing or not 600"
  [ "$(stat -c %a "$STATE" 2>/dev/null)" = 700 ] && ok "$STATE is 700" || bad "$STATE missing or not 700"
  url_src() {   # url_src CONF_VALUE DERIVED: where the URL in use comes from
    if [ -z "$1" ]; then echo "derived from MagicDNS"
    elif [ "$1" = "$2" ]; then echo "set in $CONF, equals the derived URL: the line can go"
    else echo "override in $CONF"; fi
  }
  [ -n "$KOPIA_URL" ] && ok "Kopia server $KOPIA_URL ($(url_src "$C_KOPIA_URL" "$D_KOPIA_URL"))" \
    || bad "no Kopia server URL: tailscale gave no MagicDNS suffix and $CONF sets no KOPIA_URL"
  if [ -n "$HC_URL" ]; then ok "Healthchecks $HC_URL ($(url_src "$C_HC_URL" "$D_HC_URL"))"
  else note "no Healthchecks URL: tailscale gave no MagicDNS suffix and $CONF sets no HC_URL (no pings)"; fi
  type -P kopia >/dev/null && ok "kopia binary present" || { bad "kopia not installed (run --setup)"; return; }
  kopia repository status >/dev/null 2>&1 && ok "connected to the repository server" || bad "not connected (run --setup)"
  systemctl is-enabled --quiet "$UNIT.timer" 2>/dev/null && ok "$UNIT.timer enabled" || bad "$UNIT.timer not enabled"
  local age p
  for p in $SOURCES; do
    age=$(kopia snapshot list "$p" --json 2>/dev/null | python3 -c '
import sys,json,datetime,re
l=json.load(sys.stdin)
if not l: print(""); sys.exit()
t=re.sub(r"\.(\d{1,6})\d*", lambda m: "."+m.group(1).ljust(6,"0"), l[-1]["endTime"]).replace("Z","+00:00")
print(int((datetime.datetime.now(datetime.timezone.utc)-datetime.datetime.fromisoformat(t)).total_seconds()//3600))' 2>/dev/null || true)
    if [ -z "$age" ]; then
      if [ "$MODE" = setup ]; then note "$p: no snapshot yet (the timer takes the first)"; else bad "$p: no snapshot yet"; fi
    elif [ "$age" -le 26 ]; then ok "$p: last snapshot ${age} h ago"
    else bad "$p: last snapshot ${age} h ago (over 26 h)"; fi
  done
}

# ==== server (homenas): user and append-only ACL ======================================================
kx()  { docker exec "$KOPIA_CONTAINER" kopia "$@"; }
kxi() { docker exec -it "$KOPIA_CONTAINER" kopia "$@"; }
acl_list() { kx server acl list 2>/dev/null || true; }
server_setup() {
  step "server: Kopia repository server in container $KOPIA_CONTAINER"
  [ "$(docker inspect -f '{{.State.Running}}' "$KOPIA_CONTAINER" 2>/dev/null)" = true ] \
    || { bad "$KOPIA_CONTAINER isn't running"; exit 1; }
  kx repository status >/dev/null 2>&1 \
    || { bad "no repository connected in the container: create it first (storage-stack.sh next steps)"; exit 1; }
  ok "repository connected"
  local host="$SERVER_HOST" user pw
  if [ -z "$host" ]; then
    have_tty || { echo "--server: give the client's host name (--server HOST) or run it in a terminal." >&2; exit 1; }
    ask host "Client host name (its \`hostname -s\`)" ""
  fi
  host=$(printf '%s' "$host" | tr '[:upper:]' '[:lower:]')
  [[ "$host" =~ ^[a-z][a-z0-9-]{0,30}$ ]] || { echo "Not a host name: $host" >&2; exit 1; }
  user="$KUSER@$host"

  step "user: $user"
  op_run_token
  pw=$(op_get "op://$OP_VAULT/kopia-mover-$host/password")
  [ -n "$pw" ] && note "password: from 1Password (op://$OP_VAULT/kopia-mover-$host); passed to kopia for a moment"
  local verb=add
  if kx server user list 2>/dev/null | grep -Fx "$user" >/dev/null; then
    ok "$user exists"; verb=""
    if [ -n "$pw" ] || yesno "Set a new password for $user?" N; then verb=set; fi
  fi
  if [ -n "$verb" ]; then
    if [ -n "$pw" ]; then
      # kopia reads a password only from a terminal or --user-password; the env keeps it off the docker command
      if [ "$MODE" = dry ]; then echo "  + kopia server user $verb $user --user-password ***"
      else KOPIA_NEW_PW="$pw" docker exec -e KOPIA_NEW_PW "$KOPIA_CONTAINER" \
             sh -c 'exec kopia server user "$0" "$1" --user-password "$KOPIA_NEW_PW"' "$verb" "$user"; fi
    else
      have_tty || { echo "--server: no password in 1Password for $user and no terminal to ask it." >&2; exit 1; }
      run kxi server user "$verb" "$user" --ask-password
    fi
  fi
  unset pw

  step "ACL: only $KUSER@* may write snapshots, append-only (no delete)"
  if ! acl_list | grep 'access:' >/dev/null; then run kx server acl enable; fi
  local id
  for id in $(acl_list | awk '/user:\*@\* access:FULL target:type=snapshot/ {sub("^id:","",$1); print $1}'); do
    note "removing the default FULL snapshot rule $id"
    run kx server acl remove "$id" --delete
  done
  if acl_list | grep -F "user:$KUSER@* access:APPEND target:type=snapshot" >/dev/null; then ok "$KUSER@* APPEND rule present"
  else run kx server acl add --user "$KUSER@*" --access APPEND --target type=snapshot,username=OWN_USER,hostname=OWN_HOST; fi

  step "ACL: policies are admin-only ($KUSER@* may read its own, not change it)"
  # The default *@* FULL rule on own policies would let a client shorten its retention, and the server applies
  # retention on the client's behalf: that would delete its history despite APPEND on snapshots.
  for id in $(acl_list | awk '/user:\*@\* access:FULL target:type=policy/ {sub("^id:","",$1); print $1}'); do
    note "removing the default FULL own-policy rule $id"
    run kx server acl remove "$id" --delete
  done
  if acl_list | grep -F "user:$KUSER@* access:READ target:type=policy,username=OWN_USER,hostname=OWN_HOST" >/dev/null; then ok "$KUSER@* READ policy rule present"
  else run kx server acl add --user "$KUSER@*" --access READ --target type=policy,username=OWN_USER,hostname=OWN_HOST; fi

  step "retention: $user keeps $KEEP_DAILY daily, $KEEP_WEEKLY weekly, $KEEP_MONTHLY monthly"
  run kx policy set "$user" --keep-latest 1 --keep-hourly 0 --keep-daily "$KEEP_DAILY" \
    --keep-weekly "$KEEP_WEEKLY" --keep-monthly "$KEEP_MONTHLY" --keep-annual 0 >/dev/null

  step "restart: the server loads users and ACLs"
  [ "$MODE" = dry ] || { docker restart "$KOPIA_CONTAINER" >/dev/null; sleep 15; }
  local acl; acl=$(acl_list)
  printf '%s\n' "$acl" | grep 'access:FULL target:type=snapshot' >/dev/null && bad "a FULL snapshot rule is still there" || ok "no FULL snapshot rule"
  printf '%s\n' "$acl" | grep -F "user:$KUSER@* access:APPEND target:type=snapshot" >/dev/null && ok "$KUSER@* APPEND rule active" || bad "$KUSER@* APPEND rule missing"
  printf '%s\n' "$acl" | grep 'access:FULL target:type=policy' >/dev/null && bad "a FULL policy rule is still there" || ok "no FULL policy rule"
  local pol; pol=$(kx policy show "$user" 2>/dev/null || true)
  printf '%s\n' "$pol" | grep -E "Daily snapshots:[[:space:]]+$KEEP_DAILY([[:space:]]|\$)" >/dev/null && ok "retention set on $user" || bad "retention not shown for $user (check: kopia policy show $user)"
  kx server user list 2>/dev/null | grep -Fx "$user" >/dev/null && ok "$user listed" || bad "$user not listed"
  note "next, on the client as root: ./kopia-backup.sh --setup (the password just set for $user)"
}

case "$MODE" in
  setup) setup; verify ;;
  server) server_setup ;;
  dry) setup; backup; echo; echo "Dry run, nothing changed."; exit 0 ;;
  run) backup ;;
  test) test_append_only ;;
  verify) verify ;;
esac
echo; [ "$FAIL" -eq 0 ] && echo "All checks passed." || { echo "Some checks failed."; exit 1; }
