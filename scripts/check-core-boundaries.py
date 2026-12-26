"""Enforce Faber architectural boundaries & immunity gates (A1, A3, A5 + Gate B)."""
from __future__ import annotations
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

WAIT_UNTIL_EXIT_PATTERN = re.compile(r"\bwaitUntilExit\s*\(")
RAW_PROCESS_PATTERN = re.compile(r"\bProcess\s*\(\s*\)")
LONG_LIVED_PROCESS_ALLOWLIST = {
    "Sources/FaberRuntime/Drivers/PlaywrightBridge.swift",
    "Sources/FaberRuntime/Serve/LoopbackServeManager.swift",
    "Sources/FaberRuntime/Drivers/MobileGuestStartup.swift",
    "Sources/FaberRuntime/RuntimeCommandRunner.swift",
    "Sources/FaberRuntime/Virtualization/QEMUBackend.swift",
    "Sources/FaberDaemonCore/BladeRegistry.swift",
    "Sources/FaberStageCore/FaberStageHotSwap.swift",
    "Sources/FaberRuntime/WarmGuest/MacOSGuestDaemonClient.swift",
    "Sources/FaberRuntime/WarmGuest/WindowsAgentPipeClient.swift",
    "Sources/FaberRuntime/WarmGuest/MobileShellMultiplexer.swift",
    "Sources/FaberRuntime/Drivers/MobileVideo.swift",
    "Sources/FaberDaemonCore/MobileRuntimeCanary.swift",
    "Sources/FaberCore/FaberUpdateService.swift",
    "Sources/FaberDaemonCore/SSHVNCTunnel.swift",
}

STARTER_PATTERN = re.compile(r"com\.example\.starter|Starter\.exe|Faber Starter")
VERSION_LITERAL_PATTERN = re.compile(r'"0\.5\.')
ERROR_DECL_PATTERN = re.compile(r"\b(enum|struct|class)\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*([^{\n]+)")

RATTLE_DEP = re.compile(r"\b(?:rattle|antt)\b", re.IGNORECASE)
FORBIDDEN_BRIDGES = ("core/bridge", "core/kernel-bridge", "core/plugin-bridge")
ACYCLIC_LEAF_CRATES = ("policy", "conformance", "icon")


_COMMENT_OR_STRING_RE = re.compile(
    r'///[^\n]*|//[^\n]*|/\*(?:[^*]|\*(?!/))*\*/|#+"(?:"""[\s\S]*?"""|[\s\S]*?)"#+|"""[\s\S]*?"""|"(?:\\.|[^"\\\n])*"'
)


def strip_c_style_comments(text: str) -> str:
    """Fast regex string-literal-aware comment stripper for Swift/Rust (preserves line count)."""
    def _repl(m: re.Match[str]) -> str:
        tok = m.group(0)
        if tok.startswith("//") or tok.startswith("/*"):
            return "\n" * tok.count("\n")
        return tok
    return _COMMENT_OR_STRING_RE.sub(_repl, text)


def _extract_balanced(text: str, start_idx: int, open_ch: str, close_ch: str) -> str:
    depth = 0
    in_str = False
    escaped = False
    for idx in range(start_idx, len(text)):
        ch = text[idx]
        if in_str:
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == '"':
                in_str = False
            continue
        if ch == '"':
            in_str = True
        elif ch == open_ch:
            depth += 1
        elif ch == close_ch:
            depth -= 1
            if depth == 0:
                return text[start_idx : idx + 1]
    return text[start_idx:]


def _strip_rust_test_modules(text: str) -> str:
    """Drop #[cfg(test)] mod ... { ... } blocks and #[cfg(test)] functions without hiding later code."""
    cleaned = strip_c_style_comments(text)
    out: list[str] = []
    i = 0
    pat = re.compile(r"#\[cfg\(\s*test\s*\)\]")
    while True:
        m = pat.search(cleaned, i)
        if not m:
            out.append(cleaned[i:])
            break
        out.append(cleaned[i : m.start()])
        brace = cleaned.find("{", m.end())
        semi = cleaned.find(";", m.end())
        if brace == -1 or (semi != -1 and semi < brace):
            i = (semi + 1) if semi != -1 else len(cleaned)
        else:
            block = _extract_balanced(cleaned, brace, "{", "}")
            i = brace + len(block)
    return "".join(out)


def _parse_package_target_block(pkg_clean: str, target_name: str) -> str | None:
    pat = re.compile(
        rf"\.(?:executableT|testT|t)arget\s*\((?=[^)]*name:\s*\"{re.escape(target_name)}\")",
        re.S,
    )
    m = pat.search(pkg_clean)
    if not m:
        return None
    paren_open = pkg_clean.find("(", m.start())
    return _extract_balanced(pkg_clean, paren_open, "(", ")")


violations = []

