"""Web TypeScript/TSX/HTML & CSS structural conformance analyzer."""

from __future__ import annotations

from html.parser import HTMLParser
import re
from pathlib import Path
from typing import Dict, List, Optional, Sequence, Set

from ..core_adapter import evaluate
from ..rules import Finding, make_finding
from .common import (
    comment_only_lines,
    generated_source,
    HEX_COLOR_RE,
    LAUNDERING_CONTAINER_RE,
    extract_brace_block,
    find_placeholders,
    has_allow_comment,
    is_generated_token_file,
    is_non_color_hex_literal,
    is_test_file,
    is_token_definition_file,
    line_at_offset,
    merge_token_prefixes,
    split_top_level_args,
    strip_c_comments,
    try_fold_numeric_expr,
)

WEB_TOKEN_PREFIXES = ("--ds-", "var(--")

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
UNSAFE_MINMAX_RE = re.compile(r"minmax\(\s*(\d+)px\s*,\s*1fr\s*\)", re.IGNORECASE)
USER_SELECT_PROSE_RE = re.compile(r"^(?:body|main|article|p)(?:[.#\[:].*)?$", re.IGNORECASE)
DIV_SPAN_CLICK_RE = re.compile(r"<(?:div|span)\b[^>]*(?:onClick|onclick|@click|on:click)\s*=[^>]*>")
IMG_TAG_RE = re.compile(r"<img\b([^>]*)>", re.IGNORECASE | re.DOTALL)
ONPASTE_START_RE = re.compile(r"\bonPaste\s*=\s*\{", re.IGNORECASE)
CLIPBOARD_READ_RE = re.compile(
    r"\bclipboardData\s*(?:\?\.|\.)\s*(?:getData\s*\(|items\b|files\b)"
    r"|\bnavigator\s*(?:\?\.|\.)\s*clipboard\s*(?:\?\.|\.)\s*(?:readText|read)\s*\(",
    re.IGNORECASE,
)
STYLE_BLOCK_RE = re.compile(r"<style\b[^>]*>(.*?)</style>", re.IGNORECASE | re.DOTALL)
INLINE_HTML_OUTLINE_NONE_RE = re.compile(
    r"""style\s*=\s*["'][^"']*\boutline\s*:\s*(?:none|0(?:px)?)\b[^"']*["']""",
    re.IGNORECASE,
)
_NOT_PSEUDO_RE = re.compile(r":not\([^)]*\)", re.IGNORECASE)
_NOT_FOCUS_VISIBLE_RE = re.compile(r":not\(\s*:focus-visible\s*\)", re.IGNORECASE)
_BORDER_FIELD_TOKEN_NAME_RE = re.compile(r"^--[A-Za-z0-9_-]*border[-_]field$", re.IGNORECASE)
_INVALID_FOCUS_SEL_RE = re.compile(
    r"(?:\[\s*aria-invalid\s*=\s*[\"']?true[\"']?\s*\]|:invalid\b)",
    re.IGNORECASE,
)
_SEMANTIC_ERROR_TOKEN_NAME_RE = re.compile(
    r"^--[A-Za-z0-9_-]*(?:danger|error|destructive|invalid)(?:[-_][A-Za-z0-9_-]+)?$",
    re.IGNORECASE,
)
_META_TAG_RE = re.compile(r"""<meta\b(?:[^>"']|"[^"]*"|'[^']*')*>""", re.IGNORECASE | re.DOTALL)
_CONTENT_ATTR_BEFORE_RE = re.compile(r"(?:^|\s)content\s*=\s*$", re.IGNORECASE)
_INVISIBLE_SHADOW_VALS = frozenset({"none", "0", "0px", "initial", "unset", "inherit"})
_IMPORTANT_RE = re.compile(r"\s*!\s*important\s*$", re.IGNORECASE)
_ZERO_ALPHA_HEX_RE = re.compile(r"(?:#[0-9a-f]{3}0\b|#[0-9a-f]{6}00\b)", re.IGNORECASE)
_COLOR_FN_START_RE = re.compile(r"\b(?:rgba?|hsla?|hwb|oklch|oklab|lch|lab|color)\s*\(", re.IGNORECASE)
_ATTR_BRACKET_RE = re.compile(r'\[((?:[^\]"\'\\]|\\.|"(?:[^"\\]|\\.)*"|\'(?:[^\'\\]|\\.)*\')*)\]')
_ARIA_INVALID_ATTR_RE = re.compile(
    r'^\s*aria-invalid(?:\s*=\s*(?:(?:"true"|\'true\')(?:\s*[is])?|true(?:\s+[is])?))?\s*$',
    re.IGNORECASE,
)
_CSS_LENGTH_TOKEN_RE = re.compile(
    r"^(?:[+-]?(?:\d+(?:\.\d+)?|\.\d+)(?:px|rem|em|pt|ch|vh|vw|vmin|vmax|%)?|0)$",
    re.IGNORECASE,
)


def _strip_all_functional_pseudos(sel: str) -> str:
    """Strip all balanced `:name(...)` functional pseudo-classes from `sel`, respecting quotes."""
    out: List[str] = []
    i = 0
    n = len(sel)
    in_q: Optional[str] = None
    while i < n:
        ch = sel[i]
        if in_q:
            out.append(ch)
            if ch == "\\" and i + 1 < n:
                out.append(sel[i + 1])
                i += 2
                continue
            if ch == in_q:
                in_q = None
            i += 1
            continue
        if ch in ('"', "'"):
            in_q = ch
            out.append(ch)
            i += 1
            continue
        if ch == ":":
            m = re.match(r":[A-Za-z_-]+\(", sel[i:])
            if m:
                i = _find_matching_paren(sel, i + m.end() - 1)
                continue
        out.append(ch)
        i += 1
    return "".join(out)


def _strip_functional_pseudos(sel: str, names: Sequence[str]) -> str:
    """Strip balanced functional pseudo-classes like `:is(...)`, `:where(...)`, `:not(...)`, respecting quotes."""
    out: List[str] = []
    i = 0
    n = len(sel)
    lower = sel.lower()
    prefixes = tuple(f":{name}(" for name in names)
    in_q: Optional[str] = None
    while i < n:
        ch = sel[i]
        if in_q:
            out.append(ch)
            if ch == "\\" and i + 1 < n:
                out.append(sel[i + 1])
                i += 2
                continue
            if ch == in_q:
                in_q = None
            i += 1
            continue
        if ch in ('"', "'"):
            in_q = ch
            out.append(ch)
            i += 1
            continue
        matched_prefix = next((p for p in prefixes if lower.startswith(p, i)), None)
        if matched_prefix is not None:
            i = _find_matching_paren(sel, i + len(matched_prefix) - 1)
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def _is_meta_theme_color_tag(tag_html: str) -> bool:
    """Parse a `<meta ...>` tag via stdlib HTMLParser to check for `name="theme-color"` accurately."""
    matched = False

    class _MetaAttrParser(HTMLParser):
        def handle_starttag(self, tag: str, attrs: List[tuple[str, Optional[str]]]) -> None:
            nonlocal matched
            for k, v in attrs:
                if evaluate("web-theme", tag.lower() == "meta", k.lower() == "name",
                            (v or "").strip().lower() == "theme-color"):
                    matched = True

    parser = _MetaAttrParser()
    try:
        parser.feed(tag_html)
        parser.close()
    except Exception:
        return False
    return matched


def _strip_css_comments(source: str) -> str:
    """Strip /* ... */ comments while preserving line numbers and quoted strings (e.g. `content: \"a /* b\"`)."""
    if "/*" not in source:
        return source
    out: List[str] = []
    i = 0
    n = len(source)
    while i < n:
        ch = source[i]
        if ch in ('"', "'"):
            j = i + 1
            while j < n:
                if source[j] == "\\" and j + 1 < n:
                    j += 2
                    continue
                if source[j] == ch:
                    j += 1
                    break
                j += 1
            out.append(source[i:j])
            i = j
            continue
        if ch == "/" and i + 1 < n and source[i + 1] == "*":
            end = source.find("*/", i + 2)
            stop = n if end == -1 else end + 2
            out.append("\n" * source.count("\n", i, stop))
            i = stop
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def _split_css_declarations(body: str) -> List[tuple[str, int]]:
    """Split a CSS declaration block on top-level `;` only (preserving `url(data:...;utf8,...)` and quoted strings)."""
    decls: List[tuple[str, int]] = []
    start = 0
    depth_p = depth_b = 0
    in_q: Optional[str] = None
    i = 0
    n = len(body)
    while i < n:
        ch = body[i]
        if in_q:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == in_q:
                in_q = None
        else:
            if ch in ('"', "'"):
                in_q = ch
            elif ch == "(":
                depth_p += 1
            elif ch == ")":
                depth_p = max(0, depth_p - 1)
            elif ch == "[":
                depth_b += 1
            elif ch == "]":
                depth_b = max(0, depth_b - 1)
            elif ch == ";" and depth_p == 0 and depth_b == 0:
                decls.append((body[start:i], start))
                start = i + 1
        i += 1
    if start < n:
        decls.append((body[start:], start))
    return decls


def _scan_opening_tag_end(text: str, start_idx: int) -> int:
    """Return index of closing `>` for an HTML/JSX opening tag starting at `<`, skipping quotes and `{...}` props."""
    n = len(text)
    i = start_idx + 1
    depth_b = 0
    depth_p = 0
    in_q: Optional[str] = None
    while i < n:
        ch = text[i]
        if in_q:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == in_q:
                in_q = None
        else:
            if ch in ('"', "'", "`"):
                in_q = ch
            elif ch == "{":
                depth_b += 1
            elif ch == "}":
                depth_b = max(0, depth_b - 1)
            elif ch == "(":
                depth_p += 1
            elif ch == ")":
                depth_p = max(0, depth_p - 1)
            elif ch == ">" and depth_b == 0 and depth_p == 0:
                return i
        i += 1
    return -1


def _iter_opening_tags(text: str, tag_pattern: str) -> List[tuple[int, int, str, str]]:
    """Return `(start, end_exclusive, attrs, full_tag)` for tags matching `tag_pattern` (JSX `>` safe)."""
    out: List[tuple[int, int, str, str]] = []
    pat = re.compile(rf"<({tag_pattern})(?=[\s/>])", re.IGNORECASE)
    for m in pat.finditer(text):
        close = _scan_opening_tag_end(text, m.start())
        if close == -1:
            continue
        attrs = text[m.end() : close]
        out.append((m.start(), close + 1, attrs, text[m.start() : close + 1]))
    return out


