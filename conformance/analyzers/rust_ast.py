"""Linux GTK4 / Libadwaita Rust (.rs) AST / structural conformance analyzer.

Uses real `tree-sitter` (`tree_sitter_rust`) AST traversal when available, falling back
cleanly to the hardened stdlib structural parser when tree-sitter wheels are absent,
recording `"parser_backend": "tree-sitter" | "fallback"` in output metadata.
"""

from __future__ import annotations

import re
from pathlib import Path
from typing import Any, Dict, List, Optional, Set, Tuple

from ..rules import Finding, make_finding
from .common import (
    CallExpr,
    extract_balanced_calls,
    extract_brace_block,
    find_placeholders,
    has_allow_comment,
    has_token_arithmetic,
    is_test_file,
    line_at_offset,
    split_top_level_args,
    strip_c_comments,
    strip_rust_cfg_test_blocks,
    try_fold_numeric_expr,
)
from .ts_backend import (
    extract_calls_from_tree,
    get_backend_name,
    iter_nodes,
    node_lines,
    node_text,
    parse_source,
    strip_comments_from_tree,
)

RUST_TOKEN_PREFIXES = ("ds_tokens::", "DS::", "tokens::")

RUST_LAYOUT_CALLEES: Set[str] = {
    ".margin_top",
    ".margin_bottom",
    ".margin_start",
    ".margin_end",
    ".set_margin_top",
    ".set_margin_bottom",
    ".set_margin_start",
    ".set_margin_end",
    ".spacing",
    ".set_spacing",
    ".width_request",
    ".height_request",
    ".set_size_request",
    ".row_spacing",
    ".column_spacing",
}


def get_parser_backend() -> str:
    """Return 'tree-sitter' when tree_sitter_rust is available, else 'fallback'."""
    return get_backend_name("rust")


def _extract_rust_constants(
    code: str,
    *,
    root: Optional[Any] = None,
    source_bytes: bytes = b"",
) -> Dict[str, float]:
    consts: Dict[str, float] = {}
    decl_pairs: List[Tuple[str, str]] = []

    if root is not None and source_bytes:
        for node in iter_nodes(root):
            if getattr(node, "type", "") in {"const_item", "let_declaration"}:
                text = node_text(node, source_bytes)
                m = re.search(
                    r"\b(?:const|let)\s+(?:mut\s+)?([A-Za-z_][A-Za-z0-9_]*)(?:\s*:\s*[A-Za-z0-9_]+)?\s*=\s*([^;\n]+)",
                    text,
                )
                if m:
                    decl_pairs.append((m.group(1), m.group(2).strip()))

    if not decl_pairs:
        decl_re = re.compile(
            r"\b(?:pub\s+)?(?:const|let)\s+(?:mut\s+)?([A-Za-z_][A-Za-z0-9_]*)(?:\s*:\s*[A-Za-z0-9_]+)?\s*=\s*([^;\n]+)"
        )
        for m in decl_re.finditer(code):
            decl_pairs.append((m.group(1), m.group(2).strip()))

    for _ in range(3):
        for name, rhs in decl_pairs:
            val = try_fold_numeric_expr(rhs, consts)
            if val is not None:
                consts[name] = val
    return consts


