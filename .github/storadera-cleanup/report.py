#!/usr/bin/env python3
"""Guard and report for the weekly Storadera old-version cleanup (kaywoz/home0ps#255).

  report.py guard LSJSON DAYS            changed files: current version newer than DAYS, with an older
                                         version, or only old versions left. Prints the count.
  report.py classify LOG LOCK_DAYS OUT   reads rclone's -v log of `backend cleanup-hidden`; writes
                                         counts as KEY=VALUE lines to OUT (deleted, locked, errors,
                                         failed = N from rclone's final line "failed to delete N
                                         files", -1 when that line names any other failure)
                                         and the per-version lists to OUT.lists. An error on a version
                                         uploaded less than LOCK_DAYS (+1 d slack) ago is the object
                                         lock doing its job; any other ERROR line is a failure.
                                         --dry-run's "Skipped delete" lines count as deleted.

Object names are rclone crypt names: encrypted, never the files' real names.
"""
import datetime as dt
import json
import re
import sys

# rclone's version suffix (lib/version): name-vYYYY-MM-DD-HHMMSS-mmm, before the extension
VER = re.compile(r"-v(\d{4}-\d{2}-\d{2}-\d{6}-\d{3})(?=(\.[^./]*)?$)")
NOW = dt.datetime.now(dt.timezone.utc)


def version_time(name):
    m = VER.search(name)
    if not m:
        return None
    return dt.datetime.strptime(m.group(1), "%Y-%m-%d-%H%M%S-%f").replace(tzinfo=dt.timezone.utc)


def guard(lsjson, days):
    items = json.load(open(lsjson))
    current, hidden = {}, set()
    for it in items:
        path = it["Path"]
        if VER.search(path):
            hidden.add(VER.sub("", path))
        else:
            current[path] = dt.datetime.fromisoformat(it["ModTime"].replace("Z", "+00:00"))
    limit = NOW - dt.timedelta(days=days)
    changed = [b for b in hidden if b not in current or current[b] >= limit]
    print(len(changed))


def classify(log, lock_days, out):
    deleted, locked, errors, failed = [], [], [], 0
    expect = NOW - dt.timedelta(days=lock_days + 1)
    for line in open(log, errors="replace"):
        line = line.rstrip()
        if re.search(r"NOTICE: Failed to ", line):   # rclone's last line (cmd/cmd.go)
            n = re.search(r"failed to delete (\d+) files$", line)
            failed = int(n.group(1)) if n else -1
            continue
        m = re.search(r"\b(INFO|NOTICE|ERROR)\s*:\s*(.*?): (.*)$", line)
        if not m:
            continue
        level, name, what = m.groups()
        if (level == "INFO" and what == "Deleted") or (level == "NOTICE" and what.startswith("Skipped delete")):
            deleted.append(name)
        elif level == "ERROR":
            t = version_time(name)
            if what.startswith("Couldn't delete") and t and t >= expect:
                locked.append(name)
            else:
                errors.append(f"{name}: {what[:200]}")
    with open(out, "w") as f:
        f.write(f"deleted={len(deleted)}\nlocked={len(locked)}\nerrors={len(errors)}\nfailed={failed}\n")
    with open(out + ".lists", "w") as f:
        f.write("--- deleted versions\n" + "".join(f"{n}\n" for n in deleted))
        f.write("--- kept, still locked\n" + "".join(f"{n}\n" for n in locked))
        f.write("--- errors\n" + "".join(f"{e}\n" for e in errors))


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "guard":
        guard(sys.argv[2], int(sys.argv[3]))
    elif len(sys.argv) == 5 and sys.argv[1] == "classify":
        classify(sys.argv[2], int(sys.argv[3]), sys.argv[4])
    else:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
