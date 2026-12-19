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
source_digest() {
    find core Sources/FaberRust/include -name target -prune -o -type f \
        \( -name '*.rs' -o -name '*.toml' -o -name Cargo.lock -o -name '*.h' \) -print |
        LC_ALL=C sort | while IFS= read -r file; do shasum -a 256 "$file"; done | shasum -a 256
}
inputs=$(source_digest)
if [[ "$(uname -s)" == Darwin ]]; then
    bash "$root/scripts/build-guest-policy.sh"
fi
target="$root/core/target"
cargo build --frozen --manifest-path core/Cargo.toml --target-dir "$target" -p faber-bridge --release >&2
archive="$target/release/libfaber_bridge.a"
hash=$(shasum -a 256 "$archive" | cut -d' ' -f1)
link="$target/libfaber_bridge-$hash.a"
if [[ ! -e "$link" ]]; then
    cp "$archive" "$link.$$"
    mv "$link.$$" "$link"
fi
export FABER_CORE_ARCHIVE="$link"
if [[ "$inputs" != "$(source_digest)" || "$hash" != "$(shasum -a 256 "$link" | cut -d' ' -f1)" ]]; then
    echo "Rust inputs changed during compilation. Rebuild before linking." >&2
    exit 1
fi
swift "$action" "$@"
if [[ "$inputs" != "$(source_digest)" ]]; then
    echo "Rust inputs changed during SwiftPM execution. Rebuild before using this result." >&2
    exit 1
fi