def _check_laundering_modules(
    code: str,
    file_str: str,
    findings: List[Finding],
    *,
    root: Optional[Any] = None,
    source_bytes: bytes = b"",
) -> None:
    if root is not None and source_bytes:
        found_any = False
        for node in iter_nodes(root):
            if getattr(node, "type", "") == "mod_item":
                text = node_text(node, source_bytes)
                m = re.match(r"\s*(?:pub\s+)?mod\s+([A-Za-z_][A-Za-z0-9_]*)\s*\{", text)
                if not m:
                    continue
                name = m.group(1)
                if name == "ds_tokens":
                    continue
                if re.search(r"(?:metrics|spacing|layout|sizes|paddings|radii)", name, re.IGNORECASE):
                    if re.search(r"\bconst\s+[A-Z0-9_]+\s*:\s*(?:i32|u32|f32|f64|usize)\s*=\s*\d", text):
                        ln, _ = node_lines(node)
                        found_any = True
                        findings.append(
                            make_finding(
                                "TOK-001",
                                f"Local metrics laundering module 'mod {name}' defines raw numeric layout constants outside Generated/ds_tokens.rs.",
                                path=file_str,
                                line=ln,
                                snippet=text.splitlines()[0],
                            )
                        )
        if found_any:
            return

    for m in re.finditer(r"\bmod\s+([A-Za-z_][A-Za-z0-9_]*)\s*\{", code):
        name = m.group(1)
        if name == "ds_tokens":
            continue
        if re.search(r"(?:metrics|spacing|layout|sizes|paddings|radii)", name, re.IGNORECASE):
            body, _ = extract_brace_block(code, m.end() - 1)
            if re.search(r"\bconst\s+[A-Z0-9_]+\s*:\s*(?:i32|u32|f32|f64|usize)\s*=\s*\d", body):
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Local metrics laundering module 'mod {name}' defines raw numeric layout constants outside Generated/ds_tokens.rs.",
                        path=file_str,
                        line=line_at_offset(code, m.start()),
                        snippet=m.group(0),
                    )
                )


