"""Web TypeScript/TSX/HTML & CSS structural conformance analyzer."""

from __future__ import annotations

import re
from pathlib import Path
from typing import Dict, List

from ..rules import Finding, make_finding
from .common import (
    HEX_COLOR_RE,
    LAUNDERING_CONTAINER_RE,
    extract_brace_block,
    find_placeholders,
    has_allow_comment,
    is_generated_token_file,
    is_test_file,
    line_at_offset,
    strip_c_comments,
    try_fold_numeric_expr,
)

CSS_LAYOUT_PROPS = frozenset({
    "padding",
    "padding-top",
    "padding-right",
    "padding-bottom",
    "padding-left",
    "padding-inline",
    "padding-block",
    "margin",
    "margin-top",
    "margin-right",
    "margin-bottom",
    "margin-left",
    "gap",
    "row-gap",
    "column-gap",
    "width",
    "min-width",
    "max-width",
    "height",
    "min-height",
    "max-height",
    "border-radius",
    "font-size",
})

TS_STYLE_NUMERIC_KEYS = frozenset({
    "padding",
    "paddingTop",
    "paddingBottom",
    "paddingLeft",
    "paddingRight",
    "margin",
    "marginTop",
    "marginBottom",
    "gap",
    "width",
    "height",
    "borderRadius",
    "fontSize",
})

DIVIDER_SELECTOR_RE = re.compile(r"(titlebar|sidebar|header|card|toolbar|nav|pane)", re.IGNORECASE)


def _strip_css_comments(source: str) -> str:
    """Strip /* ... */ comments while preserving line numbers."""
    def _repl(m: re.Match[str]) -> str:
        return "\n" * m.group(0).count("\n")

    return re.sub(r"/\*.*?\*/", _repl, source, flags=re.DOTALL)


