#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=$1
mkdir -p "$out"
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:$HOME/.cargo/bin"
unset RUSTC_WRAPPER RUSTC_WORKSPACE_WRAPPER CARGO_BUILD_RUSTC_WRAPPER CARGO_BUILD_RUSTC_WORKSPACE_WRAPPER
if [[ "$(uname -s)" == Darwin ]]; then
    export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-26.0}"
fi
host_cargo_home="${CARGO_HOME:-$HOME/.cargo}"
CARGO_HOME="$host_cargo_home" cargo build --frozen --offline --release \
    --config 'build.rustc-wrapper=""' --config 'build.rustc-workspace-wrapper=""' \
    --manifest-path runtime/Cargo.toml --target-dir "$out/runtime-target" \
    -p faber-host-bridge >&2
digest=$(shasum -a 256 "$out/runtime-target/release/libfaber_host_bridge.a" | cut -d' ' -f1)
cat > "$out/RustCoreDigest.swift" <<EOF
enum RustCoreDigest {
    static let archive = "$digest"
}
EOF