# Cache comment-stripped Swift source texts.
swift_sources: list[tuple[str, str]] = []
for source in sorted((root / "Sources").rglob("*.swift")):
    rel = source.relative_to(root).as_posix()
    swift_sources.append((rel, strip_c_style_comments(source.read_text(encoding="utf-8", errors="replace"))))

# 1. Swift static rules.
for rel, text in swift_sources:
    for n, line in enumerate(text.splitlines(), 1):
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

# 1b. Rust anti-starter lint (properly skips only #[cfg(test)] items, not whole remainder of file).
for rs_file in sorted((root / "core").rglob("src/**/*.rs")):
    rel = rs_file.relative_to(root).as_posix()
    prod_rs = _strip_rust_test_modules(rs_file.read_text(encoding="utf-8", errors="replace"))
    for n, line in enumerate(prod_rs.splitlines(), 1):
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

# 5. Package.swift checks (DirectStudio ban + Gate A3 target DAG invariants).
package_clean = strip_c_style_comments((root / "Package.swift").read_text(encoding="utf-8", errors="replace"))
if "DirectStudio" in package_clean:
    violations.append("Package.swift: retired DirectStudio dual-graph trait must stay removed")

spec_block = _parse_package_target_block(package_clean, "FaberSpecRegistry")
if spec_block is None:
    violations.append("[A3] Package.swift missing FaberSpecRegistry target block")
else:
    if '"FaberRust"' in spec_block or '"RustCore"' in spec_block:
        violations.append("[A3] Package.swift: FaberSpecRegistry must not depend on FaberRust or RustCore")

cli_block = _parse_package_target_block(package_clean, "FaberCLI")
if cli_block is None:
    violations.append("[A3] Package.swift missing FaberCLI target block")
else:
    for banned_dep in ("FaberPluginIconStudio", "FaberStageUI"):
        if f'"{banned_dep}"' in cli_block:
            violations.append(f"[A3] Package.swift: FaberCLI must not depend on {banned_dep}")

# 6. Decision #210 & Wave 3 zombie-file boundary guards.
for zombie in (
    "Sources/FaberPluginUICraft/LiveWall/LiveWallView.swift",
    "Sources/FaberPluginUICraft/LiveWall/LiveWallViewModel.swift",
    "Sources/FaberPluginHostUI/Shell/FaberSidebarWindowCoordinator.swift",
):
    if (root / zombie).exists():
        violations.append(f"{zombie}: resurrected Wave 3 zombie file")

for rel, text in swift_sources:
    if rel.startswith("Sources/FaberApp/") or rel.startswith("Sources/FaberPluginHostUI/"):
        for n, line in enumerate(text.splitlines(), 1):
            if m := re.search(r"\b(?:CADisplayLink|NSHostingView|NSApplicationDelegate|NSWindow\w*)\b", line):
                violations.append(f"{rel}:{n} Decision #210 forbidden UIKit/AppKit symbol '{m.group(0)}'")

# 6b. Wave E C-ABI header consolidation & domain extern "C" ratchet.
MAX_RUST_HEADERS = 7
MAX_DOMAIN_EXTERN_C = 1036
rust_headers = sorted((root / "Sources/FaberRust/include").rglob("*.h"))
if len(rust_headers) > MAX_RUST_HEADERS:
    violations.append(
        f"Sources/FaberRust/include has {len(rust_headers)} .h headers (max {MAX_RUST_HEADERS})"
    )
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
        cleaned = strip_c_style_comments(rs.read_text(encoding="utf-8", errors="replace"))
        domain_extern_c += len(extern_c_pat.findall(cleaned))
if domain_extern_c > MAX_DOMAIN_EXTERN_C:
    violations.append(
        f"domain crates export {domain_extern_c} extern fn symbols outside core/ffi & runtime/review-shm "
        f"(ratchet max {MAX_DOMAIN_EXTERN_C})"
    )

# 6c. Gate A1: Zero unwired proved T2 Rust FFI kernels.
t2_rs_path = root / "core/ffi/src/rebaseline_t2.rs"
if not t2_rs_path.is_file():
    violations.append("[A1] Missing core/ffi/src/rebaseline_t2.rs")
else:
    t2_prod = _strip_rust_test_modules(t2_rs_path.read_text(encoding="utf-8", errors="replace"))
    t2_exports = sorted(set(re.findall(r'\bpub(?:\s+unsafe)?\s+extern\s+"C"\s+fn\s+(faber_t2_[a-z0-9_]+_eval_v1)\b', t2_prod)))
    if not t2_exports:
        violations.append("[A1] Found 0 faber_t2_*_eval_v1 exports in core/ffi/src/rebaseline_t2.rs")
    for sym in t2_exports:
        call_re = re.compile(rf"\b{re.escape(sym)}\s*\(")
        call_sites = [rel for rel, txt in swift_sources if call_re.search(txt)]
        if not call_sites:
            violations.append(f"[A1] Proved T2 FFI kernel '{sym}' has 0 non-test Swift call sites in Sources/")

