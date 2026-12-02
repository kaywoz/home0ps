#!/bin/bash
# cleanup.sh: weekly removal of old object versions in the Storadera bucket of copy 4 (kaywoz/home0ps#255).
# Storadera has no lifecycle rules, so this job runs `rclone backend cleanup-hidden` with its own key
# (List, Read, Delete; no Write). The homenas key never deletes. Versions under object lock (COMPLIANCE,
# 7 days from upload) refuse the delete and survive; that's expected and counted, not a failure.
# The current version of every file is never touched: at least one version always stays (kaywoz, 2026-11-30,
# chose this over keeping replaced versions for 7 days).
#
#   cleanup.sh --install   download rclone RCLONE_VERSION for linux-amd64 by exact asset name, check its
#                          SHA256 against the pin below, install it to ~/.local/bin
#   cleanup.sh             guard, then cleanup-hidden; pings Healthchecks.io, Slack only on failure or guard stop
#   cleanup.sh --dry-run   guard and `cleanup-hidden --dry-run`; no deletes, no pings, no Slack
#   cleanup.sh --verify    read-only: rclone checksum, secrets present, bucket listable and versioned
#
# Guard: more than GUARD_MAX files changed in the last GUARD_DAYS days (a current version that new with
# an older version behind it, or only old versions left) stops the cleanup and alerts. A mass change
# from a compromised homenas would otherwise lose its pre-change versions here once their lock ends.
#
# Public log (the repo is public): status and counts only; curl errors never reach it (they can name
# hosts). Object names (rclone crypt names) and errors
# go only into the report, sent as the Healthchecks.io ping body: summary first, cut at 9 kB.
#
# Env: STORADERA_BUCKET, STORADERA_ACCESS_KEY_ID, STORADERA_SECRET_ACCESS_KEY (secrets);
# HCIO_PING_URL (Healthchecks.io check URL, secret); SLACK_WEBHOOK_URL (alerts-home, secret).
# Optional: S3_ENDPOINT [https://eu-east-1.s3.storadera.com], S3_REGION [eu-east-1], GUARD_MAX [20],
# GUARD_DAYS [7], LOCK_DAYS [7], WORK [${RUNNER_TEMP:-/tmp}/storadera-cleanup].
set -euo pipefail
trap 'rc=$?; echo "storadera-cleanup: failed at line $LINENO (exit $rc)" >&2' ERR

RCLONE_VERSION=1.75.2
RCLONE_ASSET="rclone-v$RCLONE_VERSION-linux-amd64.zip"
# SHA256 of $RCLONE_ASSET, from the release's SHA256SUMS (github.com/rclone/rclone, tag v1.75.2)
RCLONE_SHA256=349ac8fba6ff65d6247043f1750cdcb518ec5d500ef91463a10d37c0ccdf3702

MODE=run
case "${1:-}" in
  "") ;; --install) MODE=install ;; --dry-run) MODE=dry ;; --verify) MODE=verify ;;
  -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
  *) echo "unknown option: $1" >&2; exit 1 ;;
esac
HERE="$(cd "$(dirname "$0")" && pwd)"
BIN="$HOME/.local/bin/rclone"

if [ "$MODE" = install ]; then
  T=$(mktemp)
  curl -fsSL --retry 3 -o "$T" "https://github.com/rclone/rclone/releases/download/v$RCLONE_VERSION/$RCLONE_ASSET"
  [ -s "$T" ] || { echo "download of $RCLONE_ASSET is empty" >&2; exit 1; }
  echo "$RCLONE_SHA256  $T" | sha256sum -c --quiet - || { echo "SHA256 mismatch for $RCLONE_ASSET" >&2; exit 1; }
  D=$(mktemp -d)
  unzip -q -j "$T" "rclone-v$RCLONE_VERSION-linux-amd64/rclone" -d "$D"
  [ -s "$D/rclone" ] || { echo "rclone binary missing in $RCLONE_ASSET" >&2; exit 1; }
  install -D -m 755 "$D/rclone" "$BIN"; rm -rf "$T" "$D"
  "$BIN" version | head -1
  exit 0
