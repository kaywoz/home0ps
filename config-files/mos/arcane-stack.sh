#!/bin/bash
# arcane-stack.sh: prepare, serve and verify the homenas arcane stack (docker-compose/homenas/arcane/,
# kaywoz/home0ps#352; split from the infra stack, kaywoz 2026-12-03).
#
# Arcane alone, as the MOS stack "arcane": MOS autostart brings it back after a reboot, and Arcane then deploys the
# infra, media, apps and storage stacks by git sync. Arcane can't redeploy a project it runs in, so it stays a MOS
# stack; its image updates go through Arcane's Settings -> Updates.
#
# Run as root on the homenas. Files live in <appdata>/home0ps on the disk path, like the other stack scripts:
#   curl -fsSL https://raw.githubusercontent.com/kaywoz/home0ps/main/config-files/mos/arcane-stack.sh \
#     -o /var/mergerfs/merger-nvme/disk1/mos-docker/appdata/home0ps/arcane-stack.sh
#
#   bash $H/arcane-stack.sh --dry-run   show what would change
#   bash $H/arcane-stack.sh             Arcane's folders and secrets, the MOS stack's env and compose.yaml
#   bash $H/arcane-stack.sh --serve     svc:arcane
#   bash $H/arcane-stack.sh --verify    check everything, change nothing; exit 1 on a failure
#
# Re-runnable: existing secrets are kept, never overwritten. Nothing prints a secret.
# File names (CLAUDE.md §8): what you write is $H/arcane-stack.conf (optional, no secrets); what the script
# generates goes to $H/arcane-stack/: mos.env (the MOS stack's environment) and compose.yaml.
# Optional settings (environment or $H/arcane-stack.conf):
#   TZ=<Area/City>   [read from /etc/localtime, else required]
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
  --verify) MODE=verify ;;
  -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d'; exit 0 ;;
  "") ;;
  *) echo "unknown option: $1" >&2; exit 1 ;;
esac
[ "$(id -u)" -eq 0 ] || { echo "Run as root." >&2; exit 1; }

MOS_DOCKER="${MOS_DOCKER:-/var/mergerfs/merger-nvme/disk1/mos-docker}"
case "$MOS_DOCKER" in /mnt/merger*) echo "MOS_DOCKER is the mergerfs mount: use the disk path." >&2; exit 1 ;; esac
H="$MOS_DOCKER/appdata/home0ps"
# TZ moved here from infra-stack.conf with the split: read it from there once if this conf doesn't exist yet
if [ ! -e "$H/arcane-stack.conf" ] && [ -r "$H/infra-stack.conf" ]; then
  # shellcheck disable=SC1091
  TZ="${TZ:-$(. "$H/infra-stack.conf"; echo "${TZ:-}")}"
fi
# shellcheck disable=SC1091
[ -r "$H/arcane-stack.conf" ] && . "$H/arcane-stack.conf"
A="$MOS_DOCKER/appdata"
OUT_DIR="$H/arcane-stack"
REPO_RAW="${REPO_RAW:-https://raw.githubusercontent.com/kaywoz/home0ps/main}"
ARC_UID=2202
SEC="$A/arcane/secrets"
C=kr-ccp-arcane-0101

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

tz() {
  [ -n "${TZ:-}" ] && { echo "$TZ"; return; }
  readlink /etc/localtime 2>/dev/null | sed -n 's#.*/zoneinfo/##p'
}

