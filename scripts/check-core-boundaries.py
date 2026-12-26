"""Enforce Faber architectural boundaries without mandating direct micro-FFI in UI view models."""
from pathlib import Path
import re
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
rules = {
    "conditional Rust implementation": r"\bFABER_RUST_CORE\b",
    "proof dependency": r"\bimport\s+(?:Rattle|AnTT)\b",
    "SQLite access outside the Rust storage adapter": r"\bimport\s+SQLite3\b|\bsqlite3_\w+\s*\(",
    "inline ledger statement": r"\b(?:SELECT\s+[^\n]*\s+FROM|INSERT\s+(?:OR\s+\w+\s+)?INTO|UPDATE\s+\w+\s+SET|DELETE\s+FROM)\s+\w+",
    "retired write-only FaberPluginRegistry": r"\bFaberPluginRegistry\b",
}

# Wave 1 Anti-Regression Gate #2: banned direct-path / unisolated-defaults patterns outside FaberEnvironment.swift.
direct_path_rules = {
    "direct homeDirectoryForCurrentUser": (r"\bhomeDirectoryForCurrentUser\b", set()),
    "direct NSHomeDirectory()": (r"\bNSHomeDirectory\s*\(", set()),
    "direct expandingTildeInPath": (r"\bexpandingTildeInPath\b", set()),
    "direct UserDefaults.standard": (r"\bUserDefaults\.standard\b|:\s*UserDefaults\s*=\s*\.standard\b", set()),
    "direct FaberMacOSKeychainBackend()": (
        r"\bFaberMacOSKeychainBackend\s*\(\s*\)",
        {
            "Sources/FaberRuntime/AI/FaberKeychainStore.swift",
            "Sources/FaberDaemonCore/VNCKeychainStore.swift",
        },
    ),
    "parent-escaping .config path": (r"deletingLastPathComponent\(\)\s*\.appendingPathComponent\(\s*\"\.config", set()),
    "hardcoded legacy icon cache path": (r"Library/Caches/com\.lixiaolai\.faber", set()),
    "hardcoded Application Support Faber path": (r"Library/Application Support/Faber", set()),
}

PATH_AUTHORITY_FILE = "Sources/FaberProtocol/FaberEnvironment.swift"
VERSION_AUTHORITY_FILE = "Sources/FaberSpecRegistry/FaberVersion.swift"
SUBPROCESS_AUTHORITY_FILE = "Sources/FaberProtocol/SafeSubprocess.swift"

# Wave 4 Anti-Regression Gate #3: banned unsafe subprocess patterns outside SafeSubprocess.swift.
# waitUntilExit( has ZERO allowlist entries outside SafeSubprocess.swift (use SafeSubprocess.run / terminateAndReap).
# Process() is strictly allowlisted only for long-lived daemon/VM/warm-guest/detached launchers.
WAIT_UNTIL_EXIT_PATTERN = re.compile(r"\bwaitUntilExit\s*\(")
RAW_PROCESS_PATTERN = re.compile(r"\bProcess\s*\(\s*\)")
LONG_LIVED_PROCESS_ALLOWLIST = {
    "Sources/FaberRuntime/Drivers/PlaywrightBridge.swift",
    "Sources/FaberRuntime/Serve/LoopbackServeManager.swift",
    "Sources/FaberRuntime/Drivers/MobileGuestStartup.swift",
    "Sources/FaberRuntime/RuntimeCommandRunner.swift",  # launchTart only
    "Sources/FaberRuntime/Virtualization/QEMUBackend.swift",  # launchTPM only
    "Sources/FaberDaemonCore/BladeRegistry.swift",  # BladeWorkerPool persistent JSON-RPC worker
    "Sources/FaberStageCore/FaberStageHotSwap.swift",  # sandboxed compiler log streaming
    "Sources/FaberRuntime/WarmGuest/MacOSGuestDaemonClient.swift",
    "Sources/FaberRuntime/WarmGuest/WindowsAgentPipeClient.swift",
    "Sources/FaberRuntime/WarmGuest/MobileShellMultiplexer.swift",
    "Sources/FaberRuntime/Drivers/MobileVideo.swift",  # scrcpy-server stream
    "Sources/FaberDaemonCore/MobileRuntimeCanary.swift",  # disposable AVD/HVD child
    "Sources/FaberCore/FaberUpdateService.swift",  # detached app-swap helper
    "Sources/FaberDaemonCore/SSHVNCTunnel.swift",  # lifecycle-managed SSH VNC loopback tunnel
}

