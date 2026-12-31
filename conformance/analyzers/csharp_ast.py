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
    _COLOR_CTOR_BEFORE_RE,
    _COLOR_PROP_CONTEXT_RE,
    comment_only_lines,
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
    r"(?<![.\w])(?:OnKeyDown|OnPreviewKeyDown|Composer_KeyDown|Input_KeyDown)\b|\bKeyDown\s*\+="
)
_NON_TEXT_ITEM_RECEIVER_RE = re.compile(
    r"(?:\bargs\.Element|\b(?:item|row|card|container|repeater|listView|gridView|treeView)\w*)\s*\.\s*$",
    re.IGNORECASE,
)
_NON_TEXT_ITEM_HANDLER_RE = re.compile(
    r"^\s*(?:Item|Row|Card|Element|Container)_KeyDown\b",
    re.IGNORECASE,
)
_TEXT_CONTROL_HINT_RE = re.compile(
    r"(?:text|edit|input|search|composer|prompt|box|autoSuggest|password|richEdit)",
    re.IGNORECASE,
)


def _is_non_text_item_keydown_subscription(code: str, match: re.Match[str]) -> bool:
    if not match.group(0).rstrip().endswith("+="):
        return False
    line_start = code.rfind("\n", 0, match.start()) + 1
    line_end = code.find("\n", match.end())
    if line_end == -1:
        line_end = len(code)
    before = code[line_start : match.start()]
    after = code[match.end() : line_end]
    if _TEXT_CONTROL_HINT_RE.search(before) or _TEXT_CONTROL_HINT_RE.search(after):
        return False
    return bool(_NON_TEXT_ITEM_RECEIVER_RE.search(before) or _NON_TEXT_ITEM_HANDLER_RE.search(after))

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
    raw_lines = comment_only_lines(source, ext=path.suffix or ".cs")

    if root is not None:
        code = strip_comments_from_tree(root, source_bytes, {"comment"})
    else:
        code = strip_c_comments(source, nested_block=False)

    tokens = is_token_definition_file(path, source)
    tests = is_test_file(path)

    def report(kind, line, snippet, message, tag=None, *, hit=True, ast=False, handler_guarded=False):
        allowed = has_allow_comment(raw_lines, line, tag) if tag else False
        rule = evaluate("cs-rule", kind, hit, allowed, tokens, handler_guarded, tests, ast)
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
    _CS_HEX_COLOR_CTX_RE = re.compile(
        r"\b(?:Color\.FromArgb|ColorHelper\.FromArgb|Windows\.UI\.Color\.FromArgb|SolidColorBrush)\b"
    )
    for m in re.finditer(r"\b0x[0-9a-fA-F]{6,8}\b", code):
        if is_non_color_hex_literal(code, m.start(), m.end(), m.group(0)):
            continue
        if any(m.group(0).startswith(p) for p in extra_prefixes):
            continue
        line_start = code.rfind("\n", 0, m.start()) + 1
        line_end = code.find("\n", m.end())
        if line_end == -1:
            line_end = len(code)
        line_text = code[line_start:line_end]
        before = code[line_start : m.start()]
        # Restrict 0x hex detection to explicit color contexts (never Win32 bitflags like `PwRenderFullContent = 0x00000002`).
        if not (
            _CS_HEX_COLOR_CTX_RE.search(line_text)
            or _COLOR_PROP_CONTEXT_RE.search(line_text)
            or _COLOR_CTOR_BEFORE_RE.search(before)
        ):
            continue
        # Avoid double-reporting hex literals already inside Color.FromArgb(...)
        if "FromArgb" in before:
            continue
        line_no = line_at_offset(code, m.start())
        report("hex", line_no, m.group(0),
               f"Raw hex color '{m.group(0)}' forbidden in WinUI 3 C# UI; use ThemeResource / DSResources.xaml.",
               "raw-color")

    for m in IME_KEY_HANDLER_RE.finditer(code):
        if _is_non_text_item_keydown_subscription(code, m):
            continue
        brace_idx = code.find("{", m.end())
        semi_idx = code.find(";", m.end())
        if brace_idx != -1 and (semi_idx == -1 or brace_idx < semi_idx):
            n = len(code)
            depth = 1
            j = brace_idx + 1
            while j < n and depth > 0:
                if code[j] == "{":
                    depth += 1
                elif code[j] == "}":
                    depth -= 1
                j += 1
            handler_body = code[brace_idx : j]
        else:
            line_end = code.find("\n", m.end())
            handler_body = code[m.start() : (len(code) if line_end == -1 else line_end)]
        handler_guarded = bool(IME_GUARD_RE.search(handler_body))
        report("ime", line_at_offset(code, m.start()), m.group(),
               "WinUI 3 KeyDown handler lacks CJK IME composition guard (check VirtualKey.Process / 229 / IsComposing).",
               "ime-handled", handler_guarded=handler_guarded)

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