prepare() {
  command -v docker >/dev/null || { echo "docker not found: start Docker from the MOS UI first." >&2; exit 1; }
  [ -d "$A" ] || { echo "$A doesn't exist." >&2; exit 1; }

  step "Arcane folders"
  dir "$A/arcane" "$ARC_UID"; dir "$A/arcane/data" "$ARC_UID"
  dir "$A/arcane/projects" "$ARC_UID"; dir "$SEC" "$ARC_UID"

  step "Arcane encryption key"
  if [ -f "$SEC/encryption_key" ]; then ok "present (kept: changing it makes Arcane's stored secrets unreadable)"
  else
    note "generate $SEC/encryption_key (hex: + 32 random bytes)"
    if [ "$MODE" != dry ]; then
      (umask 077; printf 'hex:%s' "$(openssl rand -hex 32)" > "$SEC/encryption_key")
      chown "$ARC_UID:$ARC_UID" "$SEC/encryption_key"
    fi
  fi

  step "Arcane first admin password"
  if [ -f "$SEC/admin_password" ]; then ok "present (kept; after the first login, change it in Arcane)"
  elif [ "$MODE" = dry ]; then note "would ask for the first admin password and write $SEC/admin_password"
  else
    local pw pw2
    read -rs -p "  Arcane first admin password (12+ characters, upper, lower, digit, symbol): " pw < /dev/tty; echo
    read -rs -p "  again: " pw2 < /dev/tty; echo
    [ "$pw" = "$pw2" ] || { echo "Passwords differ." >&2; exit 1; }
    # Arcane's own policy: without it, Arcane creates no admin at all and every login fails
    # ("password must be at least 12 characters and include an uppercase letter, a lowercase letter,
    # a number, and a symbol", backend/internal/user/service.go CreateDefaultAdmin)
    [ "${#pw}" -ge 12 ] || { echo "Shorter than 12 characters." >&2; exit 1; }
    case "$pw" in *[[:upper:]]*) ;; *) echo "No uppercase letter (Arcane's policy)." >&2; exit 1 ;; esac
    case "$pw" in *[[:lower:]]*) ;; *) echo "No lowercase letter (Arcane's policy)." >&2; exit 1 ;; esac
    case "$pw" in *[[:digit:]]*) ;; *) echo "No number (Arcane's policy)." >&2; exit 1 ;; esac
    case "$pw" in *[![:alnum:]]*) ;; *) echo "No symbol (Arcane's policy)." >&2; exit 1 ;; esac
    (umask 077; printf '%s' "$pw" > "$SEC/admin_password"); unset pw pw2
    chown "$ARC_UID:$ARC_UID" "$SEC/admin_password"; ok "written (600, $ARC_UID)"
  fi

  step "the MOS stack's env and compose.yaml (MOS stack \"arcane\")"
  local tn zone
  tn=$(tailnet); zone=$(tz)
  [ -n "$tn" ] || { echo "Couldn't read the tailnet name (tailscale status)." >&2; exit 1; }
  [ -n "$zone" ] || { echo "Couldn't read the time zone: set TZ=<Area/City> in $H/arcane-stack.conf." >&2; exit 1; }
  run install -d -m 700 "$OUT_DIR"
  if [ "$MODE" = dry ]; then
    note "would fetch compose.yaml from $REPO_RAW and render $OUT_DIR/mos.env (TZ=$zone)"; return 0
  fi
  local T; T=$(mktemp)
  curl -fsSL "$REPO_RAW/docker-compose/homenas/arcane/compose.yaml" -o "$T" && [ -s "$T" ] \
    && install -m 600 "$T" "$OUT_DIR/compose.yaml"; rm -f "$T"
  (umask 077; cat > "$OUT_DIR/mos.env" <<EOF
# GENERATED by arcane-stack.sh $(date +%F). The MOS stack "arcane" environment. Don't edit: re-run the script.
APPDATA=$A
TAILNET=$tn
TZ=$zone
EOF
)
  ( cd "$OUT_DIR" && dc -f compose.yaml --env-file mos.env config --quiet ) \
    && ok "rendered and validated: $OUT_DIR/compose.yaml, $OUT_DIR/mos.env" \
    || bad "docker compose config failed on the rendered files"
  local services; services=$(cd "$OUT_DIR" && dc -f compose.yaml --env-file mos.env config --services | tr '\n' ' ')
  [ "$services" = "arcane " ] && ok "services: $services" || bad "unexpected services: $services"

  cat <<MSG

Next (first time, or the split from the old MOS stack "infra": README, "Split of the infra stack"):
  1. MOS UI -> Docker -> Stacks: the stack "arcane" with $OUT_DIR/compose.yaml and $OUT_DIR/mos.env as its
     environment, autostart on. Start it.
  2. bash $0 --serve        (svc:arcane; already served if it ran before)
  3. bash $0 --verify
MSG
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
  svc_serve arcane 127.0.0.1:3552
  step "Tailscale Service"
  svc_check arcane
  [ "$FAIL" -eq 0 ] || return 1
}

verify() {
  step "secret files"
  check_file "$SEC/encryption_key" "$ARC_UID"
  check_file "$SEC/admin_password" "$ARC_UID"
  step "container"
  local st i=0
  # a container just (re)started is "starting" until its first healthcheck passes: wait up to 3 min
  while :; do
    st=$(docker inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}no-healthcheck{{end}}' "$C" 2>/dev/null) || st=missing
    [ "$st" = "running starting" ] && [ "$i" -lt 36 ] || break
    [ "$i" -eq 0 ] && note "$C is starting: waiting up to 3 min for its healthcheck"
    i=$((i + 1)); sleep 5
  done
  case "$st" in "running healthy") ok "$C $st" ;; *) bad "$C $st" ;; esac
  local proj; proj=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$C" 2>/dev/null || true)
  # the old MOS stack "infra" must be gone: its compose project name is the Arcane project "infra"'s
  case "$proj" in
    infra) bad "$C still runs in the compose project 'infra' (the old MOS stack): README, Split of the infra stack" ;;
    "") bad "$C has no compose project label" ;;
    *) ok "$C runs in the compose project '$proj' (MOS stack)" ;;
  esac
  step "resource limits"
  local lim; lim=$(docker inspect -f '{{.HostConfig.Memory}} {{.HostConfig.NanoCpus}} {{.HostConfig.PidsLimit}}' "$C" 2>/dev/null) || lim="0 0 0"
  case "$lim" in
    "0 "*|*" 0 "*|*" 0"|*" <nil>") bad "$C limits memory/cpus/pids = $lim: a 0 means the MOS stack runs an older compose.yaml (paste $OUT_DIR/compose.yaml again)" ;;
    *) ok "$C limits memory/cpus/pids = $lim" ;;
  esac
  step "port and env"
  local p; p=$(docker port "$C" 3552/tcp 2>/dev/null || true)
  [ "$p" = "127.0.0.1:3552" ] && ok "published on 127.0.0.1:3552 only" || bad "published as '$p'"
  docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$C" 2>/dev/null \
    | grep -E '^ARCANE_(ENCRYPTION_KEY|DEFAULT_ADMIN_PASSWORD)=' >/dev/null && bad "a secret is set as an env value" || ok "secrets only as files"
  step "Tailscale Service"
  svc_check arcane
  echo; [ "$FAIL" -eq 0 ] && echo "verify: all ok" || { echo "verify: failures above"; return 1; }
}

case "$MODE" in
  apply|dry) prepare ;;
  serve) serve || exit 1 ;;
  verify) verify || exit 1 ;;
esac
