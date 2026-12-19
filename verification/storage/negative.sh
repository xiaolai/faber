#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cp -R "$here" "$scratch/storage"
cp "$here/../prove-model.sh" "$scratch/"
sed -i 's/replayed == 0/replayed == 1/' "$scratch/storage/src/main.rt"
if bash "$scratch/storage/prove.sh" "$1" "$scratch/mutant" >"$scratch/log" 2>&1; then
    echo "The invalid replay policy passed" >&2
    exit 1
fi
grep -F 'error: `schedule` has goals' "$scratch/log"
cp "$here/src/main.rt" "$scratch/storage/src/main.rt"
sed -i 's/ \& (revision == 1) \& (platform == 1)/ \& (platform == 1)/' "$scratch/storage/src/main.rt"
if bash "$scratch/storage/prove.sh" "$1" "$scratch/mutant" >"$scratch/log" 2>&1; then
    echo "A stale revision passed the evidence gate" >&2
    exit 1
fi
grep -F 'error: `observed` has goals' "$scratch/log"
