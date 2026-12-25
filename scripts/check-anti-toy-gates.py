#!/usr/bin/env python3
"""Gate B anti-toy static checks for Faber (B1-B5).

Blocks:
  B1: Dead / write-only @State variables in Sources/FaberApp & Sources/FaberPlugin*
  B2: CLIHelp <-> CLIParserCore top-level subcommand parity drift
  B3: Shrink-only UI raw .localizedDescription ratchet (vs scripts/anti-toy-baseline.json)
  B4: Hardcoded empty AX / TODO stubs in production Sources/
  B5: Direct runners.json readers bypassing MachinesRegistry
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
    "Sources/FaberPluginUICraft/LiveWall/LiveWallView.swift",
    "Sources/FaberPluginUICraft/LiveWall/LiveWallViewModel.swift",
})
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


def run_all_checks(root: Path, baseline_path: Path) -> list[str]:
    violations: list[str] = []
    violations.extend(check_b1_dead_state(root))
    violations.extend(check_b2_cli_help_parity(root))
    violations.extend(check_b3_ui_localized_description_ratchet(root, baseline_path))
    violations.extend(check_b4_anti_stub(root))
    violations.extend(check_b5_single_registry_sot(root))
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
    print("Anti-toy Gate B (B1-B5) passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