_MOTION_NONE_VALS = frozenset({"none", "initial", "unset", "inherit", "revert"})
_ARIA_LABEL_ATTR_RE = re.compile(r"(?<![A-Za-z0-9_-])aria-label(?:ledby)?\s*=", re.IGNORECASE)
_IME_KEYCODE_229_RE = re.compile(r"\b(?:keyCode|which)\s*===?\s*229\b|\b229\s*===?\s*[A-Za-z_.]*(?:keyCode|which)\b")


def _strip_html_comments(source: str) -> str:
    """Strip <!-- ... --> comments while preserving line numbers."""
    def _repl(m: re.Match[str]) -> str:
        return "\n" * m.group(0).count("\n")

    return re.sub(r"<!--.*?-->", _repl, source, flags=re.DOTALL)


def _find_matching_paren(text: str, open_idx: int) -> int:
    """Return index immediately after the matching `)` for `text[open_idx] == '('`, respecting quotes."""
    n = len(text)
    depth = 1
    j = open_idx + 1
    in_q: Optional[str] = None
    while j < n and depth > 0:
        ch = text[j]
        if in_q:
            if ch == "\\" and j + 1 < n:
                j += 2
                continue
            if ch == in_q:
                in_q = None
        else:
            if ch in ('"', "'"):
                in_q = ch
            elif ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
        j += 1
    return j


def _split_top_level_selectors(selector: str) -> List[str]:
    """Split a CSS selector list by top-level commas (outside `(...)`, `[...]`, and quoted strings)."""
    parts: List[str] = []
    buf: List[str] = []
    depth_p = depth_b = 0
    in_q: Optional[str] = None
    i = 0
    n = len(selector)
    while i < n:
        ch = selector[i]
        if in_q:
            buf.append(ch)
            if ch == "\\" and i + 1 < n:
                buf.append(selector[i + 1])
                i += 2
                continue
            if ch == in_q:
                in_q = None
            i += 1
            continue
        if ch in ('"', "'"):
            in_q = ch
            buf.append(ch)
            i += 1
            continue
        if ch == "(":
            depth_p += 1
        elif ch == ")":
            depth_p = max(0, depth_p - 1)
        elif ch == "[":
            depth_b += 1
        elif ch == "]":
            depth_b = max(0, depth_b - 1)
        elif ch == "," and depth_p == 0 and depth_b == 0:
            part = "".join(buf).strip()
            if part:
                parts.append(part)
            buf = []
            i += 1
            continue
        buf.append(ch)
        i += 1
    tail = "".join(buf).strip()
    if tail:
        parts.append(tail)
    return parts


def _strip_leading_statement_at_rules(raw_sel: str) -> str:
    """Strip any preceding statement at-rules (`@import ...;`, `@charset ...;`) without splitting on quoted semicolons."""
    last_semi = -1
    depth_p = depth_b = 0
    in_q: Optional[str] = None
    i = 0
    n = len(raw_sel)
    while i < n:
        ch = raw_sel[i]
        if in_q:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == in_q:
                in_q = None
        else:
            if ch in ('"', "'"):
                in_q = ch
            elif ch == "(":
                depth_p += 1
            elif ch == ")":
                depth_p = max(0, depth_p - 1)
            elif ch == "[":
                depth_b += 1
            elif ch == "]":
                depth_b = max(0, depth_b - 1)
            elif ch == ";" and depth_p == 0 and depth_b == 0:
                last_semi = i
        i += 1
    return raw_sel[last_semi + 1 :].strip() if last_semi != -1 else raw_sel.strip()


def _selector_subject(single_selector: str) -> str:
    """Return the subject (rightmost compound selector after top-level combinators) of a CSS selector, respecting quotes."""
    depth_p = depth_b = 0
    last_comb = -1
    in_q: Optional[str] = None
    i = 0
    n = len(single_selector)
    while i < n:
        ch = single_selector[i]
        if in_q:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == in_q:
                in_q = None
        else:
            if ch in ('"', "'"):
                in_q = ch
            elif ch == "(":
                depth_p += 1
            elif ch == ")":
                depth_p = max(0, depth_p - 1)
            elif ch == "[":
                depth_b += 1
            elif ch == "]":
                depth_b = max(0, depth_b - 1)
            elif depth_p == 0 and depth_b == 0 and ch in (" ", "\t", "\n", ">", "+", "~"):
                last_comb = i
        i += 1
    return single_selector[last_comb + 1 :].strip()


def _has_top_level_not_focus_visible(subj: str) -> bool:
    """Return True only when `subj` has a top-level `:not(:focus-visible)` (never nested `:not(:not(:focus-visible))`)."""
    i = 0
    n = len(subj)
    lower = subj.lower()
    depth = 0
    while i < n:
        if depth == 0 and lower.startswith(":not(", i):
            j = i + 5
            inner_depth = 1
            while j < n and inner_depth > 0:
                if subj[j] == "(":
                    inner_depth += 1
                elif subj[j] == ")":
                    inner_depth -= 1
                j += 1
            inner = lower[i + 5 : j - 1].strip()
            if inner == ":focus-visible":
                return True
            i = j
            continue
        if subj[i] == "(":
            depth += 1
        elif subj[i] == ")":
            depth = max(0, depth - 1)
        i += 1
    return False


def _is_pointer_only_focus_selector(selector: str) -> bool:
    """Return True when every comma-separated selector's subject directly targets `:not(:focus-visible)`."""
    parts = _split_top_level_selectors(selector)
    if not parts:
        return False
    for p in parts:
        subj = _strip_functional_pseudos(_selector_subject(p), ("is", "where", "has"))
        if not _has_top_level_not_focus_visible(subj):
            return False
    return True


def _is_focus_subject(single_selector: str, *, _depth: int = 0) -> bool:
    """Return True only when a single selector's subject is unconditionally in a `:focus*` state."""
    if _depth > _MAX_SELECTOR_RECURSION_DEPTH:
        return False
    subj = _selector_subject(single_selector)
    direct = _strip_functional_pseudos(subj, ("not", "is", "where", "has"))
    if ":focus" in direct.lower():
        return True
    # Walk top-level functional pseudos on the subject: skip `:not(...)`/`:has(...)`,
    # and for `:is(...)`/`:where(...)` require EVERY inner branch (including `:not(...)` branches) to be a focus subject.
    lower = subj.lower()
    i = 0
    n = len(subj)
    while i < n:
        skip_fn = next((p for p in (":not(", ":has(") if lower.startswith(p, i)), None)
        if skip_fn is not None:
            j = i + len(skip_fn)
            depth = 1
            while j < n and depth > 0:
                if subj[j] == "(":
                    depth += 1
                elif subj[j] == ")":
                    depth -= 1
                j += 1
            i = j
            continue
        matched = next((p for p in (":is(", ":where(") if lower.startswith(p, i)), None)
        if matched is not None:
            j = i + len(matched)
            depth = 1
            while j < n and depth > 0:
                if subj[j] == "(":
                    depth += 1
                elif subj[j] == ")":
                    depth -= 1
                j += 1
            inner = subj[i + len(matched) : j - 1]
            branches = _split_top_level_selectors(inner)
            if branches and all(_is_focus_subject(b, _depth=_depth + 1) for b in branches):
                return True
            i = j
            continue
        i += 1
    return False


def _all_selectors_are_focus(selector: str) -> bool:
    """Return True only when every comma-separated selector branch targets a `:focus*` subject."""
    parts = _split_top_level_selectors(selector)
    return bool(parts) and all(_is_focus_subject(p) for p in parts)


def _is_semantic_var_expr(val: str, token_name_re: re.Pattern[str], *, _depth: int = 0) -> bool:
    """Recursively validate 1-4 whitespace-separated `var(--name[, fallback])` calls against `token_name_re`."""
    if _depth > _MAX_SELECTOR_RECURSION_DEPTH:
        return False
    s = val.strip()
    if not s:
        return False
    # Extract top-level `var(...)` tokens; reject any non-var trailing/extra tokens
    pos = 0
    n = len(s)
    count = 0
    while pos < n:
        while pos < n and s[pos].isspace():
            pos += 1
        if pos >= n:
            break
        m = re.match(r"var\s*\(", s[pos:], re.IGNORECASE)
        if not m:
            return False
        open_idx = pos + m.end() - 1
        depth = 1
        j = open_idx + 1
        while j < n and depth > 0:
            if s[j] == "(":
                depth += 1
            elif s[j] == ")":
                depth -= 1
            j += 1
        if depth != 0:
            return False
        inner = s[open_idx + 1 : j - 1].strip()
        # Split inner at first top-level comma into (var_name, optional_fallback)
        comma_idx = -1
        d = 0
        for idx, ch in enumerate(inner):
            if ch == "(":
                d += 1
            elif ch == ")":
                d -= 1
            elif ch == "," and d == 0:
                comma_idx = idx
                break
        if comma_idx == -1:
            var_name = inner
            if not token_name_re.match(var_name):
                return False
        else:
            var_name = inner[:comma_idx].strip()
            fallback = inner[comma_idx + 1 :].strip()
            if not token_name_re.match(var_name):
                return False
            if not _is_semantic_var_expr(fallback, token_name_re, _depth=_depth + 1):
                return False
        count += 1
        pos = j
    return count > 0


def _strip_balanced_fn(text: str, fn_name: str) -> str:
    """Remove balanced `fn_name(...)` calls from CSS value text."""
    out: List[str] = []
    i = 0
    n = len(text)
    lower = text.lower()
    prefix = f"{fn_name.lower()}("
    while i < n:
        if lower.startswith(prefix, i) and (i == 0 or not (text[i - 1].isalnum() or text[i - 1] in "_-")):
            j = i + len(prefix)
            depth = 1
            while j < n and depth > 0:
                if text[j] == "(":
                    depth += 1
                elif text[j] == ")":
                    depth -= 1
                j += 1
            i = j
            continue
        out.append(text[i])
        i += 1
    return "".join(out)


def _is_zero_alpha_token(tok: str) -> bool:
    return bool(re.match(r"^[+-]?(?:0(?:\.0+)?|\.0+)%?$", tok.strip()))


def _extract_balanced_fn_calls(text: str, start_re: re.Pattern[str]) -> List[str]:
    """Return balanced inner argument strings for all matches of `start_re` (handles nested `var(...)`)."""
    results: List[str] = []
    n = len(text)
    for m in start_re.finditer(text):
        open_idx = m.end() - 1
        depth = 1
        j = open_idx + 1
        while j < n and depth > 0:
            if text[j] == "(":
                depth += 1
            elif text[j] == ")":
                depth -= 1
            j += 1
        if depth == 0:
            results.append(text[open_idx + 1 : j - 1])
    return results


