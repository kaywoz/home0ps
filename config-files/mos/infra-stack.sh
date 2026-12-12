#!/bin/bash
# infra-stack.sh: prepare, serve and verify the homenas infra stack (docker-compose/homenas/infra/,
# kaywoz/home0ps#352, #320, #487, #489).
#
# cloudflared, Pocket ID (OIDC for admin UIs, passkeys only), Tinyauth (signs in only via Pocket ID); the socket
# proxy and Beszel agent behind the `monitoring` profile (off). An Arcane project since the split (kaywoz,
# 2026-12-03): pull-only git sync from main. Arcane itself is the MOS stack "arcane" (arcane-stack.sh).
#
# Run as root on the homenas. Files live in <appdata>/home0ps on the disk path, like apps-stack.sh:
#   curl -fsSL https://raw.githubusercontent.com/kaywoz/home0ps/main/config-files/mos/infra-stack.sh \
#     -o /var/mergerfs/merger-nvme/disk1/mos-docker/appdata/home0ps/infra-stack.sh
#
#   bash $H/infra-stack.sh --dry-run   show what would change
#   bash $H/infra-stack.sh             folders and secrets, the Arcane project's env (and compose.yaml, for reference)
#   bash $H/infra-stack.sh --client-secret   Tinyauth's client secret from Pocket ID (read -s), restarts Tinyauth
#   bash $H/infra-stack.sh --whitelist       the email(s) allowed to sign in to Tinyauth, restarts Tinyauth
#   bash $H/infra-stack.sh --serve     svc:pocket-id, svc:tinyauth (after the Tailscale PRs are merged)
#   bash $H/infra-stack.sh --verify    check everything, change nothing; exit 1 on a failure
#
# Re-runnable: existing secrets are kept, never overwritten (only --client-secret replaces Tinyauth's, on purpose).
# Nothing prints a secret.
# File names (CLAUDE.md §8): what you write is $H/infra-stack.conf (optional, no secrets); what the script
# generates goes to $H/infra-stack/: arcane.env (the Arcane project's environment) and compose.yaml (reference).
# Optional settings (environment or $H/infra-stack.conf):
#   TINYAUTH_CLIENT_ID=tinyauth   the client ID set in Pocket ID for Tinyauth (not a secret)
#   COMPOSE_PROFILES=             monitoring = also the socket proxy and Beszel agent
#   MOS_DOCKER=/var/mergerfs/merger-nvme/disk1/mos-docker   Docker's own files: disk path, never /mnt/merger-*
#   REPO_RAW=https://raw.githubusercontent.com/kaywoz/home0ps/main
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
# Compose CLI: the plugin (`docker compose`) where installed, else the standalone `docker-compose` that
# MOS itself uses (its autostart runs docker-compose); the plugin isn't always there.
dc() { if docker compose version >/dev/null 2>&1; then docker compose "$@"; else docker-compose "$@"; fi; }

MODE=apply
case "${1:-}" in
  --dry-run) MODE=dry ;;
  --serve) MODE=serve ;;
  --client-secret) MODE=secret ;;
  --whitelist) MODE=whitelist ;;
  --verify) MODE=verify ;;
  -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d'; exit 0 ;;
  "") ;;
  *) echo "unknown option: $1" >&2; exit 1 ;;
esac
[ "$(id -u)" -eq 0 ] || { echo "Run as root." >&2; exit 1; }

