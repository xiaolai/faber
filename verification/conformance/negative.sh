#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cp -R "$here" "$scratch/conformance"
cp "$here/../prove-model.sh" "$scratch/"
sed -i 's/emulator == 1 { 2 }/emulator == 0 { 2 }/' "$scratch/conformance/src/main.rt"
rc=0
bash "$scratch/conformance/prove.sh" "$1" "$scratch/invalid" >"$scratch/check" 2>&1 || rc=$?
if [[ $rc != 1 ]] || ! grep -Fq 'error: `android` has goals' "$scratch/check"; then
    tail -20 "$scratch/check" >&2
    echo 'Expected android guarantee failure missing' >&2
    exit 1
fi
grep -m3 -E 'android|goal returns' "$scratch/check"
