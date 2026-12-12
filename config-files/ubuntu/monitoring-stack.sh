#!/bin/bash
# monitoring-stack.sh: lay out, start, serve and verify the monitoring stack (docker-compose/monitoring/)
# on the monitoring host. Run baseline.sh and docker-host.sh first.
#
# Run from a home0ps checkout on the host (the stack files are taken from it):
#   sudo ./config-files/ubuntu/monitoring-stack.sh --dry-run   show what would change
#   sudo ./config-files/ubuntu/monitoring-stack.sh             files, permissions, .env values, start
#   sudo ./config-files/ubuntu/monitoring-stack.sh --serve     publish the UIs and Homelable's MCP as Tailscale Services
#   sudo ./config-files/ubuntu/monitoring-stack.sh --verify    check everything, change nothing; exit 1 on a failure
#
# Re-runnable: files are replaced only when they differ from the checkout; .env values that are set are
# kept; nothing prints a secret. Steps that stay manual (interactive, once):
#   ./gatus-set-password.sh, ./dozzle-setup.sh (both from /srv/docker), the Healthchecks admin
#   (docker compose exec healthchecks /opt/healthchecks/manage.py createsuperuser), Beszel's first login and
#   "Add system" with host 172.31.250.1 port 45876, gatus/config/heartbeat.yaml and alerting.yaml.
#   Generated Gatus checks: ./config-files/ubuntu/gatus-sync.sh --setup (timer, from main).
# Homelable: keys, a login (never admin/admin), the git-sync deploy key and GitHub's host keys are generated here.
#   kaywoz sets HOMELABLE_SCANNER_RANGES, HOMELABLE_UNIFI_HOST and HOMELABLE_UNIFI_API_KEY in .env, adds the
#   printed deploy key (write) to the docs repository, and moves homelable/secrets/initial-password into
#   1Password, then deletes it. --verify tests that admin/admin, an MCP call without key and a UniFi write
#   with the key are all refused. The daily git sync is homelable-sync.sh (--install).
# Settings (environment, optional):
#   STACK_DIR=/srv/docker     where the stack lives (CLAUDE.md §8 host layout)
set -Eeuo pipefail
trap 'echo "monitoring-stack.sh: failed on line $LINENO" >&2' ERR
export LC_ALL=C

MODE=apply
case "${1:-}" in
  --dry-run) MODE=dry ;;
  --serve) MODE=serve ;;
  --verify) MODE=verify ;;
  -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
  "") ;;
  *) echo "unknown option: $1" >&2; exit 1 ;;
esac
[ "$(id -u)" -eq 0 ] || { echo "Run with sudo." >&2; exit 1; }

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../docker-compose/monitoring" && pwd)"
[ -f "$SRC/compose.yaml" ] || { echo "No stack files at $SRC: run from a home0ps checkout." >&2; exit 1; }
D="${STACK_DIR:-/srv/docker}"
ADMIN="${SUDO_USER:-}"; [ "$ADMIN" = root ] && ADMIN=""
REMAP=165534     # container uid 65534 under userns-remap (base 100000)
HC_IMAGE=healthchecks/healthchecks:latest
NOBODY=65534     # Beszel agent: host user namespace, real nobody
# Service -> local port, as published in compose.yaml
SERVICES="gatus:8081 beszel:8090 dozzle:8082 healthchecks:8085 homelable:8086 homelable-mcp:8087"
HL_IMAGE=ghcr.io/pouzor/homelable-backend:latest
HL_USER=kaywoz   # Homelable's local login (until Pocket ID, kaywoz/home0ps#487)

