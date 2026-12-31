"""Linux GTK4 / Libadwaita Rust (.rs) AST / structural conformance analyzer.

Uses real `tree-sitter` (`tree_sitter_rust`) AST traversal when available, falling back
cleanly to the hardened stdlib structural parser when tree-sitter wheels are absent,
recording `"parser_backend": "tree-sitter" | "fallback"` in output metadata.
"""

from __future__ import annotations

import re
from collections import defaultdict
from pathlib import Path
from typing import Any, Dict, Iterator, List, Optional, Sequence, Set, Tuple

from ..core_adapter import evaluate

from ..rules import Finding, make_finding
from .common import (
    comment_only_lines,
    generated_source,
    CallExpr,
    HEX_COLOR_RE,
    extract_balanced_calls,
    extract_brace_block,
    find_placeholders,
    has_allow_comment,
    has_token_arithmetic,
    is_generated_token_file,
    is_test_file,
    line_at_offset,
    merge_token_prefixes,
    split_top_level_args,
    strip_rust_cfg_test_blocks,
    try_fold_numeric_expr,
)
from .ts_backend import (
    get_backend_name,
    iter_nodes,
    node_lines,
    node_text,
    parse_source,
    strip_comments_from_tree,
)

_IRREVERSIBLE = frozenset(evaluate("gtk-irreversible"))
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


def _layout_calls(code: str, root: Any, source: bytes) -> List[CallExpr]:
    """Read the method field of each node, including nested builder calls."""
    if root is None or not hasattr(root, "child_by_field_name") or root.has_error:
        return extract_balanced_calls(code, RUST_LAYOUT_CALLEES)
    calls: List[CallExpr] = []
    for node in iter_nodes(root):
        if node.type != "call_expression":
            continue
        function = node.child_by_field_name("function")
        args = node.child_by_field_name("arguments")
        if function is None or args is None or function.type != "field_expression":
            continue
        field = function.child_by_field_name("field")
        if field is None:
            continue
        name = "." + node_text(field, source)
        if name in RUST_LAYOUT_CALLEES:
            text = node_text(args, source)
            calls.append(CallExpr(name, text[1:-1], node_lines(field)[0], node_lines(args)[1], name + text))
    return sorted(calls, key=lambda call: call.start_line)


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


_LAYOUT_CONST_NAME_RE = re.compile(
    r"(?:PAD|SPACE|SPACING|MARGIN|GAP|RADIUS|RADII|WIDTH|HEIGHT|SIZE|INSET|BORDER|OFFSET|FONT|LINE_HEIGHT|ICON|COL|ROW|HEADER|SIDEBAR|PANEL|TOOLBAR|CORNER|DIM|METRIC)",
    re.IGNORECASE,
)
_NON_LAYOUT_CONST_NAME_RE = re.compile(
    r"(?:RETR|TIMEOUT|(?:^|_)PORT(?:$|_)|VERSION|LIMIT|COUNT|CAPACITY|TTL|BUFFER|BACKOFF|DELAY_MS|MAX_ATTEMPTS|MAGIC)",
    re.IGNORECASE,
)


def _metrics_module(name: str, body: str, extra_token_prefixes: Sequence[str] = ()) -> bool:
    metrics = re.search(r"(?:metrics|spacing|layout|sizes|paddings|radii)", name, re.IGNORECASE)
    const_matches = re.findall(
        r"\bconst\s+([A-Z0-9_]+)\s*:\s*(?:i8|u8|i16|u16|i32|u32|i64|u64|i128|u128|f32|f64|usize|isize)\s*=\s*\d",
        body,
    )
    numeric = any(
        bool(_LAYOUT_CONST_NAME_RE.search(cname)) and not bool(_NON_LAYOUT_CONST_NAME_RE.search(cname))
        for cname in const_matches
    )
    is_declared = name == "ds_tokens" or any(
        p.strip().rstrip(":").split("::")[0] == name for p in extra_token_prefixes if isinstance(p, str) and p.strip()
    )
    return evaluate("source-metrics", is_declared, bool(metrics), numeric)


