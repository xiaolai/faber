#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cp -R "$here" "$scratch/parity"
cp "$here/../prove-model.sh" "$scratch/"
sed -i 's/count >= 3/count >= 4/' "$scratch/parity/src/main.rt"
rc=0
bash "$scratch/parity/prove.sh" "$1" "$scratch/invalid" >"$scratch/check" 2>&1 || rc=$?
if [[ $rc != 1 ]] || ! grep -Fq 'error: `capacity` has goals' "$scratch/check"; then
    tail -20 "$scratch/check" >&2
    echo 'Expected capacity guarantee failure missing' >&2
    exit 1
fi
grep -m3 -E 'capacity|goal returns' "$scratch/check"
grep -F 'error: `capacity` has goals' "$scratch/check"
cp "$here/src/main.rt" "$scratch/parity/src/main.rt"
sed -i 's/a != 1 || d != 0/a != 1/' "$scratch/parity/src/main.rt"
rc=0
bash "$scratch/parity/prove.sh" "$1" "$scratch/invalid" >"$scratch/check" 2>&1 || rc=$?
if [[ $rc != 1 ]] || ! grep -Fq 'error: `effect` has goals' "$scratch/check"; then
    tail -20 "$scratch/check" >&2
    exit 1
fi
grep -F 'error: `effect` has goals' "$scratch/check"