def analyze_css(path: Path, source: str) -> List[Finding]:
    """Structural CSS rule/declaration analyzer (handles multiline values, calc(), :focus, dividers)."""
    findings: List[Finding] = []
    file_str = str(path)

    if path.name in {"tokens.css", "gtk-tokens.css"} and "Generated" in path.parts:
        return findings

    exempt_tok002 = is_generated_token_file(path, source)
    raw_lines = source.splitlines()
    code = _strip_css_comments(source)
    is_gtk_css = bool(
        re.search(r"@define-color\b|@(?:window|view|card|accent|success|warning|error)_[a-z_]+|alpha\s*\(\s*@", code)
    )

    # GTK4 @define-color with raw hex outside generated token stylesheets
    if not exempt_tok002:
        for m in re.finditer(r"@define-color\s+([A-Za-z0-9_-]+)\s+([^;]+);", code):
            val = m.group(2).strip()
            if HEX_COLOR_RE.search(val):
                line_no = line_at_offset(code, m.start())
                if not has_allow_comment(raw_lines, line_no, "raw-color"):
                    findings.append(
                        make_finding(
                            "TOK-002",
                            f"Raw hex color in GTK @define-color '{m.group(1)} {val}' forbidden outside Generated/gtk-tokens.css.",
                            path=file_str,
                            line=line_no,
                            snippet=m.group(0)[:100],
                        )
                    )

    # Parse selector { declarations } blocks structurally
    i = 0
    n = len(code)
    while i < n:
        brace_idx = code.find("{", i)
        if brace_idx == -1:
            break
        selector = code[i:brace_idx].strip()
        # Skip @media / @container / @supports wrapper headers by recursing into inner rules
        if selector.startswith(("@media", "@container", "@supports", "@layer")):
            i = brace_idx + 1
            continue
        body, close_idx = extract_brace_block(code, brace_idx)
        block_start_offset = brace_idx + 1
        i = close_idx + 1

        is_root_token_block = ":root" in selector
        is_focus_selector = ":focus" in selector

        # Split declarations by ';'
        decl_offset = 0
        for decl in body.split(";"):
            decl_stripped = decl.strip()
            if ":" not in decl_stripped:
                decl_offset += len(decl) + 1
                continue
            prop, val = decl_stripped.split(":", 1)
            prop = prop.strip().lower()
            val = val.strip()
            leading_ws = len(decl) - len(decl.lstrip())
            line_no = line_at_offset(code, block_start_offset + decl_offset + leading_ws)
            decl_offset += len(decl) + 1

            # Skip custom property definitions inside :root
            if is_root_token_block and prop.startswith("--"):
                continue

            # TOK-001: calc(...) token arithmetic (e.g., calc(var(--ds-space-md) + 4px))
            if "calc(" in val and "var(--" in val and re.search(r"[+\-*/]\s*\d", val):
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"CSS token arithmetic '{prop}: {val}' is forbidden; define an explicit token.",
                        path=file_str,
                        line=line_no,
                        snippet=f"{prop}: {val}",
                    )
                )
                continue

            # TOK-001: Raw px/rem/em/pt in layout properties outside var(--*)
            if prop in CSS_LAYOUT_PROPS and not exempt_tok002:
                # Remove var(...) calls before checking for raw units
                without_vars = re.sub(r"var\s*\([^)]*\)", "", val)
                if re.search(r"(?<![A-Za-z0-9_-])(?:[1-9]\d*(?:\.\d+)?|0?\.\d+)(?:px|rem|em|pt)\b", without_vars):
                    if not (
                        has_allow_comment(raw_lines, line_no, "gtk4-14-css")
                        or has_allow_comment(raw_lines, line_no, "raw-unit")
                    ):
                        remediation = (
                            "use generated token classes, runtime var(--*) expansion (GTK 4.14), or native var(--*) (GTK 4.16+)."
                            if is_gtk_css
                            else "use var(--*)."
                        )
                        findings.append(
                            make_finding(
                                "TOK-001",
                                f"Raw numeric CSS unit in '{prop}: {val}' violates zero-magic-number policy; {remediation}",
                                path=file_str,
                                line=line_no,
                                snippet=f"{prop}: {val}",
                            )
                        )

            # TOK-002: Raw hex colors
            if not exempt_tok002 and HEX_COLOR_RE.search(val):
                findings.append(
                    make_finding(
                        "TOK-002",
                        f"Raw hex color in '{prop}: {val}' is forbidden; use semantic CSS custom properties.",
                        path=file_str,
                        line=line_no,
                        snippet=f"{prop}: {val}",
                    )
                )

            # TOK-002: Blue focus rings & all-around 3px halos & :focus border-color mutation
            if is_focus_selector:
                if prop in {"outline", "outline-color"} and re.search(r"\bblue\b|#007aff", val, re.IGNORECASE):
                    findings.append(
                        make_finding(
                            "TOK-002",
                            f"Hardcoded blue focus ring '{prop}: {val}' is forbidden.",
                            path=file_str,
                            line=line_no,
                            snippet=f"{selector} {{ {prop}: {val} }}",
                        )
                    )
                if prop == "box-shadow" and re.search(r"0\s+0\s+0\s+\d+px", val):
                    findings.append(
                        make_finding(
                            "TOK-002",
                            f"All-around focus halo '{prop}: {val}' is forbidden (Decision #114).",
                            path=file_str,
                            line=line_no,
                            snippet=f"{selector} {{ {prop}: {val} }}",
                        )
                    )
                if prop == "border-color" and "var(--border-field)" not in val:
                    findings.append(
                        make_finding(
                            "TOK-002",
                            f":focus rule mutates border-color to '{val}' instead of preserving var(--border-field) (Decision #114).",
                            path=file_str,
                            line=line_no,
                            snippet=f"{selector} {{ {prop}: {val} }}",
                        )
                    )

            # TOK-003: Stray hairline dividers on chrome containers
            if prop in {"border-bottom", "border-top"} and re.search(r"\b1px\s+solid\b", val):
                if DIVIDER_SELECTOR_RE.search(selector) and not has_allow_comment(raw_lines, line_no, "semantic-separator"):
                    findings.append(
                        make_finding(
                            "TOK-003",
                            f"Stray hairline border '{prop}: {val}' on '{selector}' without '/* faber-allow: semantic-separator */'.",
                            path=file_str,
                            line=line_no,
                            snippet=f"{selector} {{ {prop}: {val} }}",
                        )
                    )

    return findings


def _extract_ts_constants(code: str) -> Dict[str, float]:
    consts: Dict[str, float] = {}
    decl_re = re.compile(r"\b(?:const|let)\s+([A-Za-z_][A-Za-z0-9_]*)(?:\s*:\s*number)?\s*=\s*([^\n;]+)")
    matches = list(decl_re.finditer(code))
    for _ in range(3):
        for m in matches:
            val = try_fold_numeric_expr(m.group(2).strip(), consts)
            if val is not None:
                consts[m.group(1)] = val
    return consts