def _check_laundering_modules(
    code: str,
    file_str: str,
    findings: List[Finding],
    *,
    root: Optional[Any] = None,
    source_bytes: bytes = b"",
    extra_token_prefixes: Sequence[str] = (),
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
                if _metrics_module(name, text, extra_token_prefixes=extra_token_prefixes):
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
        body, _ = extract_brace_block(code, m.end() - 1)
        if _metrics_module(name, body, extra_token_prefixes=extra_token_prefixes):
            findings.append(
                make_finding(
                    "TOK-001",
                    f"Local metrics laundering module 'mod {name}' defines raw numeric layout constants outside Generated/ds_tokens.rs.",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0),
                )
            )


_GTK_RULES = evaluate("gtk-rules")
_CHROME_COLORS = frozenset(_GTK_RULES["chrome"])
_WARNINGS = frozenset(_GTK_RULES["warnings"])
_EXCEPTION_TAGS = _GTK_RULES["aliases"]
# Match raw strings before ordinary quoted literals. CSS and user-facing
# examples can contain semicolons, braces and convincing Rust expressions.
_STRING = re.compile(r'\b(?:b|c)?r(?P<hashes>#{0,255})"(?P<raw>.*?)"(?P=hashes)|"(?P<text>(?:\\.|[^"\\])*)"', re.S)
_CSS_BLOCK = re.compile(r"(?:^|(?<=[{}]))(?P<selector>[^{}]+)\{(?P<body>[^{}]*)\}")
_FIXED_COLOR = re.compile(HEX_COLOR_RE.pattern + r"|\b(?:rgba?|hsla?)\(\s*[\d.]+[^)]*\)", re.I)


_LEXEME = re.compile(_STRING.pattern + r"|//[^\n]*|/\*|'(?:\\.|[^'\\])'", re.S)
_BLOCK_DELIMITER = re.compile(r"/\*|\*/")


def _strip_comments(source: str) -> str:
    """Handle nested block comments and raw strings without treating lifetimes as quotes."""
    parts: List[str] = []
    offset = 0
    while token := _LEXEME.search(source, offset):
        parts.append(source[offset : token.start()])
        offset = token.end()
        if token[0] == "/*":
            depth = 1
            for marker in _BLOCK_DELIMITER.finditer(source, offset):
                depth += 1 if marker[0] == "/*" else -1
                if not depth:
                    offset = marker.end()
                    break
            else:
                offset = len(source)
            parts.append(" " + "\n" * source.count("\n", token.start(), offset))
        elif not token[0].startswith("//"):
            parts.append(token[0])
    parts.append(source[offset:])
    return "".join(parts)


def _emit(
    path: Path, raw: List[str], findings: List[Finding], line: int, rule: str, message: str, snippet: str
) -> None:
    allowed = has_allow_comment(raw, line, rule, aliases=_EXCEPTION_TAGS.get(rule, ()))
    severity = evaluate("gtk-severity", allowed, rule in _WARNINGS)
    if not severity:
        return
    findings.append(
        make_finding(
            rule,
            message,
            path=str(path),
            line=line,
            snippet=snippet,
            severity=severity,
        )
    )


_INVALID_RGBA_ALPHA_RE = re.compile(
    r"\brgba\s*\(\s*\d+(?:\.\d+)?\s*,\s*\d+(?:\.\d+)?\s*,\s*\d+(?:\.\d+)?\s*,\s*(\d+(?:\.\d+)?)\s*\)",
    re.IGNORECASE,
)
_CSS_DARK_MEDIA_RE = re.compile(r"@media\s*\([^)]*prefers-color-scheme\s*:\s*dark[^)]*\)\s*\{", re.IGNORECASE)
_CSS_FONT_SIZE_LITERAL_RE = re.compile(r"^\s*(\d+(?:\.\d+)?)(px|pt)\b", re.IGNORECASE)