MOS_DOCKER="${MOS_DOCKER:-/var/mergerfs/merger-nvme/disk1/mos-docker}"
case "$MOS_DOCKER" in /mnt/merger*) echo "MOS_DOCKER is the mergerfs mount: use the disk path." >&2; exit 1 ;; esac
H="$MOS_DOCKER/appdata/home0ps"
# shellcheck disable=SC1091
[ ! -e "$H/infra-stack.conf" ] && [ -f "$H/infra-stack.env" ] && mv "$H/infra-stack.env" "$H/infra-stack.conf"   # old name
[ -r "$H/infra-stack.conf" ] && . "$H/infra-stack.conf"
A="$MOS_DOCKER/appdata"
OUT_DIR="$H/infra-stack"
REPO_RAW="${REPO_RAW:-https://raw.githubusercontent.com/kaywoz/home0ps/main}"
POC_UID=2203
TA_UID=2204
POC_SEC="$A/pocketid/secrets"
TA_SEC="$A/tinyauth/secrets"
TINYAUTH_CLIENT_ID="${TINYAUTH_CLIENT_ID:-tinyauth}"
COMPOSE_PROFILES="${COMPOSE_PROFILES:-}"
CONTAINERS="kr-ccp-cloudflared-0101 kr-ccp-pocketid-0101 kr-ccp-tinyauth-0101"
case ",$COMPOSE_PROFILES," in *,monitoring,*) CONTAINERS="$CONTAINERS kr-ccp-socketproxy-0101 kr-ccp-beszelagent-0101" ;; esac

FAIL=0
step() { echo; echo "== $*"; }
ok()   { echo "  ok    $*"; }
bad()  { echo "  FAIL  $*"; FAIL=1; }
note() { echo "  ..    $*"; }
run()  { if [ "$MODE" = dry ]; then echo "  + $*"; else "$@"; fi; }

dir() {   # dir <path> <uid>: create (700) or fix the owner
  if [ -d "$1" ]; then
    [ "$(stat -c '%u:%g' "$1")" = "$2:$2" ] && return 0
    note "re-own $1 to $2:$2"; run chown "$2:$2" "$1"
  else
    note "create $1 ($2:$2, 700)"; run install -d -m 700 -o "$2" -g "$2" "$1"
  fi
}

check_file() {   # check_file <path> <uid>: exists, owned by uid, 600
  if [ ! -f "$1" ]; then bad "$1 missing"; return; fi
  local m; m=$(stat -c '%u %a' "$1")
  [ "$m" = "$2 600" ] && ok "$1 ($2, 600)" || bad "$1 is '$m', expected '$2 600'"
}

tailnet() {
  tailscale status --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["MagicDNSSuffix"].removesuffix(".ts.net"))'
}