fi

: "${STORADERA_BUCKET:?}" "${STORADERA_ACCESS_KEY_ID:?}" "${STORADERA_SECRET_ACCESS_KEY:?}"
S3_ENDPOINT="${S3_ENDPOINT:-https://eu-east-1.s3.storadera.com}"; S3_REGION="${S3_REGION:-eu-east-1}"
GUARD_MAX="${GUARD_MAX:-20}"; GUARD_DAYS="${GUARD_DAYS:-7}"; LOCK_DAYS="${LOCK_DAYS:-7}"
WORK="${WORK:-${RUNNER_TEMP:-/tmp}/storadera-cleanup}"; mkdir -p "$WORK"; chmod 700 "$WORK"
HCIO_PING_URL="${HCIO_PING_URL:-}"; SLACK_WEBHOOK_URL="${SLACK_WEBHOOK_URL:-}"
# on-the-fly :s3 remote from the environment; no config file
export RCLONE_CONFIG=/dev/null RCLONE_S3_PROVIDER=Other RCLONE_S3_ENDPOINT="$S3_ENDPOINT" \
  RCLONE_S3_REGION="$S3_REGION" RCLONE_S3_ACCESS_KEY_ID="$STORADERA_ACCESS_KEY_ID" \
  RCLONE_S3_SECRET_ACCESS_KEY="$STORADERA_SECRET_ACCESS_KEY" RCLONE_S3_NO_CHECK_BUCKET=true
REMOTE=":s3:$STORADERA_BUCKET"
[ -x "$BIN" ] || { echo "rclone not installed: cleanup.sh --install" >&2; exit 1; }
[ "$("$BIN" version | sed -n '1s/^rclone v//p')" = "$RCLONE_VERSION" ] || { echo "rclone is not v$RCLONE_VERSION" >&2; exit 1; }

ping_hc() {   # ping_hc ""|/start|/fail [report file]
  [ "$MODE" = run ] && [ -n "$HCIO_PING_URL" ] || return 0
  if [ -n "${2:-}" ]; then
    head -c 9000 "$2" | curl -fsS -m 15 --retry 3 --data-binary @- "$HCIO_PING_URL$1" >/dev/null 2>&1 || echo "Healthchecks.io ping failed"
  else
    curl -fsS -m 15 --retry 3 "$HCIO_PING_URL$1" >/dev/null 2>&1 || echo "Healthchecks.io ping failed"
  fi
}
slack() {   # counts only; names stay in the Healthchecks.io report
  [ "$MODE" = run ] && [ -n "$SLACK_WEBHOOK_URL" ] || return 0
  python3 -c 'import json,sys; print(json.dumps({"text": sys.argv[1]}))' "$1" \
    | curl -fsS -m 15 --retry 3 -H 'Content-Type: application/json' --data-binary @- "$SLACK_WEBHOOK_URL" >/dev/null 2>&1 \
    || echo "Slack post failed"
}
RUN_URL="${GITHUB_SERVER_URL:-}/${GITHUB_REPOSITORY:-}/actions/runs/${GITHUB_RUN_ID:-}"