def _is_color_mix_fully_transparent(inner: str) -> bool:
    """Return True if a `color-mix(in ..., c1 [p1], c2 [p2])` expression mixes solely to transparent."""
    args = _split_top_level_selectors(inner)
    if len(args) < 3:
        return False
    # args[0] is color space (`in srgb`), args[1:] are color stops
    for stop in args[1:]:
        s = stop.strip().lower()
        if re.search(r"\btransparent\b", s):
            continue
        # Non-transparent stop with explicit 0% weight contributes zero opacity
        if re.search(r"(?:^|\s)0(?:\.0+)?%(?:\s|$)", s):
            continue
        return False
    return True


def _is_transparent_color_expr(layer: str) -> bool:
    """Return True if `layer` specifies a fully transparent color (handling `color-mix`, nested `var(...)`, `hwb`, etc.)."""
    for mix_inner in _extract_balanced_fn_calls(layer, re.compile(r"\bcolor-mix\s*\(", re.IGNORECASE)):
        if _is_color_mix_fully_transparent(mix_inner):
            return True
    without_mix = _strip_balanced_fn(layer, "color-mix")
    # Strip `var(...)` first so fallback colors inside `var(--ring, transparent)` / `var(--ring, rgba(0,0,0,0))`
    # do not invalidate defined custom properties, while `rgb(var(--ring-rgb) / 0)` keeps `/ 0` outside `var()`.
    without_vars = _strip_balanced_fn(without_mix, "var")
    if re.search(r"\btransparent\b", without_vars, re.IGNORECASE):
        return True
    if _ZERO_ALPHA_HEX_RE.search(without_vars):
        return True
    for args_str in _extract_balanced_fn_calls(without_vars, _COLOR_FN_START_RE):
        s = args_str.strip()
        slash_idx = -1
        d = 0
        for idx, ch in enumerate(s):
            if ch == "(":
                d += 1
            elif ch == ")":
                d -= 1
            elif ch == "/" and d == 0:
                slash_idx = idx
        if slash_idx != -1:
            alpha_part = s[slash_idx + 1 :].strip()
            if _is_zero_alpha_token(alpha_part):
                return True
        else:
            comma_args = _split_top_level_selectors(s)
            if len(comma_args) == 4 and _is_zero_alpha_token(comma_args[3]):
                return True
    return False


_MAX_SELECTOR_RECURSION_DEPTH = 32


def _compound_has_direct_invalid(compound: str) -> bool:
    """Return True if a single compound selector directly targets `[aria-invalid]`/`[aria-invalid="true"]` or unescaped `:invalid`."""
    direct = _strip_all_functional_pseudos(compound)
    if any(_ARIA_INVALID_ATTR_RE.match(m.group(1)) for m in _ATTR_BRACKET_RE.finditer(direct)):
        return True
    without_attrs = _ATTR_BRACKET_RE.sub("", direct)
    return bool(re.search(r"(?<!\\):invalid\b", without_attrs, re.IGNORECASE))


def _split_top_level_compounds(single_selector: str) -> List[str]:
    """Split a single CSS selector into its top-level compound selectors (outside parens/brackets/quotes)."""
    compounds: List[str] = []
    buf: List[str] = []
    depth_p = depth_b = 0
    in_q: Optional[str] = None
    i = 0
    n = len(single_selector)
    while i < n:
        ch = single_selector[i]
        if in_q:
            buf.append(ch)
            if ch == "\\" and i + 1 < n:
                buf.append(single_selector[i + 1])
                i += 2
                continue
            if ch == in_q:
                in_q = None
            i += 1
            continue
        if ch in ('"', "'"):
            in_q = ch
            buf.append(ch)
            i += 1
            continue
        if ch == "(":
            depth_p += 1
        elif ch == ")":
            depth_p = max(0, depth_p - 1)
        elif ch == "[":
            depth_b += 1
        elif ch == "]":
            depth_b = max(0, depth_b - 1)
        elif depth_p == 0 and depth_b == 0 and ch in (" ", "\t", "\n", ">", "+", "~"):
            part = "".join(buf).strip()
            if part:
                compounds.append(part)
            buf = []
            i += 1
            continue
        buf.append(ch)
        i += 1
    tail = "".join(buf).strip()
    if tail:
        compounds.append(tail)
    return compounds


def _is_invalid_selector_branch(single_selector: str, *, _depth: int = 0, _in_has: bool = False) -> bool:
    """Return True if a single selector's subject (or required wrapper inside `:has`) targets an invalid state."""
    if _depth > _MAX_SELECTOR_RECURSION_DEPTH:
        return False
    cleaned = single_selector.strip().lstrip(">+~").strip()
    if not cleaned:
        return False
    subj = _selector_subject(cleaned)
    if _compound_has_direct_invalid(subj):
        return True
    if _in_has:
        compounds = _split_top_level_compounds(cleaned)
        if len(compounds) > 1:
            for comp in compounds[:-1]:
                if _is_invalid_selector_branch(comp, _depth=_depth + 1, _in_has=True):
                    return True
    # Walk top-level functional pseudos on the subject: skip `[...]` attribute selectors
    # (so quoted strings cannot impersonate `:has(:invalid)`), skip `:not(...)`, and for
    # `:has(...)`, `:is(...)`, `:where(...)` require EVERY comma-separated branch to be invalid.
    lower = subj.lower()
    i = 0
    n = len(subj)
    while i < n:
        if subj[i] == "[":
            j = i + 1
            in_q: Optional[str] = None
            while j < n:
                ch = subj[j]
                if in_q:
                    if ch == "\\" and j + 1 < n:
                        j += 2
                        continue
                    if ch == in_q:
                        in_q = None
                else:
                    if ch in ('"', "'"):
                        in_q = ch
                    elif ch == "]":
                        j += 1
                        break
                j += 1
            i = j
            continue
        if lower.startswith(":not(", i):
            i = _find_matching_paren(subj, i + 4)
            continue
        matched = next((p for p in (":has(", ":is(", ":where(") if lower.startswith(p, i)), None)
        if matched is not None:
            open_idx = i + len(matched) - 1
            j = _find_matching_paren(subj, open_idx)
            inner = subj[open_idx + 1 : j - 1]
            branches = _split_top_level_selectors(inner)
            child_in_has = _in_has or (matched == ":has(")
            if branches and all(
                _is_invalid_selector_branch(b, _depth=_depth + 1, _in_has=child_in_has) for b in branches
            ):
                return True
            i = j
            continue
        if subj[i] == ":":
            other_fn = re.match(r":[A-Za-z_-]+\(", subj[i:])
            if other_fn:
                i = _find_matching_paren(subj, i + other_fn.end() - 1)
                continue
        i += 1
    return False


def _is_invalid_focus_selector(selector: str) -> bool:
    """Return True only when every comma-separated selector's subject targets an invalid state (directly or via unconditional `:has`/`:is`/`:where`)."""
    parts = _split_top_level_selectors(selector)
    return bool(parts) and all(_is_invalid_selector_branch(p) for p in parts)


def _is_zero_geometry_shadow_layer(layer: str) -> bool:
    """Return True if all length tokens in a box-shadow layer are zero (e.g. `0 0 0 0 currentColor`, `0 0 rgb(var(--rgb))`)."""
    # Strip color functions first so `var(...)` inside `rgb(var(--rgb))` is not mistaken for a length expression.
    geom_part = layer
    for fn in ("color-mix", "light-dark", "rgba", "rgb", "hsla", "hsl", "hwb", "oklch", "oklab", "lch", "lab", "color"):
        geom_part = _strip_balanced_fn(geom_part, fn)
    without_fns = re.sub(r"[A-Za-z_-]+\s*\([^)]*\)", "", geom_part)
    low = geom_part.lower()
    if any(fn in low for fn in ("var(", "calc(", "min(", "max(", "clamp(")):
        lengths = [tok for tok in without_fns.split() if _CSS_LENGTH_TOKEN_RE.match(tok)]
        if len(lengths) < 4:
            return False
    else:
        lengths = [tok for tok in without_fns.split() if _CSS_LENGTH_TOKEN_RE.match(tok)]
    if len(lengths) < 2:
        return False
    return all(re.match(r"^[+-]?0(?:\.0+)?(?:[a-z%]+)?$", tok, re.IGNORECASE) for tok in lengths)


def _is_visible_shadow_value(clean_val: str) -> bool:
    """Return True when a normalized CSS `box-shadow` value has at least one visible (non-transparent, non-zero) layer."""
    if not clean_val or clean_val in _INVISIBLE_SHADOW_VALS:
        return False
    layers = _split_top_level_selectors(clean_val)
    if not layers:
        return False
    for layer in layers:
        if evaluate("css-shadow", layer in _INVISIBLE_SHADOW_VALS,
                    _is_transparent_color_expr(layer), _is_zero_geometry_shadow_layer(layer)):
            return True
    return False


def _effective_box_shadow_is_visible(parsed_decls: Sequence[tuple[str, str, int]]) -> bool:
    """Evaluate CSS cascade within a single rule block (`!important` and last-declaration-wins) for `box-shadow`."""
    eff_val: Optional[str] = None
    eff_important = False
    for prop, val, _ in parsed_decls:
        if prop != "box-shadow":
            continue
        is_imp = bool(_IMPORTANT_RE.search(val))
        clean_val = _IMPORTANT_RE.sub("", val).strip().lower()
        if evaluate("css-layer", is_imp, eff_important):
            eff_val = clean_val
            eff_important = is_imp
    return eff_val is not None and _is_visible_shadow_value(eff_val)


def _has_focus_visible_selector(selector: str) -> bool:
    """Return True when selector contains `:focus-visible` outside a single `:not(...)` (double `:not(:not(:focus-visible))` counts)."""
    out: List[str] = []
    i = 0
    n = len(selector)
    lower = selector.lower()
    while i < n:
        if lower.startswith(":not(", i):
            j = i + 5
            depth = 1
            while j < n and depth > 0:
                if selector[j] == "(":
                    depth += 1
                elif selector[j] == ")":
                    depth -= 1
                j += 1
            inner = lower[i + 5 : j - 1]
            # Strip single negation; keep double negation (e.g. `:not(:not(:focus-visible))`).
            if ":not(" in inner:
                out.append(inner)
            i = j
            continue
        out.append(lower[i])
        i += 1
    return ":focus-visible" in "".join(out)


_PARENT_FOCUS_ANY_SUFFIX_RE = re.compile(
    r"(?::focus-within|:has\(\s*\*?:focus-visible\s*\))$",
    re.IGNORECASE,
)
_PARENT_FOCUS_DIRECT_SUFFIX_RE = re.compile(
    r":has\(\s*>\s*\*?:focus-visible\s*\)$",
    re.IGNORECASE,
)
_INNER_FORM_CONTROL_RE = re.compile(r"^(?:input|textarea|select)(?:$|[.#\[:])", re.IGNORECASE)
_OUTLINE_VISIBLE_STYLES = frozenset({"solid", "dashed", "dotted", "double", "groove", "ridge", "inset", "outset", "auto"})
_ZERO_LENGTH_TOKEN_RE = re.compile(r"^[+-]?(?:0(?:\.0+)?|\.0+)(?:[a-z%]+)?$", re.IGNORECASE)


