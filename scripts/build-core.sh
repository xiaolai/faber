#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=$1
mkdir -p "$out"
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:$HOME/.cargo/bin"
if [[ "$(uname -s)" == Darwin ]]; then
    export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-26.0}"
fi
host_cargo_home="${CARGO_HOME:-$HOME/.cargo}"
CARGO_HOME="$out/cargo-home" cargo build --frozen --release --manifest-path core/Cargo.toml --target-dir "$out/target" \
    -p faber-kernel-bridge -p faber-plugin-bridge -p faber-bridge >&2
CARGO_HOME="$host_cargo_home" cargo build --frozen --offline --release --manifest-path runtime/Cargo.toml --target-dir "$out/runtime-target" \
    -p faber-host-bridge >&2
kernel_digest=$(shasum -a 256 "$out/target/release/libfaber_kernel_bridge.a" | cut -d' ' -f1)
plugin_digest=$(shasum -a 256 "$out/target/release/libfaber_plugin_bridge.a" | cut -d' ' -f1)
digest=$(shasum -a 256 "$out/runtime-target/release/libfaber_host_bridge.a" | cut -d' ' -f1)
cat > "$out/RustCoreDigest.swift" <<EOF
enum RustCoreDigest {
    static let kernelArchive = "$kernel_digest"
    static let pluginArchive = "$plugin_digest"
    static let archive = "$digest"
}
EOF