prepare() {
  command -v docker >/dev/null || { echo "docker not found: start Docker from the MOS UI first." >&2; exit 1; }
  [ -d "$A" ] || { echo "$A doesn't exist." >&2; exit 1; }

  step "Pocket ID and Tinyauth folders"
  dir "$A/pocketid" "$POC_UID"; dir "$A/pocketid/data" "$POC_UID"; dir "$POC_SEC" "$POC_UID"
  dir "$A/tinyauth" "$TA_UID"; dir "$A/tinyauth/data" "$TA_UID"; dir "$TA_SEC" "$TA_UID"

  step "Pocket ID encryption key"
  if [ -f "$POC_SEC/encryption_key" ]; then ok "present (kept: changing it makes Pocket ID's stored keys unreadable)"
  else
    note "generate $POC_SEC/encryption_key (32 random bytes, base64)"
    if [ "$MODE" != dry ]; then
      (umask 077; printf '%s' "$(openssl rand -base64 32)" > "$POC_SEC/encryption_key")
      chown "$POC_UID:$POC_UID" "$POC_SEC/encryption_key"
    fi
  fi

  step "Tinyauth client secret"
  if [ -s "$TA_SEC/client_secret" ]; then ok "present (kept; replace with: bash $0 --client-secret)"
  elif [ -f "$TA_SEC/client_secret" ]; then note "empty placeholder: sign-in fails until bash $0 --client-secret"
  else
    # compose refuses to start the stack while a secret file is missing, so an empty one holds the place until
    # the client exists in Pocket ID; with it, Tinyauth's token exchange fails and nobody can sign in.
    note "create an empty placeholder $TA_SEC/client_secret (600, $TA_UID)"
    if [ "$MODE" != dry ]; then
      (umask 077; : > "$TA_SEC/client_secret"); chown "$TA_UID:$TA_UID" "$TA_SEC/client_secret"
    fi
  fi

  step "Tinyauth sign-in whitelist"
  # Tinyauth's ACL policy is deny: an empty whitelist admits nobody (v5.2.0 auth_service.go IsEmailWhitelisted).
  # The file holds email addresses (PII), so it lives only here, never in git.
  if [ -s "$TA_SEC/oauth_whitelist" ]; then ok "present (kept; replace with: bash $0 --whitelist)"
  elif [ -f "$TA_SEC/oauth_whitelist" ]; then note "empty: nobody can sign in until bash $0 --whitelist"
  else
    note "create an empty placeholder $TA_SEC/oauth_whitelist (600, $TA_UID)"
    if [ "$MODE" != dry ]; then
      (umask 077; : > "$TA_SEC/oauth_whitelist"); chown "$TA_UID:$TA_UID" "$TA_SEC/oauth_whitelist"
    fi
  fi

  step "the Arcane project's env (and compose.yaml, for reference)"
  local tn ip
  tn=$(tailnet); ip=$(tailscale ip -4 | head -1)
  [ -n "$tn" ] || { echo "Couldn't read the tailnet name (tailscale status)." >&2; exit 1; }
  run install -d -m 700 "$OUT_DIR"
  if [ "$MODE" = dry ]; then
    note "would fetch compose.yaml from $REPO_RAW and render $OUT_DIR/arcane.env"; return 0
  fi
  local T; T=$(mktemp)
  curl -fsSL "$REPO_RAW/docker-compose/homenas/infra/compose.yaml" -o "$T" && [ -s "$T" ] \
    && install -m 600 "$T" "$OUT_DIR/compose.yaml"; rm -f "$T"
  rm -f "$OUT_DIR/infra.env" "$OUT_DIR/mos.env"   # older names, from when infra was a MOS stack
  (umask 077; cat > "$OUT_DIR/arcane.env" <<EOF
# GENERATED by infra-stack.sh $(date +%F). The Arcane project "infra" environment. Don't edit: re-run the script.
APPDATA=$A
TAILNET=$tn
BESZEL_LISTEN=$ip:45876
TINYAUTH_CLIENT_ID=$TINYAUTH_CLIENT_ID
COMPOSE_PROFILES=$COMPOSE_PROFILES
EOF
)
  ( cd "$OUT_DIR" && COMPOSE_PROFILES="$COMPOSE_PROFILES" dc -f compose.yaml --env-file arcane.env config --quiet ) \
    && ok "rendered and validated: $OUT_DIR/arcane.env (compose.yaml for reference)" \
    || bad "docker compose config failed on the rendered files"
  local services want
  services=$(cd "$OUT_DIR" && COMPOSE_PROFILES="$COMPOSE_PROFILES" dc -f compose.yaml --env-file arcane.env config --services | sort | tr '\n' ' ')
  want="cloudflared pocketid tinyauth "
  case ",$COMPOSE_PROFILES," in *,monitoring,*) want="beszelagent cloudflared pocketid socketproxy tinyauth " ;; esac
  [ "$services" = "$want" ] && ok "services: $services" || bad "unexpected services: $services"

  cat <<MSG