FAIL=0
step() { echo; echo "== $*"; }
ok()   { echo "  ok    $*"; }
bad()  { echo "  FAIL  $*"; FAIL=1; }
note() { echo "  ..    $*"; }
run()  { if [ "$MODE" = dry ]; then echo "  + $*"; else "$@"; fi; }
envval() { sed -n "s/^$1=//p" "$D/.env" 2>/dev/null | head -1 | tr -d "\"'"; }   # value only, never printed
setenv() {   # setenv KEY VALUE: replace the KEY= line (value not echoed)
  if [ "$MODE" = dry ]; then echo "  + set $1 in .env"; return; fi
  local t; t=$(mktemp)
  awk -v k="$1" -v v="$2" 'BEGIN{done=0} $0 ~ "^"k"=" {print k"=\""v"\""; done=1; next} {print} END{if(!done) print k"=\""v"\""}' "$D/.env" > "$t"
  [ -s "$t" ] && install -m 600 -o "${ADMIN:-root}" "$t" "$D/.env"; rm -f "$t"
}
# setenv_sq KEY VALUE: as setenv, single-quoted so Compose keeps $ signs literal (bcrypt hashes)
setenv_sq() {
  if [ "$MODE" = dry ]; then echo "  + set $1 in .env"; return; fi
  local t; t=$(mktemp)
  awk -v k="$1" -v v="$2" 'BEGIN{done=0;q=sprintf("%c",39)} $0 ~ "^"k"=" {print k"="q v q; done=1; next} {print} END{if(!done) print k"="q v q}' "$D/.env" > "$t"
  [ -s "$t" ] && install -m 600 -o "${ADMIN:-root}" "$t" "$D/.env"; rm -f "$t"
}
dc() { (cd "$D" && docker compose "$@"); }
# answers PORT: a UI answers on 127.0.0.1:PORT; polls up to 60 s, as `up` may have just (re)started it
answers() { local _; for _ in $(seq 12); do
  [ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://127.0.0.1:$1/")" != 000 ] && return 0; sleep 5; done; return 1; }
ts_json() { tailscale status --json 2>/dev/null || true; }

# ---- files: the stack from the checkout -------------------------------------------------------------
files() {
  step "files: $SRC -> $D"
  [ -d "$D" ] || { bad "$D missing (run docker-host.sh first)"; return; }
  local f mode
  for f in compose.yaml .gitignore gatus-set-password.sh dozzle-setup.sh hc-setup.sh gatus/config/config.yaml; do
    case "$f" in *.sh) mode=755 ;; *) mode=644 ;; esac
    if cmp -s "$SRC/$f" "$D/$f"; then ok "$f up to date"
    else note "$f differs: installing"; run install -D -m "$mode" -o "${ADMIN:-root}" "$SRC/$f" "$D/$f"; fi
  done
  run mkdir -p "$D/gatus/data" "$D/beszel/hub-data" "$D/beszel/agent-data" "$D/dozzle/data"
  run chown -R "$REMAP:$REMAP" "$D/gatus" "$D/beszel/hub-data" "$D/dozzle"
  run chown -R "$NOBODY:$NOBODY" "$D/beszel/agent-data"
  healthchecks_dir
  homelable_dirs
}

# Homelable backend runs as root inside the container (NET_RAW for ping/nmap): its files belong to the remap base.
homelable_dirs() {
  local base; base=$(remap_base)
  [ -n "$base" ] || { bad "homelable: remap base unknown (docker-host.sh run?)"; return; }
  run install -d -m 750 -o "$base" -g "$base" "$D/homelable" "$D/homelable/data"
  run install -d -m 700 -o "$base" -g "$base" "$D/homelable/secrets"
  run chown -R "$base:$base" "$D/homelable/data" "$D/homelable/secrets"
  ok "homelable/data and secrets owned $base"
}