# Wave 2 Anti-Regression Gate #6: forbid starter remnants in production Sources/ and core/**/src/.
STARTER_PATTERN = re.compile(r"com\.example\.starter|Starter\.exe|Faber Starter")
# Wave 3 Anti-Regression Gate #4: single FaberVersion.current constant across Sources/.
VERSION_LITERAL_PATTERN = re.compile(r'"0\.5\.')
# Gate #8: banned unlocalized Error types in Sources/ (every Error enum/struct/class must conform to LocalizedError).
ERROR_DECL_PATTERN = re.compile(r"\b(enum|struct|class)\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*([^{\n]+)")

RATTLE_DEP = re.compile(r"\b(?:rattle|antt)\b", re.IGNORECASE)
FORBIDDEN_BRIDGES = ("core/bridge", "core/kernel-bridge", "core/plugin-bridge")
ACYCLIC_LEAF_CRATES = ("policy", "conformance", "icon")

violations = []

# 1. Swift static rules.
for source in sorted((root / "Sources").rglob("*.swift")):
    rel = source.relative_to(root).as_posix()
    text = source.read_text()
    for n, line in enumerate(text.splitlines(), 1):
        if line.lstrip().startswith("//"):
            continue
        for reason, pattern in rules.items():
            if re.search(pattern, line):
                violations.append(f"{rel}:{n} {reason}")
        if rel != PATH_AUTHORITY_FILE:
            for reason, (pattern, allowlist) in direct_path_rules.items():
                if rel not in allowlist and re.search(pattern, line):
                    violations.append(f"{rel}:{n} {reason} (route through FaberEnvironment)")
        if rel != VERSION_AUTHORITY_FILE and VERSION_LITERAL_PATTERN.search(line):
            violations.append(f"{rel}:{n} hardcoded version literal (use FaberVersion.current)")
        if rel != SUBPROCESS_AUTHORITY_FILE:
            if WAIT_UNTIL_EXIT_PATTERN.search(line):
                violations.append(f"{rel}:{n} raw waitUntilExit() outside SafeSubprocess.swift")
            if RAW_PROCESS_PATTERN.search(line) and rel not in LONG_LIVED_PROCESS_ALLOWLIST:
                violations.append(f"{rel}:{n} raw Process() outside SafeSubprocess.swift")
        if STARTER_PATTERN.search(line):
            violations.append(f"{rel}:{n} starter remnant in production Swift source")
        if m := ERROR_DECL_PATTERN.search(line):
            kind, type_name, conformances = m.group(1), m.group(2), m.group(3)
            conformance_parts = [c.strip() for c in conformances.split(",")]
            if "Error" in conformance_parts and "LocalizedError" not in conformance_parts:
                ext_pattern = re.compile(rf"\bextension\s+{re.escape(type_name)}\s*:[^{{\n]*\bLocalizedError\b")
                if not ext_pattern.search(text):
                    violations.append(
                        f"{rel}:{n} Gate #8: {kind} {type_name} conforms to Error without LocalizedError"
                    )

# 1b. Rust anti-starter lint (core/**/src/ outside #[cfg(test)] test fixtures).
for rs_file in sorted((root / "core").rglob("src/**/*.rs")):
    rel = rs_file.relative_to(root).as_posix()
    in_test_mod = False
    for n, line in enumerate(rs_file.read_text().splitlines(), 1):
        stripped = line.lstrip()
        if stripped.startswith("#[cfg(test)]"):
            in_test_mod = True
            continue
        if in_test_mod or stripped.startswith("//"):
            continue
        if STARTER_PATTERN.search(line):
            violations.append(f"{rel}:{n} starter remnant in production Rust source")

# 2. Zero Rattle/AnTT runtime dependencies in core/ Cargo manifests.
for manifest in sorted((root / "core").glob("Cargo.toml")) + sorted((root / "core").glob("*/Cargo.toml")):
    for n, line in enumerate(manifest.read_text().splitlines(), 1):
        if line.lstrip().startswith("#"):
            continue
        if RATTLE_DEP.search(line):
            violations.append(f"{manifest.relative_to(root)}:{n} forbidden Rattle/AnTT dependency in core/")

# 3. Forbid reintroducing retired pass-through bridge crates.
for rel in FORBIDDEN_BRIDGES:
    if (root / rel).exists():
        violations.append(f"{rel}: retired pass-through bridge crate must stay removed (use core/ffi)")

