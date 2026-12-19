"""Kotlin / Android Jetpack Compose structural conformance analyzer."""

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
    is_token_definition_file,
    line_at_offset,
    split_top_level_args,
    strip_c_comments,
    try_fold_numeric_expr,
)

KT_TOKEN_PREFIXES = ("DSTokens.", "DS.", "FaberTokens.", "R.dimen.")

KT_LAYOUT_CALLEES: Set[str] = {
    ".padding",
    ".size",
    ".width",
    ".height",
    ".requiredSize",
    ".spacedBy",
    "RoundedCornerShape",
    "Spacer",
    ".offset",
}

KT_NUMERIC_LABELS = {
    "all",
    "horizontal",
    "vertical",
    "start",
    "top",
    "end",
    "bottom",
    "width",
    "height",
    "size",
    "space",
    "x",
    "y",
}


def _extract_kt_constants(code: str) -> Dict[str, float]:
    consts: Dict[str, float] = {}
    decl_re = re.compile(
        r"\b(?:private\s+|const\s+)*(?:val|var)\s+([A-Za-z_][A-Za-z0-9_]*)(?:\s*:\s*[A-Za-z0-9_.<>?]+)?\s*=\s*([^\n;]+)"
    )
    matches = list(decl_re.finditer(code))
    for _ in range(3):
        for m in matches:
            val = try_fold_numeric_expr(m.group(2).strip(), consts)
            if val is not None:
                consts[m.group(1)] = val
    return consts


def analyze_kotlin(path: Path, source: str) -> List[Finding]:
    """Analyze Kotlin / Compose source for Tier 1 scar rules."""
    findings: List[Finding] = []
    file_str = str(path)

    if path.name == "DSTokens.kt" and "Generated" in path.parts:
        return findings

    raw_lines = source.splitlines()
    code = strip_c_comments(source, nested_block=False)
    local_consts = _extract_kt_constants(code)

    # TOK-001: Laundering object/class
    for m in re.finditer(r"\b(?:object|class)\s+([A-Za-z_][A-Za-z0-9_]*)\s*\{", code):
        name = m.group(1)
        if name in {"DSTokens", "DS"}:
            continue
        if LAUNDERING_CONTAINER_RE.search(name):
            body, _ = extract_brace_block(code, m.end() - 1)
            if re.search(r"\bval\s+\w+\s*=\s*\d+(?:\.\d+)?(?:\.(?:dp|sp))?", body):
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Local metrics laundering object '{name}' defines raw numeric layout constants.",
                        path=file_str,
                        line=line_at_offset(code, m.start()),
                        snippet=m.group(0),
                    )
                )

    # TOK-001: Layout modifiers & token arithmetic
    for call in extract_balanced_calls(code, KT_LAYOUT_CALLEES):
        for arg in split_top_level_args(call.args_text):
            if "=" in arg:
                label, val_expr = arg.split("=", 1)
                label = label.strip()
                val_expr = val_expr.strip()
                if label not in KT_NUMERIC_LABELS:
                    continue
            else:
                val_expr = arg.strip()

            if has_token_arithmetic(val_expr, KT_TOKEN_PREFIXES):
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Token arithmetic '{val_expr}' in {call.callee}(...) is forbidden; define an explicit token.",
                        path=file_str,
                        line=call.start_line,
                        snippet=f"{call.callee}({arg})",
                    )
                )
                continue

            if LAUNDERING_CONTAINER_RE.search(val_expr) and not any(p in val_expr for p in KT_TOKEN_PREFIXES):
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Laundered metric reference '{val_expr}' in {call.callee}(...) is forbidden.",
                        path=file_str,
                        line=call.start_line,
                        snippet=f"{call.callee}({arg})",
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
                        snippet=f"{call.callee}({arg})",
                    )
                )

    # TOK-002: Raw hex Color(0xFF...) or Color.Blue
    if not is_token_definition_file(path, source):
        for m in re.finditer(r"\bColor\s*\(\s*0x[0-9a-fA-F]{6,8}[lLuU]?\s*\)|\bColor\.Blue\b", code):
            findings.append(
                make_finding(
                    "TOK-002",
                    f"Raw color literal '{m.group(0)}' forbidden; use DSTokens color tokens.",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0),
                )
            )

    # TOK-003: Stray HorizontalDivider / Divider
    for m in re.finditer(r"\b(?:HorizontalDivider|VerticalDivider|Divider)\s*\(", code):
        line_no = line_at_offset(code, m.start())
        if not has_allow_comment(raw_lines, line_no, "semantic-separator"):
            findings.append(
                make_finding(
                    "TOK-003",
                    f"Stray divider '{m.group(0)}' forbidden without '// faber-allow: semantic-separator'.",
                    path=file_str,
                    line=line_no,
                    snippet=m.group(0),
                )
            )

    # TOK-004: IconButton with Icon(..., contentDescription = null)
    for m in re.finditer(r"\bIconButton\s*\([^)]*\)\s*\{", code):
        body, _ = extract_brace_block(code, m.end() - 1)
        if re.search(r"contentDescription\s*=\s*null", body):
            findings.append(
                make_finding(
                    "TOK-004",
                    "IconButton has Icon with contentDescription = null; provide accessible description.",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0),
                )
            )

    # XPL-002: Android bottom dock / IME composable missing imePadding() / navigationBarsPadding()
    for m in re.finditer(r"@Composable\s+fun\s+([A-Za-z_][A-Za-z0-9_]*(?:Dock|Composer|InputBar|ImeRoot|BottomBar)[A-Za-z0-9_]*)\s*\([^)]*\)\s*\{", code):
        body, _ = extract_brace_block(code, m.end() - 1)
        if "imePadding(" not in body and "navigationBarsPadding(" not in body and "windowInsetsPadding(" not in body:
            findings.append(
                make_finding(
                    "XPL-002",
                    f"Android composable '{m.group(1)}' omits imePadding()/navigationBarsPadding() safe-area insets.",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0),
                )
            )

    # STA-001: onKeyEvent / onPreviewKeyEvent missing composing guard
    for m in re.finditer(r"\.(?:onKeyEvent|onPreviewKeyEvent)\s*\{", code):
        body, _ = extract_brace_block(code, m.end() - 1)
        if "Key.Enter" in body and "isComposing" not in body and "Composing" not in body:
            findings.append(
                make_finding(
                    "STA-001",
                    "Compose key handler intercepts Key.Enter without checking IME composing state.",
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
                f"Forbidden placeholder string {lit} found in Kotlin UI.",
                path=file_str,
                line=line_no,
                snippet=lit,
            )
        )

    return findings