# Healthchecks: bind mount owned by the image's `hc` user (created with `useradd --system`, so its uid isn't
# fixed: read it from the image) + the userns-remap base. Moves data from the old named volume once.
remap_base() { awk -F: '$1=="dockremap"{print $2; exit}' /etc/subuid 2>/dev/null; }
hc_owner() {   # prints host uid:gid for the image's hc user, or nothing
  local base u g
  base=$(remap_base); [ -n "$base" ] || return 0
  docker image inspect "$HC_IMAGE" >/dev/null 2>&1 || docker pull -q "$HC_IMAGE" >/dev/null 2>&1 || return 0
  u=$(docker run --rm --userns=host --network none --entrypoint id "$HC_IMAGE" -u 2>/dev/null) || return 0
  g=$(docker run --rm --userns=host --network none --entrypoint id "$HC_IMAGE" -g 2>/dev/null) || return 0
  [[ "$u" =~ ^[1-9][0-9]*$ && "$g" =~ ^[1-9][0-9]*$ ]] || return 0   # empty or 0 (root) is never right here
  echo "$((base + u)):$((base + g))"
}
healthchecks_dir() {
  local own vol mp
  own=$(hc_owner)
  [ -n "$own" ] || { bad "healthchecks: image uid or remap base unknown (docker-host.sh run? image pullable?)"; return; }
  run mkdir -p "$D/healthchecks/data"
  vol=$(docker volume ls -q 2>/dev/null | grep '_healthchecks_data$' | head -1 || true)
  if [ -n "$vol" ] && [ -z "$(ls -A "$D/healthchecks/data" 2>/dev/null)" ]; then
    mp=$(docker volume inspect -f '{{.Mountpoint}}' "$vol")
    note "moving Healthchecks data from volume $vol (the volume is kept; remove it after checking)"
    run dc stop healthchecks
    run cp -a "$mp/." "$D/healthchecks/data/"
  fi
  run chown -R "$own" "$D/healthchecks"
  ok "healthchecks/data owned $own"
}

# ---- env: .env from the example, values from the host -------------------------------------------------
envfile() {
  step "env: $D/.env (values never printed)"
  if [ ! -f "$D/.env" ]; then run install -m 600 -o "${ADMIN:-root}" "$SRC/.env.example" "$D/.env"; fi
  [ "$MODE" = dry ] && [ ! -f "$D/.env" ] && { note "values set after the copy"; return; }
  run chmod 600 "$D/.env"
  local js dns name
  js=$(ts_json)
  dns=$(printf '%s' "$js" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("MagicDNSSuffix") or "")' 2>/dev/null || true)
  name=$(printf '%s' "$js" | python3 -c 'import sys,json;print((json.load(sys.stdin)["Self"].get("DNSName") or "").rstrip("."))' 2>/dev/null || true)
  if [ -z "$(envval TS_TAILNET_DOMAIN)" ]; then
    if [ -n "$dns" ]; then setenv TS_TAILNET_DOMAIN "$dns"; else bad "TS_TAILNET_DOMAIN empty and Tailscale not up"; fi
  fi
  if [ -z "$(envval DOZZLE_HOSTNAME)" ] && [ -n "$name" ]; then setenv DOZZLE_HOSTNAME "$name"; fi
  if [ -z "$(envval HC_SECRET_KEY)" ]; then setenv HC_SECRET_KEY "$(openssl rand -hex 32)"; fi
  homelable_env
  # Beszel agent key: derived from the hub's own key, so it always matches (no copy-paste)
  if [ -f "$D/beszel/hub-data/id_ed25519" ]; then
    local k; k=$(ssh-keygen -y -f "$D/beszel/hub-data/id_ed25519")
    if [ "$(envval BESZEL_HUB_PUBKEY)" != "$k" ]; then setenv BESZEL_HUB_PUBKEY "$k"; else ok "BESZEL_HUB_PUBKEY matches the hub"; fi
  else
    note "hub key not created yet: the agent starts on the next run, after the hub's first start"
  fi
}

