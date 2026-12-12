#!/bin/bash
# gatus-sync.sh: keep the monitoring host's Gatus checks in step with home0ps main. Every run fetches main
# (public repo, read-only, no token), renders gatus/config/services.yaml with gatus-render.py from the
# service registry, the Tailscale grants, the Cloudflare records and this host's tailnet peers (ICMP for
# hardware; docker-compose/monitoring/gatus/checks.toml),
# and replaces the live file only when it changed; Gatus reloads changed config on its own.
# Pull-only: nothing reaches into this host, and only data comes from main; the renderer runs from this
# checkout, so new code arrives only when the checkout is updated by hand (--verify says when).
#
# Run from a home0ps checkout on the monitoring host, as root:
#   ./config-files/ubuntu/gatus-sync.sh --setup     state folder, settings, systemd timer (every 15 min), first run
#   ./config-files/ubuntu/gatus-sync.sh             one sync now (what the timer runs)
#   ./config-files/ubuntu/gatus-sync.sh --dry-run   fetch and render, show the change; the live file stays
#   ./config-files/ubuntu/gatus-sync.sh --verify    timer, last run, live file, Gatus accepted it; exit 1 on a failure
#
# File names (CLAUDE.md §8): settings /etc/home0ps/gatus-sync.conf (root, 600; written by --setup):
#   HC_PING_KEY=        Healthchecks project ping key (secret); pings HC_URL/ping/<key>/gatus-sync-<host>?create=1
#   HC_URL=             optional override; default https://healthchecks.<MagicDNS suffix>
#   ON_CALENDAR=        optional systemd OnCalendar; default *:0/15
#   STACK_DIR=          optional; default /srv/docker (live file: STACK_DIR/gatus/config/services.yaml)
# Generated: /var/lib/home0ps/gatus-sync/ (repo.git: shallow mirror of main; root 700) and the systemd units
# home0ps-gatus-sync.{service,timer} (first line: GENERATED).
set -Eeuo pipefail
trap 'echo "gatus-sync.sh: failed on line $LINENO" >&2' ERR
export LC_ALL=C

MODE=run
case "${1:-}" in
  --setup) MODE=setup ;;
  --dry-run) MODE=dry ;;
  --verify) MODE=verify ;;
  -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
  "") ;;
  *) echo "unknown option: $1" >&2; exit 1 ;;
esac
[ "$(id -u)" -eq 0 ] || { echo "Run as root." >&2; exit 1; }

SELF=$(readlink -f "$0")
RENDER="$(cd "$(dirname "$SELF")/../../docker-compose/monitoring" && pwd)/gatus-render.py"
[ -f "$RENDER" ] || { echo "No gatus-render.py next to this checkout: run from a home0ps checkout." >&2; exit 1; }
REPO_URL=https://github.com/kaywoz/home0ps.git
CONF=/etc/home0ps/gatus-sync.conf
STATE=/var/lib/home0ps/gatus-sync
UNIT=home0ps-gatus-sync
GATUS=kr-ccp-gatus-0101
INPUTS="iac/tailscale-services iac/tailscale/policy.hujson iac/cloudflare docker-compose/monitoring/gatus/checks.toml docker-compose/monitoring/gatus-render.py"
HC_PING_KEY=""; HC_URL=""; ON_CALENDAR=""; STACK_DIR=""
# shellcheck disable=SC1090
if [ -r "$CONF" ]; then . "$CONF"; fi
ON_CALENDAR=${ON_CALENDAR:-"*:0/15"}
LIVE="${STACK_DIR:-/srv/docker}/gatus/config/services.yaml"
HOST=$(hostname -s | tr '[:upper:]' '[:lower:]')   # read at run time, never in git
TZONE=$(timedatectl show -p Timezone --value 2>/dev/null || true); TZONE=${TZONE:-UTC}   # maintenance windows
TS_DNS=$(tailscale status --json 2>/dev/null \
  | python3 -c 'import sys,json; print((json.load(sys.stdin).get("MagicDNSSuffix") or "").rstrip("."))' 2>/dev/null || true)