# 6d. Gate A3: Zero monolith regressions in Sources/FaberApp, Sources/FaberPluginUICraft, and empty stubs.
for rel, text in swift_sources:
    if rel.startswith("Sources/FaberApp/"):
        for n, line in enumerate(text.splitlines(), 1):
            if re.match(r"^\s*(?:@testable\s+)?import\s+(?:FaberDaemonCore|FaberRuntime)\b", line):
                violations.append(f"[A3] {rel}:{n} forbidden monolith import in FaberApp: {line.strip()}")
    if rel.startswith("Sources/FaberPluginUICraft/"):
        for n, line in enumerate(text.splitlines(), 1):
            if m := re.search(r"\b(?:FaberMainWindowView|FaberWorkspaceNavigationState)\b", line):
                violations.append(f"[A3] {rel}:{n} host-shell symbol '{m.group(0)}' leaked back into FaberPluginUICraft")
    for m in re.finditer(r"\bfunc\s+configureFixtureMode\s*\([^)]*\)\s*\{", text):
        brace_open = text.find("{", m.start())
        body = _extract_balanced(text, brace_open, "{", "}")
        if not body[1:-1].strip():
            line_no = text.count("\n", 0, m.start()) + 1
            violations.append(f"[A3] {rel}:{line_no} empty configureFixtureMode stub method body")

# 6e. Gate A5: Zero write-only SHM channels (paired consumer + no unconditional dual-send).
media_hub_path = root / "Sources/FaberDaemonCore/MediaHub.swift"
if not media_hub_path.is_file():
    violations.append("[A5] Missing Sources/FaberDaemonCore/MediaHub.swift")
else:
    hub_text = dict(swift_sources).get("Sources/FaberDaemonCore/MediaHub.swift", "")
    if "publishFrame(" not in hub_text:
        violations.append("[A5] MediaHub.swift missing publishFrame() SHM producer")
    has_validate = any("Fbc2FrameCodec.validate(" in txt for _, txt in swift_sources)
    has_read = any(
        ("readFullFrame(" in txt or "readRange(" in txt)
        for rel, txt in swift_sources
        if rel != "Sources/FaberDaemonCore/MediaHub.swift"
    )
    has_consumer_wiring = any(
        "ReviewShmFrameConsumer(" in txt
        for rel, txt in swift_sources
        if rel.startswith("Sources/FaberPluginUICraft/") or rel.startswith("Sources/FaberApp/")
    )
    if not (has_validate and has_read and has_consumer_wiring):
        violations.append(
            f"[A5] Missing paired non-test SHM consumer (validate={has_validate}, read={has_read}, uiWiring={has_consumer_wiring})"
        )
    # Verify enqueueResolved gates raw inlineFrame inside the `else` branch of `if subscriber.shmCapable`.
    enq_m = re.search(r"\bfunc\s+enqueueResolved\b[^{]*\{", hub_text)
    if not enq_m:
        violations.append("[A5] MediaHub.swift missing enqueueResolved SHM dispatch gate")
    else:
        enq_body = _extract_balanced(hub_text, hub_text.find("{", enq_m.start()), "{", "}")
        shm_if = re.search(r"\bif\s+subscriber\.shmCapable\b", enq_body)
        if not shm_if:
            violations.append("[A5] MediaHub.enqueueResolved missing `if subscriber.shmCapable` branch")
        else:
            # Scan past parenthesized/closure expressions inside the `if` condition to find the real body `{`.
            idx = shm_if.end()
            p_depth = 0
            if_brace = -1
            while idx < len(enq_body):
                ch = enq_body[idx]
                if ch == "(":
                    p_depth += 1
                elif ch == ")":
                    p_depth = max(0, p_depth - 1)
                elif ch == "{" and p_depth == 0:
                    if_brace = idx
                    break
                idx += 1
            if if_brace < 0:
                violations.append("[A5] MediaHub.enqueueResolved missing `if subscriber.shmCapable` body block")
            else:
                if_block = _extract_balanced(enq_body, if_brace, "{", "}")
                after_if = enq_body[if_brace + len(if_block) :]
                if "enqueue(inlineFrame)" in if_block:
                    violations.append("[A5] MediaHub.enqueueResolved dual-sends raw inlineFrame inside shmCapable branch")
                else_m = re.match(r"^\s*else\s*\{", after_if)
                if not else_m:
                    violations.append("[A5] MediaHub.enqueueResolved must restrict raw inlineFrame strictly to the `else` fallback branch")
                else:
                    else_block = _extract_balanced(after_if, after_if.find("{", else_m.start()), "{", "}")
                    if "enqueue(inlineFrame)" not in else_block:
                        violations.append("[A5] MediaHub.enqueueResolved `else` fallback branch missing enqueue(inlineFrame)")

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
print("Swift storage, single-bridge DAG, core/ boundary, and A1/A3/A5 immunity checks passed")
