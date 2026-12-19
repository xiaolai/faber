#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cp -R "$here" "$scratch/parity"
cp "$here/../prove-model.sh" "$scratch/"
sed -i 's/count >= 3/count >= 4/' "$scratch/parity/src/main.rt"
if bash "$scratch/parity/prove.sh" "$1" "$scratch/invalid" >"$scratch/check" 2>&1; then
    echo 'Capacity violation accepted' >&2
    exit 1
fi
grep -i 'capacity' "$scratch/check" | head -3