def _dark_paired_custom_props(css: str) -> Set[str]:
    dark_props: Set[str] = set()
    dark_spans: List[Tuple[int, int]] = []
    for m in _CSS_DARK_MEDIA_RE.finditer(css):
        depth = 1
        i = m.end()
        n = len(css)
        while i < n and depth > 0:
            if css[i] == "{":
                depth += 1
            elif css[i] == "}":
                depth -= 1
            i += 1
        dark_spans.append((m.start(), i))
        block = css[m.end() : max(m.end(), i - 1)]
        for prop_m in re.finditer(r"(--[\w-]+)\s*:", block):
            dark_props.add(prop_m.group(1))
    if not dark_props:
        return set()
    light_parts: List[str] = []
    pos = 0
    for s, e in sorted(dark_spans):
        if s > pos:
            light_parts.append(css[pos:s])
        pos = max(pos, e)
    light_parts.append(css[pos:])
    light_css = "".join(light_parts)
    light_props = {prop_m.group(1) for prop_m in re.finditer(r"(--[\w-]+)\s*:", light_css)}
    return dark_props & light_props


def _has_invalid_rgba_alpha(text: str) -> Optional[str]:
    for m in _INVALID_RGBA_ALPHA_RE.finditer(text):
        try:
            alpha = float(m.group(1))
        except ValueError:
            continue
        if alpha > 1.0:
            return m.group(0)
    return None


def _color(path: Path, raw: List[str], findings: List[Finding], line: int, text: str, *, message: Optional[str] = None) -> None:
    if text.upper() in _CHROME_COLORS:
        _emit(
            path,
            raw,
            findings,
            line,
            "linux.chrome.no-fake-traffic-lights",
            "Use native AdwHeaderBar window controls instead of imitation traffic lights.",
            text,
        )
    else:
        _emit(
            path,
            raw,
            findings,
            line,
            "linux.tokens.named-colors",
            message or "Use an Adwaita color variable or a generated theme token.",
            text,
        )


def _check_css(
    path: Path,
    css: str,
    raw: List[str],
    findings: List[Finding],
    first_line: int,
    *,
    extra_token_prefixes: Sequence[str] = (),
    token_mode: str = "strict",
) -> None:
    css_prefixes = tuple(p.strip() for p in extra_token_prefixes if isinstance(p, str) and p.strip().startswith("--"))
    css = re.sub(r"/\*.*?\*/", lambda m: "\n" * m.group().count("\n"), css, flags=re.S)
    dark_paired_props = _dark_paired_custom_props(css) if token_mode == "universal" else set()
    for definition in re.finditer(r"@define-color\s+([\w-]+)\s+([^;]+)", css):
        if any(
            re.match(r"(?<![A-Za-z0-9_])" + re.escape(p.lstrip("-")), definition[1])
            for p in extra_token_prefixes
            if isinstance(p, str) and p.strip()
        ):
            continue
        for color in _FIXED_COLOR.finditer(definition[2]):
            _color(path, raw, findings, first_line + css.count("\n", 0, definition.start()), color.group())
    css = re.sub(r"@(?:import|define-color)\b[^;]*;", lambda m: "\n" * m.group().count("\n"), css)
    for block in _CSS_BLOCK.finditer(css):
        selector, body = block.group("selector", "body")
        selectors = [item.strip() for item in selector.split(",")]
        line = (
            first_line
            + css.count("\n", 0, block.start())
            + selector[: len(selector) - len(selector.lstrip())].count("\n")
        )
        if any(re.fullmatch(r"(?:button|entry|headerbar)(?::[\w-]+)*", item) for item in selectors):
            _emit(
                path,
                raw,
                findings,
                line,
                "linux.css.no-global-widget-override",
                "Scope GTK styling to a component class so the rest of the theme stays intact.",
                selector.strip(),
            )
        for declaration in re.finditer(r"(?P<property>[\w-]+)\s*:\s*(?P<value>[^;{}]+)", body):
            prop, value = declaration.group("property", "value")
            decl_line = first_line + css.count("\n", 0, block.start("body") + declaration.start())
            if prop == "font-size":
                val_stripped = value.strip()
                if "var(" not in val_stripped.lower() and _CSS_FONT_SIZE_LITERAL_RE.match(val_stripped):
                    if not has_allow_comment(raw, decl_line, "linux.layout.tokens", aliases=("TOK-001", "raw-unit")):
                        findings.append(
                            make_finding(
                                "linux.layout.tokens",
                                f"Hardcoded CSS font-size '{declaration.group().strip()}' bypasses semantic typography scale.",
                                path=str(path),
                                line=decl_line,
                                snippet=declaration.group().strip(),
                            )
                        )
            if prop == "min-height" and any(re.search(r"(?:^|[\s>+~])button\b", item) for item in selectors):
                size = re.fullmatch(r"(\d+(?:\.\d+)?)px|0", value.strip())
                if size and evaluate("desktop-metric", "gtk-height", size[1] or 0, False):
                    _emit(
                        path,
                        raw,
                        findings,
                        decl_line,
                        "linux.css.button-min-height",
                        "Restore the Adwaita 1.6 button minimum height of 24px.",
                        declaration.group(),
                    )
            if prop in ("font", "font-family"):
                branded = re.search(r"\b(?:Inter|SF Pro(?: Display| Text)?|Segoe(?: UI)?)\b", value, re.I)
                fallback = re.search(r"\b(?:sans-serif|system-ui|CJK|Noto Sans SC|WenQuanYi)\b", value, re.I)
                if evaluate("gtk-font", True, bool(branded), bool(fallback)):
                    _emit(
                        path,
                        raw,
                        findings,
                        decl_line,
                        "linux.font.system-cjk-safe",
                        "Use the system font and preserve Pango fallback for CJK.",
                        declaration.group(),
                    )
            # A CSS ID selector, URL fragment, or icon name is not a color.
            if css_prefixes and prop.startswith(css_prefixes):
                continue
            if prop.startswith("--") or re.search(r"color|background|border|shadow|outline|fill|stroke", prop):
                if prop in dark_paired_props and _has_invalid_rgba_alpha(value) is None:
                    continue
                for color in _FIXED_COLOR.finditer(re.sub(r"url\([^)]*\)", "", value)):
                    ctext = color.group()
                    if _has_invalid_rgba_alpha(ctext) is not None:
                        _color(
                            path, raw, findings, decl_line, ctext,
                            message=f"Invalid alpha in CSS color '{ctext}' (CSS alpha must be 0..1).",
                        )
                    else:
                        _color(
                            path, raw, findings, decl_line, ctext,
                            message=f"Use an Adwaita color variable or a generated theme token (in CSS '{prop}').",
                        )


