#!/usr/bin/env bash
# Build kernel, plugin, and umbrella static libraries. Include digests in paths
# so SwiftPM relinks when only Rust changes, including across branches and profiles.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
case "${1:-}" in
    build|test|run) action=$1; shift ;;
    *) echo 'Usage: scripts/with-rust.sh build|test|run [SwiftPM options]' >&2; exit 2 ;;
esac
source_digest() {
    find core runtime Sources/FaberRust/include Sources/FaberShm/include -name target -prune -o -type f \
        \( -name '*.rs' -o -name '*.toml' -o -name Cargo.lock -o -name '*.h' \) -print |
        LC_ALL=C sort | while IFS= read -r file; do shasum -a 256 "$file"; done | shasum -a 256
}
stamp_archive_from() {
    local dir=$1
    local name=$2
    local src="$dir/release/lib${name}.a"
    local h
    h=$(shasum -a 256 "$src" | cut -d' ' -f1)
    local dst="$dir/lib${name}-${h}.a"
    if [[ ! -e "$dst" ]]; then
        cp "$src" "$dst.$$"
        mv "$dst.$$" "$dst"
    fi
    printf '%s\n' "$dst"
}
inputs=$(source_digest)
if [[ "$(uname -s)" == Darwin ]]; then
    export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-26.0}"
    bash "$root/scripts/build-guest-policy.sh"
fi
target="$root/core/target"
runtime_target="$root/runtime/target"
cargo build --frozen --manifest-path core/Cargo.toml --target-dir "$target" \
    -p faber-kernel-bridge -p faber-plugin-bridge -p faber-bridge --release >&2
cargo build --frozen --offline --manifest-path runtime/Cargo.toml --target-dir "$runtime_target" \
    -p faber-host-bridge --release >&2
kernel_link=$(stamp_archive_from "$target" faber_kernel_bridge)
plugin_link=$(stamp_archive_from "$target" faber_plugin_bridge)
link=$(stamp_archive_from "$runtime_target" faber_host_bridge)
export FABER_KERNEL_ARCHIVE="$kernel_link"
export FABER_PLUGIN_ARCHIVE="$plugin_link"
export FABER_CORE_ARCHIVE="$link"
hash=$(shasum -a 256 "$runtime_target/release/libfaber_host_bridge.a" | cut -d' ' -f1)
if [[ "$inputs" != "$(source_digest)" || "$hash" != "$(shasum -a 256 "$link" | cut -d' ' -f1)" ]]; then
    echo "Rust inputs changed during compilation. Rebuild before linking." >&2
    exit 1
fi
swift "$action" "$@"
if [[ "$inputs" != "$(source_digest)" ]]; then
    echo "Rust inputs changed during SwiftPM execution. Rebuild before using this result." >&2
    exit 1
fi
