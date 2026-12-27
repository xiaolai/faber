#!/usr/bin/env python3
"""Gate B anti-toy static checks for Faber (B1-B11).

Blocks:
  B1: Dead / write-only @State variables in Sources/FaberApp & Sources/FaberPlugin*
  B2: CLIHelp <-> CLIParserCore top-level subcommand parity drift
  B3: Shrink-only UI raw .localizedDescription ratchet (vs scripts/anti-toy-baseline.json)
  B4: Hardcoded empty AX / TODO stubs in production Sources/
  B5: Direct runners.json readers bypassing MachinesRegistry
  B6: Decision #210 AppKit / CADisplayLink bans in Sources/FaberApp & Sources/FaberPluginHostUI
      (per-match allowlist loaded dynamically from contracts/parity-registry.json)
  B7: Stale "Faber Review" branding & nonexistent "faber daemon install" strings in UI sources
  B8: Hardcoded promoteScar(..., apply: false) / ReviewV2Request.init(..., apply: false) regressions
  B9: Duplicate .keyboardShortcut(...) collisions across CommandGroups, lenses, and plugin shortcutHints
  B10: Sticky hostWindowOptIn persistence (including variable-bound mode) in Sources/
  B11: Process-global setenv(/unsetenv( calls in Tests/**/*.swift (use @TaskLocal / TestFaberEnvironment)
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys

HELP_AND_VERSION_TOKENS = frozenset({"-h", "--help", "help", "-v", "--version", "version"})
CLI_TOPLEVEL_ALIASES = frozenset({"harvest", "smoke"})

STATE_DECL_RE = re.compile(
    r"^\s*@State(?:\s+private|\s+fileprivate|\s+internal)?\s+var\s+([A-Za-z_][A-Za-z0-9_]*)\b"
)
EMPTY_CHILDREN_RE = re.compile(r"""['"]children['"]\s*:\s*\[\s*\]""")
HARDCODED_1080P_RE = re.compile(r"""['"]width['"]\s*:\s*1920\b.*['"]height['"]\s*:\s*1080\b""")
TODO_STUB_RE = re.compile(r"""\bTODO_STUB\b|fatalError\s*\(\s*["']TODO|\bNotImplementedStub\b|FIXME.*stub""", re.I)

RUNNERS_JSON_OWNER_FILES = frozenset({
    "Sources/FaberProtocol/FaberEnvironment.swift",
    "Sources/FaberRuntime/MachinesRegistry.swift",
    "Sources/FaberRuntime/RunnerProfileRegistry.swift",
})
RUNNERS_JSON_HINT_ONLY_ALLOWLIST = frozenset({
    "Sources/FaberCLI/OrthogonalHelp.swift",
    "Sources/FaberDaemonCore/OnboardingService.swift",
    "Sources/FaberDaemonCore/FaberDaemonClient.swift",
    "Sources/FaberDaemon/main.swift",
    "Sources/FaberRuntime/Provisioning/TargetProvisioner.swift",
    "Sources/FaberRuntime/Virtualization/QEMUBackend.swift",
    "Sources/FaberRuntime/Adapters/HarmonyOSLiveAdapter.swift",
})

DECISION_210_DIRS = (
    "Sources/FaberApp",
    "Sources/FaberPluginHostUI",
)
DECISION_210_HARD_BAN_RE = re.compile(
    r"\b(?:CADisplayLink|NSHostingView|NSApplicationDelegate|NSWindow\w*|NSToolbar\w*|NSSavePanel)\b"
)
DECISION_210_APPKIT_TRIGGER_RE = re.compile(r"\b(?:NSApp|NSApplication\.shared|NSOpenPanel)\b")
STALE_BRANDING_RE = re.compile(r"Faber Review")
NONEXISTENT_CLI_RE = re.compile(r"faber daemon install", re.I)
STICKY_HOST_WINDOW_PERSIST_RE = re.compile(
    r"(?:@AppStorage[^\n]*hostWindowOptIn|\.set\([^\n]*hostWindowOptIn|\.activeMode\s*=\s*\.hostWindowOptIn)",
    re.I,
)
TEST_SETENV_RE = re.compile(r"\b(?:setenv|unsetenv)\s*\(")
RUNNERS_JSON_IO_RE = re.compile(
    r"""(?:appendingPathComponent|contentsOf|FileManager|JSONDecoder|JSONEncoder|fileURLWithPath|String\s*\(\s*contentsOf|Data\s*\(\s*contentsOf)"""
)


