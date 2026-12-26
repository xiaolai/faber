#!/usr/bin/env python3
"""Parity & Zombie-Code Static Gate for Faber (P1-P5).

Checks fail-closed against contracts/parity-registry.json:
  P1: CLI commands <-> MCP tool registry <-> parity-registry.json (zero drift)
  P2: Key CLI flags/ops match MCP tool definitions and CLI parsers
  P3: Every non-private StudioViewModel method maps to a CLI/engine capability or
      explicit gui_session_only rationale
  P4: Zero unreferenced AppDaemonBridge / AppDaemonBridgeProtocol methods
  P5: Zero resurrected Wave 3 zombie files or symbols
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys

HELP_AND_VERSION_TOKENS = frozenset({"-h", "--help", "help", "-v", "--version", "version"})


def _strip_comments(text: str) -> str:
    """Drop single-line // comments and block /* ... */ comments while preserving lines."""
    out_lines: list[str] = []
    in_block = False
    for line in text.splitlines():
        if in_block:
            end_idx = line.find("*/")
            if end_idx == -1:
                out_lines.append("")
                continue
            line = line[end_idx + 2 :]
            in_block = False
        while "/*" in line:
            start_idx = line.find("/*")
            if "//" in line[:start_idx]:
                break
            end_idx = line.find("*/", start_idx + 2)
            if end_idx == -1:
                line = line[:start_idx]
                in_block = True
                break
            line = line[:start_idx] + line[end_idx + 2 :]
        stripped = line.lstrip()
        if stripped.startswith("//"):
            out_lines.append("")
        else:
            out_lines.append(line)
    return "\n".join(out_lines)


def _extract_balanced_block(text: str, start_idx: int, open_ch: str = "(", close_ch: str = ")") -> str:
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


def _parse_cli_commands(root: Path) -> set[str]:
    parser_path = root / "Sources/FaberCLI/CLIParserCore.swift"
    if not parser_path.is_file():
        return set()
    parser_text = _strip_comments(parser_path.read_text(encoding="utf-8", errors="replace"))
    m = re.search(
        r"static func parse\(_ arguments: \[String\]\) throws -> CLICommand \{.*?switch first \{(.*?)default:",
        parser_text,
        re.S,
    )
    if not m:
        return set()
    cmds: set[str] = set()
    for case_expr in re.findall(r"^\s*case\s+([^:]+):", m.group(1), re.M):
        for lit in re.findall(r'"([^"]+)"', case_expr):
            if lit not in HELP_AND_VERSION_TOKENS:
                cmds.add(lit)
    return cmds


