#!/usr/bin/env python3
"""Find references to retired assets and designs (.github/retired.yml; CLAUDE.md §5).

Usage (exit 1 when anything is found, 0 when clean, 2 on bad usage):
  check.py diff BASE             added lines in `git diff BASE...HEAD`, per file
  check.py tree                  every tracked text file on the checkout
  check.py text LABEL [PATH]     stdin as one text, reported as LABEL; PATH applies path exemptions
  check.py json FILE             a JSON list of {"label": ..., "text": ...} (issues, comments)
Output: one line per hit, `LABEL:LINE: 'match' -> instead (retired DATE, #ISSUE)`.
Standard library only, so it runs in CI and in the Claude Code hook without extra packages.
"""
import json, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
LIST = os.path.join(ROOT, ".github", "retired.yml")
EXEMPT_PATHS = ("archive/", "MISTAKES.md", ".github/retired.yml", ".github/retired/")
EXEMPT_LINE = re.compile(r"retir|archiv", re.I)   # history notes: "retired", "archived", ...
BINARY = re.compile(r"\.(svg|png|jpe?g|gif|ico|pdf|zip|gz|lock)$", re.I)


def load(path=LIST):
    """The list's simple YAML subset: `- key: value` starts an entry, `  key: value` continues it."""
    entries, cur = [], None
    for raw in open(path, encoding="utf-8"):
        line = raw.rstrip("\n")
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        m = re.match(r"^(-\s+|\s+)(\w+):\s*(.*)$", line)
        if not m:
            raise SystemExit(f"{path}: can't parse: {line}")
        if m.group(1).startswith("-"):
            cur = {}
            entries.append(cur)
        v = m.group(3).strip()
        if len(v) >= 2 and v[0] == v[-1] and v[0] in "'\"":
            v = v[1:-1]
        cur[m.group(2)] = v
    for e in entries:
        e["re"] = re.compile(e["term"], re.I)
    return entries


def exempt(path):
    return bool(path) and (path.startswith(EXEMPT_PATHS) or BINARY.search(path) is not None)


def scan(label, text, entries, out, lineno=None):
    for i, line in enumerate(text.splitlines(), 1):
        if EXEMPT_LINE.search(line):
            continue
        for e in entries:
            m = e["re"].search(line)
            if m:
                n = lineno[i - 1] if lineno else i
                out.append(f"{label}:{n}: '{m.group(0)}' -> {e.get('instead', '?')} "
                           f"(retired {e.get('retired', '?')}, #{e.get('issue', '?')})")


def git(*args):
    return subprocess.run(["git", "-C", ROOT, *args], check=True, capture_output=True, text=True).stdout


def main(argv):
    if len(argv) < 2:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    entries, out, cmd = load(), [], argv[1]
    if cmd == "diff" and len(argv) == 3:
        path, lines, nums, n = None, [], [], 0
        def flush():
            if path and lines and not exempt(path):
                scan(path, "\n".join(lines), entries, out, nums)
        for row in git("diff", "-U0", "--no-color", f"{argv[2]}...HEAD").splitlines():
            if row.startswith("+++ "):
                flush()
                path, lines, nums = (row[6:] if row.startswith("+++ b/") else None), [], []
            elif row.startswith("@@"):
                n = int(re.search(r"\+(\d+)", row).group(1))
            elif row.startswith("+"):
                lines.append(row[1:]); nums.append(n); n += 1
        flush()
    elif cmd == "tree" and len(argv) == 2:
        for path in git("ls-files").splitlines():
            if exempt(path):
                continue
            try:
                text = open(os.path.join(ROOT, path), encoding="utf-8").read()
            except (UnicodeDecodeError, OSError):
                continue
            scan(path, text, entries, out)
    elif cmd == "text" and len(argv) in (3, 4):
        if len(argv) == 4 and exempt(os.path.relpath(argv[3], ROOT) if os.path.isabs(argv[3]) else argv[3]):
            return 0
        scan(argv[2], sys.stdin.read(), entries, out)
    elif cmd == "json" and len(argv) == 3:
        for item in json.load(open(argv[2], encoding="utf-8")):
            scan(item["label"], item.get("text") or "", entries, out)
    else:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    for line in out:
        print(line)
    return 1 if out else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