# ---------------------------------------------------------------- --verify
if [ "$MODE" = verify ]; then
  fails=0
  ok() { echo "OK   $*"; }
  bad() { echo "FAIL $*"; fails=$((fails + 1)); }
  ok "$("$BIN" version | head -1), SHA256 checked at install"
  [[ "$HCIO_PING_URL" =~ ^https://hc-ping\.com/[^[:space:]]+$ ]] && ok "HCIO_PING_URL is a Healthchecks.io ping URL" \
    || bad "HCIO_PING_URL is not an https://hc-ping.com/ URL (the hosted check, not the home one)"
  [ -n "$SLACK_WEBHOOK_URL" ] && ok "SLACK_WEBHOOK_URL set" || bad "SLACK_WEBHOOK_URL not set"
  "$BIN" lsf --max-depth 1 "$REMOTE" >/dev/null 2>&1 && ok "bucket listable" || bad "bucket not listable with this key"
  v=$("$BIN" backend versioning "$REMOTE" 2>/dev/null | tr -d '"' || true)
  [ "$v" = Enabled ] && ok "bucket versioning Enabled" || bad "bucket versioning is '${v:-unknown}', not Enabled"
  [ "$fails" = 0 ] && { echo "all ok"; exit 0; }
  echo "$fails check(s) failed"; exit 1
fi

# ---------------------------------------------------------------- run / --dry-run
REPORT="$WORK/report.txt"; LOG="$WORK/rclone.log"; : > "$LOG"
ping_hc /start
fail() {   # fail "public summary"
  echo "FAIL $1"
  { echo "storadera-cleanup $(date -u +%F): FAIL: $1"; echo "run: $RUN_URL"; [ -s "$WORK/lists" ] && cat "$WORK/lists"; } > "$REPORT"
  ping_hc /fail "$REPORT"
  slack ":x: Storadera cleanup failed: $1. $RUN_URL"
  exit 1
}

# guard
"$BIN" lsjson -R --files-only --s3-versions --use-server-modtime "$REMOTE" > "$WORK/versions.json" 2>> "$LOG" \
  || fail "could not list object versions"
total=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$WORK/versions.json")
changed=$(python3 -I "$HERE/report.py" guard "$WORK/versions.json" "$GUARD_DAYS")
echo "objects and versions listed: $total; files changed in the last $GUARD_DAYS days: $changed (limit $GUARD_MAX)"
if [ "$changed" -gt "$GUARD_MAX" ]; then
  msg="guard stop: $changed files changed in the last $GUARD_DAYS days (limit $GUARD_MAX), nothing deleted"
  echo "STOP $msg"
  { echo "storadera-cleanup $(date -u +%F): STOP: $msg"; echo "run: $RUN_URL"
    echo "Check the homenas before the locks of the pre-change versions end; the next run deletes them once fewer files are new."; } > "$REPORT"
  ping_hc /fail "$REPORT"
  slack ":warning: Storadera cleanup stopped by its guard: $changed files changed in $GUARD_DAYS days (limit $GUARD_MAX). Nothing deleted. $RUN_URL"
  exit 1
fi

# cleanup: -P with one stats line (counts only) in the public log; names and errors to the log file
dry=(); [ "$MODE" = dry ] && dry=(--dry-run)
rc=0
"$BIN" backend cleanup-hidden "$REMOTE" "${dry[@]}" -P --stats 2s --stats-one-line -v --log-file "$LOG" || rc=$?
grep -E 'bucket is not versioned' "$LOG" >/dev/null && fail "bucket is not versioned: no old versions can exist"
python3 -I "$HERE/report.py" classify "$LOG" "$LOCK_DAYS" "$WORK/counts"
mv "$WORK/counts.lists" "$WORK/lists"
deleted=$(sed -n 's/^deleted=//p' "$WORK/counts"); locked=$(sed -n 's/^locked=//p' "$WORK/counts")
errors=$(sed -n 's/^errors=//p' "$WORK/counts"); failed=$(sed -n 's/^failed=//p' "$WORK/counts")
word=deleted; [ "$MODE" = dry ] && word="would delete"
summary="$word $deleted old version(s); $locked still locked (kept); $errors other error(s); rclone exit $rc"
echo "$summary"
# ok: no unexplained error, and the deletes rclone reports as failed are exactly the locked versions
[ "$errors" = 0 ] && { [ "$rc" = 0 ] || [ "$failed" = "$locked" ]; } || fail "$summary"
{ echo "storadera-cleanup $(date -u +%F): ok: $summary"
  echo "listed: $total; changed in $GUARD_DAYS d: $changed (limit $GUARD_MAX)"; echo "run: $RUN_URL"
  cat "$WORK/lists"; } > "$REPORT"
ping_hc "" "$REPORT"
echo "ok"