def _parse_mcp_registry(root: Path) -> dict[str, object]:
    mcp_path = root / "Sources/FaberCLI/MCPToolRegistry.swift"
    if not mcp_path.is_file():
        return {}
    text = _strip_comments(mcp_path.read_text(encoding="utf-8", errors="replace"))

    map_match = re.search(r"static let cliToMCPToolMap:\s*\[String:\s*String\]\s*=\s*\[(.*?)\]", text, re.S)
    cli_to_mcp: dict[str, str] = {}
    if map_match:
        for cmd, tool in re.findall(r'"([^"]+)"\s*:\s*"([^"]+)"', map_match.group(1)):
            cli_to_mcp[cmd] = tool

    allow_match = re.search(r"static let cliOnlyAllowlist:\s*Set<String>\s*=\s*\[(.*?)\]", text, re.S)
    allowlist: set[str] = set()
    if allow_match:
        allowlist = set(re.findall(r'"([^"]+)"', allow_match.group(1)))

    op_map: dict[str, set[str]] = {}
    for cmd, _op, tool in re.findall(
        r'CLIOpMapping\(\s*command:\s*"([^"]+)"\s*,\s*op:\s*"([^"]+)"\s*,\s*tool:\s*"([^"]+)"\s*\)',
        text,
    ):
        op_map.setdefault(cmd, set()).add(tool)
    # Review v1/v2 dynamic CLIOpMapping entries map to faber_review_read / faber_review_run.
    if 'CLIOpMapping(command: "review"' in text:
        op_map.setdefault("review", set()).update({"faber_review_read", "faber_review_run"})
    # DesignOp dynamic CLIOpMapping entries map to DesignToolGroup.
    if 'CLIOpMapping(command: "design"' in text:
        design_contract = root / "Sources/FaberProtocol/DesignContract.swift"
        if design_contract.is_file():
            dc_text = _strip_comments(design_contract.read_text(encoding="utf-8", errors="replace"))
            dc_match = re.search(r"enum DesignToolGroup[^{]*\{(.*?)\}", dc_text, re.S)
            if dc_match:
                op_map.setdefault("design", set()).update(re.findall(r'"(faber_design_[a-z_]+)"', dc_match.group(1)))

    legacy_match = re.search(r"static let legacyMacToolNames\s*=\s*\[(.*?)\]", text, re.S)
    legacy_tools = set(re.findall(r'"([^"]+)"', legacy_match.group(1))) if legacy_match else set()

    review_match = re.search(r"static let reviewToolNames\s*=\s*\[(.*?)\]", text, re.S)
    review_tools = set(re.findall(r'"([^"]+)"', review_match.group(1))) if review_match else set()

    tool_blocks: dict[str, str] = {}
    for tm in re.finditer(r'\btool\(\s*"(faber_[a-z0-9_]+)"', text):
        tool_name = tm.group(1)
        start = text.find("(", tm.start())
        block = _extract_balanced_block(text, start, "(", ")")
        # Keep the largest block (full tool definition rather than offlinePortable subset).
        if tool_name not in tool_blocks or len(block) > len(tool_blocks[tool_name]):
            tool_blocks[tool_name] = block

    return {
        "cli_to_mcp": cli_to_mcp,
        "allowlist": allowlist,
        "op_map": op_map,
        "legacy_tools": legacy_tools,
        "review_tools": review_tools,
        "tool_blocks": tool_blocks,
        "raw": text,
    }