def _normalize_css_selector(sel: str) -> str:
    """Normalize whitespace around combinators for exact selector comparison."""
    s = re.sub(r"\s+", " ", sel.strip())
    s = re.sub(r"\s*([>+~])\s*", r" \1 ", s)
    return s.strip()


def _effective_outline_is_visible(parsed_decls: Sequence[tuple[str, str, int]]) -> bool:
    """Return True if a rule block's effective `outline` / `outline-width` + `outline-style` paints a visible focus ring."""
    effective: Dict[str, tuple[str, bool]] = {}
    for prop, val, _ in parsed_decls:
        if prop not in {"outline", "outline-width", "outline-style", "outline-color"}:
            continue
        is_imp = bool(_IMPORTANT_RE.search(val))
        clean_v = _IMPORTANT_RE.sub("", val).strip().lower()
        if prop == "outline":
            # Shorthand `outline` resets non-!important earlier longhands (and resets !important longhands if shorthand is !important).
            for lh in ("outline-width", "outline-style", "outline-color"):
                prev_lh = effective.get(lh)
                if prev_lh is not None and evaluate("css-layer", is_imp, prev_lh[1]):
                    del effective[lh]
        prev = effective.get(prop)
        if prev is None or evaluate("css-layer", is_imp, prev[1]):
            effective[prop] = (clean_v, is_imp)
    # An !important `outline` shorthand beats non-!important longhand overrides.
    outline_imp = bool("outline" in effective and effective["outline"][1])
    eff_style = effective.get("outline-style")
    if eff_style and (eff_style[1] or not outline_imp) and eff_style[0] in {
        "none",
        "hidden",
        "initial",
        "unset",
        "revert",
        "revert-layer",
    }:
        return False
    eff_color = effective.get("outline-color")
    if eff_color and (eff_color[1] or not outline_imp) and _is_transparent_color_expr(eff_color[0]):
        return False
    eff_width = effective.get("outline-width")
    if eff_width and (eff_width[1] or not outline_imp) and _ZERO_LENGTH_TOKEN_RE.match(eff_width[0]):
        return False
    shorthand_has_visible_style = False
    shorthand_zero_width = False
    shorthand_transparent = False
    if "outline" in effective:
        v = effective["outline"][0]
        if v not in _INVISIBLE_SHADOW_VALS:
            shorthand_transparent = _is_transparent_color_expr(v)
            stripped_v = v
            for fn in ("color-mix", "light-dark", "rgba", "rgb", "hsla", "hsl", "hwb", "oklch", "oklab", "lch", "lab", "color"):
                stripped_v = _strip_balanced_fn(stripped_v, fn)
            tokens = stripped_v.split()
            shorthand_zero_width = any(_ZERO_LENGTH_TOKEN_RE.match(t) for t in tokens)
            if not any(t in {"none", "hidden"} for t in tokens):
                shorthand_has_visible_style = any(t in _OUTLINE_VISIBLE_STYLES for t in tokens)

    explicit_style_visible = bool(
        "outline-style" in effective
        and (effective["outline-style"][1] or not outline_imp)
        and effective["outline-style"][0] in _OUTLINE_VISIBLE_STYLES
    )
    explicit_width_visible = bool(
        "outline-width" in effective
        and (effective["outline-width"][1] or not outline_imp)
        and effective["outline-width"][0] not in _INVISIBLE_SHADOW_VALS
        and not _ZERO_LENGTH_TOKEN_RE.match(effective["outline-width"][0])
    )
    explicit_color_visible = bool(
        "outline-color" in effective
        and (effective["outline-color"][1] or not outline_imp)
        and not _is_transparent_color_expr(effective["outline-color"][0])
    )

    longhand = bool(eff_width and evaluate("css-layer", eff_width[1], outline_imp))
    width = evaluate("css-paint", shorthand_zero_width, explicit_width_visible, longhand)
    color = evaluate("css-paint", shorthand_transparent, explicit_color_visible, False)
    return evaluate("css-outline", shorthand_has_visible_style or explicit_style_visible, width, color)


def _parse_layer_order(code: str) -> Dict[str, int]:
    """Parse `@layer a, b, c;` and nested `@layer name { ... }` declarations into hierarchical cascade priority ranks."""
    top_order: Dict[str, int] = {}
    sub_order: Dict[str, int] = {}

    def _register(full_name: str) -> None:
        top = full_name.split(".", 1)[0]
        if top not in top_order:
            top_order[top] = len(top_order)
        if full_name not in sub_order:
            sub_order[full_name] = top_order[top] * 1000 + (len(sub_order) if "." in full_name else 999)

    stack: List[tuple[int, int, Optional[str]]] = [(0, len(code), None)]
    while stack:
        start, end, prefix = stack.pop()
        i = start
        while i < end:
            m = re.search(r"@layer\b", code[i:end])
            if not m:
                break
            pos = i + m.end()
            # Find next `;` or `{`
            semi = code.find(";", pos, end)
            brace = code.find("{", pos, end)
            if semi != -1 and (brace == -1 or semi < brace):
                raw_names = code[pos:semi]
                for raw in raw_names.split(","):
                    name = raw.strip()
                    if name:
                        _register(f"{prefix}.{name}" if prefix else name)
                i = semi + 1
            elif brace != -1:
                raw_name = code[pos:brace].strip()
                full_name = f"{prefix}.{raw_name}" if (prefix and raw_name) else (raw_name or prefix)
                if full_name:
                    _register(full_name)
                _, close_idx = extract_brace_block(code, brace)
                if close_idx + 1 < end:
                    stack.append((close_idx + 1, end, prefix))
                stack.append((brace + 1, close_idx, full_name))
                break
            else:
                break
    return sub_order