Next (first time, or the split from the old MOS stack "infra": README, "Split of the infra stack"):
  1. In Arcane (https://arcane.$tn.ts.net): Projects -> the project "infra" as a pull-only git sync of
     docker-compose/homenas/infra/compose.yaml, branch main; its environment = the values of $OUT_DIR/arcane.env.
     Deploy it.
  2. Once the Tailscale PR for the Services is merged: bash $0 --serve
  3. Pocket ID (https://pocket-id.$tn.ts.net/setup): create the first admin and register a passkey. Then
     Administration -> User Groups: group "admins", add yourself. Administration -> OIDC Clients -> Add:
     name Tinyauth, confidential, client ID "$TINYAUTH_CLIENT_ID" (Set custom client ID; if you keep the generated
     ID, put TINYAUTH_CLIENT_ID=<it> in $H/infra-stack.conf, re-run bash $0 and update the Arcane project's env), PKCE on,
     callback https://tinyauth.$tn.ts.net/api/oauth/callback/pocketid, allowed user groups: admins only.
     Save and copy the client secret.
  4. bash $0 --client-secret     (paste the secret; Tinyauth restarts)
  5. bash $0 --whitelist         (your Pocket ID email; Tinyauth restarts)
  6. bash $0 --verify
MSG
}

client_secret() {
  step "Tinyauth client secret (from Pocket ID -> OIDC Clients -> Tinyauth)"
  [ -d "$TA_SEC" ] || { echo "$TA_SEC missing: run bash $0 first." >&2; exit 1; }
  local s
  read -rs -p "  client secret: " s < /dev/tty; echo
  [ -n "$s" ] || { echo "Empty: nothing written." >&2; exit 1; }
  case "$s" in *[[:space:]]*) echo "Contains whitespace: not a Pocket ID secret, nothing written." >&2; exit 1 ;; esac
  (umask 077; printf '%s' "$s" > "$TA_SEC/client_secret"); unset s
  chown "$TA_UID:$TA_UID" "$TA_SEC/client_secret"; ok "written (600, $TA_UID) for client ID $TINYAUTH_CLIENT_ID"
  if docker inspect kr-ccp-tinyauth-0101 >/dev/null 2>&1; then
    docker restart kr-ccp-tinyauth-0101 >/dev/null && ok "kr-ccp-tinyauth-0101 restarted"
  else note "kr-ccp-tinyauth-0101 not created yet: deploy the Arcane project \"infra\""
  fi
}

whitelist() {
  step "Tinyauth sign-in whitelist (each Pocket ID user's email exactly as Pocket ID shows it: the match is exact)"
  [ -d "$TA_SEC" ] || { echo "$TA_SEC missing: run bash $0 first." >&2; exit 1; }
  local e list=""
  while :; do
    read -r -p "  email (empty line to finish): " e < /dev/tty
    [ -n "$e" ] || break
    case "$e" in *[[:space:],]*|*@*@*|@*|*@) echo "  not one email address, skipped" >&2; continue ;; *@*) ;; *) echo "  no @, skipped" >&2; continue ;; esac
    list="$list$e"$'\n'
  done
  [ -n "$list" ] || { echo "No address: nothing written." >&2; exit 1; }
  (umask 077; printf '%s' "$list" > "$TA_SEC/oauth_whitelist")
  chown "$TA_UID:$TA_UID" "$TA_SEC/oauth_whitelist"; ok "written (600, $TA_UID): $(grep -c . "$TA_SEC/oauth_whitelist") address(es)"
  if docker inspect kr-ccp-tinyauth-0101 >/dev/null 2>&1; then
    docker restart kr-ccp-tinyauth-0101 >/dev/null && ok "kr-ccp-tinyauth-0101 restarted"
  else note "kr-ccp-tinyauth-0101 not created yet: deploy the Arcane project \"infra\""
  fi
}

