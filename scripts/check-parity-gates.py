#!/usr/bin/env python3
"""Parity, Blade-Manifest & Zombie-Code Static Gate for Faber (P1-P5, A2).

Checks fail-closed against contracts/parity-registry.json:
  P1: CLI commands <-> MCP tool registry <-> parity-registry.json (zero drift)
  P2: Key CLI flags/ops/positional usage match scoped CLI parsers & MCP tool definitions
  P3: Every non-private StudioViewModel method (across class & extensions) maps to a
      CLI/engine capability or explicit gui_session_only rationale
  P4: Zero unreferenced AppDaemonBridge / AppDaemonBridgeProtocol methods
  P5: Zero resurrected Wave 3 zombie files or symbols (non-empty lists enforced)
  A2: Honest built-in blade.json manifests (uiTier, permissions.exec vs subprocess)
      and rendered Tier-1 engine coverage in UniversalReviewView.swift
"""
from __future__ import annotations

import argparse
import ast
import json
from pathlib import Path
import re
import sys

_SCRIPTS_DIR = str(Path(__file__).resolve().parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from _swift_lex import strip_comments as strip_c_style_comments  # noqa: E402

HELP_AND_VERSION_TOKENS = frozenset({"-h", "--help", "help", "-v", "--version", "version"})
BUILTIN_TIER2_LENS_MAP: dict[str, str] = {
    "faber.icon-asset": "icon",
    "faber.stage-mock": "stage",
}

_SUBPROCESS_FUNCS = frozenset({
    "run",
    "Popen",
    "call",
    "check_call",
    "check_output",
    "getoutput",
    "getstatusoutput",
})
_OS_EXEC_FUNCS = frozenset({
    "system",
    "popen",
    "fork",
    "forkpty",
    "posix_spawn",
    "posix_spawnp",
    "execl",
    "execle",
    "execlp",
    "execlpe",
    "execv",
    "execve",
    "execvp",
    "execvpe",
    "spawnl",
    "spawnle",
    "spawnlp",
    "spawnlpe",
    "spawnv",
    "spawnve",
    "spawnvp",
    "spawnvpe",
})
_ASYNCIO_EXEC_FUNCS = frozenset({
    "create_subprocess_exec",
    "create_subprocess_shell",
})


def _attr_chain(node: ast.AST) -> tuple[str, list[str]] | None:
    """Return (root_name, [attr1, attr2, ...]) for a dotted attribute expression, else None."""
    attrs: list[str] = []
    cur = node
    while isinstance(cur, ast.Attribute):
        attrs.append(cur.attr)
        cur = cur.value
    if isinstance(cur, ast.Name):
        attrs.reverse()
        return cur.id, attrs
    return None


def find_python_exec_calls(source: str) -> list[str]:
    """Return detected subprocess/exec calls via Python AST, tracking import aliases.

    Raises SyntaxError if `source` is not valid Python so callers fail closed.
    """
    tree = ast.parse(source)
    module_aliases: dict[str, str] = {}
    direct_exec: dict[str, str] = {}

    def _resolve_target(node: ast.AST) -> str | None:
        if isinstance(node, ast.Name):
            return direct_exec.get(node.id)
        if isinstance(node, ast.Attribute):
            chain = _attr_chain(node)
            if chain is None:
                return None
            root_name, attrs = chain
            mod = module_aliases.get(root_name)
            if mod is None:
                return None
            if mod == "subprocess" and len(attrs) == 1 and attrs[0] in _SUBPROCESS_FUNCS:
                return f"subprocess.{attrs[0]}"
            if mod in ("os", "posix") and len(attrs) == 1 and attrs[0] in _OS_EXEC_FUNCS:
                return f"{mod}.{attrs[0]}"
            if mod == "pty" and attrs == ["spawn"]:
                return "pty.spawn"
            if mod == "asyncio":
                if len(attrs) == 1 and attrs[0] in _ASYNCIO_EXEC_FUNCS:
                    return f"asyncio.{attrs[0]}"
                if len(attrs) == 2 and attrs[0] == "subprocess" and attrs[1] in _ASYNCIO_EXEC_FUNCS:
                    return f"asyncio.subprocess.{attrs[1]}"
            if mod == "asyncio.subprocess" and len(attrs) == 1 and attrs[0] in _ASYNCIO_EXEC_FUNCS:
                return f"asyncio.subprocess.{attrs[0]}"
        return None

    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for alias in node.names:
                mod = alias.name
                bound = alias.asname or mod.split(".")[0]
                target_mod = mod if alias.asname else mod.split(".")[0]
                module_aliases[bound] = target_mod
        elif isinstance(node, ast.ImportFrom):
            mod = node.module or ""
            for alias in node.names:
                orig = alias.name
                local = alias.asname or orig
                if orig == "*":
                    if mod == "subprocess":
                        for fn in _SUBPROCESS_FUNCS:
                            direct_exec[fn] = f"subprocess.{fn}"
                    elif mod in ("os", "posix"):
                        for fn in _OS_EXEC_FUNCS:
                            direct_exec[fn] = f"{mod}.{fn}"
                    elif mod == "pty":
                        direct_exec["spawn"] = "pty.spawn"
                    elif mod in ("asyncio", "asyncio.subprocess"):
                        for fn in _ASYNCIO_EXEC_FUNCS:
                            direct_exec[fn] = f"{mod}.{fn}"
                    continue
                if mod == "subprocess" and orig in _SUBPROCESS_FUNCS:
                    direct_exec[local] = f"subprocess.{orig}"
                elif mod in ("os", "posix") and orig in _OS_EXEC_FUNCS:
                    direct_exec[local] = f"{mod}.{orig}"
                elif mod == "pty" and orig == "spawn":
                    direct_exec[local] = "pty.spawn"
                elif mod in ("asyncio", "asyncio.subprocess") and orig in _ASYNCIO_EXEC_FUNCS:
                    direct_exec[local] = f"{mod}.{orig}"
                elif mod == "asyncio" and orig == "subprocess":
                    module_aliases[local] = "asyncio.subprocess"

    found: list[str] = []

    class _Visitor(ast.NodeVisitor):
        def visit_Assign(self, node: ast.Assign) -> None:
            resolved = _resolve_target(node.value)
            if resolved:
                for tgt in node.targets:
                    if isinstance(tgt, ast.Name):
                        direct_exec[tgt.id] = resolved
            self.generic_visit(node)

        def visit_Call(self, node: ast.Call) -> None:
            resolved = _resolve_target(node.func)
            if resolved:
                found.append(f"{resolved} (line {node.lineno})")
            self.generic_visit(node)

    _Visitor().visit(tree)
    return found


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


def _extract_swift_func_body(text: str, func_name: str) -> str | None:
    m = re.search(rf"\bfunc\s+{re.escape(func_name)}\s*\(", text)
    if not m:
        return None
    paren_open = text.find("(", m.start())
    sig_params = _extract_balanced_block(text, paren_open, "(", ")")
    brace_search_start = paren_open + len(sig_params)
    brace_open = text.find("{", brace_search_start)
    if brace_open < 0:
        return None
    return _extract_balanced_block(text, brace_open, "{", "}")


def _parse_cli_commands(root: Path) -> set[str]:
    parser_path = root / "Sources/FaberCLI/CLIParserCore.swift"
    if not parser_path.is_file():
        return set()
    parser_text = strip_c_style_comments(parser_path.read_text(encoding="utf-8", errors="replace"))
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


def _parse_review_v2_access_map(root: Path) -> dict[str, int]:
    """Return {ReviewV2Op.caseName: accessClass} from ReviewV2Contract.swift + core/ffi/src/universal.rs."""
    contract_path = root / "Sources/FaberProtocol/ReviewV2Contract.swift"
    rs_path = root / "core/ffi/src/universal.rs"
    if not contract_path.is_file() or not rs_path.is_file():
        return {}
    contract_text = strip_c_style_comments(contract_path.read_text(encoding="utf-8", errors="replace"))
    m_enum = re.search(r"enum\s+ReviewV2Op\b[^{]*\{", contract_text)
    if not m_enum:
        return {}
    enum_body = _extract_balanced_block(contract_text, contract_text.find("{", m_enum.start()), "{", "}")
    rs_text = strip_c_style_comments(rs_path.read_text(encoding="utf-8", errors="replace"))
    m_fn = re.search(r"fn\s+faber_review_v2_op_access\b[^{]*\{(.*?)\n\}", rs_text, re.S)
    if not m_fn:
        return {}
    fn_body = m_fn.group(1)
    arms: list[tuple[str, int]] = [
        (arms_expr, int(acc_str))
        for arms_expr, acc_str in re.findall(r"([0-9.\s|=]+)=>\s*(\d+)\s*,", fn_body)
    ]

    def resolve_access(tag: int) -> int:
        for arms_expr, acc in arms:
            for part in arms_expr.split("|"):
                part = part.strip()
                if "..=" in part:
                    lo, hi = part.split("..=", 1)
                    if int(lo.strip()) <= tag <= int(hi.strip()):
                        return acc
                elif part.isdigit() and int(part) == tag:
                    return acc
        return 255

    result: dict[str, int] = {}
    for op_name, tag_str in re.findall(r"\bcase\s+\.([A-Za-z0-9_]+)\s*:\s*(\d+)", enum_body):
        result[op_name] = resolve_access(int(tag_str))
    return result


def _parse_mcp_registry(root: Path) -> dict[str, object]:
    mcp_path = root / "Sources/FaberCLI/MCPToolRegistry.swift"
    if not mcp_path.is_file():
        return {}
    text = strip_c_style_comments(mcp_path.read_text(encoding="utf-8", errors="replace"))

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

    # Dynamically verify review v1 + v2 mappings from actual Swift/Rust declarations.
    v2_access = _parse_review_v2_access_map(root)
    if re.search(r"let\s+v1Mappings\s*=\s*ReviewOp\.allCases", text) and re.search(
        r"let\s+v2Mappings\s*=\s*ReviewV2Op\.allCases", text
    ):
        if any(acc == 1 for acc in v2_access.values()) and 'tool: "faber_review_read"' in text:
            op_map.setdefault("review", set()).add("faber_review_read")
        if any(acc == 2 for acc in v2_access.values()) and 'tool: "faber_review_run"' in text:
            op_map.setdefault("review", set()).add("faber_review_run")

    # Dynamically verify design mappings from DesignContract.swift + DesignOp.descriptors.
    design_contract = root / "Sources/FaberProtocol/DesignContract.swift"
    if (
        design_contract.is_file()
        and re.search(r"let\s+design\s*=\s*DesignOp\.descriptors\(for:\s*profile\)", text)
        and 'CLIOpMapping(command: "design"' in text
    ):
        dc_text = strip_c_style_comments(design_contract.read_text(encoding="utf-8", errors="replace"))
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
    tool_blocks: dict[str, str] = mcp["tool_blocks"]  # type: ignore[assignment]

    reg_tools = set(registry.get("mcp_tools") or [])  # type: ignore[arg-type]
    reg_allow: dict[str, str] = dict(registry.get("cli_only_allowlist") or {})  # type: ignore[arg-type]
    reg_cmds: dict[str, dict[str, object]] = dict(registry.get("cli_commands") or {})  # type: ignore[arg-type]

    design_tools: set[str] = set()
    dc_path = root / "Sources/FaberProtocol/DesignContract.swift"
    if dc_path.is_file():
        dc_text = strip_c_style_comments(dc_path.read_text(encoding="utf-8", errors="replace"))
        m = re.search(r"enum DesignToolGroup[^{]*\{(.*?)\}", dc_text, re.S)
        if m:
            design_tools = set(re.findall(r'"(faber_design_[a-z_]+)"', m.group(1)))

    swift_tools = legacy_tools | review_tools | design_tools
    for missing in sorted(swift_tools - reg_tools):
        violations.append(f"[P1] MCP tool '{missing}' exists in Swift but is missing from contracts/parity-registry.json")
    for extra in sorted(reg_tools - swift_tools):
        violations.append(f"[P1] contracts/parity-registry.json lists unknown MCP tool '{extra}'")
    # Verify every listed tool actually has a `tool("...")` definition in MCPToolRegistry.swift.
    for tool_name in sorted(swift_tools):
        if tool_name not in tool_blocks:
            violations.append(f"[P1] MCP tool '{tool_name}' lacks an actual tool(\"{tool_name}\", ...) definition in MCPToolRegistry.swift")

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

    sub_allow: dict[str, str] = dict(registry.get("sub_allowlist") or {})  # type: ignore[arg-type]
    review_cmd_path = root / "Sources/FaberCLI/ReviewCommands.swift"
    review_cmd_text = (
        strip_c_style_comments(review_cmd_path.read_text(encoding="utf-8", errors="replace"))
        if review_cmd_path.is_file()
        else ""
    )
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
    v2_access = _parse_review_v2_access_map(root)

    contracts = list(registry.get("key_flag_contracts") or [])  # type: ignore[arg-type]
    if not contracts:
        return ["[P2] parity-registry.json has empty key_flag_contracts"]

    for item in contracts:
        cid = str(item.get("id", "<unnamed>"))
        cli_file = root / str(item.get("cli_parser_file", ""))
        parser_func = str(item.get("cli_parser_func") or "")
        mcp_tool = str(item.get("mcp_tool", ""))
        mcp_op = item.get("mcp_op")
        flags: dict[str, str] = dict(item.get("flags") or {})
        positional_usage = str(item.get("positional_usage") or "")

        if not cli_file.is_file():
            violations.append(f"[P2] '{cid}': missing CLI parser file {cli_file.relative_to(root).as_posix()}")
            continue
        cli_text = strip_c_style_comments(cli_file.read_text(encoding="utf-8", errors="replace"))
        if parser_func:
            scoped_cli_text = _extract_swift_func_body(cli_text, parser_func)
            if scoped_cli_text is None:
                violations.append(f"[P2] '{cid}': parser function '{parser_func}' not found in {item.get('cli_parser_file')}")
                continue
        else:
            scoped_cli_text = cli_text

        block = tool_blocks.get(mcp_tool)
        if not block:
            violations.append(f"[P2] '{cid}': MCP tool '{mcp_tool}' not found in MCPToolRegistry.swift")
            continue

        request_fields: list[str] = list(item.get("request_fields") or [])
        contract_rel = str(item.get("request_contract_file", ""))
        contract_file = root / contract_rel if contract_rel else None
        contract_text = (
            strip_c_style_comments(contract_file.read_text(encoding="utf-8", errors="replace"))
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
            if mcp_tool in ("faber_review_read", "faber_review_run"):
                expected_access = 1 if mcp_tool == "faber_review_read" else 2
                actual_access = v2_access.get(str(mcp_op), 255)
                expected_enum_expr = (
                    "enumProp(v1ReadOps + v2ReadOps,"
                    if mcp_tool == "faber_review_read"
                    else "enumProp(v1RunOps + v2RunOps,"
                )
                if actual_access != expected_access or expected_enum_expr not in block:
                    violations.append(
                        f"[P2] '{cid}': review MCP op '{mcp_op}' is not authorized and registered in '{mcp_tool}' op enum"
                    )
            elif f'"{mcp_op}"' not in block and f'op: "{mcp_op}"' not in raw_mcp:
                violations.append(f"[P2] '{cid}': MCP op '{mcp_op}' missing from '{mcp_tool}' definition")

        if positional_usage and positional_usage not in scoped_cli_text:
            violations.append(
                f"[P2] '{cid}': positional usage '{positional_usage}' not found in {parser_func or item.get('cli_parser_file')}"
            )

        for cli_flag, mcp_arg in sorted(flags.items()):
            if f'"{cli_flag}"' not in scoped_cli_text:
                violations.append(
                    f"[P2] '{cid}': CLI flag '{cli_flag}' missing from {item.get('cli_parser_file')}::{parser_func or '*'}"
                )
            if f'"{mcp_arg}":' not in block:
                violations.append(f"[P2] '{cid}': MCP property '{mcp_arg}' missing from '{mcp_tool}' schema")

        if request_fields:
            if not review_req_block:
                violations.append(f"[P2] '{cid}': struct ReviewV2Request not found in '{contract_rel}'")
            else:
                for field in request_fields:
                    if not re.search(rf"\bvar\s+{re.escape(field)}\s*:", review_req_block):
                        violations.append(
                            f"[P2] '{cid}': request field '{field}' missing from ReviewV2Request in {contract_rel}"
                        )
                    if f'"{field}":' not in block:
                        violations.append(f"[P2] '{cid}': MCP property '{field}' missing from '{mcp_tool}' schema")

    return violations


_FUNC_DECL_RE = re.compile(
    r"(?:^|\n)[ \t]*(?:@[A-Za-z_][A-Za-z0-9_]*(?:\([^)]*\))?[ \t]+)*"
    r"((?:(?:public|internal|open|package|private|fileprivate|static|class|final|nonisolated|override|mutating)[ \t]+)*)"
    r"func[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]*\("
)


def _extract_non_private_methods_from_body(body: str) -> set[str]:
    """Extract non-private func names from a Swift class/extension body (handles multiline signatures)."""
    methods: set[str] = set()
    depth = 0
    i = 0
    n = len(body)
    buf: list[str] = []
    while i < n:
        ch = body[i]
        if ch == "{":
            if depth == 1:
                header = "".join(buf)
                matches = list(_FUNC_DECL_RE.finditer(header))
                if matches:
                    m = matches[-1]
                    mods = m.group(1)
                    if not re.search(r"\b(?:private|fileprivate)\b", mods):
                        methods.add(m.group(2))
                buf.clear()
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 1:
                buf.clear()
        elif depth == 1:
            if ch == ";":
                buf.clear()
            else:
                buf.append(ch)
        i += 1
    return methods


def check_p3_studio_view_model_parity(root: Path, registry: dict[str, object]) -> list[str]:
    violations: list[str] = []
    svm_path = root / "Sources/FaberPluginIconStudio/UI/StudioViewModel.swift"
    if not svm_path.is_file():
        return ["[P3] Missing Sources/FaberPluginIconStudio/UI/StudioViewModel.swift"]

    found_methods: set[str] = set()
    icon_studio_dir = root / "Sources/FaberPluginIconStudio"
    for p in sorted(icon_studio_dir.rglob("*.swift")):
        cleaned = strip_c_style_comments(p.read_text(encoding="utf-8", errors="replace"))
        for tm in re.finditer(r"\b(?:class|extension)\s+StudioViewModel\b[^{]*\{", cleaned):
            brace_open = cleaned.find("{", tm.start())
            if brace_open < 0:
                continue
            body = _extract_balanced_block(cleaned, brace_open, "{", "}")
            found_methods.update(_extract_non_private_methods_from_body(body))

    reg_actions: dict[str, dict[str, object]] = dict(registry.get("studio_view_model_actions") or {})  # type: ignore[arg-type]
    cli_cmds = _parse_cli_commands(root)

    engine_path = root / "Sources/FaberIconCore/CLI/IconStudioEditEngine.swift"
    engine_ops: set[str] = set()
    if engine_path.is_file():
        eng_text = strip_c_style_comments(engine_path.read_text(encoding="utf-8", errors="replace"))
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

    icon_cmd_path = root / "Sources/FaberIconCore/CLI/IconCommands.swift"
    compare_ops: set[str] = set()
    if icon_cmd_path.is_file():
        ic_text = strip_c_style_comments(icon_cmd_path.read_text(encoding="utf-8", errors="replace"))
        comp_body = _extract_swift_func_body(ic_text, "runIconCompare") or ic_text
        for case_expr in re.findall(r"^\s*case\s+([^:\n]+?)(?:\s+where\b.*?)?:", comp_body, re.M):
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


def _load_swift_cache(root: Path) -> list[tuple[str, str, str]]:
    """Read and comment-strip every Sources/**/*.swift file once: (rel, raw, cleaned)."""
    out: list[tuple[str, str, str]] = []
    src_dir = root / "Sources"
    if not src_dir.is_dir():
        return out
    for p in sorted(src_dir.rglob("*.swift")):
        rel = p.relative_to(root).as_posix()
        raw = p.read_text(encoding="utf-8", errors="replace")
        out.append((rel, raw, strip_c_style_comments(raw)))
    return out


def check_p4_app_daemon_bridge_used(
    root: Path,
    swift_cache: list[tuple[str, str, str]] | None = None,
) -> list[str]:
    violations: list[str] = []
    bridge_path = root / "Sources/FaberPluginUICraft/LiveWall/AppDaemonBridge.swift"
    if not bridge_path.is_file():
        return ["[P4] Missing Sources/FaberPluginUICraft/LiveWall/AppDaemonBridge.swift"]

    cache = swift_cache if swift_cache is not None else _load_swift_cache(root)
    bridge_rel = "Sources/FaberPluginUICraft/LiveWall/AppDaemonBridge.swift"
    bridge_text = next((cleaned for rel, _, cleaned in cache if rel == bridge_rel), "")
    if not bridge_text:
        bridge_text = strip_c_style_comments(bridge_path.read_text(encoding="utf-8", errors="replace"))
    declared_methods = sorted(
        set(
            re.findall(
                r"\bfunc\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(",
                bridge_text,
            )
        )
    )
    if not declared_methods:
        return ["[P4] Failed to parse any methods from AppDaemonBridge.swift"]

    all_swift_texts = [cleaned for _, _, cleaned in cache]

    for method in declared_methods:
        call_re = re.compile(rf"(?<!func )(?<!\w){re.escape(method)}\s*\(")
        decl_prefix_re = re.compile(r"\bfunc\s+$")
        found_call = False
        for txt in all_swift_texts:
            for m in call_re.finditer(txt):
                prefix = txt[max(0, m.start() - 16) : m.start()]
                if decl_prefix_re.search(prefix):
                    continue
                found_call = True
                break
            if found_call:
                break
        if not found_call:
            violations.append(f"[P4] Unreferenced AppDaemonBridge method '{method}()' (0 call sites in Sources/)")

    return violations


def check_p5_zombie_files_and_symbols(
    root: Path,
    registry: dict[str, object],
    swift_cache: list[tuple[str, str, str]] | None = None,
) -> list[str]:
    violations: list[str] = []
    zombie_files = list(registry.get("forbidden_zombie_files") or [])  # type: ignore[arg-type]
    zombie_symbols = list(registry.get("forbidden_zombie_symbols") or [])  # type: ignore[arg-type]

    if not zombie_files:
        violations.append("[P5] contracts/parity-registry.json forbidden_zombie_files must be non-empty")
    if not zombie_symbols:
        violations.append("[P5] contracts/parity-registry.json forbidden_zombie_symbols must be non-empty")

    for rel in zombie_files:
        if (root / rel).exists():
            violations.append(f"[P5] Resurrected zombie file detected: {rel}")

    if zombie_symbols and (root / "Sources").is_dir():
        cache = swift_cache if swift_cache is not None else _load_swift_cache(root)
        sym_res = [(sym, re.compile(rf"\b{re.escape(sym)}\b")) for sym in zombie_symbols]
        for rel, _, text in cache:
            for n, line in enumerate(text.splitlines(), 1):
                for sym, pat in sym_res:
                    if pat.search(line):
                        violations.append(f"[P5] {rel}:{n} resurrected zombie symbol '{sym}'")

    return violations


def _collect_registered_lens_ids(
    root: Path,
    swift_cache: list[tuple[str, str, str]] | None = None,
) -> set[str]:
    cache = swift_cache if swift_cache is not None else _load_swift_cache(root)
    lens_ids: set[str] = set()
    for _, _, txt in cache:
        for m in re.finditer(r'\b(?:static\s+)?let\s+lensID(?:\s*:\s*String)?\s*=\s*"([^"]+)"', txt):
            lens_ids.add(m.group(1))
        for m in re.finditer(r'\bvar\s+lensID\s*:\s*String\s*\{\s*"([^"]+)"\s*\}', txt):
            lens_ids.add(m.group(1))
    return lens_ids


def check_a2_honest_blade_manifests_and_tier1_engine(
    root: Path,
    swift_cache: list[tuple[str, str, str]] | None = None,
) -> list[str]:
    """Gate A2: verify built-in blade.json uiTier/permissions.exec & UniversalReviewView coverage."""
    violations: list[str] = []
    blades_dir = root / "conformance/blades"
    manifests = sorted(blades_dir.glob("*/blade.json")) if blades_dir.is_dir() else []
    if not manifests:
        return ["[A2] No built-in conformance/blades/*/blade.json manifests found"]

    cache = swift_cache if swift_cache is not None else _load_swift_cache(root)
    registered_lenses = _collect_registered_lens_ids(root, cache)
    urv_rels = [
        "Sources/FaberApp/Workbench/UniversalReviewModel.swift",
        "Sources/FaberApp/Workbench/UniversalReviewSidebarView.swift",
        "Sources/FaberApp/Workbench/UniversalReviewDetailView.swift",
        "Sources/FaberApp/Workbench/UniversalReviewSheets.swift",
    ]
    urv_parts: list[str] = []
    for urv_rel in urv_rels:
        chunk = next((cleaned for rel, _, cleaned in cache if rel == urv_rel), "")
        if not chunk:
            urv_path = root / urv_rel
            if not urv_path.is_file():
                return [f"[A2] Missing {urv_rel}"]
            chunk = strip_c_style_comments(urv_path.read_text(encoding="utf-8", errors="replace"))
        urv_parts.append(chunk)
    urv_text = "\n".join(urv_parts)

    # Parse supported inspectorSchema field kinds and action hooks from UniversalReviewView switches.
    handled_field_kinds: set[str] = set()
    m_kind_sw = re.search(r"switch\s+field\.kind\s*\{", urv_text)
    if m_kind_sw:
        sw_body = _extract_balanced_block(urv_text, urv_text.find("{", m_kind_sw.start()), "{", "}")
        for case_expr in re.findall(r"^\s*case\s+([^:]+):", sw_body, re.M):
            handled_field_kinds.update(re.findall(r'"([a-z0-9_-]+)"', case_expr))
    else:
        violations.append("[A2] UniversalReviewView.swift missing `switch field.kind` renderer")

    handled_hooks: set[str] = set()
    m_hook_sw = re.search(r"switch\s+action\.hook\s*\{", urv_text)
    if m_hook_sw:
        sw_body = _extract_balanced_block(urv_text, urv_text.find("{", m_hook_sw.start()), "{", "}")
        for case_expr in re.findall(r"^\s*case\s+([^:]+):", sw_body, re.M):
            handled_hooks.update(re.findall(r'"([a-z0-9_-]+)"', case_expr))
    else:
        violations.append("[A2] UniversalReviewView.swift missing `switch action.hook` dispatcher")

    # Verify Tier-1 engine renders image surface, inspectorSchema, actions, and findings[].
    if not re.search(r'case\s+"image"\s*:|view\.surface\s*==\s*"image"', urv_text) or "imageSurface(" not in urv_text:
        violations.append("[A2] UniversalReviewView.swift does not render the `image` surface")
    if "declarativeInspectorSection(" not in urv_text or "inspectorSchema" not in urv_text:
        violations.append("[A2] UniversalReviewView.swift does not render `inspectorSchema`")
    if "declarativeActionsBar(" not in urv_text or "triggerAction(" not in urv_text:
        violations.append("[A2] UniversalReviewView.swift does not render/execute `actions`")
    if "findingsSection(" not in urv_text or "checkReceipts" not in urv_text:
        violations.append("[A2] UniversalReviewView.swift does not render `findings[]`")

    for manifest_path in manifests:
        rel = manifest_path.relative_to(root).as_posix()
        try:
            data = json.loads(manifest_path.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            violations.append(f"[A2] {rel}: invalid JSON ({exc})")
            continue
        blade_id = str(data.get("id") or manifest_path.parent.name)
        ui_tier = data.get("uiTier")
        if blade_id == "faber.ui-visual" and ui_tier != "tier0_ir":
            violations.append(f"[A2] {rel}: faber.ui-visual must declare uiTier='tier0_ir' (got '{ui_tier}')")
        if ui_tier == "tier2_native":
            mapped_lens = BUILTIN_TIER2_LENS_MAP.get(blade_id)
            if not mapped_lens:
                violations.append(f"[A2] {rel}: blade '{blade_id}' declares tier2_native without a mapped SwiftUI lensID")
            elif mapped_lens not in registered_lenses:
                violations.append(
                    f"[A2] {rel}: blade '{blade_id}' maps to lensID '{mapped_lens}' not registered in Sources/"
                )

        # Verify permissions.exec matches actual script subprocess usage.
        perms = data.get("permissions") or {}
        exec_allowed = bool(perms.get("exec"))
        cmd = (data.get("transport") or {}).get("command") or []
        if cmd:
            entry = str(cmd[-1])
            script_path = root / entry if (root / entry).is_file() else manifest_path.parent / Path(entry).name
            if script_path.is_file() and script_path.suffix == ".py":
                py_src = script_path.read_text(encoding="utf-8", errors="replace")
                try:
                    exec_calls = find_python_exec_calls(py_src)
                except SyntaxError as exc:
                    violations.append(
                        f"[A2] {rel}: failed to parse {script_path.relative_to(root).as_posix()} as Python AST ({exc.msg} at line {exc.lineno})"
                    )
                else:
                    if not exec_allowed and exec_calls:
                        violations.append(
                            f"[A2] {rel}: declares permissions.exec=false but {script_path.relative_to(root).as_posix()} invokes subprocess/exec ({exec_calls[0]})"
                        )

        # Verify every declared inspectorSchema field kind and action hook is rendered.
        schema = data.get("inspectorSchema") or {}
        for section in schema.get("sections") or []:
            for field in section.get("fields") or []:
                kind = str(field.get("kind") or "")
                if kind not in handled_field_kinds:
                    violations.append(
                        f"[A2] {rel}: inspectorSchema field '{field.get('key')}' uses unhandled kind '{kind}'"
                    )
        for action in data.get("actions") or []:
            hook = str(action.get("hook") or "")
            if hook not in handled_hooks:
                violations.append(
                    f"[A2] {rel}: action '{action.get('id')}' uses unhandled hook '{hook}'"
                )

    return violations


def run_all_checks(root: Path, registry_path: Path) -> list[str]:
    if not registry_path.is_file():
        return [f"[P0] Missing parity registry: {registry_path}"]
    try:
        registry = json.loads(registry_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        return [f"[P0] Invalid JSON in {registry_path}: {exc}"]

    swift_cache = _load_swift_cache(root)
    violations: list[str] = []
    violations.extend(check_p1_cli_mcp_registry_parity(root, registry))
    violations.extend(check_p2_key_flag_contracts(root, registry))
    violations.extend(check_p3_studio_view_model_parity(root, registry))
    violations.extend(check_p4_app_daemon_bridge_used(root, swift_cache))
    violations.extend(check_p5_zombie_files_and_symbols(root, registry, swift_cache))
    violations.extend(check_a2_honest_blade_manifests_and_tier1_engine(root, swift_cache))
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
    print("Parity gate (P1-P5, A2) passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