def analyze_ts_html(path: Path, source: str) -> List[Finding]:
    """Analyze TypeScript / TSX / HTML files for Tier 1 scar rules."""
    findings: List[Finding] = []
    file_str = str(path)
    raw_lines = source.splitlines()
    code = strip_c_comments(source, nested_block=False)
    local_consts = _extract_ts_constants(code)

    # TOK-001: Local metrics laundering objects
    for m in re.finditer(r"\bconst\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*\{", code):
        name = m.group(1)
        if LAUNDERING_CONTAINER_RE.search(name):
            body, _ = extract_brace_block(code, m.end() - 1)
            if re.search(r":\s*\d+(?:\.\d+)?", body):
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Local metrics laundering object '{name}' defines raw numeric layout constants.",
                        path=file_str,
                        line=line_at_offset(code, m.start()),
                        snippet=m.group(0),
                    )
                )

    # TOK-001: Inline React style={{ padding: 12 }} or style={{ gap: GAP }}
    for m in re.finditer(r"style\s*=\s*\{\s*\{", code):
        inner_brace = m.end() - 1
        body, _ = extract_brace_block(code, inner_brace)
        line_no = line_at_offset(code, m.start())
        for entry in body.split(","):
            if ":" not in entry:
                continue
            k, v = entry.split(":", 1)
            k = k.strip()
            v = v.strip().strip("\"'")
            if k not in TS_STYLE_NUMERIC_KEYS:
                continue
            if "var(--" in v:
                continue
            folded = try_fold_numeric_expr(v, local_consts)
            if folded is not None and folded != 0.0:
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Raw/folded numeric inline style '{k}: {v}' (={folded:g}) forbidden; use CSS var(--*).",
                        path=file_str,
                        line=line_no,
                        snippet=f"style={{{{ {k}: {v} }}}}",
                    )
                )

    # TOK-002: Raw hex colors in TSX/HTML
    for m in re.finditer(r'["\'](#[0-9a-fA-F]{3,8})["\']', code):
        line_no = line_at_offset(code, m.start())
        findings.append(
            make_finding(
                "TOK-002",
                f"Raw hex color '{m.group(1)}' forbidden in TS/HTML; use semantic CSS custom properties.",
                path=file_str,
                line=line_no,
                snippet=m.group(0),
            )
        )

    # TOK-003: Stray <hr> dividers
    for m in re.finditer(r"<hr\b[^>]*>", code, re.IGNORECASE):
        line_no = line_at_offset(code, m.start())
        if not has_allow_comment(raw_lines, line_no, "semantic-separator"):
            findings.append(
                make_finding(
                    "TOK-003",
                    "Stray <hr> hairline divider forbidden without 'faber-allow: semantic-separator'.",
                    path=file_str,
                    line=line_no,
                    snippet=m.group(0),
                )
            )

    # TOK-004: Icon-only <button> missing aria-label
    for m in re.finditer(r"<button\b([^>]*)>(.*?)</button>", code, re.DOTALL | re.IGNORECASE):
        attrs, inner = m.group(1), m.group(2)
        inner_clean = re.sub(r"<[^>]+>", "", inner).strip()
        has_icon = bool(re.search(r"<svg\b|<Icon\b|className=[\"'][^\"']*icon", inner, re.IGNORECASE))
        if has_icon and not inner_clean and "aria-label" not in attrs and "aria-labelledby" not in attrs:
            findings.append(
                make_finding(
                    "TOK-004",
                    "Icon-only <button> is missing aria-label.",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0)[:120],
                )
            )

    # STA-001: onKeyDown handling Enter/Backspace without isComposing guard
    for m in re.finditer(r"(?:onKeyDown|handleKeyDown)\s*[=:]\s*(?:\([^)]*\)|[A-Za-z_]\w*)\s*=>\s*\{", code):
        body, _ = extract_brace_block(code, m.end() - 1)
        if re.search(r"['\"](?:Enter|Backspace)['\"]", body) and "isComposing" not in body:
            findings.append(
                make_finding(
                    "STA-001",
                    "Keyboard handler intercepts Enter/Backspace without checking isComposing (CJK IME guard).",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0),
                )
            )

    # OPT-003: Placeholder strings (skip unit test files)
    if not is_test_file(path):
        for line_no, lit in find_placeholders(code):
            findings.append(
                make_finding(
                    "OPT-003",
                    f"Forbidden placeholder string {lit} found in Web UI.",
                    path=file_str,
                    line=line_no,
                    snippet=lit,
                )
            )

    return findings