# Homelable: keys and a login generated once; the deploy key and GitHub's host keys for the git sync
homelable_env() {
  local k pw hash base sec="$D/homelable/secrets"
  for k in HOMELABLE_SECRET_KEY HOMELABLE_MCP_SERVICE_KEY HOMELABLE_MCP_API_KEY; do
    [ -n "$(envval "$k")" ] || setenv "$k" "$(openssl rand -hex 32)"
  done
  [ -n "$(envval HOMELABLE_GIT_SYNC_REPO_URL)" ] || setenv HOMELABLE_GIT_SYNC_REPO_URL "git@github.com:kaywoz/home0ps-homelable-docs.git"
  [ -n "$(envval HOMELABLE_AUTH_USERNAME)" ] || setenv HOMELABLE_AUTH_USERNAME "$HL_USER"
  base=$(remap_base)
  if [ -z "$(envval HOMELABLE_AUTH_PASSWORD_HASH)" ]; then
    if [ "$MODE" = dry ]; then echo "  + generate the Homelable password, hash it, write $sec/initial-password"
    else
      pw=$(openssl rand -base64 33 | tr -d '/+=\n' | cut -c1-32)
      # bcrypt with the backend image's own library (the version that checks it); password via stdin only
      hash=$(printf '%s' "$pw" | docker run --rm -i --network none --entrypoint python "$HL_IMAGE" \
        -c 'import sys,bcrypt;print(bcrypt.hashpw(sys.stdin.buffer.read(),bcrypt.gensalt()).decode())')
      case "$hash" in '$2'*) ;; *) unset pw; bad "Homelable password hash not created (image pullable?)"; return ;; esac
      (umask 077; printf '%s\n' "$pw" > "$sec/initial-password"); unset pw
      setenv_sq HOMELABLE_AUTH_PASSWORD_HASH "$hash"
      ok "Homelable login $HL_USER: password in $sec/initial-password (600): move it to 1Password, then delete the file"
    fi
  fi
  if [ ! -f "$sec/git-sync-key" ]; then
    run ssh-keygen -q -t ed25519 -N "" -C homelable-git-sync -f "$sec/git-sync-key"
    [ -n "$base" ] && run chown "$base:$base" "$sec/git-sync-key" "$sec/git-sync-key.pub"
    run chmod 600 "$sec/git-sync-key"
  fi
  [ -f "$sec/git-sync-key.pub" ] && note "deploy key (add with write access to the docs repository): $(cat "$sec/git-sync-key.pub")"
  # GitHub's SSH host keys from its API over TLS, so the sync never trusts a first contact (accept-new)
  local t; t=$(mktemp)
  if curl -fsS -m 15 https://api.github.com/meta 2>/dev/null \
      | python3 -c 'import sys,json;[print("github.com",k) for k in json.load(sys.stdin)["ssh_keys"]]' > "$t" 2>/dev/null && [ -s "$t" ]; then
    if cmp -s "$t" "$D/homelable/data/git-sync-known_hosts"; then ok "GitHub host keys up to date"
    else run install -m 644 -o "${base:-root}" -g "${base:-root}" "$t" "$D/homelable/data/git-sync-known_hosts"; ok "GitHub host keys written"; fi
  else bad "GitHub host keys not fetched (api.github.com)"; fi
  rm -f "$t"
}

# ---- up: start what can start ----------------------------------------------------------------------
up() {
  step "up: docker compose"
  if [ "$MODE" = dry ]; then echo "  + docker compose config --quiet && docker compose up -d"; return; fi
  dc config --quiet
  if [ -n "$(envval BESZEL_HUB_PUBKEY)" ]; then dc up -d
  else dc up -d socketproxy gatus beszel dozzle healthchecks homelable homelable-ui homelable-mcp; note "beszel-agent waits for the hub key: run this script again"; fi
}

