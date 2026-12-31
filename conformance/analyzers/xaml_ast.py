"""Windows 11 WinUI 3 XAML real XML AST conformance analyzer."""

from __future__ import annotations

import re
import xml.etree.ElementTree as ET
import xml.parsers.expat as expat
from pathlib import Path
from urllib.parse import quote
from typing import Dict, List, Sequence, Tuple

from ..core_adapter import evaluate
from ..rules import Finding, make_finding
from .common import (
    comment_only_lines,
    generated_source,
    has_allow_comment,
    has_token_arithmetic,
    HEX_COLOR_RE,
    is_token_definition_file,
    merge_token_prefixes,
    has_placeholder_copy,
)

XAML_TOKEN_PREFIXES = (
    "DS.", "DS_", "DSTokens", "FaberTokens",
    "DSColor", "DSSpace", "DSRadius", "DSFont",
    "DSPadding", "DSMargin", "DSCorner", "DSBorder",
    "DSWidth", "DSHeight",
)


def _local_tag(tag: str) -> str:
    if "}" in tag:
        return tag.split("}", 1)[1]
    return tag


def _is_resource_ref(val: str, token_prefixes: Sequence[str] = XAML_TOKEN_PREFIXES) -> bool:
    v = val.strip()
    if v.startswith("{StaticResource ") or v.startswith("{ThemeResource ") or v.startswith("{x:Bind "):
        return True
    return any(p and v.startswith(p) for p in token_prefixes)


def _is_declared_xaml_token_ref(val: str, extra_token_prefixes: Sequence[str]) -> bool:
    v = val.strip()
    prefixes = tuple(p.strip() for p in extra_token_prefixes if isinstance(p, str) and p.strip())
    if not prefixes:
        return False
    m = re.match(r"^\{(?:StaticResource|ThemeResource)\s+([^}\s]+)\s*\}$", v)
    target = m.group(1) if m else v
    return any(target.startswith(p) for p in prefixes)


def _is_raw_numeric_thickness(val: str, token_prefixes: Sequence[str] = XAML_TOKEN_PREFIXES) -> bool:
    """Detect raw numeric values like '12', '12,8', '12,8,12,8' (ignoring exact '0')."""
    v = val.strip()
    if _is_resource_ref(v, token_prefixes) or v.lower() == "auto":
        return False
    parts = [p.strip() for p in re.split(r"[,\s]+", v) if p.strip()]
    if not parts:
        return False
    nums: List[float] = []
    for p in parts:
        try:
            nums.append(float(p))
        except ValueError:
            return False
    return any(evaluate("numeric", "layout", x) for x in nums)


def _parse_xaml_with_lines(source: str) -> Tuple[ET.Element, Dict[int, Tuple[int, int]], bytes]:
    """Parse XAML via stdlib expat + ElementTree TreeBuilder, recording (line, byte_offset) per element."""
    raw_bytes = source.encode("utf-8")
    builder = ET.TreeBuilder()
    elem_loc: Dict[int, Tuple[int, int]] = {}
    parser = expat.ParserCreate(namespace_separator="}")

    def _start(tag: str, attrs: Dict[str, str]) -> None:
        line_no = parser.CurrentLineNumber
        byte_idx = parser.CurrentByteIndex
        elem = builder.start(tag, attrs)
        elem_loc[id(elem)] = (line_no, byte_idx)

    def _end(tag: str) -> None:
        builder.end(tag)

    def _data(data: str) -> None:
        builder.data(data)

    parser.StartElementHandler = _start
    parser.EndElementHandler = _end
    parser.CharacterDataHandler = _data
    parser.Parse(raw_bytes, True)
    root = builder.close()
    if root is None:
        raise expat.ExpatError("Empty XAML document")
    return root, elem_loc, raw_bytes