def analyze_rust_with_meta(path: Path, source: str) -> Tuple[List[Finding], Dict[str, Any]]:
    """Analyze Rust GTK4 / Libadwaita files for Tier 1 scar rules and return `(findings, metadata)`."""
    findings: List[Finding] = []
    file_str = str(path)

    if path.name == "ds_tokens.rs" and "Generated" in path.parts:
        return findings, {"parser_backend": get_parser_backend()}

    root, source_bytes, backend = parse_source("rust", source)
    raw_lines = source.splitlines()

    if root is not None:
        code = strip_comments_from_tree(root, source_bytes, {"line_comment", "block_comment"})
    else:
        code = strip_c_comments(source, nested_block=True)

    local_consts = _extract_rust_constants(code, root=root, source_bytes=source_bytes)

    # TOK-001: Local metrics laundering module (e.g., `mod local_metrics { pub const PAD: i32 = 12; }`)
    _check_laundering_modules(code, file_str, findings, root=root, source_bytes=source_bytes)

    # TOK-001: Layout builder calls (multiline, constant-folded, indirect const, token arithmetic)
    if root is not None:
        calls: List[CallExpr] = extract_calls_from_tree(root, source_bytes, RUST_LAYOUT_CALLEES, {"call_expression"})
        if not calls:
            calls = extract_balanced_calls(code, RUST_LAYOUT_CALLEES)
    else:
        calls = extract_balanced_calls(code, RUST_LAYOUT_CALLEES)

    for call in calls:
        for arg in split_top_level_args(call.args_text):
            val_expr = arg.strip()
            if has_token_arithmetic(val_expr, RUST_TOKEN_PREFIXES):
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Token arithmetic '{val_expr}' in {call.callee}(...) is forbidden; define an explicit token.",
                        path=file_str,
                        line=call.start_line,
                        snippet=f"{call.callee}({val_expr})",
                    )
                )
                continue
            if re.search(r"\b[a-z_]*metrics::", val_expr, re.IGNORECASE) and "ds_tokens::" not in val_expr:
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
            if folded is not None and folded != 0.0 and folded != -1.0:
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Raw/folded numeric literal '{val_expr}' (={folded:g}) in {call.callee}(...) violates zero-magic-number policy.",
                        path=file_str,
                        line=call.start_line,
                        snippet=f"{call.callee}({val_expr})",
                    )
                )

    # SDK-001: Require AdwApplicationWindow instead of raw gtk4::ApplicationWindow
    for m in re.finditer(r"\bgtk4::ApplicationWindow::(?:new|builder)\s*\(", code):
        line_no = line_at_offset(code, m.start())
        if not has_allow_comment(raw_lines, line_no, "raw-gtk-window"):
            findings.append(
                make_finding(
                    "SDK-001",
                    f"Use adw::ApplicationWindow + adw::HeaderBar instead of raw '{m.group(0)}' on Linux (Libadwaita HIG).",
                    path=file_str,
                    line=line_no,
                    snippet=m.group(0),
                )
            )

    # SDK-001: Forbid fake macOS traffic light widgets/identifiers on Linux
    for m in re.finditer(r"\btraffic_lights?\b|\"[^\"]*traffic[-_ ]?light[^\"]*\"", code, re.IGNORECASE):
        line_no = line_at_offset(code, m.start())
        findings.append(
            make_finding(
                "SDK-001",
                "Fake macOS traffic lights are forbidden on Linux GTK4/Libadwaita (use native AdwHeaderBar window buttons).",
                path=file_str,
                line=line_no,
                snippet=m.group(0)[:100],
            )
        )

    # SDK-004: WebKitGTK is sidecar-only; forbid binding WebView directly as ApplicationWindow root content
    if re.search(r"\b(?:webkit6::)?WebView::(?:new|builder)\b", code):
        for m in re.finditer(
            r"ApplicationWindow::builder\s*\([^;]*\.(?:content|child)\s*\(\s*&?\s*[A-Za-z0-9_]*web_?view[A-Za-z0-9_]*\s*\)",
            code,
            re.IGNORECASE | re.DOTALL,
        ):
            line_no = line_at_offset(code, m.start())
            if not has_allow_comment(raw_lines, line_no, "sidecar-webview"):
                findings.append(
                    make_finding(
                        "SDK-004",
                        "WebKitGTK WebView is sidecar-only and forbidden as the root ApplicationWindow shell (Decision #197).",
                        path=file_str,
                        line=line_no,
                        snippet=m.group(0)[:100],
                    )
                )

    # TOK-002: Raw hex colors in embedded CSS/strings
    for m in re.finditer(r'"[^"]*(#[0-9a-fA-F]{6,8})[^"]*"', code):
        hex_upper = m.group(1).upper()
        if hex_upper in {"#FF5F56", "#FFBD2E", "#27C93F"}:
            findings.append(
                make_finding(
                    "SDK-001",
                    f"Fake macOS traffic light color '{m.group(1)}' forbidden in Linux GTK4/Libadwaita UI.",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0)[:100],
                )
            )
        else:
            findings.append(
                make_finding(
                    "TOK-002",
                    f"Raw hex color '{m.group(1)}' forbidden in Rust GTK4 UI; use Libadwaita named colors or ds_tokens.",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0)[:100],
                )
            )

    # TOK-003: Stray GTK4 Separator
    for m in re.finditer(r"\b(?:gtk4::)?Separator::(?:new|builder)\s*\(", code):
        line_no = line_at_offset(code, m.start())
        if not has_allow_comment(raw_lines, line_no, "semantic-separator"):
            findings.append(
                make_finding(
                    "TOK-003",
                    f"Stray GTK4 Separator '{m.group(0)}' forbidden without '// faber-allow: semantic-separator'.",
                    path=file_str,
                    line=line_no,
                    snippet=m.group(0),
                )
            )

    # OPT-003: Placeholders (skip unit test files and #[cfg(test)] blocks; sanitizer checks skipped in find_placeholders)
    if not is_test_file(path):
        non_test_code = strip_rust_cfg_test_blocks(code)
        for line_no, lit in find_placeholders(non_test_code):
            findings.append(
                make_finding(
                    "OPT-003",
                    f"Forbidden placeholder string {lit} found in Rust GTK4 UI.",
                    path=file_str,
                    line=line_no,
                    snippet=lit,
                )
            )

    return findings, {"parser_backend": backend}


def analyze_rust(path: Path, source: str) -> List[Finding]:
    """Analyze Rust GTK4 / Libadwaita files for Tier 1 scar rules."""
    findings, _ = analyze_rust_with_meta(path, source)
    return findings
