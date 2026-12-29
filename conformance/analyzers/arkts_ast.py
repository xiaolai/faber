"""HarmonyOS NEXT ArkTS (.ets) structural conformance analyzer."""

from __future__ import annotations

import re
from pathlib import Path
from typing import Dict, List, Sequence, Set

from ..core_adapter import evaluate
from ..rules import Finding, make_finding
from .common import (
    comment_only_lines,
    generated_source,
    extract_balanced_calls,
    extract_brace_block,
    find_placeholders,
    has_allow_comment,
    is_test_file,
    merge_token_prefixes,
    mobile_dimension,
    is_non_color_hex_literal,
    is_token_definition_file,
    line_at_offset,
    split_top_level_args,
    strip_c_comments,
    try_fold_numeric_expr,
)

ARKTS_TOKEN_PREFIXES = ("$r(", "DSTokens.", "DS.")

ARKTS_LAYOUT_CALLEES: Set[str] = {
    ".padding",
    ".margin",
    ".width",
    ".height",
    ".borderRadius",
    ".fontSize",
    "Column",
    "Row",
}


_ARKTS_COLOR_RE = re.compile(
    r"['\"]#[0-9a-fA-F]{3,8}['\"]"
    r"|0x[0-9a-fA-F]{6,8}\b"
    r"|\bColor\.rgba?\s*\("
    r"|\bColor\.(?!Transparent\b)[A-Z][A-Za-z]+\b"
)


def _split_object_entry(entry: str) -> tuple[str | None, str | None]:
    """Split JS/ArkTS object literal entry `key: value` safely without breaking on ternaries `cond ? a : b`."""
    depth_p = depth_b = depth_k = ternary = 0
    in_str: str | None = None
    i = 0
    n = len(entry)
    while i < n:
        ch = entry[i]
        if in_str:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == in_str:
                in_str = None
        else:
            if ch in ('"', "'", "`"):
                in_str = ch
            elif ch == "(":
                depth_p += 1
            elif ch == ")":
                depth_p = max(0, depth_p - 1)
            elif ch == "{":
                depth_b += 1
            elif ch == "}":
                depth_b = max(0, depth_b - 1)
            elif ch == "[":
                depth_k += 1
            elif ch == "]":
                depth_k = max(0, depth_k - 1)
            elif depth_p == 0 and depth_b == 0 and depth_k == 0:
                if ch == "?":
                    ternary += 1
                elif ch == ":":
                    if ternary > 0:
                        ternary -= 1
                    else:
                        return entry[:i].strip(), entry[i + 1 :].strip()
        i += 1
    return None, None


def _match_balanced_parens(code: str, open_idx: int) -> int:
    if open_idx < 0 or open_idx >= len(code) or code[open_idx] != "(":
        return -1
    depth = 1
    i = open_idx + 1
    n = len(code)
    in_str: str | None = None
    while i < n and depth > 0:
        ch = code[i]
        if in_str:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == in_str:
                in_str = None
        else:
            if ch in ('"', "'", "`"):
                in_str = ch
            elif ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
        i += 1
    return i - 1 if depth == 0 else -1


def _extract_arkts_constants(code: str) -> Dict[str, float]:
    consts: Dict[str, float] = {}
    decl_re = re.compile(
        r"\b(?:const|let|readonly)\s+([A-Za-z_][A-Za-z0-9_]*)(?:\s*:\s*number)?\s*=\s*([^\n;]+)"
    )
    matches = list(decl_re.finditer(code))
    for _ in range(3):
        for m in matches:
            val = try_fold_numeric_expr(m.group(2).strip(), consts)
            if val is not None:
                consts[m.group(1)] = val
    return consts