[ -n "$HC_URL" ] || { [ -n "$TS_DNS" ] && HC_URL="https://healthchecks.$TS_DNS"; } || true

FAIL=0
step() { echo; echo "== $*"; }
ok()   { echo "  ok    $*"; }
bad()  { echo "  FAIL  $*"; FAIL=1; }
note() { echo "  ..    $*"; }
ping_hc() {   # ping_hc ""|/start|/fail
  [ -n "$HC_URL" ] && [ -n "$HC_PING_KEY" ] || return 0
  curl -fsS -m 10 --retry 3 -o /dev/null "${HC_URL%/}/ping/$HC_PING_KEY/gatus-sync-$HOST$1?create=1" || true
}
git_m() { git --git-dir="$STATE/repo.git" "$@"; }
op_get() {   # 1Password, as kopia-backup.sh: prints nothing without op or a sealed token
  type -P op >/dev/null && [ -f /etc/home0ps/op-token.cred ] || return 0
  local tok; tok=$(systemd-creds decrypt --name=op-token /etc/home0ps/op-token.cred - 2>/dev/null || true)
  [ -n "$tok" ] && OP_SERVICE_ACCOUNT_TOKEN="$tok" command op read "$1" 2>/dev/null || true
}

# fetch_render OUT: main's inputs into a temp tree, rendered into OUT; prints main's short commit.
# Runs inside `if`, where set -e is off: every step returns on failure itself.
fetch_render() {
  [ -n "$TS_DNS" ] || { echo "no MagicDNS suffix from tailscale" >&2; return 1; }
  [ -d "$STATE/repo.git" ] || git init -q --bare "$STATE/repo.git" || return 1
  git_m fetch -q --depth 1 "$REPO_URL" main || return 1
  local tree rc=0; tree=$(mktemp -d)
  # shellcheck disable=SC2086
  { git_m archive FETCH_HEAD $INPUTS | tar -x -C "$tree"; } || rc=1
  # peers for the hardware ICMP checks: names stay in this temp file (600) and the live config
  [ "$rc" = 1 ] || (umask 077; tailscale status --json > "$tree/peers.json") || rc=1
  [ "$rc" = 1 ] || python3 "$RENDER" --src "$tree" --suffix "$TS_DNS" --peers "$tree/peers.json" --timezone "$TZONE" > "$1" || rc=1
  rm -rf "$tree"
  [ "$rc" = 0 ] && [ -s "$1" ] && grep '^endpoints:' "$1" >/dev/null || return 1
  git_m rev-parse --short FETCH_HEAD
}

sync_now() {
  step "sync: main -> $LIVE"
  [ -d "$(dirname "$LIVE")" ] || { bad "$(dirname "$LIVE") missing (run monitoring-stack.sh first)"; return; }
  install -d -m 700 "$STATE"
  [ "$MODE" = dry ] || ping_hc /start
  local t rev n; t=$(mktemp)
  if ! rev=$(fetch_render "$t"); then
    rm -f "$t"; bad "fetch or render failed"; [ "$MODE" = dry ] || ping_hc /fail; return
  fi
  n=$(grep -c '^  - name:' "$t")
  if cmp -s "$t" "$LIVE"; then ok "$n checks from main@$rev: unchanged"
  elif [ "$MODE" = dry ]; then note "$n checks from main@$rev would replace the live file:"; diff -u "$( [ -f "$LIVE" ] && echo "$LIVE" || echo /dev/null)" "$t" || true
  else install -m 644 "$t" "$LIVE" && ok "$n checks from main@$rev: installed (Gatus reloads it)"; fi
  rm -f "$t"
  [ "$MODE" = dry ] || ping_hc ""
}