def analyze_gtk_css(
    path: Path,
    source: str,
    *,
    extra_token_prefixes: Sequence[str] = (),
    token_mode: str = "strict",
) -> List[Finding]:
    """Check GTK styles separately from Web CSS, including generated-token exemptions."""
    findings: List[Finding] = []
    if not is_generated_token_file(path, source):
        _check_css(
            path, source, source.splitlines(), findings, 1,
            extra_token_prefixes=extra_token_prefixes,
            token_mode=token_mode,
        )
    return findings


def _mask_literals(
    path: Path,
    code: str,
    source: str,
    findings: List[Finding],
    *,
    extra_token_prefixes: Sequence[str] = (),
    token_mode: str = "strict",
) -> str:
    raw = comment_only_lines(source, ext=path.suffix or ".rs") if "faber-allow:" in source else []

    def mask(match: re.Match) -> str:
        value = match["raw"] if match["raw"] is not None else match["text"]
        if "{" in value and ":" in value:
            _check_css(
                path,
                value,
                raw,
                findings,
                line_at_offset(code, match.start()),
                extra_token_prefixes=extra_token_prefixes,
                token_mode=token_mode,
            )
        elif _FIXED_COLOR.fullmatch(value.strip()):
            _color(path, raw, findings, line_at_offset(code, match.start()), value.strip())
        # Preserve identifiers, action names and other simple property values.
        # Rust examples in strings must not create statements or function scopes.
        if re.search(r"[{}();]|\b(?:let|fn|use)\s+\w+", value):
            value = "example" + "\n" * value.count("\n")
        return '"' + re.sub(r"[^\w .#\-\n]", " ", value) + '"'

    return _STRING.sub(mask, code)