_COMMENT_OR_STRING_RE = re.compile(
    r'///[^\n]*|//[^\n]*|/\*(?:[^*]|\*(?!/))*\*/|#+"(?:"""[\s\S]*?"""|[\s\S]*?)"#+|"""[\s\S]*?"""|"(?:\\.|[^"\\\n])*"'
)


def strip_c_style_comments(text: str) -> str:
    """Fast regex string-literal-aware comment stripper for Swift (preserves line count)."""
    def _repl(m: re.Match[str]) -> str:
        tok = m.group(0)
        if tok.startswith("//") or tok.startswith("/*"):
            return "\n" * tok.count("\n")
        return tok
    return _COMMENT_OR_STRING_RE.sub(_repl, text)


def strip_c_style_comments_and_strings(text: str) -> str:
    """Strip Swift comments and string literals while preserving line count."""
    def _repl(m: re.Match[str]) -> str:
        return "\n" * m.group(0).count("\n")
    return _COMMENT_OR_STRING_RE.sub(_repl, text)


def _ui_swift_files(root: Path) -> list[Path]:
    files: list[Path] = []
    app_dir = root / "Sources" / "FaberApp"
    if app_dir.is_dir():
        files.extend(sorted(app_dir.rglob("*.swift")))
    sources_dir = root / "Sources"
    if sources_dir.is_dir():
        for plugin_dir in sorted(sources_dir.glob("FaberPlugin*")):
            if plugin_dir.is_dir():
                files.extend(sorted(plugin_dir.rglob("*.swift")))
    return files


def _extract_call_args(text: str, open_paren_idx: int) -> str:
    depth = 0
    in_str = False
    escaped = False
    for idx in range(open_paren_idx, len(text)):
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
        elif ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                return text[open_paren_idx : idx + 1]
    return text[open_paren_idx:]