# ---- Tailscale Services: state on this host (kaywoz/home0ps#499) -------------------------------------
# served   = a handler for the Service in `tailscale serve status --json` (.Services), local config only.
# approved = the Service is defined (iac/tailscale-services) and approved for this host: control lists its IPs in
#            `tailscale status --json` .Self.CapMap["service-host"] (tailcfg/nodecap ServiceHost; the CLI's own
#            "approval from an admin is required" test). No request to the Service URL: no grant to own Services.
ts_served()   { tailscale serve status --json 2>/dev/null | python3 -c 'import sys,json; print(" ".join((json.load(sys.stdin) or {}).get("Services") or {}))' 2>/dev/null || true; }
ts_approved() { tailscale status --json 2>/dev/null | python3 -c '
import sys,json; m={}
for v in ((json.load(sys.stdin).get("Self") or {}).get("CapMap") or {}).get("service-host") or []: m.update(v or {})
print(" ".join(k for k, ips in m.items() if ips))' 2>/dev/null || true; }
svc_check() {   # svc_check name...: served and approved, waiting up to 60 s for approval (it follows --serve)
  local n i=0 appr served miss
  while :; do
    appr=" $(ts_approved) "; miss=""
    for n in "$@"; do case "$appr" in *" svc:$n "*) ;; *) miss="$miss svc:$n" ;; esac; done
    [ -n "$miss" ] && [ "$i" -lt 12 ] || break
    [ "$i" -eq 0 ] && note "not approved yet:$miss; waiting up to 60 s"
    i=$((i + 1)); sleep 5
  done
  served=" $(ts_served) "
  for n in "$@"; do
    case "$served" in *" svc:$n "*) ok "svc:$n served on this host" ;; *) bad "svc:$n not served (bash $0 --serve)" ;; esac
    case "$appr" in
      *" svc:$n "*) ok "svc:$n defined and approved for this host" ;;
      *) bad "svc:$n not approved for this host: not defined in iac/tailscale-services, not auto-approved for its tag, or served before it existed (bash $0 --serve)" ;;
    esac
  done
}
svc_serve() {   # svc_serve name target: off, then on, so the host advertises the Service again (MISTAKES.md 2026-12-03)
  step "svc:$1 -> $2"
  tailscale serve --service="svc:$1" --https=443 off >/dev/null 2>&1 || true   # not served yet: nothing to turn off
  tailscale serve --service="svc:$1" --https=443 "$2" || bad "svc:$1 not served"
}

serve() {
  # run only after the Services deploy has succeeded on main; one failing doesn't stop the rest
  svc_serve pocket-id 127.0.0.1:1411
  svc_serve tinyauth 127.0.0.1:3003
  step "Tailscale Services"
  svc_check pocket-id tinyauth
  [ "$FAIL" -eq 0 ] || return 1
}