def check_p1_cli_mcp_registry_parity(root: Path, registry: dict[str, object]) -> list[str]:
    violations: list[str] = []
    cli_cmds = _parse_cli_commands(root)
    if not cli_cmds:
        return ["[P1] Unable to parse top-level CLI commands from CLIParserCore.swift"]

    mcp = _parse_mcp_registry(root)
    if not mcp:
        return ["[P1] Missing or unreadable MCPToolRegistry.swift"]

    cli_to_mcp: dict[str, str] = mcp["cli_to_mcp"]  # type: ignore[assignment]
    swift_allow: set[str] = mcp["allowlist"]  # type: ignore[assignment]
    op_map: dict[str, set[str]] = mcp["op_map"]  # type: ignore[assignment]
    legacy_tools: set[str] = mcp["legacy_tools"]  # type: ignore[assignment]
    review_tools: set[str] = mcp["review_tools"]  # type: ignore[assignment]

    reg_tools = set(registry.get("mcp_tools") or [])  # type: ignore[arg-type]
    reg_allow: dict[str, str] = dict(registry.get("cli_only_allowlist") or {})  # type: ignore[arg-type]
    reg_cmds: dict[str, dict[str, object]] = dict(registry.get("cli_commands") or {})  # type: ignore[arg-type]

    # Verify design tool names from DesignContract.swift.
    design_tools: set[str] = set()
    dc_path = root / "Sources/FaberProtocol/DesignContract.swift"
    if dc_path.is_file():
        dc_text = _strip_comments(dc_path.read_text(encoding="utf-8", errors="replace"))
        m = re.search(r"enum DesignToolGroup[^{]*\{(.*?)\}", dc_text, re.S)
        if m:
            design_tools = set(re.findall(r'"(faber_design_[a-z_]+)"', m.group(1)))

    swift_tools = legacy_tools | review_tools | design_tools
    for missing in sorted(swift_tools - reg_tools):
        violations.append(f"[P1] MCP tool '{missing}' exists in Swift but is missing from contracts/parity-registry.json")
    for extra in sorted(reg_tools - swift_tools):
        violations.append(f"[P1] contracts/parity-registry.json lists unknown MCP tool '{extra}'")

    for cmd in sorted(swift_allow - set(reg_allow.keys())):
        violations.append(f"[P1] cliOnlyAllowlist command '{cmd}' missing from parity-registry.json cli_only_allowlist")
    for cmd in sorted(set(reg_allow.keys()) - swift_allow):
        violations.append(f"[P1] parity-registry.json cli_only_allowlist command '{cmd}' missing from MCPToolRegistry.swift")
    for cmd, reason in sorted(reg_allow.items()):
        if not isinstance(reason, str) or len(reason.strip()) < 8:
            violations.append(f"[P1] cli_only_allowlist entry '{cmd}' lacks a justification string")

    for cmd in sorted(cli_cmds):
        if cmd not in reg_cmds:
            violations.append(f"[P1] CLI command 'faber {cmd}' missing from parity-registry.json cli_commands")
            continue
        entry = reg_cmds[cmd]
        mode = entry.get("mode")
        if mode == "cli_only_allowlisted":
            if cmd not in swift_allow or cmd not in reg_allow:
                violations.append(f"[P1] 'faber {cmd}' marked cli_only_allowlisted but absent from allowlist")
        elif mode == "mcp_1to1":
            expected = cli_to_mcp.get(cmd)
            if not expected:
                violations.append(f"[P1] 'faber {cmd}' marked mcp_1to1 but absent from MCPToolRegistry.cliToMCPToolMap")
            elif entry.get("mcp_tool") != expected:
                violations.append(
                    f"[P1] 'faber {cmd}' maps to '{entry.get('mcp_tool')}' in registry but '{expected}' in Swift"
                )
        elif mode == "mcp_multi_op":
            expected_set = op_map.get(cmd, set())
            reg_set = set(entry.get("mcp_tools") or [])  # type: ignore[arg-type]
            if not expected_set:
                violations.append(f"[P1] 'faber {cmd}' marked mcp_multi_op but has no CLIOpMapping entries in Swift")
            elif reg_set != expected_set:
                violations.append(
                    f"[P1] 'faber {cmd}' mcp_tools mismatch: registry={sorted(reg_set)} swift={sorted(expected_set)}"
                )
        else:
            violations.append(f"[P1] 'faber {cmd}' has invalid registry mode '{mode}'")

    for cmd in sorted(set(reg_cmds.keys()) - cli_cmds):
        violations.append(f"[P1] parity-registry.json lists CLI command 'faber {cmd}' not parsed in CLIParserCore.swift")

    # Verify sub_allowlist entries still exist in ReviewCommands.swift.
    sub_allow: dict[str, str] = dict(registry.get("sub_allowlist") or {})  # type: ignore[arg-type]
    review_cmd_path = root / "Sources/FaberCLI/ReviewCommands.swift"
    review_cmd_text = _strip_comments(review_cmd_path.read_text(encoding="utf-8", errors="replace")) if review_cmd_path.is_file() else ""
    for sub, reason in sorted(sub_allow.items()):
        if not isinstance(reason, str) or len(reason.strip()) < 8:
            violations.append(f"[P1] sub_allowlist entry '{sub}' lacks a justification string")
        parts = sub.split()
        if len(parts) == 2 and parts[0] == "review":
            if f'"{parts[1]}"' not in review_cmd_text:
                violations.append(f"[P1] sub_allowlist entry '{sub}' no longer found in ReviewCommands.swift")

    return violations


