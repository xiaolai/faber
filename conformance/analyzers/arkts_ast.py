"""HarmonyOS NEXT ArkTS (.ets) structural conformance analyzer."""

from __future__ import annotations

import re
from pathlib import Path
from typing import Dict, List, Set

from ..core_adapter import evaluate
from ..rules import Finding, make_finding
from .common import (
    LAUNDERING_CONTAINER_RE,
    extract_balanced_calls,
    extract_brace_block,
    find_placeholders,
    has_allow_comment,
    has_token_arithmetic,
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


def analyze_arkts(path: Path, source: str) -> List[Finding]:
    """Analyze HarmonyOS NEXT ArkTS (.ets) files for Tier 1 scar rules."""
    findings: List[Finding] = []
    file_str = str(path)

    if path.name == "DSTokens.ets" and "Generated" in path.parts:
        return findings

    raw_lines = source.splitlines()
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
                if ":" not in entry:
                    continue
                k, val_expr = entry.split(":", 1)
                k = k.strip()
                val_expr = val_expr.strip()
                if k not in {"space", "top", "bottom", "left", "right", "width", "height"}:
                    continue
                if has_token_arithmetic(val_expr, ARKTS_TOKEN_PREFIXES):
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
                folded = try_fold_numeric_expr(val_expr, local_consts)
                if evaluate("numeric", "layout", folded if folded is not None else "none"):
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
        # Allow percentage strings like '100%'
        if re.fullmatch(r"['\"]\d+%['\"]", val_expr):
            continue
        if has_token_arithmetic(val_expr, ARKTS_TOKEN_PREFIXES):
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
        if LAUNDERING_CONTAINER_RE.search(val_expr) and not any(p in val_expr for p in ARKTS_TOKEN_PREFIXES):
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
        folded = try_fold_numeric_expr(val_expr, local_consts)
        if evaluate("numeric", "layout", folded if folded is not None else "none"):
            findings.append(
                make_finding(
                    "TOK-001",
                    f"Raw/folded numeric literal '{val_expr}' (={folded:g}) in {call.callee}(...) violates zero-magic-number policy.",
                    path=file_str,
                    line=call.start_line,
                    snippet=f"{call.callee}({val_expr})",
                )
            )

    # TOK-002: Raw hex colors or Color.Blue
    if not is_token_definition_file(path, source):
        for m in re.finditer(r"['\"]#[0-9a-fA-F]{3,8}['\"]|0x[0-9a-fA-F]{6,8}\b|\bColor\.Blue\b", code):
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
        if not has_allow_comment(raw_lines, line_no, "semantic-separator"):
            findings.append(
                make_finding(
                    "TOK-003",
                    "Stray ArkUI Divider() forbidden without '// faber-allow: semantic-separator'.",
                    path=file_str,
                    line=line_no,
                    snippet=m.group(0),
                )
            )

    # STA-001: onKeyEvent missing composing guard
    for m in re.finditer(r"\.onKeyEvent\s*\([^)]*=>\s*\{", code):
        body, _ = extract_brace_block(code, m.end() - 1)
        if "KEYCODE_ENTER" in body and "isComposing" not in body:
            findings.append(
                make_finding(
                    "STA-001",
                    "ArkTS onKeyEvent intercepts Enter without checking IME composition state.",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0),
                )
            )

    # OPT-003: Placeholders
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
