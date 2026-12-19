#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cp -R "$here" "$scratch/icon"
cp "$here/../prove-model.sh" "$scratch/"
sed -i 's/conflict != 0 { 4 }/conflict != 0 { 0 }/' "$scratch/icon/src/main.rt"
rc=0
bash "$scratch/icon/prove.sh" "$1" "$scratch/invalid" >"$scratch/check" 2>&1 || rc=$?
if [[ $rc != 1 ]] || ! grep -Fq 'error: `undo` has goals' "$scratch/check"; then
    tail -20 "$scratch/check" >&2
    echo 'Expected undo guarantee failure missing' >&2
    exit 1
fi
grep -m3 -E 'undo|goal returns' "$scratch/check"