def check_p2_key_flag_contracts(root: Path, registry: dict[str, object]) -> list[str]:
    violations: list[str] = []
    mcp = _parse_mcp_registry(root)
    tool_blocks: dict[str, str] = mcp.get("tool_blocks", {})  # type: ignore[assignment]
    raw_mcp: str = str(mcp.get("raw", ""))

    contracts = list(registry.get("key_flag_contracts") or [])  # type: ignore[arg-type]
    if not contracts:
        return ["[P2] parity-registry.json has empty key_flag_contracts"]

    for item in contracts:
        cid = str(item.get("id", "<unnamed>"))
        cli_file = root / str(item.get("cli_parser_file", ""))
        mcp_tool = str(item.get("mcp_tool", ""))
        mcp_op = item.get("mcp_op")
        flags: dict[str, str] = dict(item.get("flags") or {})

        if not cli_file.is_file():
            violations.append(f"[P2] '{cid}': missing CLI parser file {cli_file.relative_to(root).as_posix()}")
            continue
        cli_text = _strip_comments(cli_file.read_text(encoding="utf-8", errors="replace"))

        block = tool_blocks.get(mcp_tool)
        if not block:
            violations.append(f"[P2] '{cid}': MCP tool '{mcp_tool}' not found in MCPToolRegistry.swift")
            continue

        request_fields: list[str] = list(item.get("request_fields") or [])
        contract_rel = str(item.get("request_contract_file", ""))
        contract_file = root / contract_rel if contract_rel else None
        contract_text = (
            _strip_comments(contract_file.read_text(encoding="utf-8", errors="replace"))
            if contract_file and contract_file.is_file()
            else ""
        )

        review_req_block = ""
        if contract_text:
            m_req = re.search(r"\bstruct\s+ReviewV2Request\b[^{]*\{", contract_text)
            if m_req:
                brace_start = contract_text.find("{", m_req.start())
                review_req_block = _extract_balanced_block(contract_text, brace_start, "{", "}")

        if mcp_op:
            # Verify op is declared in tool's op enum, CLIOpMapping, or matched to the exact
            # accessClass in core/ffi/src/universal.rs for review.v2 tools.
            v2_op_matches_tool = False
            if mcp_tool in ("faber_review_read", "faber_review_run") and contract_text:
                expected_access = 1 if mcp_tool == "faber_review_read" else 2
                m_enum = re.search(r"enum\s+ReviewV2Op\b[^{]*\{", contract_text)
                if m_enum:
                    enum_start = contract_text.find("{", m_enum.start())
                    enum_body = _extract_balanced_block(contract_text, enum_start, "{", "}")
                    m_tag = re.search(rf"\bcase\s+\.{re.escape(str(mcp_op))}\s*:\s*(\d+)", enum_body)
                    if m_tag:
                        op_tag = int(m_tag.group(1))
                        rs_path = root / "core/ffi/src/universal.rs"
                        if rs_path.is_file():
                            rs_text = rs_path.read_text(encoding="utf-8", errors="replace")
                            m_fn = re.search(r"fn\s+faber_review_v2_op_access\b[^{]*\{(.*?)\n\}", rs_text, re.S)
                            if m_fn:
                                fn_body = m_fn.group(1)
                                # Parse match arms `a..=b | c..=d => access,`
                                for arms_expr, acc_str in re.findall(r"([0-9.\s|=]+)=>\s*(\d+)\s*,", fn_body):
                                    matched_tag = False
                                    for part in arms_expr.split("|"):
                                        part = part.strip()
                                        if "..=" in part:
                                            lo, hi = part.split("..=", 1)
                                            if int(lo.strip()) <= op_tag <= int(hi.strip()):
                                                matched_tag = True
                                        elif part.isdigit() and int(part) == op_tag:
                                            matched_tag = True
                                    if matched_tag:
                                        v2_op_matches_tool = int(acc_str) == expected_access
                                        break
            if mcp_tool in ("faber_review_read", "faber_review_run"):
                expected_enum_expr = (
                    'enumProp(v1ReadOps + v2ReadOps,' if mcp_tool == "faber_review_read" else 'enumProp(v1RunOps + v2RunOps,'
                )
                op_registered = expected_enum_expr in block
                if not (v2_op_matches_tool and op_registered):
                    violations.append(
                        f"[P2] '{cid}': review MCP op '{mcp_op}' is not authorized and registered in '{mcp_tool}' op enum"
                    )
            elif f'"{mcp_op}"' not in block and f'op: "{mcp_op}"' not in raw_mcp:
                violations.append(f"[P2] '{cid}': MCP op '{mcp_op}' missing from '{mcp_tool}' definition")

        for cli_flag, mcp_arg in sorted(flags.items()):
            if f'"{cli_flag}"' not in cli_text:
                violations.append(f"[P2] '{cid}': CLI flag '{cli_flag}' missing from {item.get('cli_parser_file')}")
            if f'"{mcp_arg}":' not in block:
                violations.append(f"[P2] '{cid}': MCP property '{mcp_arg}' missing from '{mcp_tool}' schema")

        if request_fields:
            if not review_req_block:
                violations.append(f"[P2] '{cid}': struct ReviewV2Request not found in '{contract_rel}'")
            else:
                for field in request_fields:
                    if not re.search(rf"\bvar\s+{re.escape(field)}\s*:", review_req_block):
                        violations.append(f"[P2] '{cid}': request field '{field}' missing from ReviewV2Request in {contract_rel}")
                    if f'"{field}":' not in block:
                        violations.append(f"[P2] '{cid}': MCP property '{field}' missing from '{mcp_tool}' schema")

    return violations


