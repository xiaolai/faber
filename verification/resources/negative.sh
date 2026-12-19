#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cp -R "$here" "$scratch/resources"
cp "$here/../prove-model.sh" "$scratch/"
sed -i 's/phase == 2 { 3 }/phase == 2 { 2 }/' "$scratch/resources/src/main.rt"
rc=0
bash "$scratch/resources/prove.sh" "$1" "$scratch/invalid" >"$scratch/check" 2>&1 || rc=$?
if [[ $rc != 1 ]] || ! grep -Fq 'error: `reservation` has goals' "$scratch/check"; then
    tail -20 "$scratch/check" >&2
    echo 'Expected reservation guarantee failure missing' >&2
    exit 1
fi
grep -m3 -E 'reservation|goal returns' "$scratch/check"
