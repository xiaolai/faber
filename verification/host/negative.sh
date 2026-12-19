#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cp -R "$here" "$scratch/host"
cp "$here/../prove-model.sh" "$scratch/"
sed -i 's/signed == 1) { 2 }/signed == 0) { 2 }/' "$scratch/host/src/main.rt"
rc=0
bash "$scratch/host/prove.sh" "$1" "$scratch/invalid" >"$scratch/check" 2>&1 || rc=$?
if [[ $rc != 1 ]] || ! grep -Fq 'error: `destination` has goals' "$scratch/check"; then
    tail -20 "$scratch/check" >&2
    echo 'Expected destination guarantee failure missing' >&2
    exit 1
fi
grep -m3 -E 'destination|goal returns' "$scratch/check"