def _layer_rank_for(lname: Optional[str], l_order: Dict[str, int]) -> int:
    if not lname:
        return (len(l_order) + 1) * 1000
    if lname in l_order:
        return l_order[lname]
    top = lname.split(".", 1)[0]
    if top in l_order:
        return (l_order[top] // 1000) * 1000 + 500
    return (len(l_order) + 1) * 1000


def _layer_name_from_at_rule(selector: str) -> Optional[str]:
    m = re.match(r"^@layer\s+([A-Za-z0-9_.-]+)", selector.strip())
    return m.group(1) if m else None


def _collect_composite_focus_parent_decls(
    code: str,
    *,
    base_offset: int = 0,
    in_layer: bool = False,
    layer_rank: Optional[int] = None,
    layer_name: Optional[str] = None,
    layer_order: Optional[Dict[str, int]] = None,
    known_any_parents: Optional[Set[str]] = None,
    known_direct_parents: Optional[Set[str]] = None,
) -> tuple[Dict[str, List[tuple[str, str, int]]], Dict[str, List[tuple[str, str, int]]]]:
    """Collect cascade-ordered declarations for unconditional parent focus-ring rules (respecting named/nested `@layer` order & bare `!important` resets)."""
    decls_any: Dict[str, List[tuple[str, str, int]]] = {}
    decls_direct: Dict[str, List[tuple[str, str, int]]] = {}
    bare_imp_decls: Dict[str, List[tuple[str, str, int]]] = {}
    l_order = layer_order if layer_order is not None else _parse_layer_order(code)
    stack: List[tuple[int, int, bool, Optional[int], Optional[str]]] = [
        (0, len(code), in_layer, layer_rank, layer_name)
    ]
    while stack:
        start, end, cur_layer, cur_rank, cur_lname = stack.pop()
        i = start
        while i < end:
            brace_idx = code.find("{", i, end)
            if brace_idx == -1:
                break
            selector = _strip_leading_statement_at_rules(code[i:brace_idx])
            body, close_idx = extract_brace_block(code, brace_idx)
            block_start = brace_idx + 1
            i = close_idx + 1
            # Recurse iteratively into unconditional @layer blocks (preserving nested layer names & priority)
            if selector.startswith("@layer"):
                raw_lname = _layer_name_from_at_rule(selector)
                full_lname = f"{cur_lname}.{raw_lname}" if (cur_lname and raw_lname) else (raw_lname or cur_lname)
                next_rank = _layer_rank_for(full_lname, l_order)
                if i < end:
                    stack.append((i, end, cur_layer, cur_rank, cur_lname))
                stack.append((block_start, close_idx, True, next_rank, full_lname))
                break
            if selector.startswith("@"):
                continue
            has_focus_sel = ":focus-within" in selector.lower() or ":focus-visible" in selector.lower()
            has_imp_ring = bool(re.search(r"!\s*important\b", body, re.IGNORECASE)) and any(
                p in body.lower() for p in ("outline", "box-shadow")
            )
            if not has_focus_sel and not has_imp_ring:
                continue
            parsed_decls: List[tuple[str, str, int]] = []
            eff_rank = cur_rank if cur_rank is not None else 0
            for decl, decl_off in _split_css_declarations(body):
                decl_stripped = decl.strip()
                if ":" in decl_stripped:
                    prop, val = decl_stripped.split(":", 1)
                    is_imp = bool(_IMPORTANT_RE.search(val))
                    # CSS Cascade Level 5: earlier layer < later layer < unlayered (normal),
                    # and unlayered < later layer < earlier layer (!important).
                    if cur_layer:
                        layer_bias = (1_000_000 - eff_rank) * 10_000 if is_imp else (eff_rank - 1_000_000) * 10_000
                    else:
                        layer_bias = 0
                    parsed_decls.append(
                        (prop.strip().lower(), val.strip(), layer_bias + base_offset + block_start + decl_off)
                    )
            if not parsed_decls:
                continue
            imp_ring_decls = [
                (p, v, off - 500_000) for p, v, off in parsed_decls if p in _RING_PROPS and _IMPORTANT_RE.search(v)
            ]
            for part in _split_top_level_selectors(selector):
                stripped = part.strip()
                m_any = _PARENT_FOCUS_ANY_SUFFIX_RE.search(stripped)
                m_dir = None if m_any else _PARENT_FOCUS_DIRECT_SUFFIX_RE.search(stripped)
                m = m_any or m_dir
                if not m:
                    if imp_ring_decls:
                        norm_p = _normalize_css_selector(part)
                        if norm_p:
                            bare_imp_decls.setdefault(norm_p, []).extend(imp_ring_decls)
                    continue
                raw_base = stripped[: m.start()]
                # Reject descendant/combinator pseudo (e.g. `.field :has(:focus-visible)`) — pseudo must attach directly to parent
                if not raw_base or raw_base[-1].isspace() or raw_base[-1] in ">+~":
                    continue
                base = raw_base.strip()
                if not base:
                    continue
                # Require unconditional parent container selector (not negated or error-state-only)
                low_base = base.lower()
                if ":not(" in low_base or ":invalid" in low_base or "aria-invalid" in low_base:
                    continue
                norm_base = _normalize_css_selector(base)
                target_map = decls_any if m_any else decls_direct
                target_map.setdefault(norm_base, []).extend(parsed_decls)
    for k, imp_list in bare_imp_decls.items():
        if k in decls_any or (known_any_parents and k in known_any_parents):
            decls_any.setdefault(k, []).extend(imp_list)
        if k in decls_direct or (known_direct_parents and k in known_direct_parents):
            decls_direct.setdefault(k, []).extend(imp_list)
    for d in decls_any.values():
        d.sort(key=lambda t: t[2])
    for d in decls_direct.values():
        d.sort(key=lambda t: t[2])
    return decls_any, decls_direct


def _merge_parent_decls(
    base: Dict[str, List[tuple[str, str, int]]],
    override: Dict[str, List[tuple[str, str, int]]],
) -> Dict[str, List[tuple[str, str, int]]]:
    if not override:
        return base
    merged = dict(base)
    for k, v in override.items():
        merged[k] = sorted(merged.get(k, []) + v, key=lambda t: t[2])
    return merged


def _media_kind(selector: str) -> Optional[str]:
    low = selector.lower()
    if not low.startswith("@media"):
        return None
    if re.search(r"\bprint\b", low) and not re.search(r"\bscreen\b", low):
        return "print"
    if re.search(r"\bscreen\b", low) and not re.search(r"\bprint\b", low):
        return "screen"
    return None


_RING_PROPS = frozenset({"box-shadow", "outline", "outline-width", "outline-style", "outline-color"})


def _find_conditionally_revoked_parents(
    code: str,
    global_any_decls: Dict[str, List[tuple[str, str, int]]],
    global_direct_decls: Dict[str, List[tuple[str, str, int]]],
    *,
    base_offset: int = 0,
    target_media: Optional[str] = None,
    layer_order: Optional[Dict[str, int]] = None,
) -> tuple[Dict[str, tuple[int, bool]], Dict[str, tuple[int, bool]]]:
    """Return `{selector: (max_revocation_offset, is_important)}` for parent selectors revoked inside compatible `@media`/`@container`/`@supports`."""
    revoked_any: Dict[str, tuple[int, bool]] = {}
    revoked_direct: Dict[str, tuple[int, bool]] = {}
    l_order = layer_order if layer_order is not None else _parse_layer_order(code)

    def _record_rev(target_map: Dict[str, tuple[int, bool]], key: str, off: int, is_imp: bool) -> None:
        prev = target_map.get(key)
        if prev is None or (is_imp and not prev[1]) or (is_imp == prev[1] and off > prev[0]):
            target_map[key] = (off, is_imp)

    stack: List[
        tuple[int, int, Dict[str, List[tuple[str, str, int]]], Dict[str, List[tuple[str, str, int]]], bool, Optional[int]]
    ] = [
        (0, len(code), global_any_decls, global_direct_decls, False, None)
    ]
    while stack:
        start, end, cur_any, cur_direct, cur_layer, cur_rank = stack.pop()
        i = start
        while i < end:
            brace_idx = code.find("{", i, end)
            if brace_idx == -1:
                break
            selector = _strip_leading_statement_at_rules(code[i:brace_idx])
            body, close_idx = extract_brace_block(code, brace_idx)
            block_start = brace_idx + 1
            i = close_idx + 1
            if selector.startswith(("@media", "@container", "@supports")):
                mk = _media_kind(selector)
                if target_media is not None and mk is not None and mk != target_media:
                    continue
                local_any, local_direct = _collect_composite_focus_parent_decls(
                    body,
                    base_offset=base_offset + block_start,
                    in_layer=cur_layer,
                    layer_rank=cur_rank,
                    layer_order=l_order,
                    known_any_parents=set(cur_any.keys()),
                    known_direct_parents=set(cur_direct.keys()),
                )
                merged_any = _merge_parent_decls(cur_any, local_any)
                merged_direct = _merge_parent_decls(cur_direct, local_direct)
                for k, ldecls in local_any.items():
                    ring_decls = [t for t in ldecls if t[0] in _RING_PROPS]
                    if not ring_decls:
                        continue
                    rev_imp = any(bool(_IMPORTANT_RE.search(t[1])) for t in ring_decls)
                    max_off = max(t[2] for t in ring_decls)
                    is_vis = _effective_box_shadow_is_visible(merged_any[k]) or _effective_outline_is_visible(merged_any[k])
                    if not is_vis:
                        _record_rev(revoked_any, k, max_off, rev_imp)
                    if k in global_direct_decls:
                        combined_d = sorted(
                            merged_direct.get(k, []) + merged_any.get(k, []),
                            key=lambda t: t[2],
                        )
                        if not (
                            _effective_box_shadow_is_visible(combined_d) or _effective_outline_is_visible(combined_d)
                        ):
                            _record_rev(revoked_direct, k, max_off, rev_imp)
                for k, ldecls in local_direct.items():
                    ring_decls = [t for t in ldecls if t[0] in _RING_PROPS]
                    if not ring_decls:
                        continue
                    rev_imp = any(bool(_IMPORTANT_RE.search(t[1])) for t in ring_decls)
                    max_off = max(t[2] for t in ring_decls)
                    combined_d = sorted(
                        merged_any.get(k, []) + merged_direct.get(k, []),
                        key=lambda t: t[2],
                    )
                    if not (
                        _effective_box_shadow_is_visible(combined_d)
                        or _effective_outline_is_visible(combined_d)
                    ):
                        _record_rev(revoked_direct, k, max_off, rev_imp)
                stack.append((block_start, close_idx, merged_any, merged_direct, cur_layer, cur_rank))
            elif selector.startswith("@layer"):
                lname = _layer_name_from_at_rule(selector)
                next_rank = _layer_rank_for(lname, l_order)
                stack.append((block_start, close_idx, cur_any, cur_direct, True, next_rank))
    return revoked_any, revoked_direct


def _visible_parents_from_decls(decls_map: Dict[str, List[tuple[str, str, int]]]) -> Set[str]:
    return {
        k
        for k, d in decls_map.items()
        if _effective_box_shadow_is_visible(d) or _effective_outline_is_visible(d)
    }


def _is_composite_inner_field_with_parent_ring(
    selector: str,
    any_parents: Set[str],
    direct_parents: Set[str],
    any_decls: Optional[Dict[str, List[tuple[str, str, int]]]] = None,
    direct_decls: Optional[Dict[str, List[tuple[str, str, int]]]] = None,
    revoked_any: Optional[Set[str]] = None,
    revoked_direct: Optional[Set[str]] = None,
) -> bool:
    """Return True when every comma-separated selector targets an inner `<input>`/`<textarea>`/`<select>` whose parent defines a matching visible focus ring."""
    if not any_parents and not direct_parents:
        return False
    parts = _split_top_level_selectors(selector)
    if not parts:
        return False
    for p in parts:
        depth_p = depth_b = 0
        comb_positions: List[int] = []
        for idx, ch in enumerate(p):
            if ch == "(":
                depth_p += 1
            elif ch == ")":
                depth_p = max(0, depth_p - 1)
            elif ch == "[":
                depth_b += 1
            elif ch == "]":
                depth_b = max(0, depth_b - 1)
            elif depth_p == 0 and depth_b == 0 and ch in ("+", "~"):
                # Sibling combinators break ancestor-descendant containment (`.f + .wrap input` is NOT inside `.f`).
                comb_positions = []
            elif depth_p == 0 and depth_b == 0 and ch in (" ", "\t", "\n", ">"):
                comb_positions.append(idx)
        if not comb_positions:
            return False
        last_comb = comb_positions[-1]
        child = p[last_comb + 1 :].strip()
        if not _INNER_FORM_CONTROL_RE.match(child):
            return False

        # Collect candidate ancestor prefixes (immediate parent first, then outer ancestors for `.f .wrap input`).
        matched_parent = False
        seen_anc: Set[str] = set()
        for ci in reversed(comb_positions):
            comb_segment = p[: ci + 1]
            is_immediate = ci == last_comb
            is_direct_child = is_immediate and comb_segment.rstrip(" \t\n").endswith(">")
            ancestor = _normalize_css_selector(comb_segment.rstrip(" \t\n>"))
            if not ancestor or ancestor in seen_anc:
                continue
            seen_anc.add(ancestor)
            if (revoked_direct and ancestor in revoked_direct) or (revoked_any and ancestor in revoked_any):
                continue
            if direct_decls and ancestor in direct_decls:
                combined = sorted(
                    (any_decls.get(ancestor, []) if any_decls else []) + direct_decls[ancestor],
                    key=lambda t: t[2],
                )
                if not (_effective_box_shadow_is_visible(combined) or _effective_outline_is_visible(combined)):
                    continue
                if is_direct_child:
                    matched_parent = True
                    break
            if ancestor in any_parents:
                matched_parent = True
                break
            if is_direct_child and ancestor in direct_parents:
                matched_parent = True
                break
        if not matched_parent:
            return False
    return True


def _has_focus_visible_indicator(code: str) -> bool:
    """Return True if stylesheet defines a visible (effective) :focus-visible outline, box-shadow, or border."""
    indicator_props = {"outline", "outline-width", "box-shadow", "border", "border-color"}
    for m in re.finditer(r"([^{}]*:focus-visible[^{}]*)\{", code, re.IGNORECASE):
        if not _has_focus_visible_selector(m.group(1)):
            continue
        body, _ = extract_brace_block(code, m.end() - 1)
        effective: Dict[str, tuple[str, bool]] = {}
        for decl, _ in _split_css_declarations(body):
            if ":" not in decl:
                continue
            prop, val = decl.split(":", 1)
            p = prop.strip().lower()
            if p not in indicator_props:
                continue
            is_imp = bool(_IMPORTANT_RE.search(val))
            clean_v = _IMPORTANT_RE.sub("", val).strip().lower()
            prev = effective.get(p)
            if prev is None or evaluate("css-layer", is_imp, prev[1]):
                effective[p] = (clean_v, is_imp)
        for p, (v, _) in effective.items():
            if p == "box-shadow":
                if _is_visible_shadow_value(v):
                    return True
            elif v not in _INVISIBLE_SHADOW_VALS and not _is_transparent_color_expr(v):
                return True
    return False


def analyze_css(
    path: Path,
    source: str,
    *,
    line_offset: int = 0,
    raw_lines_override: Optional[Sequence[str]] = None,
    extra_token_prefixes: Sequence[str] = (),
) -> List[Finding]:
    """Structural CSS rule/declaration analyzer (handles multiline values, calc(), :focus, dividers)."""
    findings: List[Finding] = []
    file_str = str(path)
    token_prefixes = merge_token_prefixes(WEB_TOKEN_PREFIXES, extra_token_prefixes)
    extra_css_prefixes = tuple(p.strip() for p in extra_token_prefixes if isinstance(p, str) and p.strip().startswith("--"))
    extra_all_prefixes = tuple(p.strip() for p in extra_token_prefixes if isinstance(p, str) and p.strip())

    if generated_source("web", path):
        return findings

    exempt_tok001 = is_generated_token_file(path, source)
    exempt_tok002 = is_token_definition_file(path, source)
    source_lines = source.splitlines()
    raw_lines = raw_lines_override if raw_lines_override is not None else comment_only_lines(source, ext=path.suffix or ".css")
    code = _strip_css_comments(source)
    is_gtk_css = bool(
        re.search(r"@define-color\b|@(?:window|view|card|accent|success|warning|error)_[a-z_]+|alpha\s*\(\s*@", code)
    )
    has_focus_visible_fallback = _has_focus_visible_indicator(code)
    stylesheet_layer_order = _parse_layer_order(code)
    composite_any_decls, composite_direct_decls = _collect_composite_focus_parent_decls(
        code, layer_order=stylesheet_layer_order
    )
    has_motion_decl = "@keyframes" in code.lower()
    first_motion_line = 0

    # GTK4 @define-color with raw hex outside generated token stylesheets
    if not exempt_tok002:
        for m in re.finditer(r"@define-color\s+([A-Za-z0-9_-]+)\s+([^;]+);", code):
            val = m.group(2).strip()
            if HEX_COLOR_RE.search(val):
                line_no = line_offset + line_at_offset(code, m.start())
                if not has_allow_comment(raw_lines, line_no, "raw-color", aliases=("TOK-002",)):
                    findings.append(
                        make_finding(
                            "TOK-002",
                            f"Raw hex color in GTK @define-color '{m.group(1)} {val}' forbidden outside Generated/gtk-tokens.css.",
                            path=file_str,
                            line=line_no,
                            snippet=m.group(0)[:100],
                        )
                    )

    # Precompute stylesheet-wide conditional revocations ONCE per media kind (O(N), avoiding quadratic rescanning).
    has_focus_pseudo = ":focus-within" in code.lower() or ":focus-visible" in code.lower()
    if has_focus_pseudo:
        top_rev_by_media: Dict[Optional[str], tuple[Dict[str, tuple[int, bool]], Dict[str, tuple[int, bool]]]] = {
            mk: _find_conditionally_revoked_parents(
                code,
                composite_any_decls,
                composite_direct_decls,
                base_offset=0,
                target_media=mk,
                layer_order=stylesheet_layer_order,
            )
            for mk in (None, "screen", "print")
        }
    else:
        top_rev_by_media = {None: ({}, {}), "screen": ({}, {}), "print": ({}, {})}
    top_rev_any, top_rev_direct = top_rev_by_media[None]

    _RESTORE_PROPS = frozenset({"box-shadow", "outline", "outline-style"})

    def _effective_revoked_set(
        rev_map: Dict[str, tuple[int, bool]],
        local_decls: Dict[str, List[tuple[str, str, int]]],
    ) -> Set[str]:
        out: Set[str] = set()
        for k, (rev_off, rev_imp) in rev_map.items():
            # Only style-defining ring properties (`box-shadow`, `outline`, `outline-style`) can restore a revoked ring!
            if k in local_decls and (
                _effective_box_shadow_is_visible(local_decls[k]) or _effective_outline_is_visible(local_decls[k])
            ):
                restore_decls = [t for t in local_decls[k] if t[0] in _RESTORE_PROPS]
                if restore_decls:
                    local_imp = any(bool(_IMPORTANT_RE.search(t[1])) for t in restore_decls)
                    max_ring_off = max(t[2] for t in restore_decls)
                    if (local_imp and not rev_imp) or (local_imp == rev_imp and max_ring_off > rev_off):
                        continue
            out.add(k)
        return out

    def _merge_rev_maps(
        a: Dict[str, tuple[int, bool]],
        b: Dict[str, tuple[int, bool]],
    ) -> Dict[str, tuple[int, bool]]:
        if not b:
            return a
        out = dict(a)
        for k, (off, is_imp) in b.items():
            prev = out.get(k)
            if prev is None or (is_imp and not prev[1]) or (is_imp == prev[1] and off > prev[0]):
                out[k] = (off, is_imp)
        return out

    region_stack: List[
        tuple[
            int,
            int,
            Dict[str, List[tuple[str, str, int]]],
            Dict[str, List[tuple[str, str, int]]],
            Dict[str, tuple[int, bool]],
            Dict[str, tuple[int, bool]],
            bool,
            Optional[int],
            Optional[str],
        ]
    ] = [
        (0, len(code), composite_any_decls, composite_direct_decls, top_rev_any, top_rev_direct, False, None, None)
    ]
    while region_stack:
        (
            region_start,
            region_end,
            active_any_decls,
            active_direct_decls,
            revoked_any_map,
            revoked_direct_map,
            cur_in_layer,
            cur_layer_rank,
            cur_layer_name,
        ) = region_stack.pop()
        revoked_any = _effective_revoked_set(revoked_any_map, active_any_decls)
        revoked_direct = _effective_revoked_set(revoked_direct_map, active_direct_decls)
        active_any_parents = _visible_parents_from_decls(active_any_decls) - revoked_any
        active_direct_parents = _visible_parents_from_decls(active_direct_decls) - revoked_direct
        i = region_start
        while i < region_end:
            brace_idx = code.find("{", i, region_end)
            if brace_idx == -1:
                break
            selector = _strip_leading_statement_at_rules(code[i:brace_idx])
            body, close_idx = extract_brace_block(code, brace_idx)
            block_start_offset = brace_idx + 1
            i = close_idx + 1

            # Push remainder of current region first (preserving its region-wide revocations & layer state!),
            # then nested @media/@container/@supports/@layer block on top for exact source-order DFS.
            if selector.startswith(("@media", "@container", "@supports", "@layer")):
                if selector.startswith("@layer"):
                    child_in_layer = True
                    raw_lname = _layer_name_from_at_rule(selector)
                    child_layer_name: Optional[str] = (
                        f"{cur_layer_name}.{raw_lname}"
                        if (cur_layer_name and raw_lname)
                        else (raw_lname or cur_layer_name)
                    )
                    child_layer_rank: Optional[int] = _layer_rank_for(child_layer_name, stylesheet_layer_order)
                else:
                    child_in_layer = cur_in_layer
                    child_layer_name = cur_layer_name
                    child_layer_rank = cur_layer_rank
                local_any_d, local_direct_d = _collect_composite_focus_parent_decls(
                    body,
                    base_offset=block_start_offset,
                    in_layer=child_in_layer,
                    layer_rank=child_layer_rank,
                    layer_name=child_layer_name,
                    layer_order=stylesheet_layer_order,
                )
                merged_any_d = _merge_parent_decls(active_any_decls, local_any_d)
                merged_direct_d = _merge_parent_decls(active_direct_decls, local_direct_d)
                mk = _media_kind(selector)
                base_rev_any, base_rev_direct = top_rev_by_media[mk] if mk is not None else (revoked_any_map, revoked_direct_map)
                eff_child_rev_any = base_rev_any
                eff_child_rev_direct = base_rev_direct
                if i < region_end:
                    region_stack.append(
                        (
                            i,
                            region_end,
                            active_any_decls,
                            active_direct_decls,
                            revoked_any_map,
                            revoked_direct_map,
                            cur_in_layer,
                            cur_layer_rank,
                            cur_layer_name,
                        )
                    )
                region_stack.append(
                    (
                        block_start_offset,
                        close_idx,
                        merged_any_d,
                        merged_direct_d,
                        eff_child_rev_any,
                        eff_child_rev_direct,
                        child_in_layer,
                        child_layer_rank,
                        child_layer_name,
                    )
                )
                break

            def _is_theme_root_selector(raw_sel: str) -> bool:
                parts = [p.strip() for p in _split_top_level_selectors(raw_sel) if p.strip()]
                if not parts:
                    return False
                token_re = re.compile(
                    r"^(?::root|:host|html)(?:\[[^\]]+\]|:[a-zA-Z-]+(?:\([^)]*\))?)*$"
                    r"|^(?:\[data-(?:theme|color-scheme|appearance)(?:[~|^$*]?=[^\]]*)?\])+"
                    r"(?::[a-zA-Z-]+(?:\([^)]*\))?)*$"
                )
                return all(bool(token_re.fullmatch(p)) for p in parts)

            is_root_token_block = ":root" in selector or _is_theme_root_selector(selector)
            is_focus_selector = ":focus" in selector
            is_pointer_only_focus_sel = _is_pointer_only_focus_selector(selector)
            is_focus_visible_sel = _has_focus_visible_selector(selector)

            # Pre-parse declarations in this rule block so block-level compensating indicators
            # (such as a visible `box-shadow` focus ring) are visible before evaluating `outline: none`.
            parsed_decls: List[tuple[str, str, int]] = []
            for decl, decl_offset in _split_css_declarations(body):
                decl_stripped = decl.strip()
                if ":" not in decl_stripped:
                    continue
                prop, val = decl_stripped.split(":", 1)
                prop = prop.strip().lower()
                val = val.strip()
                leading_ws = len(decl) - len(decl.lstrip())
                line_no = line_offset + line_at_offset(code, block_start_offset + decl_offset + leading_ws)
                parsed_decls.append((prop, val, line_no))

            block_has_visible_focus_box_shadow = _all_selectors_are_focus(selector) and _effective_box_shadow_is_visible(parsed_decls)

            for prop, val, line_no in parsed_decls:

                # Skip custom property definitions inside :root or project-declared token prefixes
                if (is_root_token_block and prop.startswith("--")) or (extra_css_prefixes and prop.startswith(extra_css_prefixes)):
                    continue

                if prop in {"animation", "animation-name", "transition", "transition-property"}:
                    clean_motion = _IMPORTANT_RE.sub("", val).strip().lower()
                    if clean_motion and clean_motion not in _MOTION_NONE_VALS and not re.fullmatch(r"none(?:\s+0(?:\.0+)?m?s)*", clean_motion):
                        has_motion_decl = True
                        if first_motion_line == 0:
                            first_motion_line = line_no

                # TOK-001: calc(...) token arithmetic (e.g., calc(var(--ds-space-md) + 4px))
                if "calc(" in val and any(p in val for p in token_prefixes) and re.search(r"[+\-*/]\s*\d", val):
                    if not has_allow_comment(raw_lines, line_no, "TOK-001"):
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
                if prop in CSS_LAYOUT_PROPS and not exempt_tok001:
                    without_vars = _strip_balanced_fn(val, "var")
                    for pfx in extra_all_prefixes:
                        if not pfx.startswith("--"):
                            without_vars = without_vars.replace(pfx, "")
                    if re.search(r"(?<![A-Za-z0-9_-])(?:[1-9]\d*(?:\.\d+)?|0?\.\d+)(?:px|rem|em|pt)\b", without_vars):
                        if not (
                            has_allow_comment(raw_lines, line_no, "gtk4-14-css")
                            or has_allow_comment(raw_lines, line_no, "raw-unit", aliases=("TOK-001",))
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
                    if not has_allow_comment(raw_lines, line_no, "raw-color", aliases=("TOK-002",)):
                        findings.append(
                            make_finding(
                                "TOK-002",
                                f"Raw hex color in '{prop}: {val}' is forbidden; use semantic CSS custom properties.",
                                path=file_str,
                                line=line_no,
                                snippet=f"{prop}: {val}",
                            )
                        )

                # web.focus.outline-none: outline: none/0 without :focus-visible indicator
                if prop in {"outline", "outline-width"} and _IMPORTANT_RE.sub("", val).strip().lower() in {"none", "0", "0px"}:
                    if evaluate(
                        "css-focus", bool(is_pointer_only_focus_sel), bool(block_has_visible_focus_box_shadow),
                        bool(_is_composite_inner_field_with_parent_ring(
                            selector,
                            active_any_parents,
                            active_direct_parents,
                            active_any_decls,
                            active_direct_decls,
                            revoked_any,
                            revoked_direct,
                        )),
                        bool(is_focus_visible_sel), bool(has_focus_visible_fallback),
                        has_allow_comment(raw_lines, line_no, "web.focus.outline-none", aliases=("WEB-OUTLINE-NONE",)),
                    ):
                        findings.append(
                            make_finding(
                                "web.focus.outline-none",
                                f"Focus indicator stripped via '{prop}: {val}' on '{selector}' without visible :focus-visible ring.",
                                path=file_str,
                                line=line_no,
                                snippet=f"{selector} {{ {prop}: {val} }}",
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
                        clean_shadow = _IMPORTANT_RE.sub("", val).strip().lower()
                        if _is_visible_shadow_value(clean_shadow):
                            findings.append(
                                make_finding(
                                    "TOK-002",
                                    f"All-around focus halo '{prop}: {val}' is forbidden (Decision #114).",
                                    path=file_str,
                                    line=line_no,
                                    snippet=f"{selector} {{ {prop}: {val} }}",
                                )
                            )
                    if prop == "border-color":
                        clean_border_val = _IMPORTANT_RE.sub("", val).strip()
                        is_field_border_var = _is_semantic_var_expr(clean_border_val, _BORDER_FIELD_TOKEN_NAME_RE)
                        is_invalid_semantic_err = bool(
                            _is_invalid_focus_selector(selector)
                            and _is_semantic_var_expr(clean_border_val, _SEMANTIC_ERROR_TOKEN_NAME_RE)
                        )
                        if not is_field_border_var and not is_invalid_semantic_err and not has_allow_comment(
                            raw_lines, line_no, "raw-color", aliases=("TOK-002", "web.color.semantic")
                        ):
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
                    if DIVIDER_SELECTOR_RE.search(selector) and not has_allow_comment(
                        raw_lines, line_no, "semantic-separator", aliases=("TOK-003",)
                    ):
                        findings.append(
                            make_finding(
                                "TOK-003",
                                f"Stray hairline border '{prop}: {val}' on '{selector}' without '/* faber-allow: semantic-separator */'.",
                                path=file_str,
                                line=line_no,
                                snippet=f"{selector} {{ {prop}: {val} }}",
                            )
                        )

                # web.layout.grid-overflow-375: bare minmax(>200px, 1fr)
                if prop == "grid-template-columns" and "min(" not in val:
                    gm = UNSAFE_MINMAX_RE.search(val)
                    if gm and evaluate("desktop-metric", "grid", gm.group(1), has_allow_comment(
                        raw_lines, line_no, "web.layout.grid-overflow-375", aliases=("WEB-GRID-OVERFLOW-375",)
                    )):
                        findings.append(
                            make_finding(
                                "web.layout.grid-overflow-375",
                                f"Bare '{gm.group(0)}' overflows 375px viewports; wrap with min({gm.group(1)}px, 100%).",
                                path=file_str,
                                line=line_no,
                                snippet=f"{prop}: {val}",
                            )
                        )

                # web.motion.transition-all
                if prop in {"transition", "transition-property"} and re.search(r"(?:^|[\s,])all(?:\s|$|,)", val, re.IGNORECASE):
                    if not has_allow_comment(
                        raw_lines, line_no, "web.motion.transition-all", aliases=("WEB-TRANSITION-ALL",)
                    ):
                        findings.append(
                            make_finding(
                                "web.motion.transition-all",
                                "Avoid 'transition: all'; list explicit compositor properties (transform, opacity).",
                                path=file_str,
                                line=line_no,
                                snippet=f"{prop}: {val}",
                            )
                        )

                # web.layout.raw-vh
                if re.search(r"(?<![A-Za-z0-9_])100vh\b", val, re.IGNORECASE) and "dvh" not in val.lower():
                    if not has_allow_comment(raw_lines, line_no, "web.layout.raw-vh", aliases=("WEB-RAW-VH",)):
                        findings.append(
                            make_finding(
                                "web.layout.raw-vh",
                                f"Raw '100vh' in '{prop}: {val}' clips under mobile browser chrome; use '100dvh'.",
                                path=file_str,
                                line=line_no,
                                snippet=f"{prop}: {val}",
                            )
                        )

                # web.typography.user-select-none on prose/body
                if prop in {"user-select", "-webkit-user-select"} and _IMPORTANT_RE.sub("", val).strip().lower() == "none":
                    selectors = [s.strip() for s in selector.split(",")]
                    if any(USER_SELECT_PROSE_RE.match(s) for s in selectors) and not has_allow_comment(
                        raw_lines, line_no, "web.typography.user-select-none", aliases=("WEB-USER-SELECT-NONE",)
                    ):
                        findings.append(
                            make_finding(
                                "web.typography.user-select-none",
                                f"'{prop}: none' on prose/root selector '{selector}' prevents text selection.",
                                path=file_str,
                                line=line_no,
                                snippet=f"{selector} {{ {prop}: {val} }}",
                            )
                        )

    if has_motion_decl and not re.search(r"prefers-reduced-motion\s*:\s*reduce", code, re.IGNORECASE):
        check_line = first_motion_line or (line_offset + 1)
        if not has_allow_comment(raw_lines, check_line, "web.motion.reduced-motion", aliases=("WEB-REDUCED-MOTION",)):
            findings.append(
                make_finding(
                    "web.motion.reduced-motion",
                    "Stylesheet defines animations/transitions without '@media (prefers-reduced-motion: reduce)'.",
                    path=file_str,
                    line=check_line,
                    snippet="prefers-reduced-motion: reduce",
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


def analyze_ts_html(
    path: Path,
    source: str,
    *,
    extra_token_prefixes: Sequence[str] = (),
) -> List[Finding]:
    """Analyze TypeScript / TSX / HTML files for Tier 1 scar and Web HIG rules."""
    findings: List[Finding] = []
    file_str = str(path)
    source_lines = source.splitlines()
    raw_lines = comment_only_lines(source, ext=path.suffix or ".tsx")
    is_html = path.suffix.lower() in {".html", ".htm", ".vue", ".svelte"}
    token_prefixes = merge_token_prefixes(WEB_TOKEN_PREFIXES, extra_token_prefixes)
    extra_all_prefixes = tuple(p.strip() for p in extra_token_prefixes if isinstance(p, str) and p.strip())

    code = _strip_html_comments(source) if is_html else source
    code = strip_c_comments(code, nested_block=False, language="html" if is_html else "js")
    local_consts = _extract_ts_constants(code)

    # For HTML/HTM files, also analyze embedded <style>...</style> blocks cleanly
    if is_html:
        for sm in STYLE_BLOCK_RE.finditer(code):
            style_inner = sm.group(1)
            style_start_line = line_at_offset(code, sm.start(1))
            findings.extend(
                analyze_css(
                    path,
                    style_inner,
                    line_offset=style_start_line - 1,
                    raw_lines_override=raw_lines,
                    extra_token_prefixes=extra_token_prefixes,
                )
            )
        # Strip <style> bodies before scanning HTML markup for JS/JSX/hex tokens
        code_markup = STYLE_BLOCK_RE.sub(lambda m: "\n" * m.group(0).count("\n"), code)
    else:
        code_markup = code

    # TOK-001: Local metrics laundering objects
    for m in re.finditer(r"\bconst\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*\{", code_markup):
        name = m.group(1)
        is_declared = any(p.rstrip(".").split(".")[0] == name for p in extra_all_prefixes)
        if not is_declared and LAUNDERING_CONTAINER_RE.search(name):
            body, _ = extract_brace_block(code_markup, m.end() - 1)
            line_no = line_at_offset(code_markup, m.start())
            if re.search(r":\s*\d+(?:\.\d+)?", body) and not has_allow_comment(raw_lines, line_no, "TOK-001"):
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Local metrics laundering object '{name}' defines raw numeric layout constants.",
                        path=file_str,
                        line=line_no,
                        snippet=m.group(0),
                    )
                )

    # TOK-001 + web.focus.outline-none: Inline React style={{ ... }}
    for m in re.finditer(r"style\s*=\s*\{\s*\{", code_markup):
        inner_brace = m.end() - 1
        body, _ = extract_brace_block(code_markup, inner_brace)
        line_no = line_at_offset(code_markup, m.start())
        for entry in split_top_level_args(body):
            if ":" not in entry:
                continue
            k, v = entry.split(":", 1)
            k = k.strip()
            v_clean = v.strip().strip("\"'")
            if k == "outline" and v_clean.lower() in {"none", "0", "0px"}:
                if not has_allow_comment(raw_lines, line_no, "web.focus.outline-none", aliases=("WEB-OUTLINE-NONE",)):
                    findings.append(
                        make_finding(
                            "web.focus.outline-none",
                            "Inline JSX style strips outline without a visible :focus-visible replacement.",
                            path=file_str,
                            line=line_no,
                            snippet=f"style={{{{ {k}: {v.strip()} }}}}",
                        )
                    )
                continue
            if k not in TS_STYLE_NUMERIC_KEYS:
                continue
            if any(p in v_clean for p in token_prefixes):
                continue
            folded = try_fold_numeric_expr(v_clean, local_consts)
            if evaluate("numeric", "layout", folded if folded is not None else "none") and not has_allow_comment(raw_lines, line_no, "TOK-001"):
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Raw/folded numeric inline style '{k}: {v_clean}' (={folded:g}) forbidden; use CSS var(--*).",
                        path=file_str,
                        line=line_no,
                        snippet=f"style={{{{ {k}: {v_clean} }}}}",
                    )
                )

    # web.focus.outline-none in inline HTML style="..."
    for m in INLINE_HTML_OUTLINE_NONE_RE.finditer(code_markup):
        line_no = line_at_offset(code_markup, m.start())
        if not has_allow_comment(raw_lines, line_no, "web.focus.outline-none", aliases=("WEB-OUTLINE-NONE",)):
            findings.append(
                make_finding(
                    "web.focus.outline-none",
                    "Inline HTML style strips outline without a visible :focus-visible indicator.",
                    path=file_str,
                    line=line_no,
                    snippet=m.group(0)[:120],
                )
            )

    # web.focus.outline-none: Tailwind/utility outline-none without focus-visible replacement
    for m in re.finditer(r"\boutline-none\b", code_markup):
        line_no = line_at_offset(code_markup, m.start())
        line_text = source_lines[line_no - 1] if 0 <= line_no - 1 < len(source_lines) else ""
        if re.search(r"\bfocus-visible:(?:outline|ring)\b", line_text):
            continue
        if not has_allow_comment(raw_lines, line_no, "web.focus.outline-none", aliases=("WEB-OUTLINE-NONE",)):
            findings.append(
                make_finding(
                    "web.focus.outline-none",
                    "Utility class 'outline-none' lacks a visible 'focus-visible:outline' or 'focus-visible:ring' replacement.",
                    path=file_str,
                    line=line_no,
                    snippet=line_text.strip()[:120] or "outline-none",
                )
            )

    # web.motion.transition-all: Tailwind/utility transition-all
    for m in re.finditer(r"\btransition-all\b", code_markup):
        line_no = line_at_offset(code_markup, m.start())
        if not has_allow_comment(raw_lines, line_no, "web.motion.transition-all", aliases=("WEB-TRANSITION-ALL",)):
            findings.append(
                make_finding(
                    "web.motion.transition-all",
                    "Avoid utility class 'transition-all'; animate explicit compositor properties.",
                    path=file_str,
                    line=line_no,
                    snippet="transition-all",
                )
            )

    # web.a11y.div-click: clickable <div> or <span> (JSX `>` safe)
    for tag_start, _tag_end, attrs, full_tag in _iter_opening_tags(code_markup, "div|span"):
        if not re.search(r"(?:^|\s)(?:onClick|onclick|@click|on:click)\s*=", attrs):
            continue
        line_no = line_at_offset(code_markup, tag_start)
        if not has_allow_comment(
            raw_lines, line_no, "web.a11y.div-click", aliases=("WEB-CLICKABLE-NONSEMANTIC",)
        ):
            findings.append(
                make_finding(
                    "web.a11y.div-click",
                    "Non-semantic clickable <div> or <span> detected; use native <button type='button'> or <a href>.",
                    path=file_str,
                    line=line_no,
                    snippet=full_tag[:120],
                )
            )

    # web.a11y.img-no-alt: <img> without alt attribute (JSX `>` safe)
    for tag_start, _tag_end, attrs, full_tag in _iter_opening_tags(code_markup, "img"):
        if not evaluate("web-image", "{..." in attrs, bool(re.search(r"(?<![A-Za-z0-9_-])alt\s*=", attrs, re.IGNORECASE))):
            continue
        line_no = line_at_offset(code_markup, tag_start)
        if not has_allow_comment(raw_lines, line_no, "web.a11y.img-no-alt", aliases=("WEB-IMG-NO-ALT",)):
            findings.append(
                make_finding(
                    "web.a11y.img-no-alt",
                    "<img> element is missing an alt attribute.",
                    path=file_str,
                    line=line_no,
                    snippet=full_tag[:120],
                )
            )

    # web.a11y.block-paste: flag preventDefault() only when handler does NOT read clipboardData (e.g. OTP paste distribution)
    for m in ONPASTE_START_RE.finditer(code_markup):
        body, _ = extract_brace_block(code_markup, m.end() - 1)
        if not evaluate("web-paste", bool(re.search(r"\bpreventDefault\s*\(\s*\)", body)),
                        bool(CLIPBOARD_READ_RE.search(body))):
            continue
        line_no = line_at_offset(code_markup, m.start())
        if not has_allow_comment(raw_lines, line_no, "web.a11y.block-paste", aliases=("WEB-BLOCK-PASTE",)):
            findings.append(
                make_finding(
                    "web.a11y.block-paste",
                    "Blocking paste via onPaste preventDefault() harms accessibility and password managers.",
                    path=file_str,
                    line=line_no,
                    snippet=f"onPaste={body}"[:120],
                )
            )

    # TOK-002: Raw hex colors in TSX/HTML (skip `content="#..."` inside `<meta name="theme-color">`)
    if not is_token_definition_file(path, source):
        theme_color_spans = [
            (tm.start(), tm.end())
            for tm in _META_TAG_RE.finditer(code_markup)
            if _is_meta_theme_color_tag(tm.group(0))
        ]
        for m in re.finditer(r'["\'](#[0-9a-fA-F]{3,8})["\']|\b0x[0-9a-fA-F]{6,8}\b', code_markup):
            raw_tok = m.group(1) if m.group(1) is not None else m.group(0)
            if is_non_color_hex_literal(code_markup, m.start(), m.end(), raw_tok):
                continue
            if any(
                start <= m.start() and m.end() <= end and _CONTENT_ATTR_BEFORE_RE.search(code_markup[start : m.start()])
                for start, end in theme_color_spans
            ):
                continue
            line_no = line_at_offset(code_markup, m.start())
            if not has_allow_comment(raw_lines, line_no, "raw-color", aliases=("TOK-002",)):
                findings.append(
                    make_finding(
                        "TOK-002",
                        f"Raw hex color '{raw_tok}' forbidden in TS/HTML; use semantic CSS custom properties.",
                        path=file_str,
                        line=line_no,
                        snippet=m.group(0),
                    )
                )

    # TOK-003: Stray <hr> dividers (JSX `>` safe)
    for tag_start, _tag_end, _attrs, full_tag in _iter_opening_tags(code_markup, "hr"):
        line_no = line_at_offset(code_markup, tag_start)
        if not has_allow_comment(raw_lines, line_no, "semantic-separator", aliases=("TOK-003",)):
            findings.append(
                make_finding(
                    "TOK-003",
                    "Stray <hr> hairline divider forbidden without 'faber-allow: semantic-separator'.",
                    path=file_str,
                    line=line_no,
                    snippet=full_tag,
                )
            )

    # TOK-004: Icon-only <button> missing aria-label (JSX `>` safe, skip self-closing tags, no `data-aria-label` false negative)
    for tag_start, tag_end, attrs, _full_tag in _iter_opening_tags(code_markup, "button"):
        if attrs.rstrip().endswith("/"):
            continue
        close_btn = re.search(r"</button\s*>", code_markup[tag_end:], re.IGNORECASE)
        if not close_btn:
            continue
        inner = code_markup[tag_end : tag_end + close_btn.start()]
        inner_clean = re.sub(r"<[^>]+>", "", inner).strip()
        has_icon = bool(re.search(r"<svg\b|<Icon\b|className=[\"'][^\"']*icon", inner, re.IGNORECASE))
        has_aria_label = bool(_ARIA_LABEL_ATTR_RE.search(attrs))
        if evaluate("web-label", bool(has_icon), bool(inner_clean), has_aria_label, has_aria_label):
            line_no = line_at_offset(code_markup, tag_start)
            if not has_allow_comment(raw_lines, line_no, "TOK-004"):
                snippet = code_markup[tag_start : tag_end + close_btn.end()]
                findings.append(
                    make_finding(
                        "TOK-004",
                        "Icon-only <button> is missing aria-label.",
                        path=file_str,
                        line=line_no,
                        snippet=snippet[:120],
                    )
                )

    # STA-001: onKeyDown / function handleKeyDown handling Enter/Backspace without isComposing or keyCode === 229 guard
    key_handler_re = re.compile(
        r"(?:(?:onKeyDown|handleKeyDown)\s*[=:]\s*(?:\([^)]*\)|[A-Za-z_]\w*)\s*=>\s*\{"
        r"|\bfunction\s+(?:onKeyDown|handleKeyDown)\s*\([^)]*\)[^{]*\{)"
    )
    for m in key_handler_re.finditer(code_markup):
        body, _ = extract_brace_block(code_markup, m.end() - 1)
        has_ime_guard = "isComposing" in body or bool(_IME_KEYCODE_229_RE.search(body))
        if re.search(r"['\"](?:Enter|Backspace)['\"]", body) and not has_ime_guard:
            line_no = line_at_offset(code_markup, m.start())
            if not has_allow_comment(raw_lines, line_no, "STA-001"):
                findings.append(
                    make_finding(
                        "STA-001",
                        "Keyboard handler intercepts Enter/Backspace without checking isComposing (CJK IME guard).",
                        path=file_str,
                        line=line_no,
                        snippet=m.group(0),
                    )
                )

    # web.chrome.no-fake-traffic-lights
    lower_src = code.lower()
    if not is_token_definition_file(path, source) and (
        "#ff5f56" in lower_src and "#ffbd2e" in lower_src and "#27c93f" in lower_src
    ):
        first_pos = min(lower_src.find("#ff5f56"), lower_src.find("#ffbd2e"), lower_src.find("#27c93f"))
        first_line = line_at_offset(code, first_pos)
        if not has_allow_comment(raw_lines, first_line, "web.chrome.no-fake-traffic-lights"):
            findings.append(
                make_finding(
                    "web.chrome.no-fake-traffic-lights",
                    "Fake macOS traffic-light palette detected inside Web UI.",
                    path=file_str,
                    line=first_line,
                    snippet="#ff5f56 #ffbd2e #27c93f",
                )
            )

    # OPT-003: Placeholder strings (skip unit test files)
    if not is_test_file(path):
        for line_no, lit in find_placeholders(code_markup):
            if not has_allow_comment(raw_lines, line_no, "OPT-003"):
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