def analyze_arkts(
    path: Path,
    source: str,
    *,
    extra_token_prefixes: Sequence[str] = (),
) -> List[Finding]:
    """Analyze HarmonyOS NEXT ArkTS (.ets) files for Tier 1 scar rules."""
    findings: List[Finding] = []
    file_str = str(path)
    token_prefixes = merge_token_prefixes(ARKTS_TOKEN_PREFIXES, extra_token_prefixes)

    if generated_source("arkts", path):
        return findings

    raw_lines = comment_only_lines(source, ext=path.suffix or ".ets")
    code = strip_c_comments(source, nested_block=False)
    local_consts = _extract_arkts_constants(code)

    # TOK-001: Layout modifiers (supports multiline `.padding(\n 12 \n)` and `{ space: 8 }`)
    for call in extract_balanced_calls(code, ARKTS_LAYOUT_CALLEES):
        args_text = call.args_text.strip()
        if not args_text:
            continue
        # Handle object literal args like Column({ space: 12 }) or .padding({ top: 8 })
        if args_text.startswith("{") and args_text.endswith("}"):
            inner = args_text[1:-1]
            for entry in split_top_level_args(inner):
                k, val_expr = _split_object_entry(entry)
                if k is None or val_expr is None:
                    continue
                action, folded = mobile_dimension("arkts", k, val_expr, token_prefixes, local_consts)
                if action == 1:
                    findings.append(
                        make_finding(
                            "TOK-001",
                            f"Token arithmetic '{val_expr}' in {call.callee}(...) is forbidden.",
                            path=file_str,
                            line=call.start_line,
                            snippet=f"{call.callee}({entry})",
                        )
                    )
                    continue
                if action == 2:
                    findings.append(
                        make_finding(
                            "TOK-001",
                            f"Laundered metric reference '{val_expr}' in {call.callee}({{{k}: ...}}) is forbidden.",
                            path=file_str,
                            line=call.start_line,
                            snippet=f"{call.callee}({entry})",
                        )
                    )
                    continue
                if action == 3:
                    findings.append(
                        make_finding(
                            "TOK-001",
                            f"Raw/folded numeric literal '{val_expr}' (={folded:g}) in {call.callee}({{{k}: ...}}) violates zero-magic-number policy.",
                            path=file_str,
                            line=call.start_line,
                            snippet=f"{call.callee}({entry})",
                        )
                    )
            continue

        # Direct argument
        val_expr = args_text
        action, folded = mobile_dimension("arkts", None, val_expr, token_prefixes, local_consts)
        if action == 1:
            findings.append(
                make_finding(
                    "TOK-001",
                    f"Token arithmetic '{val_expr}' in {call.callee}(...) is forbidden.",
                    path=file_str,
                    line=call.start_line,
                    snippet=f"{call.callee}({val_expr})",
                )
            )
            continue
        if action == 2:
            findings.append(
                make_finding(
                    "TOK-001",
                    f"Laundered metric reference '{val_expr}' in {call.callee}(...) is forbidden.",
                    path=file_str,
                    line=call.start_line,
                    snippet=f"{call.callee}({val_expr})",
                )
            )
            continue
        if action == 3:
            findings.append(
                make_finding(
                    "TOK-001",
                    f"Raw/folded numeric literal '{val_expr}' (={folded:g}) in {call.callee}(...) violates zero-magic-number policy.",
                    path=file_str,
                    line=call.start_line,
                    snippet=f"{call.callee}({val_expr})",
                )
            )

    # TOK-002: Raw hex colors, Color.rgb/rgba, or named Color.* (excluding Color.Transparent)
    if not is_token_definition_file(path, source):
        for m in _ARKTS_COLOR_RE.finditer(code):
            if is_non_color_hex_literal(code, m.start(), m.end(), m.group(0)):
                continue
            findings.append(
                make_finding(
                    "TOK-002",
                    f"Raw color '{m.group(0)}' forbidden in ArkTS; use $r('sys.color.*') or DSTokens.",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0),
                )
            )

    # TOK-003: Stray Divider()
    for m in re.finditer(r"\bDivider\s*\(\s*\)", code):
        line_no = line_at_offset(code, m.start())
        if evaluate("detector", True, has_allow_comment(raw_lines, line_no, "semantic-separator"), False, False):
            findings.append(
                make_finding(
                    "TOK-003",
                    "Stray ArkUI Divider() forbidden without '// faber-allow: semantic-separator'.",
                    path=file_str,
                    line=line_no,
                    snippet=m.group(0),
                )
            )

    # STA-001: onKeyEvent missing composing guard (balanced params)
    for m in re.finditer(r"\.onKeyEvent\s*\(", code):
        close_p = _match_balanced_parens(code, m.end() - 1)
        if close_p == -1:
            continue
        params_text = code[m.end() : close_p]
        brace_m = re.search(r"=>\s*\{", params_text)
        if not brace_m:
            continue
        brace_open = m.end() + brace_m.end() - 1
        body, _ = extract_brace_block(code, brace_open)
        if evaluate("mobile-guard", "KEYCODE_ENTER" in body, "isComposing" in body, False):
            findings.append(
                make_finding(
                    "STA-001",
                    "ArkTS onKeyEvent intercepts Enter without checking IME composition state.",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0),
                )
            )

    # OPT-003: Placeholders (skip unit test files)
    if not is_test_file(path):
        for line_no, lit in find_placeholders(code):
            findings.append(
                make_finding(
                    "OPT-003",
                    f"Forbidden placeholder string {lit} found in ArkTS UI.",
                    path=file_str,
                    line=line_no,
                    snippet=lit,
                )
            )

    return findings