# 4. Enforce icon-agnostic, acyclic policy/conformance/icon leaf crates.
for crate in ACYCLIC_LEAF_CRATES:
    manifest = root / "core" / crate / "Cargo.toml"
    text = manifest.read_text()
    for other in ACYCLIC_LEAF_CRATES:
        if other == crate:
            continue
        if re.search(rf"\bfaber-{other}\b", text):
            violations.append(f"core/{crate}/Cargo.toml: forbidden cross-edge to faber-{other}")

# 5. Forbid reintroducing DirectStudio dual-graph trait in Package.swift.
package_text = (root / "Package.swift").read_text()
if "DirectStudio" in package_text:
    violations.append("Package.swift: retired DirectStudio dual-graph trait must stay removed")

# 6. Decision #210 & Wave 3 zombie-file boundary guards.
for zombie in (
    "Sources/FaberPluginUICraft/LiveWall/LiveWallView.swift",
    "Sources/FaberPluginUICraft/LiveWall/LiveWallViewModel.swift",
    "Sources/FaberPluginHostUI/Shell/FaberSidebarWindowCoordinator.swift",
):
    if (root / zombie).exists():
        violations.append(f"{zombie}: resurrected Wave 3 zombie file")

for ui_dir in ("Sources/FaberApp", "Sources/FaberPluginHostUI"):
    base = root / ui_dir
    if not base.is_dir():
        continue
    for swift_file in sorted(base.rglob("*.swift")):
        rel = swift_file.relative_to(root).as_posix()
        for n, line in enumerate(swift_file.read_text().splitlines(), 1):
            if line.lstrip().startswith("//"):
                continue
            if m := re.search(r"\b(?:CADisplayLink|NSHostingView|NSApplicationDelegate|NSWindow\w*)\b", line):
                violations.append(f"{rel}:{n} Decision #210 forbidden UIKit/AppKit symbol '{m.group(0)}'")

# 6b. Wave E C-ABI header consolidation & domain extern "C" ratchet.
MAX_RUST_HEADERS = 7
MAX_DOMAIN_EXTERN_C = 1036  # Strict comment-stripped baseline after core/parity (42 fns) moved behind faber_parity_eval_v1.
rust_headers = sorted((root / "Sources/FaberRust/include").rglob("*.h"))
if len(rust_headers) > MAX_RUST_HEADERS:
    violations.append(
        f"Sources/FaberRust/include has {len(rust_headers)} .h headers (max {MAX_RUST_HEADERS})"
    )
block_comment_pat = re.compile(r"/\*.*?\*/", re.DOTALL)
line_comment_pat = re.compile(r"//[^\n]*")
extern_c_pat = re.compile(
    r"\b(?:pub(?:\([^)]*\))?\s+)?(?:unsafe\s+)?extern(?:\s+\"C(?:-unwind)?\")?\s+fn\s+[A-Za-z0-9_]+",
    re.MULTILINE,
)
domain_extern_c = 0
for base in ("core", "runtime"):
    for rs in sorted((root / base).rglob("src/**/*.rs")):
        rel_parts = rs.relative_to(root).parts
        crate_id = f"{rel_parts[0]}/{rel_parts[1]}"
        if crate_id in ("core/ffi", "runtime/review-shm"):
            continue
        cleaned = line_comment_pat.sub("", block_comment_pat.sub("", rs.read_text()))
        domain_extern_c += len(extern_c_pat.findall(cleaned))
if domain_extern_c > MAX_DOMAIN_EXTERN_C:
    violations.append(
        f"domain crates export {domain_extern_c} extern fn symbols outside core/ffi & runtime/review-shm "
        f"(ratchet max {MAX_DOMAIN_EXTERN_C})"
    )

# 7. Anti-Toy Gate B (B1-B10).
anti_toy_script = root / "scripts/check-anti-toy-gates.py"
if not anti_toy_script.is_file():
    violations.append("scripts/check-anti-toy-gates.py missing")
else:
    anti_toy = subprocess.run(
        [sys.executable, str(anti_toy_script), "--root", str(root)],
        capture_output=True,
        text=True,
        check=False,
    )
    if anti_toy.returncode != 0:
        detail = (anti_toy.stderr or anti_toy.stdout).strip()
        violations.extend(detail.splitlines() if detail else ["anti-toy Gate B failed"])

if violations:
    sys.exit("\n".join(violations))
print("Swift storage, single-bridge DAG, and core/ boundary checks passed")
