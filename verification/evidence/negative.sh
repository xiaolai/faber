#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cp -R "$here" "$scratch/evidence"
cp "$here/../prove-model.sh" "$scratch/"
sed -i "s/else if blocked != 0 { 0 }/else if blocked != 0 { 1 }/" "$scratch/evidence/src/main.rt"
rc=0
bash "$scratch/evidence/prove.sh" "$1" "$scratch/invalid" >"$scratch/check" 2>&1 || rc=$?
if [[ $rc != 1 ]] || ! grep -Fq 'error: `display` has goals' "$scratch/check"; then
    tail -20 "$scratch/check" >&2
    echo 'Expected display guarantee failure missing' >&2
    exit 1
fi
grep -m3 -E 'display|goal returns' "$scratch/check"
