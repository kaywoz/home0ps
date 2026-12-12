---
name: mos-host-steps
description: Host steps for home0ps scripts on the MOS homenas. Use when handing kaywoz the steps to install, schedule, monitor or verify a script from config-files/mos/ — checking that the host runs the main version, cron jobs in MOS's cron.json, Healthchecks periods through the API, and recording the result. Holds the tested one-liners.
---

# MOS host steps

CLAUDE.md §8 (host steps ship as a script, cron by CLI one-liner, tailnet URLs
at run time) and §9 (chat format, host labels) apply in full; this skill adds
the commands. Commands marked **tested** have run on the homenas for kaywoz.

## Facts about the host

- Scripts that must work without the pool live on the boot stick,
  `/boot/config/home0ps/`; Docker-related ones in `<appdata>/home0ps/`
  (MISTAKES.md 2026-11-19, 2026-11-30). `/boot` is mounted `noexec`: run
  them as `bash SCRIPT`, also in cron.
- Settings are `<script>.conf` next to the script, root, 600.
- `python3` is on the host; don't assume `jq`.
- Cron: MOS keeps jobs in `/boot/config/system/cron.json`
  (`[{id,name,schedule,command,enabled,scriptPath}]`) and
  `/usr/local/bin/mos-cron_update` rebuilds the live crontab from it. A
  `crontab -e` edit is lost.
- Healthchecks checks are created on a script's first ping (`?create=1`)
  with a 1-day period and 1-hour grace; set the real ones afterwards (step 3).
  Period = the job's schedule; grace = normal run time plus margin (#225).

## 1. The host runs the `main` version (**tested** 2026-12-12)

Merged is not deployed (§2). Replace `SCRIPT_PATH` (on the host) and
`REPO_PATH` (in the repo). Installs `main` only when it differs and shows
the first lines of the difference.

homenas (root shell):
```bash
( set -euo pipefail; S=SCRIPT_PATH; T=$(mktemp); curl -fsSL https://raw.githubusercontent.com/kaywoz/home0ps/main/REPO_PATH -o "$T"; [ -s "$T" ]; if cmp -s "$T" "$S"; then echo "host script = main"; else diff "$S" "$T" | head -20 || true; install -m 644 "$T" "$S"; echo "installed main"; fi; rm -f "$T" )
```
Expect: `host script = main` or `installed main`.

## 2. Cron jobs (logic **tested** on the host 2026-12-12; this argument form tested on sample files)

One argument per job, `NAME|SCHEDULE|COMMAND`. New entries copy the shape
of the existing SnapRAID entry (fails if there is none); a job with the same
command is replaced, so re-running doesn't duplicate. Keeps `cron.json.bak`,
applies, prints the active lines. Adjust the final `grep` to the scripts shown.

homenas (root shell):
```bash
( set -euo pipefail; F=/boot/config/system/cron.json; T=$(mktemp); python3 -c 'import json,sys,uuid; d=json.load(open(sys.argv[1])); J=[a.split("|",2) for a in sys.argv[2:]]; assert all(len(j)==3 for j in J), "entries are NAME|SCHEDULE|COMMAND"; t=[e for e in d if "snapraid-run.sh" in str(e.get("command"))]; assert t, "no snapraid-run.sh entry to copy"; t=t[0]; cs=[c for n,sc,c in J]; d=[e for e in d if e.get("command") not in cs]; num=isinstance(t.get("id"),int); sp="" if isinstance(t.get("scriptPath"),str) else None; [d.append(dict(t,id=(max([e["id"] for e in d if isinstance(e.get("id"),int)]+[0])+1) if num else str(uuid.uuid4()),name=n,schedule=sc,command=c,enabled=True,scriptPath=sp)) for n,sc,c in J]; json.dump(d,sys.stdout,indent=2)' "$F" "kopia-backup|0 3 * * *|bash /boot/config/home0ps/kopia-backup.sh" "kopia-backup restore test|0 12 * * 4|bash /boot/config/home0ps/kopia-backup.sh --restore-test" > "$T"; [ -s "$T" ]; cp -p "$F" "$F.bak"; cat "$T" > "$F"; rm -f "$T"; /usr/local/bin/mos-cron_update; crontab -l | grep -E 'kopia-backup|snapraid-run|offsite-copy' )
```
Expect: the new lines next to the existing ones. Schedules sit in the gaps
of the night chain (SnapRAID 04:30, copy 3 06:00); scripts that share a lock
wait for each other.

## 3. Healthchecks periods (**tested** 2026-12-12 with full slugs; prefix form untested)

One word triple per check: `CHECK-PREFIX PERIOD-SECONDS GRACE-SECONDS`; the
host name is appended as the script does. Needs a read-write project API key
(Healthchecks → project Settings → API Access; path not confirmed), read
without echo. The check must exist (the script pinged once).

homenas (root shell):
```bash
( set -euo pipefail; H=$(hostname | cut -d. -f1 | tr '[:upper:]' '[:lower:]'); D=$(tailscale status --json | python3 -c 'import sys,json; print(json.load(sys.stdin)["MagicDNSSuffix"])'); U="https://healthchecks.$D/api/v3/checks/"; printf 'Healthchecks API key: '; read -rs K; echo; for c in "kopia-backup 86400 10800" "kopia-restore 604800 10800"; do set -- $c; id=$(curl -fsS -H "X-Api-Key: $K" "$U?slug=$1-$H" | python3 -c 'import sys,json; c=json.load(sys.stdin)["checks"]; print(c[0]["uuid"] if c else "")'); [ -n "$id" ] || { echo "no check $1-$H yet: run the script once first"; exit 1; }; curl -fsS -H "X-Api-Key: $K" -H 'Content-Type: application/json' -d "{\"timeout\": $2, \"grace\": $3}" "$U$id" | python3 -c 'import sys,json; c=json.load(sys.stdin); print(c["slug"], "period", c["timeout"], "grace", c["grace"])'; done )
```
Expect: one `SLUG period N grace N` line per check.

## 4. Verify and record

- Run the script's `--verify` (the next day, for daily jobs). A WARN for a
  stack that isn't deployed yet is expected; say so.
- Record the result in the script's issue (`<host>` for the host name, never
  the real name, §4) and add or tick its lines in the check register,
  kaywoz/home0ps#225: check slug, schedule, period + grace, date fired.