def _resolve_imports(code: str) -> str:
    """Resolve GTK aliases without treating unrelated Dialog or Button types as GTK."""
    aliases: Dict[str, str] = {}
    for imp in re.finditer(r"\buse\s+(gtk4?|adw|libadwaita|webkit6|webkit2gtk)(?:\s+as\s+(\w+)|::([^;]+))\s*;", code):
        crate, alias, names = imp.groups()
        if alias:
            aliases[alias] = crate
        else:
            for item in names.strip().strip("{}").split(","):
                name = re.fullmatch(r"(\w+)(?:\s+as\s+(\w+))?", item.strip())
                if name:
                    aliases[name[2] or name[1]] = f"{crate}::{name[1]}"
    if not aliases:
        return code
    return re.sub(r"(?<![:\w])(\w+)(?=::)", lambda m: aliases.get(m[1], m[1]), code)


_GTK_CTOR = re.compile(
    r"\b(?:gtk4?::|Gtk)(?P<widget>ApplicationWindow|Window|MessageDialog|Dialog|ActionBar|TreeView|Separator|Button|ToggleButton|MenuButton)"
    r"\s*::\s*(?P<ctor>new|builder|with_model|with_buttons|from_icon_name|with_label)\s*\("
)
_WINDOW_CTOR = re.compile(r"\b(?:(?:adw|libadwaita|gtk4?)::|Adw|Gtk)(?:Application)?Window::(?:new|builder)\s*\(")
_WEBVIEW_CTOR = re.compile(r"\b(?:(?:webkit6|webkit2gtk)::)?WebView::(?:new|builder|with_context)\s*\(")
_BINDING = re.compile(r"\blet\s+(?:mut\s+)?(\w+)(?:\s*:[^=]+)?\s*=\s*")
_METHOD = re.compile(r"\b(\w+)\s*\.\s*(\w+)\s*\(")
_ACTION_STYLE = re.compile(r'\.(?:add_css_class|set_css_classes|css_classes|css_class)\s*\([^)]*"suggested-action"')
_DESTRUCTIVE = re.compile(
    r'\.(?:set_)?action_name\s*\(\s*(?:Some\(\s*)?"(?:[\w-]+\.)?(?:delete|erase|discard|purge|remove)(?:[-_][a-z0-9_-]+)?"',
    re.IGNORECASE,
)
_ICON = re.compile(r"\b(?:from_icon_name|set_icon_name|icon_name)\s*\(")
_NONEMPTY_ARG = r'\(\s*(?!(?:Some\(\s*)?"\s*"|None\b|\))\S'
_TOOLTIP = re.compile(r"\.(?:set_)?tooltip_(?:text|markup)\s*" + _NONEMPTY_ARG)
_LABEL = re.compile(r"\b(?:Label|LabelledBy|accessible_label|set_accessible_label|labelled_by)\s*" + _NONEMPTY_ARG)
_VISIBLE_LABEL = re.compile(r"\.(?:set_)?label\s*" + _NONEMPTY_ARG)
_SHELL_RULES = {
    "ApplicationWindow": ("linux.adw.window", "Use adw::ApplicationWindow with adw::ToolbarView and adw::HeaderBar."),
    "TreeView": ("linux.list.no-tree-view", "Replace the deprecated GtkTreeView with GtkColumnView or GtkListView."),
    "Separator": ("TOK-003", "Use native grouping or document the semantic separator."),
    "Dialog": ("linux.dialog.adw-alert", "Use adw::AlertDialog for decisions or adw::Dialog for custom content."),
    "MessageDialog": ("linux.dialog.adw-alert", "Present an adw::AlertDialog on the parent window."),
}


