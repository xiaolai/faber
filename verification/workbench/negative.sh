#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cp -R "$here" "$scratch/workbench"
cp "$here/../prove-model.sh" "$scratch/"
replace_once() {
    python3 - "$scratch/workbench/src/main.rt" "$1" "$2" <<'PYEDIT'
import sys
from pathlib import Path
path, before, after = sys.argv[1:]
text = Path(path).read_text()
if text.count(before) != 1:
    raise SystemExit("Expected one negative-control mutation site")
Path(path).write_text(text.replace(before, after))
PYEDIT
}
replace_once 'else if restart == 1 { 4 }' 'else if restart == 0 { 4 }'
if bash "$scratch/workbench/prove.sh" "$1" "$scratch/mutant" >"$scratch/log" 2>&1; then
    echo "The invalid restart policy passed" >&2
    exit 1
fi
grep -F 'error: `lifecycle` has goals' "$scratch/log"
cp "$here/src/main.rt" "$scratch/workbench/src/main.rt"
replace_once ' && muted == 0 { 1 }' '{ 1 }'
if bash "$scratch/workbench/prove.sh" "$1" "$scratch/mutant" >"$scratch/log" 2>&1; then
    echo "Muted finding was allowed" >&2
    exit 1
fi
grep -F 'error: `pin_finding` has goals' "$scratch/log"
cp "$here/src/main.rt" "$scratch/workbench/src/main.rt"
replace_once 'context == 1 && identity == 1' 'context == 0 && identity == 1'
if bash "$scratch/workbench/prove.sh" "$1" "$scratch/mutant" >"$scratch/log" 2>&1; then
    echo "A stale pin receipt was accepted" >&2
    exit 1
fi
grep -F 'error: `pin_reply` has goals' "$scratch/log"
cp "$here/src/main.rt" "$scratch/workbench/src/main.rt"
replace_once 'else if human == 1 { 2 }' 'else if human == 0 { 2 }'
if bash "$scratch/workbench/prove.sh" "$1" "$scratch/mutant" >"$scratch/log" 2>&1; then
    echo "Verification resolved a pin without a human" >&2
    exit 1
fi
grep -F 'error: `pin_transition` has goals' "$scratch/log"
cp "$here/src/main.rt" "$scratch/workbench/src/main.rt"
replace_once 'else if failed != 0 {3}' 'else if failed != 0 {1}'
if bash "$scratch/workbench/prove.sh" "$1" "$scratch/status" >"$scratch/log" 2>&1; then
    echo "A new frame erased a failed audit" >&2
    exit 1
fi
grep -F 'error: `frame_status` has goals' "$scratch/log"
cp "$here/src/main.rt" "$scratch/workbench/src/main.rt"
replace_once 'else if settled == 1 {1} else {0}' 'else if settled == 1 {1} else {1}'
if bash "$scratch/workbench/prove.sh" "$1" "$scratch/status" >"$scratch/log" 2>&1; then
    echo "An unknown change acknowledgement was accepted" >&2
    exit 1
fi
grep -F 'error: `change_status` has goals' "$scratch/log"
cp "$here/src/main.rt" "$scratch/workbench/src/main.rt"
replace_once 'else if token != 1 {0} else if op == 3' 'else if token == 1 {0} else if op == 3'
if bash "$scratch/workbench/prove.sh" "$1" "$scratch/console" >"$scratch/log" 2>&1; then
    echo "An overlay accepted a stale token" >&2
    exit 1
fi
grep -F 'error: `console_step` has goals' "$scratch/log"
