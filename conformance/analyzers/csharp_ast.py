"""Windows 11 WinUI 3 C# (.cs) AST / structural conformance analyzer.

Uses real `tree-sitter` (`tree_sitter_c_sharp`) AST traversal when available, falling back
cleanly to the hardened stdlib structural parser when tree-sitter wheels are absent,
recording `"parser_backend": "tree-sitter" | "fallback"` in output metadata.
"""

from __future__ import annotations

import re
from pathlib import Path
from typing import Any, Dict, List, Sequence, Set, Tuple

from ..core_adapter import evaluate
from ..rules import Finding, make_finding
from .common import (
    generated_source,
    HEX_COLOR_RE,
    find_placeholders,
    has_allow_comment,
    is_non_color_hex_literal,
    is_test_file,
    is_token_definition_file,
    line_at_offset,
    merge_token_prefixes,
    strip_c_comments,
)
from .ts_backend import (
    extract_calls_from_tree,
    extract_string_literals_from_tree,
    get_backend_name,
    parse_source,
    strip_comments_from_tree,
)

FORBIDDEN_LEGACY_WINDOWS_RE = re.compile(
    r"\b(?:System\.Windows\.Forms|System\.Windows\.Controls|Windows\.UI\.Xaml\.Controls\.WebView|ElectronNET|Tauri)\b"
)

HARDCODED_COLOR_RE = re.compile(
    r"\b(?:Color\.FromArgb|ColorHelper\.FromArgb|Windows\.UI\.Color\.FromArgb)\s*\("
)

CSHARP_COLOR_CALLEES: Set[str] = {".FromArgb", "FromArgb"}

IME_GUARD_RE = re.compile(
    r"(?:\bIsComposing\b|\bComposing\b|\bVirtualKey\.Process\b|\bCoreTextEditContext\b|\bImeProcessed\b"
    r"|\bKey(?:Code)?\s*==\s*(?:\(\s*(?:Windows\.System\.)?VirtualKey\s*\)\s*)?229\b"
    r"|\b229\s*==\s*(?:\([^)]*\)\s*)?[A-Za-z_.]*Key(?:Code)?\b)"
)


IME_KEY_HANDLER_RE = re.compile(
    r"\b(?:OnKeyDown|OnPreviewKeyDown|Composer_KeyDown|Input_KeyDown|KeyDown\s*\+=)\b"
)

CSHARP_TOKEN_PREFIXES = ("DS.", "DSTokens.", "FaberTokens.")


def get_parser_backend() -> str:
    """Return 'tree-sitter' when tree_sitter_c_sharp is available, else 'fallback'."""
    return get_backend_name("c_sharp")


