#!/usr/bin/env bash
# Emit a small self-contained object. The guest needs no Rust installation.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
dest="${1:-$root/core/target/GuestPolicy.o}"
mkdir -p "$(dirname "$dest")"
out=$(mktemp "$dest.XXXXXX")
trap 'rm -f "$out"' EXIT
rustc --edition 2021 --crate-type lib --emit=obj -C panic=abort -O \
    "$root/core/policy/src/guest.rs" -o "$out"
undefined=$(nm -u "$out")
if [[ -n "$undefined" ]]; then
    echo "Unexpected guest object dependencies: $undefined" >&2
    exit 1
fi
chmod 644 "$out"
mv "$out" "$dest"