verify() {
  step "secret files"
  check_file "$POC_SEC/encryption_key" "$POC_UID"
  check_file "$TA_SEC/client_secret" "$TA_UID"
  [ -s "$TA_SEC/client_secret" ] && ok "Tinyauth client secret set" || bad "Tinyauth client secret empty (bash $0 --client-secret)"
  check_file "$TA_SEC/oauth_whitelist" "$TA_UID"
  local n; n=$(grep -c '@' "$TA_SEC/oauth_whitelist" 2>/dev/null) || n=0
  [ "$n" -gt 0 ] && ok "Tinyauth whitelist: $n address(es)" || bad "Tinyauth whitelist empty: nobody can sign in (bash $0 --whitelist)"
  step "containers"
  local c st i
  for c in $CONTAINERS; do
    # a container just (re)started is "starting" until its first healthcheck passes: wait up to 3 min
    i=0
    while :; do
      st=$(docker inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}no-healthcheck{{end}}' "$c" 2>/dev/null) || st=missing
      [ "$st" = "running starting" ] && [ "$i" -lt 36 ] || break
      [ "$i" -eq 0 ] && note "$c is starting: waiting up to 3 min for its healthcheck"
      i=$((i + 1)); sleep 5
    done
    case "$st" in "running healthy"|"running no-healthcheck") ok "$c $st" ;; *) bad "$c $st" ;; esac
  done
  step "deployed by Arcane (project \"infra\"), not by the old MOS stack"
  local proj mos
  for c in $CONTAINERS; do
    proj=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$c" 2>/dev/null || true)
    mos=$(docker inspect -f '{{index .Config.Labels "mos.stack.name"}}' "$c" 2>/dev/null || true)
    if [ -n "$mos" ]; then bad "$c carries the MOS label mos.stack.name=$mos: still the old MOS stack (README, Split of the infra stack)"
    elif [ "$proj" = infra ]; then ok "$c in project infra"
    else bad "$c in project '$proj', expected 'infra'"
    fi
  done
  step "resource limits (compose.yaml sets memory, CPU and pids caps on every service)"
  local lim
  for c in $CONTAINERS; do
    lim=$(docker inspect -f '{{.HostConfig.Memory}} {{.HostConfig.NanoCpus}} {{.HostConfig.PidsLimit}}' "$c" 2>/dev/null) || lim="0 0 0"
    case "$lim" in
      "0 "*|*" 0 "*|*" 0"|*" <nil>") bad "$c limits memory/cpus/pids = $lim: a 0 means an older compose.yaml (redeploy the Arcane project 'infra')" ;;
      *) ok "$c limits memory/cpus/pids = $lim" ;;
    esac
  done
  step "Pocket ID and Tinyauth: ports, env, sign-in path"
  local cp env p
  for cp in kr-ccp-pocketid-0101:1411:127.0.0.1:1411 kr-ccp-tinyauth-0101:3000:127.0.0.1:3003; do
    c=${cp%%:*}; p=$(docker port "$c" "$(echo "$cp" | cut -d: -f2)/tcp" 2>/dev/null || true)
    [ "$p" = "${cp#*:*:}" ] && ok "$c published on $p only" || bad "$c published as '$p'"
  done
  # env checks only on a container that exists: an empty env would pass the "not set" checks
  if env=$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' kr-ccp-pocketid-0101 2>/dev/null); then
    echo "$env" | grep -E '^ENCRYPTION_KEY=' >/dev/null && bad "Pocket ID: ENCRYPTION_KEY set as env" || ok "Pocket ID: key only as a file"
  else bad "kr-ccp-pocketid-0101 missing: env not checked"
  fi
  if env=$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' kr-ccp-tinyauth-0101 2>/dev/null); then
    echo "$env" | grep -E '^TINYAUTH_OAUTH_PROVIDERS_POCKETID_CLIENTSECRET=' >/dev/null && bad "Tinyauth: client secret set as env" || ok "Tinyauth: client secret only as a file"
    echo "$env" | grep -E '^TINYAUTH_AUTH_USERS(FILE)?=.' >/dev/null && bad "Tinyauth: local users configured" || ok "Tinyauth: no local users (sign-in only via Pocket ID)"
    echo "$env" | grep -Fx 'TINYAUTH_LABELPROVIDER=none' >/dev/null && ok "Tinyauth: label provider off" || bad "Tinyauth: label provider not 'none'"
    echo "$env" | grep -Fx 'TINYAUTH_AUTH_SECURECOOKIE=true' >/dev/null && ok "Tinyauth: secure cookies" || bad "Tinyauth: secure cookies off"
    echo "$env" | grep -Fx 'TINYAUTH_OAUTH_PROVIDERS_POCKETID_WHITELISTFILE=/run/secrets/tinyauth_oauth_whitelist' >/dev/null \
      && ok "Tinyauth: sign-in whitelist from file" || bad "Tinyauth: no whitelist file set (older compose.yaml: redeploy the Arcane project 'infra')"
    # Tinyauth's token and userinfo calls go to Pocket ID over pocketid-backchannel (busybox wget in the image)
    docker exec kr-ccp-tinyauth-0101 wget -qO /dev/null -T 5 http://kr-ccp-pocketid-0101:1411/.well-known/openid-configuration 2>/dev/null \
      && ok "Tinyauth reaches Pocket ID over pocketid-backchannel" || bad "Tinyauth can't reach Pocket ID over pocketid-backchannel"
  else bad "kr-ccp-tinyauth-0101 missing: env and back-channel not checked"
  fi
  step "Tailscale Services"
  svc_check pocket-id tinyauth
  echo; [ "$FAIL" -eq 0 ] && echo "verify: all ok" || { echo "verify: failures above"; return 1; }
}

case "$MODE" in
  apply|dry) prepare ;;
  serve) serve || exit 1 ;;
  secret) client_secret ;;
  whitelist) whitelist ;;
  verify) verify || exit 1 ;;
esac
