#!/usr/bin/env python3
"""Gate B anti-toy static checks for Faber (B1-B10).

Blocks:
  B1: Dead / write-only @State variables in Sources/FaberApp & Sources/FaberPlugin*
  B2: CLIHelp <-> CLIParserCore top-level subcommand parity drift
  B3: Shrink-only UI raw .localizedDescription ratchet (vs scripts/anti-toy-baseline.json)
  B4: Hardcoded empty AX / TODO stubs in production Sources/
  B5: Direct runners.json readers bypassing MachinesRegistry
  B6: Decision #210 AppKit / CADisplayLink bans in Sources/FaberApp & Sources/FaberPluginHostUI
  B7: Stale "Faber Review" branding & nonexistent "faber daemon install" strings in UI sources
  B8: Hardcoded promoteScar(..., apply: false) regressions in Sources/
  B9: Duplicate .keyboardShortcut(...) collisions in Sources/FaberApp menus
  B10: Sticky hostWindowOptIn persistence regressions in Sources/
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys

HELP_AND_VERSION_TOKENS = frozenset({"-h", "--help", "help", "-v", "--version", "version"})
# Documented shorthand aliases whose canonical commands are already listed in faber --help.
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
DECISION_210_ALLOWLIST: dict[str, tuple[str, ...]] = {
    "Sources/FaberApp/FaberApp.swift": (
        "NSApp?.activate(ignoringOtherApps: true)",
        "NSApp?.terminate(nil)",
        "NSApplication.shared.applicationIconImage",
    ),
    "Sources/FaberApp/Updates/FaberUpdateController.swift": (
        "NSApp?.dockTile.badgeLabel =",
        "NSApp?.terminate(nil)",
    ),
    "Sources/FaberPluginHostUI/FaberPermissionsManager.swift": (
        "NSOpenPanel()",
    ),
}
STALE_BRANDING_RE = re.compile(r"Faber Review")
NONEXISTENT_CLI_RE = re.compile(r"faber daemon install", re.I)
STICKY_HOST_WINDOW_PERSIST_RE = re.compile(
    r"(?:@AppStorage[^\n]*hostWindowOptIn|\.set\([^\n]*hostWindowOptIn|\.activeMode\s*=\s*\.hostWindowOptIn)",
    re.I,
)
RUNNERS_JSON_IO_RE = re.compile(
    r"""(?:appendingPathComponent|contentsOf|FileManager|JSONDecoder|JSONEncoder|fileURLWithPath|String\s*\(\s*contentsOf|Data\s*\(\s*contentsOf)"""
)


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


def check_b1_dead_state(root: Path) -> list[str]:
    violations: list[str] = []
    for path in _ui_swift_files(root):
        rel = path.relative_to(root).as_posix()
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        for decl_idx, decl_line in enumerate(lines, 1):
            if decl_line.lstrip().startswith("//"):
                continue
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
                if line.lstrip().startswith("//"):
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

    parser_text = parser_path.read_text(encoding="utf-8", errors="replace")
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

    cli_help_text = cli_help_path.read_text(encoding="utf-8", errors="replace")
    orth_help_text = (
        orth_help_path.read_text(encoding="utf-8", errors="replace")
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


def check_b3_ui_localized_description_ratchet(root: Path, baseline_path: Path) -> list[str]:
    if not baseline_path.is_file():
        return [f"[B3] Missing baseline file: {baseline_path}"]
    baseline_data = json.loads(baseline_path.read_text(encoding="utf-8"))
    cfg = baseline_data.get("ui_raw_localized_description") or {}
    max_total = int(cfg.get("max_total", 0))
    baseline_files: dict[str, int] = dict(cfg.get("files") or {})

    total = 0
    file_counts: dict[str, int] = {}
    for path in _ui_swift_files(root):
        rel = path.relative_to(root).as_posix()
        c = 0
        for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
            if line.lstrip().startswith("//"):
                continue
            if "FaberErrorCatalog" in line or "faber-allow: raw-error" in line:
                continue
            c += len(re.findall(r"\.localizedDescription\b", line))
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


def check_b4_anti_stub(root: Path) -> list[str]:
    violations: list[str] = []
    sources_dir = root / "Sources"
    if not sources_dir.is_dir():
        return violations
    for path in sorted(sources_dir.rglob("*.swift")):
        rel = path.relative_to(root).as_posix()
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        for idx, line in enumerate(lines, 1):
            stripped = line.lstrip()
            if stripped.startswith("//") or "faber-allow: empty-children" in line:
                continue
            if EMPTY_CHILDREN_RE.search(line):
                violations.append(
                    f"[B4] {rel}:{idx} hardcoded empty 'children: []' stub payload in production Sources/"
                )
            if HARDCODED_1080P_RE.search(line):
                window = "\n".join(lines[max(0, idx - 15) : idx + 10])
                if "'children': apps" not in window and '"children": apps' not in window:
                    violations.append(
                        f"[B4] {rel}:{idx} hardcoded 1920x1080 stub payload in production Sources/"
                    )
            if TODO_STUB_RE.search(line):
                violations.append(
                    f"[B4] {rel}:{idx} TODO/stub marker in production Sources/"
                )
    return violations


def check_b5_single_registry_sot(root: Path) -> list[str]:
    violations: list[str] = []
    sources_dir = root / "Sources"
    if not sources_dir.is_dir():
        return violations
    for path in sorted(sources_dir.rglob("*.swift")):
        rel = path.relative_to(root).as_posix()
        if rel in RUNNERS_JSON_OWNER_FILES:
            continue
        for idx, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            stripped = line.lstrip()
            if stripped.startswith("//"):
                continue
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


def _strip_line_comments(text: str) -> str:
    out: list[str] = []
    for line in text.splitlines():
        if line.lstrip().startswith("//"):
            out.append("")
        else:
            out.append(line)
    return "\n".join(out)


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


def check_b6_decision_210_pure_swiftui(root: Path) -> list[str]:
    violations: list[str] = []
    for rel_dir in DECISION_210_DIRS:
        base = root / rel_dir
        if not base.is_dir():
            continue
        for path in sorted(base.rglob("*.swift")):
            rel = path.relative_to(root).as_posix()
            allowed_snippets = DECISION_210_ALLOWLIST.get(rel, ())
            for idx, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
                if line.lstrip().startswith("//"):
                    continue
                hard = DECISION_210_HARD_BAN_RE.search(line)
                if hard:
                    violations.append(
                        f"[B6] {rel}:{idx} Decision #210 forbidden AppKit/CADisplayLink symbol '{hard.group(0)}'"
                    )
                    continue
                if DECISION_210_APPKIT_TRIGGER_RE.search(line):
                    if not any(snippet in line for snippet in allowed_snippets):
                        violations.append(
                            f"[B6] {rel}:{idx} Decision #210 non-allowlisted AppKit usage: {line.strip()[:100]}"
                        )
    return violations


def check_b7_stale_branding_and_cli_strings(root: Path) -> list[str]:
    violations: list[str] = []
    for path in _ui_swift_files(root):
        rel = path.relative_to(root).as_posix()
        for idx, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            if line.lstrip().startswith("//"):
                continue
            if STALE_BRANDING_RE.search(line):
                violations.append(f"[B7] {rel}:{idx} stale 'Faber Review' branding string in UI source")
            if NONEXISTENT_CLI_RE.search(line):
                violations.append(f"[B7] {rel}:{idx} nonexistent 'faber daemon install' CLI string in UI source")
    return violations


def check_b8_no_hardcoded_promote_scar_apply_false(root: Path) -> list[str]:
    violations: list[str] = []
    sources_dir = root / "Sources"
    if not sources_dir.is_dir():
        return violations
    for path in sorted(sources_dir.rglob("*.swift")):
        rel = path.relative_to(root).as_posix()
        text = _strip_line_comments(path.read_text(encoding="utf-8", errors="replace"))
        for m in re.finditer(r"\b(?:promoteScar|ReviewV2Request)\s*\(", text):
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


def check_b9_duplicate_keyboard_shortcuts(root: Path) -> list[str]:
    violations: list[str] = []
    app_dir = root / "Sources" / "FaberApp"
    if not app_dir.is_dir():
        return violations

    seen: dict[tuple[str, tuple[str, ...]], str] = {}

    # Seed lens digit shortcuts declared in UICraftPluginUI (rendered dynamically as cmd+<digit>).
    uicraft_ui = root / "Sources/FaberPluginUICraft/UICraftPluginUI.swift"
    if uicraft_ui.is_file():
        uc_text = _strip_line_comments(uicraft_ui.read_text(encoding="utf-8", errors="replace"))
        lens_match = re.search(r"var availableLensDescriptors.*?\{(.*?)\n    \}", uc_text, re.S)
        if lens_match:
            for digit in re.findall(r'case\s+\.\w+\s*:\s*"([0-9a-zA-Z])"', lens_match.group(1)):
                combo = (digit.lower(), ("command",))
                seen[combo] = f"UICraftPluginUI.availableLensDescriptors ({digit})"

    shortcut_re = re.compile(
        r'\.keyboardShortcut\(\s*(?:"([^"]+)"|KeyEquivalent\(\s*"([^"]+)"\s*\)|\.(return|escape|space|tab|delete|upArrow|downArrow|leftArrow|rightArrow))'
        r'(?:\s*,\s*modifiers:\s*(\[[^\]]*\]|\.[A-Za-z]+))?\s*\)'
    )
    for path in sorted(app_dir.rglob("*.swift")):
        rel = path.relative_to(root).as_posix()
        # Scope menu collision checks to files that declare CommandGroup / menu commands.
        raw_text = path.read_text(encoding="utf-8", errors="replace")
        if "CommandGroup" not in raw_text:
            continue
        text = _strip_line_comments(raw_text)
        for m in shortcut_re.finditer(text):
            key = (m.group(1) or m.group(2) or m.group(3) or "").lower()
            mods = _parse_modifiers(m.group(4))
            combo = (key, mods)
            line_no = text.count("\n", 0, m.start()) + 1
            loc = f"{rel}:{line_no}"
            if combo in seen:
                violations.append(
                    f"[B9] {loc} duplicate keyboard shortcut '{'+'.join(mods)}+{key}' collides with {seen[combo]}"
                )
            else:
                seen[combo] = loc
    return violations


def check_b10_no_sticky_host_window_opt_in(root: Path) -> list[str]:
    violations: list[str] = []
    sources_dir = root / "Sources"
    if not sources_dir.is_dir():
        return violations
    for path in sorted(sources_dir.rglob("*.swift")):
        rel = path.relative_to(root).as_posix()
        text = _strip_line_comments(path.read_text(encoding="utf-8", errors="replace"))
        for m in STICKY_HOST_WINDOW_PERSIST_RE.finditer(text):
            line_no = text.count("\n", 0, m.start()) + 1
            violations.append(
                f"[B10] {rel}:{line_no} sticky hostWindowOptIn persistence forbidden (Decision #254)"
            )
        for m in re.finditer(r"MachinesRegistry\.usePlatformMode\s*\(", text):
            open_idx = text.find("(", m.start())
            call_text = _extract_call_args(text, open_idx)
            if re.search(r"\bmode\s*:\s*\.hostWindowOptIn\b", call_text):
                line_no = text.count("\n", 0, m.start()) + 1
                violations.append(
                    f"[B10] {rel}:{line_no} MachinesRegistry.usePlatformMode must never persist .hostWindowOptIn"
                )
    doctor_model = root / "Sources/FaberPluginUICraft/Onboarding/HealthDoctorModel.swift"
    if doctor_model.is_file():
        dm_text = _strip_line_comments(doctor_model.read_text(encoding="utf-8", errors="replace"))
        if "func revertToIsolatedVM()" not in dm_text:
            violations.append("[B10] HealthDoctorModel.swift missing revertToIsolatedVM() reset path")
    return violations


def run_all_checks(root: Path, baseline_path: Path) -> list[str]:
    violations: list[str] = []
    violations.extend(check_b1_dead_state(root))
    violations.extend(check_b2_cli_help_parity(root))
    violations.extend(check_b3_ui_localized_description_ratchet(root, baseline_path))
    violations.extend(check_b4_anti_stub(root))
    violations.extend(check_b5_single_registry_sot(root))
    violations.extend(check_b6_decision_210_pure_swiftui(root))
    violations.extend(check_b7_stale_branding_and_cli_strings(root))
    violations.extend(check_b8_no_hardcoded_promote_scar_apply_false(root))
    violations.extend(check_b9_duplicate_keyboard_shortcuts(root))
    violations.extend(check_b10_no_sticky_host_window_opt_in(root))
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
    print("Anti-toy Gate B (B1-B10) passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