setup() {
  step "settings: $CONF (root, 600)"
  install -d -m 700 /etc/home0ps "$STATE"
  if [ -f "$CONF" ]; then chmod 600 "$CONF"; ok "$CONF present: kept"
  else
    local key; key=$(op_get op://home0ps/healthchecks-ping-key/password)
    [ -n "$key" ] || key=$(sed -n 's/^HC_PING_KEY=//p' /etc/home0ps/kopia-backup.conf 2>/dev/null | head -1 | tr -d '"')
    if [ -z "$key" ]; then read -rs -p "  Healthchecks ping key (hidden; Enter = no pings): " key </dev/tty || true; echo; fi
    (umask 077; printf '# gatus-sync.sh settings (see its header)\nHC_PING_KEY=%s\n' "$key" > "$CONF")
    HC_PING_KEY=$key
    ok "$CONF written (ping key ${key:+set}${key:-not set})"
  fi
  step "schedule: $UNIT.service + .timer ($ON_CALENDAR)"
  cat > "/etc/systemd/system/$UNIT.service" <<EOF
# GENERATED by $SELF: don't edit
[Unit]
Description=Render Gatus checks from home0ps main (gatus-sync.sh)
Wants=network-online.target
After=network-online.target tailscaled.service docker.service
[Service]
Type=oneshot
ExecStart=$SELF
EOF
  cat > "/etc/systemd/system/$UNIT.timer" <<EOF
# GENERATED by $SELF: don't edit
[Unit]
Description=Sync Gatus checks from home0ps main
[Timer]
OnCalendar=$ON_CALENDAR
RandomizedDelaySec=60
Persistent=true
[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload && systemctl enable --now "$UNIT.timer" >/dev/null
  ok "timer enabled: next run $(systemctl show -p NextElapseUSecRealtime --value "$UNIT.timer")"
  step "first run: $UNIT.service (as the timer runs it, so --verify sees it)"
  if systemctl start "$UNIT.service"; then ok "first run: success"
  else bad "first run failed (journalctl -u $UNIT.service)"; fi
  journalctl -u "$UNIT.service" -n 3 --no-pager -o cat 2>/dev/null | sed 's/^/  /' || true
}

verify() {
  step "verify"
  [ "$(stat -c %a "$CONF" 2>/dev/null)" = 600 ] && ok "$CONF is 600" || bad "$CONF missing or not 600 (run --setup)"
  [ -n "$HC_PING_KEY" ] && ok "ping key set" || note "no ping key: runs aren't reported to Healthchecks"
  [ -n "$TS_DNS" ] && ok "MagicDNS suffix found" || bad "no MagicDNS suffix from tailscale"
  systemctl is-enabled --quiet "$UNIT.timer" 2>/dev/null && ok "$UNIT.timer enabled" || bad "$UNIT.timer not enabled"
  local res at; res=$(systemctl show -p Result --value "$UNIT.service" 2>/dev/null || true)
  at=$(systemctl show -p ExecMainExitTimestamp --value "$UNIT.service" 2>/dev/null || true)
  if [ -z "$at" ] || [ "$at" = n/a ]; then bad "the timer hasn't run yet"
  elif [ "$res" = success ]; then ok "last run $at: success"
  else bad "last run $at: $res (journalctl -u $UNIT.service)"; fi
  if [ -f "$LIVE" ] && head -1 "$LIVE" | grep '^# GENERATED by gatus-render.py' >/dev/null; then
    ok "$LIVE: $(grep -c '^  - name:' "$LIVE") checks, updated $(stat -c %y "$LIVE" | cut -d. -f1)"
  else bad "$LIVE missing or not generated"; fi
  if [ -d "$STATE/repo.git" ] && git_m rev-parse -q --verify FETCH_HEAD >/dev/null; then
    git_m show FETCH_HEAD:docker-compose/monitoring/gatus-render.py | cmp -s - "$RENDER" \
      && ok "renderer matches main" || note "renderer differs from main: update this checkout (git pull)"
  fi
  local inv; inv=$(docker logs --since 24h "$GATUS" 2>&1 | grep -c 'but it is not valid' || true)
  [ "${inv:-0}" = 0 ] && ok "Gatus accepted its config (24 h)" || bad "Gatus rejected a config update $inv times in 24 h (docker logs $GATUS)"
}

case "$MODE" in
  setup) setup ;;
  verify) verify ;;
  run|dry) sync_now ;;
esac
[ "$MODE" = verify ] || [ "$FAIL" = 0 ] || exit 1
[ "$FAIL" = 0 ] || { echo; echo "FAILED"; exit 1; }
