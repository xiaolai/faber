#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=$1
mkdir -p "$out"
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:$HOME/.cargo/bin"
export CARGO_HOME="$out/cargo-home"
cargo build --frozen --release --manifest-path core/Cargo.toml --target-dir "$out/target" -p faber-bridge >&2
archive="$out/target/release/libfaber_bridge.a"
digest=$(shasum -a 256 "$archive" | cut -d' ' -f1)
printf 'enum RustCoreDigest { static let archive = "%s" }\n' "$digest" > "$out/RustCoreDigest.swift"