# ---- serve: the UIs as Tailscale Services ------------------------------------------------------------
serve() {
  step "serve: Tailscale Services (auto-approved for tag:monitoring)"
  local s svc port
  for s in $SERVICES; do
    svc=${s%%:*}; port=${s##*:}
    run tailscale serve --bg --service="svc:$svc" --https=443 "127.0.0.1:$port" >/dev/null
    ok "svc:$svc -> 127.0.0.1:$port"
  done
}

# ---- verify ------------------------------------------------------------------------------------------
verify() {
  step "verify"
  local f s svc port k st appr own
  for f in compose.yaml gatus/config/config.yaml; do
    cmp -s "$SRC/$f" "$D/$f" && ok "$f matches the checkout" || bad "$f differs from the checkout"
  done
  [ "$(stat -c %a "$D/.env" 2>/dev/null)" = 600 ] && ok ".env is 600" || bad ".env missing or not 600"
  for k in TS_TAILNET_DOMAIN DOZZLE_HOSTNAME HC_SECRET_KEY BESZEL_HUB_PUBKEY; do
    [ -n "$(envval "$k")" ] && ok "$k set" || bad "$k empty"
  done
  if [ -f "$D/beszel/hub-data/id_ed25519" ]; then
    [ "$(envval BESZEL_HUB_PUBKEY)" = "$(ssh-keygen -y -f "$D/beszel/hub-data/id_ed25519")" ] \
      && ok "Beszel agent key matches the hub" || bad "Beszel agent key doesn't match the hub (run without options)"
  fi
  [ "$(stat -c %u "$D/beszel/agent-data" 2>/dev/null)" = "$NOBODY" ] && ok "agent data owned $NOBODY" || bad "agent data not owned $NOBODY"
  [ "$(stat -c %u "$D/gatus/data" 2>/dev/null)" = "$REMAP" ] && ok "gatus data owned $REMAP" || bad "gatus data not owned $REMAP"
  own=$(hc_owner)
  [ -n "$own" ] && [ "$(stat -c %u:%g "$D/healthchecks/data" 2>/dev/null)" = "$own" ] && ok "healthchecks data owned $own" || bad "healthchecks data not owned ${own:-?} (run without options)"
  [ -f "$D/healthchecks/data/hc.sqlite" ] && ok "healthchecks database in the bind mount" || note "no hc.sqlite yet (created on first start)"
  grep -E '^volumes:' "$D/compose.yaml" >/dev/null && bad "compose.yaml declares named volumes" || ok "no named volumes"
  for s in gatus beszel beszel-agent dozzle socketproxy healthchecks homelable homelable-ui homelable-mcp; do
    st=$(dc ps --format '{{.Status}}' "$s" 2>/dev/null | head -1 || true)
    case "$st" in
      *unhealthy*|"") bad "$s: ${st:-not running}" ;;
      Up*) ok "$s: $st" ;;
      *) bad "$s: $st" ;;
    esac
  done
  verify_homelable
  ss -ltn | grep '172.31.250.1:45876 ' >/dev/null && ok "agent listens on 172.31.250.1:45876" || bad "agent not listening on 172.31.250.1:45876"
  appr=$(ts_json | python3 -c 'import sys,json;h=json.load(sys.stdin)["Self"].get("CapMap",{}).get("service-host") or [{}];print(" ".join(h[0].keys()))' 2>/dev/null || true)
  for s in $SERVICES; do
    svc=${s%%:*}; port=${s##*:}
    answers "$port" && ok "$svc answers on 127.0.0.1:$port" || bad "$svc not answering on 127.0.0.1:$port within 60 s"
    case " $appr " in *" svc:$svc "*) ok "svc:$svc approved for this host" ;; *) bad "svc:$svc not approved (tag:monitoring? --serve, then check the console)" ;; esac
  done
}