def check_p3_studio_view_model_parity(root: Path, registry: dict[str, object]) -> list[str]:
    violations: list[str] = []
    svm_path = root / "Sources/FaberPluginIconStudio/UI/StudioViewModel.swift"
    if not svm_path.is_file():
        return ["[P3] Missing Sources/FaberPluginIconStudio/UI/StudioViewModel.swift"]

    svm_text = _strip_comments(svm_path.read_text(encoding="utf-8", errors="replace"))
    found_methods: set[str] = set()
    for line in svm_text.splitlines():
        if re.match(
            r"^\s*(?:@MainActor\s+)?(?:@discardableResult\s+)?(?:public\s+|internal\s+)?func\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(",
            line,
        ):
            if "private " in line or "fileprivate " in line:
                continue
            m = re.search(r"\bfunc\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(", line)
            if m:
                found_methods.add(m.group(1))

    reg_actions: dict[str, dict[str, object]] = dict(registry.get("studio_view_model_actions") or {})  # type: ignore[arg-type]
    cli_cmds = _parse_cli_commands(root)

    engine_path = root / "Sources/FaberPluginIconStudio/CLI/IconStudioEditEngine.swift"
    engine_ops: set[str] = set()
    if engine_path.is_file():
        eng_text = _strip_comments(engine_path.read_text(encoding="utf-8", errors="replace"))
        em = re.search(r"public enum Kind:\s*String[^{]*\{(.*?)\}", eng_text, re.S)
        if em:
            for part in re.findall(r"case\s+([^\n]+)", em.group(1)):
                for token in part.split(","):
                    token = token.strip()
                    if "=" in token:
                        rhs = token.split("=", 1)[1].strip().strip('"')
                        engine_ops.add(rhs)
                    elif token:
                        engine_ops.add(token)

    icon_cmd_path = root / "Sources/FaberPluginIconStudio/CLI/IconCommands.swift"
    compare_ops: set[str] = set()
    if icon_cmd_path.is_file():
        ic_text = _strip_comments(icon_cmd_path.read_text(encoding="utf-8", errors="replace"))
        comp_match = re.search(r"public static func runIconCompare\b.*?\n    \}", ic_text, re.S)
        scope = comp_match.group(0) if comp_match else ic_text
        for case_expr in re.findall(r"^\s*case\s+([^:\n]+?)(?:\s+where\b.*?)?:", scope, re.M):
            for lit in re.findall(r'"([a-z-]+)"', case_expr):
                compare_ops.add(lit)

    for method in sorted(found_methods):
        if method not in reg_actions:
            violations.append(
                f"[P3] StudioViewModel.{method}() is unmapped in parity-registry.json (new CLI-first gap?)"
            )
            continue
        meta = reg_actions[method]
        kind = meta.get("kind")
        if kind == "cli_capability":
            cap = str(meta.get("capability") or "")
            if ":" in cap:
                cmd, sub = cap.split(":", 1)
                if cmd not in cli_cmds:
                    violations.append(f"[P3] StudioViewModel.{method}() references unknown CLI command '{cmd}'")
                elif cmd == "icon-edit" and sub not in engine_ops:
                    violations.append(
                        f"[P3] StudioViewModel.{method}() references unknown IconStudioEditEngine op '{sub}'"
                    )
                elif cmd == "icon-compare" and sub not in compare_ops:
                    violations.append(
                        f"[P3] StudioViewModel.{method}() references unknown icon-compare op '{sub}'"
                    )
            else:
                if cap not in cli_cmds:
                    violations.append(f"[P3] StudioViewModel.{method}() references unknown CLI command '{cap}'")
        elif kind == "gui_session_only":
            reason = meta.get("reason")
            if not isinstance(reason, str) or len(reason.strip()) < 8:
                violations.append(f"[P3] StudioViewModel.{method}() gui_session_only entry lacks justification")
        else:
            violations.append(f"[P3] StudioViewModel.{method}() has invalid mapping kind '{kind}'")

    for stale in sorted(set(reg_actions.keys()) - found_methods):
        violations.append(
            f"[P3] parity-registry.json studio_view_model_actions lists removed method '{stale}'"
        )

    return violations


