#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cp -R "$here" "$scratch/project"
cp "$here/../prove-model.sh" "$scratch/"
sed -i "s/(current == 1)/(current == 0)/" "$scratch/project/src/main.rt"
rc=0
bash "$scratch/project/prove.sh" "$1" "$scratch/invalid" >"$scratch/check" 2>&1 || rc=$?
if [[ $rc != 1 ]] || ! grep -Fq 'error: `publish` has goals' "$scratch/check"; then
    tail -20 "$scratch/check" >&2
    echo 'Expected publish guarantee failure missing' >&2
    exit 1
fi
grep -m3 -E 'publish|goal returns' "$scratch/check"