def _function_scopes(code: str, root: Any, source: bytes) -> Iterator[Tuple[int, str]]:
    """Keep window ownership and setter resolution local to each Rust function (including nested `fn`)."""
    if root is None or not hasattr(root, "child_by_field_name") or root.has_error:
        fn_re = re.compile(r"\bfn\s+[A-Za-z_][A-Za-z0-9_]*[^{;]*\{")
        spans: List[Tuple[int, int]] = []
        for m in fn_re.finditer(code):
            open_b = m.end() - 1
            _, close_b = extract_brace_block(code, open_b)
            spans.append((m.start(), close_b + 1))
        if not spans:
            if code:
                yield 1, code
            return
        masked_chars = list(code)
        # Emit inner functions separately and blank their bodies out of enclosing spans.
        for start, end in reversed(spans):
            fragment = "".join(masked_chars[start:end])
            yield line_at_offset(code, start), fragment
            for idx in range(start, min(len(masked_chars), end)):
                if masked_chars[idx] != "\n":
                    masked_chars[idx] = " "
        remainder = "".join(masked_chars)
        if remainder.strip():
            yield 1, remainder
        return

    # Collect all `function_item` nodes (including nested functions).
    # Process innermost-first while blanking child ranges out of their parent bytes.
    fn_nodes = [node for node in iter_nodes(root) if node.type == "function_item"]
    fn_nodes.sort(key=lambda n: (n.end_byte - n.start_byte, n.start_byte))
    buf = bytearray(source)
    for node in fn_nodes:
        start_b, end_b = int(node.start_byte), int(node.end_byte)
        start_line, _ = node_lines(node)
        fragment = buf[start_b:end_b].decode("utf-8", errors="replace")
        yield start_line, fragment
        for idx in range(start_b, min(len(buf), end_b)):
            if buf[idx] != 10:  # preserve '\n'
                buf[idx] = 32
    remainder = buf.decode("utf-8", errors="replace")
    if remainder.strip():
        yield 1, remainder