def check_p4_app_daemon_bridge_used(root: Path) -> list[str]:
    violations: list[str] = []
    bridge_path = root / "Sources/FaberPluginUICraft/LiveWall/AppDaemonBridge.swift"
    if not bridge_path.is_file():
        return ["[P4] Missing Sources/FaberPluginUICraft/LiveWall/AppDaemonBridge.swift"]

    bridge_text = _strip_comments(bridge_path.read_text(encoding="utf-8", errors="replace"))
    declared_methods = sorted(
        set(
            re.findall(
                r"^\s*(?:public\s+|internal\s+|@discardableResult\s+)*(?:static\s+)?func\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(",
                bridge_text,
                re.M,
            )
        )
    )
    if not declared_methods:
        return ["[P4] Failed to parse any methods from AppDaemonBridge.swift"]

    all_swift_texts: list[tuple[Path, str]] = []
    for p in sorted((root / "Sources").rglob("*.swift")):
        all_swift_texts.append((p, _strip_comments(p.read_text(encoding="utf-8", errors="replace"))))

    for method in declared_methods:
        call_re = re.compile(rf"\b{re.escape(method)}\s*\(")
        decl_re = re.compile(rf"\bfunc\s+{re.escape(method)}\s*\(")
        found_call = False
        for p, txt in all_swift_texts:
            for line in txt.splitlines():
                if not call_re.search(line):
                    continue
                if p == bridge_path and decl_re.search(line):
                    continue
                found_call = True
                break
            if found_call:
                break
        if not found_call:
            violations.append(f"[P4] Unreferenced AppDaemonBridge method '{method}()' (0 call sites in Sources/)")

    return violations


def check_p5_zombie_files_and_symbols(root: Path, registry: dict[str, object]) -> list[str]:
    violations: list[str] = []
    zombie_files = list(registry.get("forbidden_zombie_files") or [])  # type: ignore[arg-type]
    zombie_symbols = list(registry.get("forbidden_zombie_symbols") or [])  # type: ignore[arg-type]

    for rel in zombie_files:
        if (root / rel).exists():
            violations.append(f"[P5] Resurrected zombie file detected: {rel}")

    if zombie_symbols and (root / "Sources").is_dir():
        sym_res = [(sym, re.compile(rf"\b{re.escape(sym)}\b")) for sym in zombie_symbols]
        for p in sorted((root / "Sources").rglob("*.swift")):
            rel = p.relative_to(root).as_posix()
            text = _strip_comments(p.read_text(encoding="utf-8", errors="replace"))
            for n, line in enumerate(text.splitlines(), 1):
                for sym, pat in sym_res:
                    if pat.search(line):
                        violations.append(f"[P5] {rel}:{n} resurrected zombie symbol '{sym}'")

    return violations


def run_all_checks(root: Path, registry_path: Path) -> list[str]:
    if not registry_path.is_file():
        return [f"[P0] Missing parity registry: {registry_path}"]
    try:
        registry = json.loads(registry_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        return [f"[P0] Invalid JSON in {registry_path}: {exc}"]

    violations: list[str] = []
    violations.extend(check_p1_cli_mcp_registry_parity(root, registry))
    violations.extend(check_p2_key_flag_contracts(root, registry))
    violations.extend(check_p3_studio_view_model_parity(root, registry))
    violations.extend(check_p4_app_daemon_bridge_used(root))
    violations.extend(check_p5_zombie_files_and_symbols(root, registry))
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
        "--registry",
        type=Path,
        default=None,
        help="Path to parity-registry.json (default: <root>/contracts/parity-registry.json)",
    )
    args = parser.parse_args()
    root = args.root.resolve()
    registry_path = (args.registry or (root / "contracts/parity-registry.json")).resolve()

    violations = run_all_checks(root, registry_path)
    if violations:
        for v in violations:
            print(v, file=sys.stderr)
        print(f"Parity gate FAILED ({len(violations)} violation(s))", file=sys.stderr)
        return 1
    print("Parity gate (P1-P5) passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
