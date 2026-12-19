#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cp -R "$here" "$scratch/workbench"
cp "$here/../prove-model.sh" "$scratch/"
sed -i 's/else if restart == 1 { 4 }/else if restart == 0 { 4 }/' "$scratch/workbench/src/main.rt"
if bash "$scratch/workbench/prove.sh" "$1" "$scratch/mutant" >"$scratch/log" 2>&1; then
    echo "The invalid restart policy passed" >&2
    exit 1
fi
grep -F 'error: `lifecycle` has goals' "$scratch/log"
