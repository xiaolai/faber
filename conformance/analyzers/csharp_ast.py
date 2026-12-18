"""Windows 11 WinUI 3 C# (.cs) AST / structural conformance analyzer.

Uses real `tree-sitter` (`tree_sitter_c_sharp`) AST traversal when available, falling back
cleanly to the hardened stdlib structural parser when tree-sitter wheels are absent,
recording `"parser_backend": "tree-sitter" | "fallback"` in output metadata.
"""

from __future__ import annotations

import re
from pathlib import Path
from typing import Any, Dict, List, Set, Tuple

from ..rules import Finding, make_finding
from .common import (
    HEX_COLOR_RE,
    find_placeholders,
    has_allow_comment,
    is_test_file,
    is_token_definition_file,
    line_at_offset,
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

IME_KEY_HANDLER_RE = re.compile(
    r"\b(?:OnKeyDown|OnPreviewKeyDown|Composer_KeyDown|Input_KeyDown|KeyDown\s*\+=)\b"
)

IME_GUARD_RE = re.compile(
    r"(?:IsComposing|Composing|VirtualKey\.Process|229|CoreTextEditContext|ImeProcessed)"
)


def get_parser_backend() -> str:
    """Return 'tree-sitter' when tree_sitter_c_sharp is available, else 'fallback'."""
    return get_backend_name("c_sharp")


def analyze_csharp_with_meta(path: Path, source: str) -> Tuple[List[Finding], Dict[str, Any]]:
    """Analyze Windows WinUI 3 C# files for Tier 1 scar rules and return `(findings, metadata)`."""
    findings: List[Finding] = []
    file_str = str(path)

    if "Generated" in path.parts:
        return findings, {"parser_backend": get_parser_backend()}

    root, source_bytes, backend = parse_source("c_sharp", source)
    raw_lines = source.splitlines()

    if root is not None:
        code = strip_comments_from_tree(root, source_bytes, {"comment"})
    else:
        code = strip_c_comments(source, nested_block=False)

    # SDK-004: Reject legacy WPF / WinForms / Electron / Tauri in pure WinUI 3 targets
    for m in FORBIDDEN_LEGACY_WINDOWS_RE.finditer(code):
        line_no = line_at_offset(code, m.start())
        if not has_allow_comment(raw_lines, line_no, "legacy-windows-interop"):
            findings.append(
                make_finding(
                    "SDK-004",
                    f"Forbidden non-WinUI3 desktop framework reference '{m.group(0)}'; use pure WinUI 3 / Windows App SDK 1.8.",
                    path=file_str,
                    line=line_no,
                    snippet=m.group(0),
                )
            )

    # TOK-002: Hardcoded Color.FromArgb(...) in C# UI (AST invocation traversal when tree-sitter active)
    if not is_token_definition_file(path, source):
        seen_color_lines: Set[int] = set()
        if root is not None:
            color_calls = extract_calls_from_tree(root, source_bytes, CSHARP_COLOR_CALLEES, {"invocation_expression"})
            for call in color_calls:
                if "Color" not in call.raw:
                    continue
                if not has_allow_comment(raw_lines, call.start_line, "raw-color"):
                    seen_color_lines.add(call.start_line)
                    findings.append(
                        make_finding(
                            "TOK-002",
                            f"Hardcoded color construction '{call.raw}' forbidden in WinUI 3 C# UI; use ThemeResource / DSResources.xaml.",
                            path=file_str,
                            line=call.start_line,
                            snippet=call.raw[:100],
                        )
                    )

        if not seen_color_lines:
            for m in HARDCODED_COLOR_RE.finditer(code):
                line_no = line_at_offset(code, m.start())
                if not has_allow_comment(raw_lines, line_no, "raw-color"):
                    findings.append(
                        make_finding(
                            "TOK-002",
                            f"Hardcoded color construction '{m.group(0)}' forbidden in WinUI 3 C# UI; use ThemeResource / DSResources.xaml.",
                            path=file_str,
                            line=line_no,
                            snippet=m.group(0),
                        )
                    )

        # TOK-002: Hardcoded hex color strings in C# UI
        if root is not None:
            str_lits = extract_string_literals_from_tree(
                root, source_bytes, {"string_literal", "verbatim_string_literal", "interpolated_string_expression"}
            )
            if str_lits:
                for line_no, lit, _, _ in str_lits:
                    if has_allow_comment(raw_lines, line_no, "raw-color"):
                        continue
                    hex_match = HEX_COLOR_RE.search(lit)
                    if hex_match:
                        findings.append(
                            make_finding(
                                "TOK-002",
                                f"Raw hex color '{hex_match.group(0)}' forbidden in WinUI 3 C# UI; use ThemeResource / DSResources.xaml.",
                                path=file_str,
                                line=line_no,
                                snippet=lit[:100],
                            )
                        )
            else:
                for m in re.finditer(r'"([^"]*#[0-9a-fA-F]{6,8}[^"]*)"', code):
                    line_no = line_at_offset(code, m.start())
                    if not has_allow_comment(raw_lines, line_no, "raw-color"):
                        hex_match = HEX_COLOR_RE.search(m.group(1))
                        if hex_match:
                            findings.append(
                                make_finding(
                                    "TOK-002",
                                    f"Raw hex color '{hex_match.group(0)}' forbidden in WinUI 3 C# UI; use ThemeResource / DSResources.xaml.",
                                    path=file_str,
                                    line=line_no,
                                    snippet=m.group(0)[:100],
                                )
                            )
        else:
            for m in re.finditer(r'"([^"]*#[0-9a-fA-F]{6,8}[^"]*)"', code):
                line_no = line_at_offset(code, m.start())
                if not has_allow_comment(raw_lines, line_no, "raw-color"):
                    hex_match = HEX_COLOR_RE.search(m.group(1))
                    if hex_match:
                        findings.append(
                            make_finding(
                                "TOK-002",
                                f"Raw hex color '{hex_match.group(0)}' forbidden in WinUI 3 C# UI; use ThemeResource / DSResources.xaml.",
                                path=file_str,
                                line=line_no,
                                snippet=m.group(0)[:100],
                            )
                        )

    # STA-001: CJK IME composition guard on composer KeyDown handlers
    if IME_KEY_HANDLER_RE.search(code) and not IME_GUARD_RE.search(code):
        m = IME_KEY_HANDLER_RE.search(code)
        line_no = line_at_offset(code, m.start()) if m else 1
        if not has_allow_comment(raw_lines, line_no, "ime-handled"):
            findings.append(
                make_finding(
                    "STA-001",
                    "WinUI 3 KeyDown handler lacks CJK IME composition guard (check VirtualKey.Process / 229 / IsComposing).",
                    path=file_str,
                    line=line_no,
                    snippet=m.group(0) if m else "",
                )
            )

    # OPT-003: Placeholders (skip unit test projects/files; sanitizer comparisons skipped in find_placeholders)
    if not is_test_file(path):
        for line_no, lit in find_placeholders(code):
            findings.append(
                make_finding(
                    "OPT-003",
                    f"Forbidden placeholder string {lit} found in WinUI 3 C# UI.",
                    path=file_str,
                    line=line_no,
                    snippet=lit,
                )
            )

    return findings, {"parser_backend": backend}


def analyze_csharp(path: Path, source: str) -> List[Finding]:
    """Analyze Windows WinUI 3 C# files for Tier 1 scar rules."""
    findings, _ = analyze_csharp_with_meta(path, source)
    return findings