def _find_attr_line(raw_bytes: bytes, elem_byte_offset: int, elem_line: int, attr_name: str) -> int:
    """Locate the exact 1-based line number of an attribute within an element's opening tag."""
    if elem_byte_offset < 0 or elem_byte_offset >= len(raw_bytes):
        return elem_line
    # Scan to the closing '>' of the opening tag, respecting quoted attribute values
    i = elem_byte_offset
    n = len(raw_bytes)
    quote = 0
    while i < n:
        b = raw_bytes[i]
        if quote:
            if b == quote:
                quote = 0
        else:
            if b in (34, 39):  # '"' or "'"
                quote = b
            elif b == 62:  # '>'
                break
        i += 1
    tag_slice = raw_bytes[elem_byte_offset : i + 1]
    attr_re = re.compile(rb"(?:[\s:]|^)" + re.escape(attr_name.encode("utf-8")) + rb"\s*=")
    m = attr_re.search(tag_slice)
    if not m:
        return elem_line
    return elem_line + tag_slice[: m.start()].count(b"\n")


def analyze_xaml(
    path: Path,
    source: str,
    *,
    extra_token_prefixes: Sequence[str] = (),
) -> List[Finding]:
    """Parse XAML with xml.etree.ElementTree (real XML AST) and enforce Tier 1 scar rules."""
    findings: List[Finding] = []
    file_str = str(path)
    token_prefixes = merge_token_prefixes(XAML_TOKEN_PREFIXES, extra_token_prefixes)

    if generated_source("xaml", path):
        return findings

    exempt_tok002 = is_token_definition_file(path, source)
    source_lines = source.splitlines()
    raw_lines = comment_only_lines(source, ext=path.suffix or ".xaml")

    def _has_xaml_allow(line_no: int, tag: str) -> bool:
        # Trailing inline comment on line L applies ONLY to line L, never line L+1.
        # Only a standalone preceding comment line (no XML element text on L-1) applies to line L.
        if has_allow_comment(raw_lines, line_no, tag, allow_prev_line=False):
            return True
        prev_idx = line_no - 2
        if 0 <= prev_idx < len(source_lines):
            prev_non_comment = re.sub(r"<!--[\s\S]*?-->", "", source_lines[prev_idx]).strip()
            # Also reject lines carrying an opening element tag before an unclosed multiline comment.
            if prev_non_comment == "" or (
                "<!--" in source_lines[prev_idx]
                and source_lines[prev_idx].split("<!--", 1)[0].strip() == ""
                and "-->" not in source_lines[prev_idx]
            ):
                if "<!--" in source_lines[prev_idx] and source_lines[prev_idx].split("<!--", 1)[0].strip() != "":
                    return False
                if has_allow_comment(raw_lines, line_no - 1, tag, allow_prev_line=False):
                    return True
        return False

    try:
        root, elem_loc, raw_bytes = _parse_xaml_with_lines(source)
    except (expat.ExpatError, ET.ParseError) as exc:
        err_line = getattr(exc, "lineno", 0) or 1
        findings.append(
            make_finding(
                "XAML-PARSE-ERROR",
                f"Fail-closed: malformed XAML could not be parsed by XML AST: {exc}",
                path=file_str,
                line=err_line,
            )
        )
        return findings

    parent_map = {child: parent for parent in root.iter() for child in parent}

    def _is_in_secondary_pane(node: ET.Element) -> bool:
        cur: ET.Element | None = node
        chain: List[ET.Element] = []
        while cur is not None:
            chain.append(cur)
            cur = parent_map.get(cur)
        for idx, anc in enumerate(chain):
            atag = _local_tag(anc.tag)
            if atag == "SplitView.Pane":
                split_parent = parent_map.get(anc)
                if split_parent is not None and _local_tag(split_parent.tag) == "SplitView":
                    has_native_content = any(
                        _local_tag(ch.tag) == "SplitView.Content"
                        and not any(_local_tag(d.tag) == "WebView2" for d in ch.iter())
                        for ch in split_parent
                    )
                    if has_native_content:
                        return True
            if atag == "NavigationView":
                has_nav_chrome = any(
                    _local_tag(d.tag) in {"NavigationView.MenuItems", "NavigationViewItem"}
                    for d in anc.iter()
                )
                # Direct sole child `<NavigationView><WebView2/></NavigationView>` is still primary surface;
                # allow only when nested inside a secondary pane alongside native sibling controls.
                if has_nav_chrome and idx >= 2:
                    container = chain[idx - 1]
                    direct_children = [ch for ch in container]
                    has_native_sibling = any(
                        "." not in _local_tag(ch.tag)
                        and _local_tag(ch.tag) != "WebView2"
                        and not any(_local_tag(d.tag) == "WebView2" for d in ch.iter())
                        for ch in direct_children
                    )
                    if has_native_sibling:
                        return True
        return False

    root_line, _ = elem_loc.get(id(root), (1, 0))
    root_tag = _local_tag(root.tag)
    if root_tag == "Window":
        has_native_backdrop = any(
            _local_tag(e.tag) in {"MicaBackdrop", "DesktopAcrylicBackdrop"}
            for e in root.iter()
        )
        window = evaluate(
            "xaml-window",
            has_native_backdrop,
            _has_xaml_allow(root_line, "custom-backdrop"),
            False,
            False,
        )
        if window & 1:
            findings.append(
                make_finding(
                    "SDK-001",
                    "WinUI 3 <Window> is missing native <MicaBackdrop /> or <DesktopAcrylicBackdrop /> (add '<!-- faber-allow: custom-backdrop -->' only if justified).",
                    path=file_str,
                    line=root_line,
                    snippet="<Window>",
                )
            )
        # Reject every unwaived primary-surface <WebView2> inside <Window>
        # (allow secondary panes like SplitView.Pane alongside native SplitView.Content or NavigationView chrome).
        for wv_node in root.iter():
            if _local_tag(wv_node.tag) != "WebView2":
                continue
            wv_line = elem_loc.get(id(wv_node), (root_line, 0))[0]
            if _is_in_secondary_pane(wv_node) or _has_xaml_allow(wv_line, "sidecar-webview"):
                continue
            findings.append(
                make_finding(
                    "SDK-004",
                    "<WebView2> cannot be used inside a <Window> shell in pure-native WinUI 3 apps (Decision #197; sidecar panes only).",
                    path=file_str,
                    line=wv_line,
                    snippet="<WebView2>",
                )
            )

    def _is_in_native_separator_scope(node: ET.Element, tag_name: str) -> bool:
        parent = parent_map.get(node)
        if parent is None:
            return False
        ptag = _local_tag(parent.tag)
        if tag_name == "MenuFlyoutSeparator":
            return ptag in {"MenuFlyout", "MenuBarItem"}
        if tag_name == "AppBarSeparator":
            return ptag in {"CommandBar.PrimaryCommands", "CommandBar.SecondaryCommands"}
        return False

    def _has_scroll_viewer_ancestor(node: ET.Element) -> bool:
        cur = parent_map.get(node)
        while cur is not None:
            if _local_tag(cur.tag) == "ScrollViewer":
                return True
            cur = parent_map.get(cur)
        return False

    for elem in root.iter():
        tag = _local_tag(elem.tag)
        elem_line, elem_byte_offset = elem_loc.get(id(elem), (1, 0))

        # windows.layout.nested-scroll: ListView/GridView/ListBox inside ScrollViewer breaks virtualization
        if tag in {"ListView", "GridView", "ListBox"} and _has_scroll_viewer_ancestor(elem):
            if not (
                _has_xaml_allow(elem_line, "nested-scroll")
                or _has_xaml_allow(elem_line, "windows.layout.nested-scroll")
            ):
                findings.append(
                    make_finding(
                        "windows.layout.nested-scroll",
                        f"<{tag}> nested inside <ScrollViewer> disables UI virtualization; remove the outer ScrollViewer or use {tag}.Header/Footer.",
                        path=file_str,
                        line=elem_line,
                        snippet=f"<{tag}>",
                    )
                )

        # TOK-002: Raw <Color>#RRGGBB</Color> outside generated token dictionaries
        color, separator = evaluate("xaml-tag", quote(tag), bool(HEX_COLOR_RE.search((elem.text or "").strip())),
                                    exempt_tok002, _has_xaml_allow(elem_line, "semantic-separator"))
        if color:
            findings.append(
                make_finding(
                    "TOK-002",
                    f"Raw hex <Color>{elem.text.strip()}</Color> forbidden outside Generated/DSResources.xaml.",
                    path=file_str,
                    line=elem_line,
                    snippet=f"<Color>{elem.text.strip()}</Color>",
                )
            )

        # TOK-003: Stray hairline separators (exempt native menu/command-bar scopes)
        if separator and not _is_in_native_separator_scope(elem, tag):
            findings.append(
                make_finding(
                    "TOK-003",
                    f"Stray XAML separator <{tag}/> forbidden without 'faber-allow: semantic-separator'.",
                    path=file_str,
                    line=elem_line,
                    snippet=f"<{tag}/>",
                )
            )

        # Inspect attributes
        has_icon = False
        has_text = False
        has_a11y_name = False

        for attr_key, attr_val in elem.attrib.items():
            attr_name = _local_tag(attr_key)
            attr_line = _find_attr_line(raw_bytes, elem_byte_offset, elem_line, attr_name)

            is_declared_tok = _is_declared_xaml_token_ref(attr_val, extra_token_prefixes)
            is_tok_arith = has_token_arithmetic(attr_val, token_prefixes) and not is_declared_tok
            hex_match = HEX_COLOR_RE.search(attr_val)
            facts, color = evaluate(
                "xaml-attr", quote(attr_name), hex_match.group().upper() if hex_match else "-",
                bool(attr_val.strip()), "AutomationProperties" in attr_key,
                (_is_raw_numeric_thickness(attr_val, token_prefixes) and not is_declared_tok) or is_tok_arith,
                attr_val.strip() in {"None", "True"}, "trafficlight" in attr_val.lower().replace("_", "").replace("-", ""),
                exempt_tok002 or is_declared_tok, has_placeholder_copy(attr_val),
            )
            icon, text, accessible, numeric, frameless, traffic_name, placeholder = facts
            has_icon |= icon
            has_text |= text
            has_a11y_name |= accessible
            if numeric:
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Raw numeric XAML attribute {attr_name}=\"{attr_val}\" on <{tag}>; use {{StaticResource DS...}}.",
                        path=file_str,
                        line=attr_line,
                        snippet=f'<{tag} {attr_name}="{attr_val}"/>',
                    )
                )

            # SDK-001: Legacy WPF frameless window chrome & fake macOS traffic lights
            if frameless:
                findings.append(
                    make_finding(
                        "SDK-001",
                        f"Legacy WPF frameless chrome {attr_name}=\"{attr_val}\" forbidden on WinUI 3; use ExtendsContentIntoTitleBar + TitleBar.",
                        path=file_str,
                        line=attr_line,
                        snippet=f'<{tag} {attr_name}="{attr_val}"/>',
                    )
                )
            if traffic_name:
                findings.append(
                    make_finding(
                        "SDK-001",
                        f"Fake macOS traffic light control '{attr_val}' forbidden on Windows 11 (respect native Snap Layouts caption buttons).",
                        path=file_str,
                        line=attr_line,
                        snippet=f'<{tag} {attr_name}="{attr_val}"/>',
                    )
                )

            # TOK-002: Raw hex color attributes
            if color == 1:
                findings.append(
                    make_finding(
                        "SDK-001",
                        f"Fake macOS traffic light color {attr_name}=\"{attr_val}\" forbidden on Windows 11.",
                        path=file_str,
                        line=attr_line,
                        snippet=f'<{tag} {attr_name}="{attr_val}"/>',
                    )
                )
            elif color == 2:
                findings.append(
                    make_finding(
                        "TOK-002",
                        f"Raw hex color {attr_name}=\"{attr_val}\" on <{tag}>; use {{ThemeResource ...}} or DSResources.",
                        path=file_str,
                        line=attr_line,
                        snippet=f'<{tag} {attr_name}="{attr_val}"/>',
                    )
                )

            # OPT-003: Placeholder strings in Text/Content/Header attributes
            if placeholder:
                findings.append(
                    make_finding(
                        "OPT-003",
                        f"Forbidden placeholder string {attr_name}=\"{attr_val}\" on <{tag}>.",
                        path=file_str,
                        line=attr_line,
                        snippet=f'<{tag} {attr_name}="{attr_val}"/>',
                    )
                )

        # TOK-004: Icon-only AppBarButton / Button missing AutomationProperties.Name
        if evaluate("xaml-icon", quote(tag), has_icon, has_text, has_a11y_name):
            findings.append(
                make_finding(
                    "TOK-004",
                    f"Icon-only <{tag}> is missing AutomationProperties.Name.",
                    path=file_str,
                    line=elem_line,
                    snippet=f"<{tag} .../>",
                )
            )

    return findings