def _check_gtk(path: Path, code: str, source: str, findings: List[Finding], root: Any, source_bytes: bytes) -> None:
    # A string that documents an exception tag is not itself an exception.
    raw = comment_only_lines(source, ext=path.suffix or ".rs") if "faber-allow:" in source else []
    for first_line, fragment in _function_scopes(code, root, source_bytes):

        def report(match: re.Match, rule: str, message: str) -> None:
            line = first_line + fragment.count("\n", 0, match.start())
            _emit(path, raw, findings, line, rule, message, match.group().strip())

        for match in _GTK_CTOR.finditer(fragment):
            if match["widget"] in _SHELL_RULES:
                report(match, *_SHELL_RULES[match["widget"]])

        if _WINDOW_CTOR.search(fragment):
            for match in re.finditer(r"\b(?:gtk4?::|Gtk)HeaderBar::(?:new|builder)\s*\(", fragment):
                report(match, "linux.adw.window", "Use adw::HeaderBar for the application toolbar.")

        for pattern, rule, message in (
            (
                r'\.(?:set_)?decorated\s*\(\s*false\s*\)|\b(?:let\s+(?:mut\s+)?traffic_lights?\b|(?:add_css_class|css_class)\(\s*"traffic[-_]lights?")',
                "linux.chrome.no-fake-traffic-lights",
                "Keep native window decorations and AdwHeaderBar controls.",
            ),
            (
                r'\.(?:set_)?gtk_application_prefer_dark_theme\s*\(|\.set_property\s*\(\s*"(?:gtk-application-prefer-dark-theme|prefer-dark)"',
                "linux.style.no-prefer-dark",
                "Use adw::StyleManager to follow the active color scheme.",
            ),
            (
                r'(?:\.(?:set_)?gtk_font_name|FontDescription::from_string)\s*\(\s*(?:Some\(\s*)?"(?:Inter|SF Pro(?: Display| Text)?|Segoe(?: UI)?)(?: [\d.]+)?"',
                "linux.font.system-cjk-safe",
                "Keep system font fallback for CJK text.",
            ),
            (
                r"\b(?:BottomNavigationBar|BottomTabBar|BottomTabs)::(?:new|builder)\s*\(",
                "linux.nav.no-bottom-tabs-desktop",
                "Use an adaptive AdwNavigationSplitView for desktop destinations.",
            ),
        ):
            for match in re.finditer(pattern, fragment):
                report(match, rule, message)

        # Collect named widgets and later setter calls before checking builder
        # chains. This also supports a WebView held in a differently named local.
        statements = list(re.finditer(r"[^\s;{}][^;{}]*", fragment))
        related: Dict[str, List[str]] = defaultdict(list)
        windows: Set[str] = set()
        webviews: Set[str] = set()
        switchers: Set[str] = set()
        parents: Dict[str, str] = {}
        bindings: Dict[int, str] = {}
        for stmt in statements:
            text = stmt.group()
            binding = _BINDING.search(text)
            method = _METHOD.search(text)
            owner = binding[1] if binding else method[1] if method else ""
            if not owner:
                continue
            related[owner].append(text)
            bindings[stmt.start()] = owner
            if binding:
                if _WINDOW_CTOR.match(text, binding.end()):
                    windows.add(owner)
                if _WEBVIEW_CTOR.match(text, binding.end()):
                    webviews.add(owner)
                if re.search(r"\b(?:StackSwitcher|ViewSwitcher|TabBar)::(?:new|builder)\(", text):
                    switchers.add(owner)
            for child in re.finditer(
                r"\.(?:append|prepend|pack_start|pack_end|add_top_bar|add_bottom_bar|(?:set_)?(?:content|child|titlebar))\s*\(\s*(?:Some\(\s*)?&?(\w+)\s*\)",
                text,
            ):
                parents[child[1]] = owner

        suggested: Dict[str, Set[str]] = defaultdict(set)
        widget_text = {key: "\n".join(parts) for key, parts in related.items()}
        for stmt in statements:
            text = stmt.group()
            owner = bindings.get(stmt.start(), "")
            context = widget_text.get(owner, text)
            gtk = _GTK_CTOR.search(text)
            if _WINDOW_CTOR.search(text) or (gtk and gtk["widget"] == "Dialog"):
                if re.search(r'\.(?:set_)?title\s*\(\s*(?:Some\(\s*)?"(?:Settings|Preferences)"', context, re.I):
                    report(stmt, "linux.prefs.adw", "Use AdwPreferencesDialog with pages and groups for settings.")
            if gtk and gtk["widget"] == "ActionBar":
                if (
                    owner in {"bottom_tabs", "bottom_nav", "bottom_tab_bar", "bottom_navigation"}
                    or re.search(
                        r'\b(?:StackSwitcher|ViewSwitcher|TabBar)::|"(?:bottom-tabs|bottom-navigation|tab-bar)"',
                        context,
                    )
                    or any(re.search(rf"&{name}\b", context) for name in switchers)
                ):
                    report(stmt, "linux.nav.no-bottom-tabs-desktop", "Move desktop navigation out of GtkActionBar.")
            if gtk and gtk["widget"] in {"Button", "ToggleButton", "MenuButton"}:
                if evaluate("desktop-icon", bool(_ICON.search(context)), bool(_VISIBLE_LABEL.search(context)),
                            bool(_LABEL.search(context)), False, True, bool(_TOOLTIP.search(context))):
                    report(
                        stmt,
                        "linux.a11y.icon-button-name",
                        "Provide an accessible label and tooltip for the icon button.",
                    )
                if _DESTRUCTIVE.search(context) and '"destructive-action"' not in context:
                    report(
                        stmt, "linux.actions.single-suggested", "Mark the destructive command with destructive-action."
                    )
            if evaluate("gtk-shell", bool(_WINDOW_CTOR.search(text)), owner in windows, bool(_BINDING.search(text))):
                for child in re.finditer(r"\.(?:set_)?(?:child|content)\s*\(\s*(?:Some\(\s*)?&?\s*", text):
                    arg = text[child.end() :]
                    name = re.match(r"\w+", arg)
                    if _WEBVIEW_CTOR.match(arg) or (name and name[0] in webviews):
                        report(
                            stmt,
                            "linux.shell.no-root-webview",
                            "Move the WebKitGTK preview inside a native application shell.",
                        )
                    break  # A nested toolbar or preview pane can have its own content.
            response = re.search(
                r'\.set_response_appearance\(\s*"(\w+)"\s*,\s*(?:adw::)?ResponseAppearance::(\w+)', text
            )
            if response and evaluate("gtk-response", response[1].lower() in _IRREVERSIBLE, response[2] == "Destructive"):
                report(stmt, "linux.actions.single-suggested", "Mark an irreversible response as destructive.")
            if _ACTION_STYLE.search(text) or (response and response[2] == "Suggested"):
                ancestor = owner
                seen: Set[str] = set()
                while ancestor in parents and ancestor not in seen:
                    seen.add(ancestor)
                    ancestor = parents[ancestor]
                window = ancestor if ancestor in windows else next(iter(windows), "")
                if response:
                    window = owner
                action = response[1] if response else owner or str(stmt.start())
                issue = evaluate("suggested-action", len(windows) > 1, ancestor in windows,
                                 bool(suggested[window]), action in suggested[window])
                if not issue:
                    continue
                if issue == 2:
                    report(stmt, "linux.actions.single-suggested", "Keep one suggested-action per window.")
                suggested[window].add(action)


