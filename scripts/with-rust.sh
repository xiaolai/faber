#!/usr/bin/env bash
# Build one static library. Include its digest in the path so SwiftPM relinks
# when only Rust changes, including when switching branches and profiles.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
case "${1:-}" in
    build|test|run) action=$1; shift ;;
    *) echo 'Usage: scripts/with-rust.sh build|test|run [SwiftPM options]' >&2; exit 2 ;;
esac
target="$root/core/target"
cargo build --frozen --manifest-path core/Cargo.toml --target-dir "$target" -p faber-bridge --release >&2
archive="$target/release/libfaber_bridge.a"
hash=$(shasum -a 256 "$archive" | cut -d' ' -f1)
link="$target/libfaber_bridge-$hash.a"
if [[ ! -e "$link" ]]; then
    cp "$archive" "$link.$$"
    mv "$link.$$" "$link"
fi
exec swift "$action" -Xswiftc -DFABER_RUST_CORE -Xlinker "$link" "$@"