# Homelable: login, keys and exposure; the UniFi key must read but not write
verify_homelable() {
  local k base code r w sec="$D/homelable/secrets"
  for k in HOMELABLE_SECRET_KEY HOMELABLE_MCP_SERVICE_KEY HOMELABLE_MCP_API_KEY HOMELABLE_AUTH_USERNAME HOMELABLE_GIT_SYNC_REPO_URL; do
    [ -n "$(envval "$k")" ] && ok "$k set" || bad "$k empty"
  done
  case "$(envval HOMELABLE_AUTH_PASSWORD_HASH)" in '$2'*) ok "HOMELABLE_AUTH_PASSWORD_HASH is bcrypt" ;; *) bad "HOMELABLE_AUTH_PASSWORD_HASH missing or not bcrypt" ;; esac
  grep "^HOMELABLE_AUTH_PASSWORD_HASH='" "$D/.env" >/dev/null && ok "password hash single-quoted" || bad "password hash not single-quoted (Compose would eat its \$ signs)"
  [ -f "$sec/initial-password" ] && note "$sec/initial-password still there: move it to 1Password, then delete it"
  base=$(remap_base)
  [ -n "$base" ] && [ "$(stat -c %u "$D/homelable/data" 2>/dev/null)" = "$base" ] && ok "homelable data owned $base" || bad "homelable data not owned ${base:-?}"
  [ "$(stat -c %a:%u "$sec/git-sync-key" 2>/dev/null)" = "600:$base" ] && ok "git-sync deploy key 600, owned $base" || bad "git-sync deploy key missing, not 600 or not owned $base"
  [ -s "$D/homelable/data/git-sync-known_hosts" ] && ok "GitHub host keys pinned" || bad "GitHub host keys not pinned"
  [ -n "$(envval HOMELABLE_SCANNER_RANGES)" ] && ok "HOMELABLE_SCANNER_RANGES set" || note "HOMELABLE_SCANNER_RANGES empty: scans need a range per call"
  # no unauthenticated views: LIVEVIEW_KEY and DOCS_VIEW_KEY must be unset in the running container
  if docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' kr-ccp-homelable-0101 2>/dev/null | grep -E '^(LIVEVIEW_KEY|DOCS_VIEW_KEY)=.' >/dev/null
  then bad "LIVEVIEW_KEY or DOCS_VIEW_KEY set: unauthenticated views are on"; else ok "live view and docs view off"; fi
  if answers 8086; then
    code=$(curl -s -o /dev/null -w '%{http_code}' -m 10 -H 'Content-Type: application/json' \
      -d '{"username":"admin","password":"admin"}' http://127.0.0.1:8086/api/v1/auth/login || true)
    [ "$code" = 401 ] && ok "admin/admin refused" || bad "admin/admin login answered $code (expected 401)"
    code=$(curl -s -o /dev/null -w '%{http_code}' -m 10 http://127.0.0.1:8086/api/v1/nodes || true)
    [ "$code" = 401 ] && ok "API without login refused" || bad "API without login answered $code (expected 401)"
    code=$(curl -s -o /dev/null -w '%{http_code}' -m 10 http://127.0.0.1:8086/openapi.json || true)
    note "/docs, /redoc, /openapi.json answer $code without login (API schema only, no data; accepted risk)"
  fi
  if answers 8087; then
    code=$(curl -s -o /dev/null -w '%{http_code}' -m 10 -X POST http://127.0.0.1:8087/mcp || true)
    [ "$code" = 401 ] && ok "MCP without X-API-Key refused" || bad "MCP without key answered $code (expected 401)"
  fi
  # UniFi: read (stat/device) must work, a write must be refused. The write is a no-op even if allowed:
  # forget-sta with an empty MAC list. The key never leaves the container's own environment.
  if [ -n "$(envval HOMELABLE_UNIFI_API_KEY)" ] && [ -n "$(envval HOMELABLE_UNIFI_HOST)" ]; then
    r=$(dc exec -T homelable sh -c 'curl -sk -o /dev/null -w "%{http_code}" -m 10 -H "X-API-KEY: $UNIFI_API_KEY" "https://$UNIFI_HOST/proxy/network/api/s/$UNIFI_SITE/stat/device"' 2>/dev/null || true)
    w=$(dc exec -T homelable sh -c 'curl -sk -o /dev/null -w "%{http_code}" -m 10 -X POST -H "X-API-KEY: $UNIFI_API_KEY" -H "Content-Type: application/json" -d "{\"cmd\":\"forget-sta\",\"macs\":[]}" "https://$UNIFI_HOST/proxy/network/api/s/$UNIFI_SITE/cmd/stamgr"' 2>/dev/null || true)
    [ "$r" = 200 ] && ok "UniFi key reads devices" || bad "UniFi read answered ${r:-nothing} (expected 200; key, host, or monitoring VLAN rule?)"
    case "$w" in 401|403) ok "UniFi write with the key refused ($w)" ;; *) bad "UniFi write with the key answered ${w:-nothing} (expected 401/403): use a View Only admin's key" ;; esac
  else
    note "HOMELABLE_UNIFI_HOST or _API_KEY empty: UniFi read/write test skipped"
  fi
}

case "$MODE" in
  apply|dry) files; envfile; up ;;
  serve) serve ;;
esac
[ "$MODE" = dry ] && { echo; echo "Dry run, nothing changed."; exit 0; }
verify
echo; [ "$FAIL" -eq 0 ] && echo "All checks passed." || { echo "Some checks failed."; exit 1; }