def analyze_rust_with_meta(
    path: Path,
    source: str,
    *,
    extra_token_prefixes: Sequence[str] = (),
    token_mode: str = "strict",
) -> Tuple[List[Finding], Dict[str, Any]]:
    """Analyze Rust GTK4 / Libadwaita files for Tier 1 scar rules and return `(findings, metadata)`."""
    findings: List[Finding] = []
    file_str = str(path)
    token_prefixes = merge_token_prefixes(RUST_TOKEN_PREFIXES, extra_token_prefixes)

    if generated_source("rust", path):
        return findings, {"parser_backend": get_parser_backend()}

    root, source_bytes, backend = parse_source("rust", source)

    if root is not None:
        code = strip_comments_from_tree(root, source_bytes, {"line_comment", "block_comment"})
    else:
        code = _strip_comments(source)

    unmasked = strip_rust_cfg_test_blocks(code)
    code = _resolve_imports(
        _mask_literals(
            path, unmasked, source, findings,
            extra_token_prefixes=extra_token_prefixes,
            token_mode=token_mode,
        )
    )
    # The source for AST offsets must match the normalized text. This also
    # prevents constants in test modules from tainting production layout.
    if root is not None and code != source:
        root, source_bytes, _ = parse_source("rust", code)
    local_consts = _extract_rust_constants(code, root=root, source_bytes=source_bytes)

    # TOK-001: Local metrics laundering module (e.g., `mod local_metrics { pub const PAD: i32 = 12; }`)
    _check_laundering_modules(code, file_str, findings, root=root, source_bytes=source_bytes, extra_token_prefixes=extra_token_prefixes)

    # TOK-001: Layout builder calls (multiline, constant-folded, indirect const, token arithmetic)
    # Inspect every link of a builder chain, even when other layout calls
    # in the same file were successfully parsed as standalone expressions.
    calls = _layout_calls(code, root, source_bytes)

    for call in calls:
        for arg in split_top_level_args(call.args_text):
            val_expr = arg.strip()
            folded = try_fold_numeric_expr(val_expr, local_consts)
            numeric = evaluate("numeric", "gtk", folded if folded is not None else "none")
            is_extra_tok = any(
                re.search(r"(?<![A-Za-z0-9_])" + re.escape(p), val_expr)
                for p in extra_token_prefixes
                if isinstance(p, str) and p.strip()
            )
            issue = evaluate("token-source", has_token_arithmetic(val_expr, token_prefixes),
                             bool(re.search(r"\b[a-z_]*metrics::", val_expr, re.IGNORECASE)) and not is_extra_tok,
                             any(re.search(r"(?<![A-Za-z0-9_])" + re.escape(p), val_expr) for p in token_prefixes),
                             numeric, folded == 0, False)
            if issue == 1:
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
            if issue == 2:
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
            if issue == 3:
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Raw/folded numeric literal '{val_expr}' (={folded:g}) in {call.callee}(...) violates zero-magic-number policy.",
                        path=file_str,
                        line=call.start_line,
                        snippet=f"{call.callee}({val_expr})",
                    )
                )

    _check_gtk(path, code, source, findings, root, source_bytes)
    if not is_test_file(path):
        for line_no, lit in find_placeholders(unmasked):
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


def analyze_rust(
    path: Path,
    source: str,
    *,
    extra_token_prefixes: Sequence[str] = (),
    token_mode: str = "strict",
) -> List[Finding]:
    """Analyze Rust GTK4 / Libadwaita files for Tier 1 scar rules."""
    findings, _ = analyze_rust_with_meta(
        path, source, extra_token_prefixes=extra_token_prefixes, token_mode=token_mode
    )
    return findings