def _load_appkit_allowlist(root: Path) -> tuple[dict[str, tuple[str, ...]], str | None]:
    registry_path = root / "contracts/parity-registry.json"
    if not registry_path.is_file():
        return {}, f"[B6] Missing parity registry for appkit_allowlist: {registry_path}"
    try:
        data = json.loads(registry_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        return {}, f"[B6] Invalid JSON in parity-registry.json: {exc}"
    raw_map = data.get("appkit_allowlist")
    if not isinstance(raw_map, dict) or not raw_map:
        return {}, "[B6] parity-registry.json appkit_allowlist missing or empty"
    out: dict[str, tuple[str, ...]] = {}
    for rel, snippets in raw_map.items():
        if not isinstance(snippets, list):
            return {}, f"[B6] appkit_allowlist['{rel}'] must be a list of exact snippet strings"
        out[str(rel)] = tuple(str(s) for s in snippets if str(s))
    return out, None


def _load_swift_cache(root: Path) -> list[tuple[str, str, str]]:
    out: list[tuple[str, str, str]] = []
    src = root / "Sources"
    if not src.is_dir():
        return out
    for p in sorted(src.rglob("*.swift")):
        rel = p.relative_to(root).as_posix()
        raw = p.read_text(encoding="utf-8", errors="replace")
        out.append((rel, raw, strip_c_style_comments(raw)))
    return out


def _is_ui_rel(rel: str) -> bool:
    return rel.startswith("Sources/FaberApp/") or bool(re.match(r"^Sources/FaberPlugin[^/]+/", rel))


def check_b1_dead_state(root: Path, cache: list[tuple[str, str, str]] | None = None) -> list[str]:
    violations: list[str] = []
    entries = [(rel, cleaned) for rel, _, cleaned in cache if _is_ui_rel(rel)] if cache is not None else [
        (p.relative_to(root).as_posix(), strip_c_style_comments(p.read_text(encoding="utf-8", errors="replace")))
        for p in _ui_swift_files(root)
    ]
    for rel, cleaned in entries:
        lines = cleaned.splitlines()
        for decl_idx, decl_line in enumerate(lines, 1):
            m = STATE_DECL_RE.match(decl_line)
            if not m:
                continue
            var = m.group(1)
            lhs_assign_re = re.compile(
                rf"(?<![.$\w])(?:self\.)?{re.escape(var)}\b\s*(?:[+\-*/]?=)(?!=)"
            )
            word_re = re.compile(rf"\b{re.escape(var)}\b")
            reads = 0
            for idx, line in enumerate(lines, 1):
                if idx == decl_idx:
                    continue
                if not word_re.search(line):
                    continue
                without_lhs = lhs_assign_re.sub("", line)
                if word_re.search(without_lhs):
                    reads += 1
                    break
            if reads == 0:
                violations.append(
                    f"[B1] {rel}:{decl_idx} dead/write-only @State variable '{var}' (0 reads)"
                )
    return violations


def check_b2_cli_help_parity(root: Path) -> list[str]:
    violations: list[str] = []
    parser_path = root / "Sources/FaberCLI/CLIParserCore.swift"
    cli_help_path = root / "Sources/FaberCLI/CLIHelp.swift"
    orth_help_path = root / "Sources/FaberCLI/OrthogonalHelp.swift"
    if not parser_path.is_file() or not cli_help_path.is_file():
        return ["[B2] Missing CLIParserCore.swift or CLIHelp.swift"]

    parser_text = strip_c_style_comments(parser_path.read_text(encoding="utf-8", errors="replace"))
    m = re.search(
        r"static func parse\(_ arguments: \[String\]\) throws -> CLICommand \{.*?switch first \{(.*?)default:",
        parser_text,
        re.S,
    )
    if not m:
        return ["[B2] Unable to locate CLIParser.parse switch block in CLIParserCore.swift"]

    parsed_cmds: list[str] = []
    for case_expr in re.findall(r"^\s*case\s+([^:]+):", m.group(1), re.M):
        for lit in re.findall(r'"([^"]+)"', case_expr):
            if lit not in HELP_AND_VERSION_TOKENS:
                parsed_cmds.append(lit)

    cli_help_text = strip_c_style_comments(cli_help_path.read_text(encoding="utf-8", errors="replace"))
    orth_help_text = (
        strip_c_style_comments(orth_help_path.read_text(encoding="utf-8", errors="replace"))
        if orth_help_path.is_file()
        else ""
    )

    help_cases: set[str] = set()
    for txt in (cli_help_text, orth_help_text):
        for case_match in re.finditer(r"^\s*case\s+([^:]+):", txt, re.M):
            for lit in re.findall(r'"([^"]+)"', case_match.group(1)):
                help_cases.add(lit)

    default_idx = cli_help_text.rfind("default:")
    if default_idx < 0:
        return ["[B2] Unable to locate default: block in CLIHelp.swift"]
    default_help_text = cli_help_text[default_idx:]
    documented_in_default = set(re.findall(r"\bfaber\s+([a-z][a-z0-9-]*)", default_help_text))

    for cmd in parsed_cmds:
        if cmd in CLI_TOPLEVEL_ALIASES:
            continue
        if cmd not in documented_in_default:
            violations.append(
                f"[B2] CLIHelp.swift default (--help) is missing top-level subcommand 'faber {cmd}' parsed in CLIParserCore.swift"
            )
        if cmd not in help_cases:
            violations.append(
                f"[B2] CLIHelp.swift / OrthogonalHelp.swift is missing 'case \"{cmd}\":' help handler"
            )
    return violations


def check_b3_ui_localized_description_ratchet(
    root: Path,
    baseline_path: Path,
    cache: list[tuple[str, str, str]] | None = None,
) -> list[str]:
    if not baseline_path.is_file():
        return [f"[B3] Missing baseline file: {baseline_path}"]
    baseline_data = json.loads(baseline_path.read_text(encoding="utf-8"))
    cfg = baseline_data.get("ui_raw_localized_description") or {}
    max_total = int(cfg.get("max_total", 0))
    baseline_files: dict[str, int] = dict(cfg.get("files") or {})

    entries = [(rel, raw, cleaned) for rel, raw, cleaned in cache if _is_ui_rel(rel)] if cache is not None else [
        (
            p.relative_to(root).as_posix(),
            (raw := p.read_text(encoding="utf-8", errors="replace")),
            strip_c_style_comments(raw),
        )
        for p in _ui_swift_files(root)
    ]
    total = 0
    file_counts: dict[str, int] = {}
    for rel, raw, cleaned in entries:
        raw_lines = raw.splitlines()
        cleaned_lines = cleaned.splitlines()
        c = 0
        for raw_line, clean_line in zip(raw_lines, cleaned_lines):
            if "FaberErrorCatalog" in clean_line or "faber-allow: raw-error" in raw_line:
                continue
            c += len(re.findall(r"\.localizedDescription\b", clean_line))
        if c:
            file_counts[rel] = c
            total += c

    violations: list[str] = []
    if total > max_total:
        violations.append(
            f"[B3] UI raw .localizedDescription count increased ({total} > baseline {max_total}); route errors through FaberErrorCatalog"
        )
    for rel, count in sorted(file_counts.items()):
        allowed = int(baseline_files.get(rel, 0))
        if count > allowed:
            violations.append(
                f"[B3] {rel} raw .localizedDescription count increased ({count} > baseline {allowed}); route errors through FaberErrorCatalog"
            )
    return violations


def check_b4_anti_stub(root: Path, cache: list[tuple[str, str, str]] | None = None) -> list[str]:
    violations: list[str] = []
    entries = cache if cache is not None else _load_swift_cache(root)
    for rel, raw, cleaned in entries:
        raw_lines = raw.splitlines()
        cleaned_lines = cleaned.splitlines()
        for idx, (raw_line, line) in enumerate(zip(raw_lines, cleaned_lines), 1):
            if "faber-allow: empty-children" in raw_line:
                continue
            if EMPTY_CHILDREN_RE.search(line):
                violations.append(
                    f"[B4] {rel}:{idx} hardcoded empty 'children: []' stub payload in production Sources/"
                )
            if HARDCODED_1080P_RE.search(line):
                window = "\n".join(cleaned_lines[max(0, idx - 15) : idx + 10])
                if "'children': apps" not in window and '"children": apps' not in window:
                    violations.append(
                        f"[B4] {rel}:{idx} hardcoded 1920x1080 stub payload in production Sources/"
                    )
            if TODO_STUB_RE.search(line):
                violations.append(
                    f"[B4] {rel}:{idx} TODO/stub marker in production Sources/"
                )
    return violations


def check_b5_single_registry_sot(root: Path, cache: list[tuple[str, str, str]] | None = None) -> list[str]:
    violations: list[str] = []
    entries = cache if cache is not None else _load_swift_cache(root)
    for rel, _, cleaned in entries:
        if rel in RUNNERS_JSON_OWNER_FILES:
            continue
        for idx, line in enumerate(cleaned.splitlines(), 1):
            if "runners.json" not in line:
                continue
            if rel not in RUNNERS_JSON_HINT_ONLY_ALLOWLIST:
                violations.append(
                    f"[B5] {rel}:{idx} references runners.json outside MachinesRegistry/RunnerProfileRegistry/FaberEnvironment"
                )
            elif RUNNERS_JSON_IO_RE.search(line):
                violations.append(
                    f"[B5] {rel}:{idx} direct runners.json I/O bypassing MachinesRegistry"
                )
    return violations


def _match_covered_by_allowlist(line: str, start: int, end: int, snippets: tuple[str, ...]) -> bool:
    for snippet in snippets:
        search_from = 0
        while True:
            idx = line.find(snippet, search_from)
            if idx < 0:
                break
            if idx <= start and end <= idx + len(snippet):
                return True
            search_from = idx + 1
    return False


def check_b6_decision_210_pure_swiftui(root: Path, cache: list[tuple[str, str, str]] | None = None) -> list[str]:
    violations: list[str] = []
    allowlist, err = _load_appkit_allowlist(root)
    if err:
        return [err]
    entries = cache if cache is not None else _load_swift_cache(root)
    prefixes = tuple(d + "/" for d in DECISION_210_DIRS)
    for rel, _, cleaned in entries:
        if not rel.startswith(prefixes):
            continue
        allowed_snippets = allowlist.get(rel, ())
        for idx, line in enumerate(cleaned.splitlines(), 1):
            hard = DECISION_210_HARD_BAN_RE.search(line)
            if hard:
                violations.append(
                    f"[B6] {rel}:{idx} Decision #210 forbidden AppKit/CADisplayLink symbol '{hard.group(0)}'"
                )
                continue
            for m in DECISION_210_APPKIT_TRIGGER_RE.finditer(line):
                if not _match_covered_by_allowlist(line, m.start(), m.end(), allowed_snippets):
                    violations.append(
                        f"[B6] {rel}:{idx} Decision #210 non-allowlisted AppKit usage '{m.group(0)}': {line.strip()[:100]}"
                    )
    return violations


def check_b7_stale_branding_and_cli_strings(root: Path, cache: list[tuple[str, str, str]] | None = None) -> list[str]:
    violations: list[str] = []
    entries = [(rel, cleaned) for rel, _, cleaned in cache if _is_ui_rel(rel)] if cache is not None else [
        (p.relative_to(root).as_posix(), strip_c_style_comments(p.read_text(encoding="utf-8", errors="replace")))
        for p in _ui_swift_files(root)
    ]
    for rel, cleaned in entries:
        for idx, line in enumerate(cleaned.splitlines(), 1):
            if STALE_BRANDING_RE.search(line):
                violations.append(f"[B7] {rel}:{idx} stale 'Faber Review' branding string in UI source")
            if NONEXISTENT_CLI_RE.search(line):
                violations.append(f"[B7] {rel}:{idx} nonexistent 'faber daemon install' CLI string in UI source")
    return violations


def check_b8_no_hardcoded_promote_scar_apply_false(root: Path, cache: list[tuple[str, str, str]] | None = None) -> list[str]:
    violations: list[str] = []
    entries = cache if cache is not None else _load_swift_cache(root)
    for rel, _, text in entries:
        for m in re.finditer(r"\b(?:promoteScar|ReviewV2Request(?:\.init)?)\s*\(", text):
            open_idx = text.find("(", m.start())
            call_text = _extract_call_args(text, open_idx)
            if m.group(0).startswith("ReviewV2Request") and ".promoteScar" not in call_text:
                continue
            if re.search(r"\bapply\s*:\s*false\b", call_text):
                line_no = text.count("\n", 0, m.start()) + 1
                violations.append(
                    f"[B8] {rel}:{line_no} hardcoded promoteScar(..., apply: false) regression"
                )
    return violations


def _parse_modifiers(raw: str | None) -> tuple[str, ...]:
    if raw is None:
        return ("command",)
    mods = re.findall(r"\.(command|shift|option|control|function|capsLock)\b", raw)
    return tuple(sorted(set(mods)))


def check_b9_duplicate_keyboard_shortcuts(root: Path, cache: list[tuple[str, str, str]] | None = None) -> list[str]:
    violations: list[str] = []
    app_dir = root / "Sources" / "FaberApp"
    if not app_dir.is_dir():
        return violations

    entries = cache if cache is not None else _load_swift_cache(root)
    seen: dict[tuple[str, tuple[str, ...]], str] = {}

    def register(combo: tuple[str, tuple[str, ...]], loc: str) -> None:
        if combo in seen:
            violations.append(
                f"[B9] {loc} duplicate keyboard shortcut '{'+'.join(combo[1])}+{combo[0]}' collides with {seen[combo]}"
            )
        else:
            seen[combo] = loc

    uc_text = next((cleaned for rel, _, cleaned in entries if rel == "Sources/FaberPluginUICraft/UICraftPluginUI.swift"), "")
    if uc_text:
        lens_match = re.search(r"var availableLensDescriptors.*?\{(.*?)\n    \}", uc_text, re.S)
        if lens_match:
            for digit in re.findall(r'case\s+\.\w+\s*:\s*"([0-9a-zA-Z])"', lens_match.group(1)):
                register((digit.lower(), ("command",)), f"UICraftPluginUI.availableLensDescriptors ({digit})")

    for rel, _, txt in entries:
        for m in re.finditer(r'\b(?:let|var)\s+shortcutHint\s*:\s*Character\?\s*=\s*"([0-9a-zA-Z])"', txt):
            line_no = txt.count("\n", 0, m.start()) + 1
            register((m.group(1).lower(), ("command",)), f"{rel}:{line_no} (plugin shortcutHint)")

    shortcut_re = re.compile(
        r'\.keyboardShortcut\(\s*(?:"([^"]+)"|KeyEquivalent\(\s*"([^"]+)"\s*\)|\.(return|escape|space|tab|delete|upArrow|downArrow|leftArrow|rightArrow))'
        r'(?:\s*,\s*modifiers:\s*(\[[^\]]*\]|\.[A-Za-z]+))?\s*\)'
    )
    for rel, _, text in entries:
        if not rel.startswith("Sources/FaberApp/") or "CommandGroup" not in text:
            continue
        for m in shortcut_re.finditer(text):
            key = (m.group(1) or m.group(2) or m.group(3) or "").lower()
            mods = _parse_modifiers(m.group(4))
            line_no = text.count("\n", 0, m.start()) + 1
            register((key, mods), f"{rel}:{line_no}")
    return violations


def check_b10_no_sticky_host_window_opt_in(root: Path, cache: list[tuple[str, str, str]] | None = None) -> list[str]:
    violations: list[str] = []
    entries = cache if cache is not None else _load_swift_cache(root)
    var_assign_re = re.compile(
        r"\b(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)(?:\s*:[^=\n]+)?\s*=\s*(?:[A-Za-z_][A-Za-z0-9_.]*)?\.hostWindowOptIn\b"
    )
    for rel, _, text in entries:
        for m in STICKY_HOST_WINDOW_PERSIST_RE.finditer(text):
            line_no = text.count("\n", 0, m.start()) + 1
            violations.append(
                f"[B10] {rel}:{line_no} sticky hostWindowOptIn persistence forbidden (Decision #254)"
            )
        tainted_vars = {m.group(1) for m in var_assign_re.finditer(text)}
        for m in re.finditer(r"MachinesRegistry\.usePlatformMode\s*\(", text):
            open_idx = text.find("(", m.start())
            call_text = _extract_call_args(text, open_idx)
            line_no = text.count("\n", 0, m.start()) + 1
            if re.search(r"\bmode\s*:\s*(?:[A-Za-z_][A-Za-z0-9_.]*)?\.hostWindowOptIn\b", call_text):
                violations.append(
                    f"[B10] {rel}:{line_no} MachinesRegistry.usePlatformMode must never persist .hostWindowOptIn"
                )
                continue
            mode_var = re.search(r"\bmode\s*:\s*([A-Za-z_][A-Za-z0-9_]*)\b", call_text)
            if mode_var and mode_var.group(1) in tainted_vars:
                violations.append(
                    f"[B10] {rel}:{line_no} MachinesRegistry.usePlatformMode called with variable '{mode_var.group(1)}' assigned .hostWindowOptIn"
                )
    dm_text = next((cleaned for rel, _, cleaned in entries if rel == "Sources/FaberPluginUICraft/Onboarding/HealthDoctorModel.swift"), "")
    if dm_text and "func revertToIsolatedVM()" not in dm_text:
        violations.append("[B10] HealthDoctorModel.swift missing revertToIsolatedVM() reset path")
    return violations


def check_b11_no_test_setenv(root: Path) -> list[str]:
    violations: list[str] = []
    tests_dir = root / "Tests"
    if not tests_dir.is_dir():
        return violations
    for path in sorted(tests_dir.rglob("*.swift")):
        rel = path.relative_to(root).as_posix()
        raw = path.read_text(encoding="utf-8", errors="replace")
        cleaned = strip_c_style_comments_and_strings(raw)
        for idx, line in enumerate(cleaned.splitlines(), 1):
            m = TEST_SETENV_RE.search(line)
            if m:
                fn_name = m.group(0).rstrip("( \t")
                violations.append(
                    f"[B11] {rel}:{idx} process-global {fn_name}(...) call forbidden in Tests/; use @TaskLocal overrides or TestFaberEnvironment.isolated"
                )
    return violations


def run_all_checks(root: Path, baseline_path: Path) -> list[str]:
    cache = _load_swift_cache(root)
    violations: list[str] = []
    violations.extend(check_b1_dead_state(root, cache))
    violations.extend(check_b2_cli_help_parity(root))
    violations.extend(check_b3_ui_localized_description_ratchet(root, baseline_path, cache))
    violations.extend(check_b4_anti_stub(root, cache))
    violations.extend(check_b5_single_registry_sot(root, cache))
    violations.extend(check_b6_decision_210_pure_swiftui(root, cache))
    violations.extend(check_b7_stale_branding_and_cli_strings(root, cache))
    violations.extend(check_b8_no_hardcoded_promote_scar_apply_false(root, cache))
    violations.extend(check_b9_duplicate_keyboard_shortcuts(root, cache))
    violations.extend(check_b10_no_sticky_host_window_opt_in(root, cache))
    violations.extend(check_b11_no_test_setenv(root))
    return violations


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--root",
        type=Path,
        default=Path(__file__).resolve().parents[1],
        help="Repository root to scan (default: parent of scripts/)",
    )
    parser.add_argument(
        "--baseline",
        type=Path,
        default=Path(__file__).resolve().parent / "anti-toy-baseline.json",
        help="Path to shrink-only baseline JSON",
    )
    args = parser.parse_args()
    root = args.root.resolve()
    baseline_path = args.baseline.resolve()

    violations = run_all_checks(root, baseline_path)
    if violations:
        for v in violations:
            print(v, file=sys.stderr)
        print(f"Anti-toy Gate B FAILED ({len(violations)} violation(s))", file=sys.stderr)
        return 1
    print("Anti-toy Gate B (B1-B11) passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
