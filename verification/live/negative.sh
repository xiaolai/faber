#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cp -R "$here" "$scratch/live"
cp "$here/../prove-model.sh" "$scratch/"
sed -i 's/attempt == 2 {2250}/attempt == 3 {2250}/' "$scratch/live/src/main.rt"
rc=0
bash "$scratch/live/prove.sh" "$1" "$scratch/invalid" >"$scratch/check" 2>&1 || rc=$?
if [[ $rc != 1 ]] || ! grep -Fq 'error: `backoff` has goals' "$scratch/check"; then
    tail -20 "$scratch/check" >&2
    echo 'Expected backoff guarantee failure missing' >&2
    exit 1
fi
grep -m3 -E 'backoff|goal returns' "$scratch/check"
cp "$here/src/main.rt" "$scratch/live/src/main.rt"
sed -i 's/else if loaded == 1 {2}/else if loaded == 0 {2}/' "$scratch/live/src/main.rt"
if bash "$scratch/live/prove.sh" "$1" "$scratch/snapshot" >"$scratch/log" 2>&1; then
    echo "Failed repository load was allowed to update the previous project" >&2
    exit 1
fi
grep -F 'error: `snapshot` has goals' "$scratch/log"
cp "$here/src/main.rt" "$scratch/live/src/main.rt"
sed -i 's/else if decoded == 1/else if decoded == 0/' "$scratch/live/src/main.rt"
if bash "$scratch/live/prove.sh" "$1" "$scratch/unreadable" >"$scratch/log" 2>&1; then
    echo "An unreadable wall snapshot was accepted" >&2
    exit 1
fi
grep -F 'error: `read_state` has goals' "$scratch/log"
cp "$here/src/main.rt" "$scratch/live/src/main.rt"
sed -i 's/if ok == 1 \&\& identity == 1 \&\& (capture/if ok == 0 \&\& identity == 1 \&\& (capture/' "$scratch/live/src/main.rt"
if bash "$scratch/live/prove.sh" "$1" "$scratch/failed" >"$scratch/log" 2>&1; then
    echo "A failed action acknowledgement was accepted" >&2
    exit 1
fi
grep -F 'error: `receipt` has goals' "$scratch/log"