def analyze_csharp_with_meta(
    path: Path,
    source: str,
    *,
    extra_token_prefixes: Sequence[str] = (),
) -> Tuple[List[Finding], Dict[str, Any]]:
    """Analyze Windows WinUI 3 C# files for Tier 1 scar rules and return `(findings, metadata)`."""
    findings: List[Finding] = []
    file_str = str(path)
    token_prefixes = merge_token_prefixes(CSHARP_TOKEN_PREFIXES, extra_token_prefixes)
    extra_prefixes = tuple(p.strip() for p in extra_token_prefixes if isinstance(p, str) and p.strip())

    if generated_source("csharp", path):
        return findings, {"parser_backend": get_parser_backend()}

    root, source_bytes, backend = parse_source("c_sharp", source)
    raw_lines = source.splitlines()

    if root is not None:
        code = strip_comments_from_tree(root, source_bytes, {"comment"})
    else:
        code = strip_c_comments(source, nested_block=False)

    tokens = is_token_definition_file(path, source)
    tests = is_test_file(path)
    guarded = bool(IME_GUARD_RE.search(code))

    def report(kind, line, snippet, message, tag=None, *, hit=True, ast=False):
        allowed = has_allow_comment(raw_lines, line, tag) if tag else False
        rule = evaluate("cs-rule", kind, hit, allowed, tokens, guarded, tests, ast)
        if rule:
            findings.append(make_finding(rule, message, path=file_str, line=line, snippet=snippet))
        return bool(rule)

    for m in FORBIDDEN_LEGACY_WINDOWS_RE.finditer(code):
        report("framework", line_at_offset(code, m.start()), m.group(),
               f"Forbidden non-WinUI3 desktop framework reference '{m.group()}'; use pure WinUI 3 / Windows App SDK 1.8.",
               "legacy-windows-interop")

    def color(kind, line, text, **facts):
        return report(kind, line, text[:100],
                      f"Hardcoded color construction '{text}' forbidden in WinUI 3 C# UI; use ThemeResource / DSResources.xaml.",
                      "raw-color", **facts)

    def _is_declared_token_callee(text: str) -> bool:
        if not extra_prefixes:
            return False
        head = text.split("(", 1)[0].strip()
        return any(head.startswith(p) for p in extra_prefixes)

    def _qualified_callee_before(pos: int) -> str:
        start = pos
        while start > 0 and (code[start - 1].isalnum() or code[start - 1] in "_."):
            start -= 1
        return code[start:pos]

    ast_found = False
    literals = []
    if root is not None:
        for call in extract_calls_from_tree(
            root, source_bytes, CSHARP_COLOR_CALLEES, {"invocation_expression"}, language="c_sharp"
        ):
            ast_found |= color(
                "color",
                call.start_line,
                call.raw,
                hit=("Color" in call.raw and not _is_declared_token_callee(call.raw)),
            )
        literals = [(line, lit) for line, lit, _, _ in extract_string_literals_from_tree(
            root, source_bytes, {"string_literal", "verbatim_string_literal", "interpolated_string_expression"})]
    for m in HARDCODED_COLOR_RE.finditer(code):
        callee = _qualified_callee_before(m.end() - 1)
        color("fallback", line_at_offset(code, m.start()), m.group(), ast=ast_found, hit=not _is_declared_token_callee(callee))

    if not literals:
        literals = [(line_at_offset(code, m.start()), m.group())
                    for m in re.finditer(r'"([^"]*#[0-9a-fA-F]{6,8}[^"]*)"', code)]
    for line, lit in literals:
        match = HEX_COLOR_RE.search(lit)
        if match and not (any(lit.strip('"\'').startswith(p) for p in token_prefixes if p in extra_prefixes)):
            report("hex", line, lit[:100],
                   f"Raw hex color '{match.group()}' forbidden in WinUI 3 C# UI; use ThemeResource / DSResources.xaml.",
                   "raw-color")
    for m in re.finditer(r"\b0x[0-9a-fA-F]{6,8}\b", code):
        if is_non_color_hex_literal(code, m.start(), m.end(), m.group(0)):
            continue
        if any(m.group(0).startswith(p) for p in extra_prefixes):
            continue
        # Avoid double-reporting hex literals already inside Color.FromArgb(...)
        line_no = line_at_offset(code, m.start())
        line_start = code.rfind("\n", 0, m.start()) + 1
        if "FromArgb" in code[line_start : m.start()]:
            continue
        report("hex", line_no, m.group(0),
               f"Raw hex color '{m.group(0)}' forbidden in WinUI 3 C# UI; use ThemeResource / DSResources.xaml.",
               "raw-color")

    for m in IME_KEY_HANDLER_RE.finditer(code):
        report("ime", line_at_offset(code, m.start()), m.group(),
               "WinUI 3 KeyDown handler lacks CJK IME composition guard (check VirtualKey.Process / 229 / IsComposing).",
               "ime-handled")

    for line, lit in find_placeholders(code):
        report("placeholder", line, lit, f"Forbidden placeholder string {lit} found in WinUI 3 C# UI.")

    return findings, {"parser_backend": backend}


def analyze_csharp(
    path: Path,
    source: str,
    *,
    extra_token_prefixes: Sequence[str] = (),
) -> List[Finding]:
    """Analyze Windows WinUI 3 C# files for Tier 1 scar rules."""
    findings, _ = analyze_csharp_with_meta(path, source, extra_token_prefixes=extra_token_prefixes)
    return findings
