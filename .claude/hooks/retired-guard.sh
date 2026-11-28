#!/usr/bin/env bash
# retired-guard.sh -- Claude Code hook for home0ps (CLAUDE.md §5, "Retired references").
#
# Checks new text against .github/retired.yml with .github/retired/check.py:
#   PreToolUse, GitHub MCP writes (PR/issue text, comments): blocks the call (exit 2) on a hit.
#   PostToolUse, Edit/Write/MultiEdit: the new text only (not the whole file, so files not yet
#     cleaned up don't block unrelated edits); exit 2 sends the hits back to Claude.
# Path exemptions (archive/, MISTAKES.md, the list itself) and history lines ("retired",
# "archived") are handled by check.py. CI checks PRs and issues again.
# Fails open (exit 0) when python3 is missing or on an internal error: this is a style gate, not a
# security one (pii-guard.sh is the fail-closed hook). Portable to macOS (bash 3.2).

set -Euo pipefail
trap 'echo "retired-guard: internal error on line $LINENO; skipped (CI still checks)" >&2; exit 0' ERR

command -v python3 >/dev/null 2>&1 || exit 0
root="${CLAUDE_PROJECT_DIR:-$(pwd)}"
[ -f "$root/.github/retired/check.py" ] || exit 0
input=$(cat)

# Prints "PATH<TAB>" on the first line (empty when none), then the text to check.
extracted=$(printf '%s' "$input" | python3 -I -c '
import json, sys
d = json.load(sys.stdin); ti = d.get("tool_input") or {}; tool = d.get("tool_name", "")
if tool in ("Edit", "Write", "MultiEdit"):
    parts = [ti.get("new_string") or "", ti.get("content") or ""]
    parts += [e.get("new_string") or "" for e in ti.get("edits") or []]
    path = ti.get("file_path") or ""
else:
    def strings(v):
        if isinstance(v, str): yield v
        elif isinstance(v, dict):
            for x in v.values(): yield from strings(x)
        elif isinstance(v, list):
            for x in v: yield from strings(x)
    parts, path = list(strings(ti)), ""
print(path + "\t")
print("\n".join(p for p in parts if p))
')
path=$(printf '%s\n' "$extracted" | head -1 | cut -f1)
text=$(printf '%s\n' "$extracted" | sed 1d)
[ -n "$text" ] || exit 0
case "$path" in "$root"/*) path="${path#"$root"/}" ;; esac

rc=0
args=(text "${path:-tool input}")
[ -n "$path" ] && args+=("$path")
out=$(printf '%s\n' "$text" | python3 -I "$root/.github/retired/check.py" "${args[@]}" 2>&1) || rc=$?
case "$rc" in
  0) exit 0 ;;
  1) printf 'Retired references (.github/retired.yml): name what replaced them, or mark a history note with "retired"/"archived".\n%s\n' "$out" >&2
     exit 2 ;;
  *) echo "retired-guard: check.py failed (exit $rc); skipped: $out" >&2; exit 0 ;;
esac
