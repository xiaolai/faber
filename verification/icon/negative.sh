#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cp -R "$here" "$scratch/icon"
cp "$here/../prove-model.sh" "$scratch/"
sed -i 's/conflict != 0 { 4 }/conflict != 0 { 0 }/' "$scratch/icon/src/main.rt"
rc=0
bash "$scratch/icon/prove.sh" "$1" "$scratch/invalid" >"$scratch/check" 2>&1 || rc=$?
if [[ $rc != 1 ]] || ! grep -Fq 'error: `undo` has goals' "$scratch/check"; then
    tail -20 "$scratch/check" >&2
    echo 'Expected undo guarantee failure missing' >&2
    exit 1
fi
grep -m3 -E 'undo|goal returns' "$scratch/check"
cp "$here/src/main.rt" "$scratch/icon/src/main.rt"
sed -i 's/if fixture != 0 { 1 }/if fixture != 0 { 0 }/' "$scratch/icon/src/main.rt"
rc=0
bash "$scratch/icon/prove.sh" "$1" "$scratch/invalid" >"$scratch/check" 2>&1 || rc=$?
if [[ $rc != 1 ]] || ! grep -Fq 'error: `authorize` has goals' "$scratch/check"; then
    tail -20 "$scratch/check" >&2
    exit 1
fi
grep -F 'error: `authorize` has goals' "$scratch/check"
cp "$here/src/main.rt" "$scratch/icon/src/main.rt"
sed -i 's/if seen != 0 { 2 }/if seen != 0 { 0 }/' "$scratch/icon/src/main.rt"
rc=0
bash "$scratch/icon/prove.sh" "$1" "$scratch/invalid" >"$scratch/check" 2>&1 || rc=$?
if [[ $rc != 1 ]] || ! grep -Fq 'error: `target` has goals' "$scratch/check"; then
    tail -20 "$scratch/check" >&2
    exit 1
fi
grep -F 'error: `target` has goals' "$scratch/check"
cp "$here/src/main.rt" "$scratch/icon/src/main.rt"
sed -i 's/(fixture == 0) { 1 }/(fixture == 1) { 1 }/' "$scratch/icon/src/main.rt"
rc=0
bash "$scratch/icon/prove.sh" "$1" "$scratch/invalid" >"$scratch/check" 2>&1 || rc=$?
if [[ $rc != 1 ]] || ! grep -Fq 'error: `autosave` has goals' "$scratch/check"; then
    tail -20 "$scratch/check" >&2
    exit 1
fi
grep -F 'error: `autosave` has goals' "$scratch/check"
cp "$here/src/main.rt" "$scratch/icon/src/main.rt"
sed -i 's/(required == 0) { 2 }/(required == 1) { 2 }/' "$scratch/icon/src/main.rt"
rc=0
bash "$scratch/icon/prove.sh" "$1" "$scratch/invalid" >"$scratch/check" 2>&1 || rc=$?
if [[ $rc != 1 ]] || ! grep -Fq 'error: `advance` has goals' "$scratch/check"; then
    tail -20 "$scratch/check" >&2
    exit 1
fi
grep -F 'error: `advance` has goals' "$scratch/check"
cp "$here/src/main.rt" "$scratch/icon/src/main.rt"
sed -i 's/if slot == 0 { 108 }/if slot == 0 { 107 }/' "$scratch/icon/src/main.rt"
rc=0
bash "$scratch/icon/prove.sh" "$1" "$scratch/invalid" >"$scratch/check" 2>&1 || rc=$?
if [[ $rc != 1 ]] || ! grep -Fq 'error: `android_pixels` has goals' "$scratch/check"; then
    tail -20 "$scratch/check" >&2
    exit 1
fi
grep -F 'error: `android_pixels` has goals' "$scratch/check"
cp "$here/src/main.rt" "$scratch/icon/src/main.rt"
sed -i 's/if high < 128 { 0 }/if high < 129 { 0 }/' "$scratch/icon/src/main.rt"
rc=0
bash "$scratch/icon/prove.sh" "$1" "$scratch/invalid" >"$scratch/check" 2>&1 || rc=$?
if [[ $rc != 1 ]] || ! grep -Fq 'error: `stroke` has goals' "$scratch/check"; then
    tail -20 "$scratch/check" >&2
    exit 1
fi
grep -F 'error: `stroke` has goals' "$scratch/check"
cp "$here/src/main.rt" "$scratch/icon/src/main.rt"
sed -i 's/if alpha < 240 { 0 }/if alpha < 241 { 0 }/' "$scratch/icon/src/main.rt"
rc=0
bash "$scratch/icon/prove.sh" "$1" "$scratch/invalid" >"$scratch/check" 2>&1 || rc=$?
if [[ $rc != 1 ]] || ! grep -Fq 'error: `texture_sample` has goals' "$scratch/check"; then
    tail -20 "$scratch/check" >&2
    exit 1
fi
grep -F 'error: `texture_sample` has goals' "$scratch/check"
