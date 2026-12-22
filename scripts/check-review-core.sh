#!/usr/bin/env bash
# Run from any directory. Only product sources enter the scratch build.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

# Resolve rustup shims before dropping user configuration and tool caches.
cargo=$(command -v cargo)
if command -v rustup >/dev/null && rustup which cargo >/dev/null 2>&1; then
    cargo=$(rustup which cargo)
fi
mkdir -p "$scratch/home" "$scratch/bin"
for tool in rustc rustdoc cargo; do
    ln -s "$(dirname "$cargo")/$tool" "$scratch/bin/$tool"
done
python3 - "$root/core" "$scratch/core" <<'PY'
import pathlib, shutil, sys
src, dest = map(pathlib.Path, sys.argv[1:])
def exclude(folder, names):
    for name in set(names) - {"target", ".git"}:
        path = pathlib.Path(folder, name)
        if path.is_symlink():
            sys.exit(f"Product source must be self-contained: {path}")
    return {"target", ".git"}
shutil.copytree(src, dest, ignore=exclude)
PY
cd "$scratch/core"
clean=(env -i "PATH=$scratch/bin:/usr/bin:/bin" "HOME=$scratch/home" "CARGO_HOME=$scratch/home/cargo" CARGO_NET_OFFLINE=true)
# rustup's Darwin rust-objcopy resolves LLVM from the selected sysroot.
toolchain_lib="$(dirname "$cargo")/../lib"
if [[ $(uname -s) == Darwin && -f "$toolchain_lib/libLLVM.dylib" ]]; then
    clean+=("DYLD_FALLBACK_LIBRARY_PATH=$toolchain_lib")
fi
"${clean[@]}" sh -c '! command -v rattle && ! command -v antt'
"${clean[@]}" cargo metadata --format-version 1 --locked --offline > "$scratch/metadata.json"
python3 - "$scratch/metadata.json" <<'PY'
import json, sys
with open(sys.argv[1]) as stream:
    data = json.load(stream)
    packages = data["packages"]
from pathlib import Path
roots = {str(Path(p["manifest_path"]).parent) for p in packages if p["id"] in data["workspace_members"]}
for package in packages:
    if any(dep.get("path") not in roots for dep in package["dependencies"]) or any("custom-build" in t["kind"] for t in package["targets"]):
        sys.exit("Only workspace dependencies are allowed. Build scripts are forbidden.")
PY
"${clean[@]}" cargo test --frozen
"${clean[@]}" cargo build --release --frozen
"${clean[@]}" cargo package --workspace --exclude faber-bridge --exclude faber-kernel-bridge --exclude faber-plugin-bridge --exclude faber-policy --exclude faber-conformance --allow-dirty --frozen
# The private bridges, faber-policy, and faber-conformance link local workspace crates directly without crates.io versions.
test -s target/release/libfaber_kernel_bridge.a
test -s target/release/libfaber_plugin_bridge.a
test -s target/release/libfaber_bridge.a
# Assert kernel-bridge stays free of plugin symbols.
python3 - target/release/libfaber_kernel_bridge.a <<'PY'
import subprocess, sys
# macOS Xcode nm may exit 1 after printing all Mach-O symbols when skipping newer Rust LLVM bitcode compiler_builtins entries.
proc = subprocess.run(["nm", "-g", "--defined-only", sys.argv[1]], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, errors="replace")
out = proc.stdout
syms = {line.split()[-1].lstrip("_") for line in out.splitlines() if line.strip() and len(line.split()) >= 3}
for req in ("faber_review_apply_v1", "faber_anchor_validate_v2", "faber_blade_magic_gate_v2", "faber_sql_open_v1"):
    if req not in syms:
        sys.exit(f"libfaber_kernel_bridge.a missing required kernel symbol: {req}")
forbidden_prefixes = (
    "faber_icon_",
    "faber_parity_",
    "faber_design_projection_",
    "faber_design_writer_",
    "faber_project_",
    "faber_visual_",
    "faber_optical_",
    "faber_audit_blocks_",
    "faber_audit_result_",
    "faber_spec_freshness_",
    "faber_desktop_",
    "faber_compare_admit_",
    "faber_posture_",
    "faber_admission_",
    "faber_evict",
    "faber_linux_",
    "faber_windows_",
    "faber_rfb_",
    "faber_shm_",
    "faber_ui_craft_",
    "faber_conformance_",
)
leaked = sorted(s for s in syms if s.startswith(forbidden_prefixes))
if leaked:
    sys.exit(f"libfaber_kernel_bridge.a leaked plugin symbols: {leaked[:10]}")
print(f"Kernel bridge boundary verified ({len(syms)} defined global symbols, 0 plugin leaks)")
PY

# External compatibility check after packaging. No fixture enters the crate.
python3 - "$root/examples/review-lease-trace.json" <<'PY'
import json, subprocess, sys
with open(sys.argv[1]) as stream:
    trace = json.load(stream)
if not trace or any(len(row) != 10 for row in trace):
    sys.exit("Empty or malformed review trace")
state = [0, 0, 0]
for index, row in enumerate(trace):
    data = " ".join(map(str, state + row[:5])) + "\n"
    actual = json.loads(subprocess.check_output(
        ["target/release/faber-review-core", "--json"], input=data, text=True, timeout=5))
    if actual != row[5:]:
        sys.exit(f"Review trace step {index}: expected {row[5:]}, received {actual}")
    state = actual[1:4]
print(f"Review trace passed ({len(trace)} steps)")
PY
