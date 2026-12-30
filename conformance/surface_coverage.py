#!/usr/bin/env python3
"""Pure-stdlib UI surface-inventory completeness scanner (`AUD-SURFACE-COVERAGE`).

Discovers declared UI surfaces across SwiftUI (`.swift`) and Web (`.html`, `.htm`,
`.tsx`, `.jsx`, `.ts`) sources while ignoring comments, string literals, tests,
and `faber.yaml` exclusions, then compares them against `faber.yaml` `routes`,
`fixtures`, and `matrix` scoped strictly to the audited platform.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Set, Tuple

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
    from conformance.analyzers.common import (  # type: ignore[import-not-found]
        extract_balanced_calls,
        extract_brace_block,
        is_test_file,
        line_at_offset,
        load_faber_yaml_config,
        strip_c_comments,
        walk_files,
    )
    from conformance.analyzers.swift_ast import is_swift_file_for_platform  # type: ignore[import-not-found]
    from conformance.yaml_compat import loads_yaml  # type: ignore[import-not-found]
else:
    from .analyzers.common import (
        extract_balanced_calls,
        extract_brace_block,
        is_test_file,
        line_at_offset,
        load_faber_yaml_config,
        strip_c_comments,
        walk_files,
    )
    from .analyzers.swift_ast import is_swift_file_for_platform
    from .yaml_compat import loads_yaml

WEB_SURFACE_EXTENSIONS = frozenset({".html", ".htm", ".tsx", ".jsx", ".ts"})
SWIFT_SHEET_RE = re.compile(r"\.\s*sheet\s*\(")
SWIFT_POPOVER_RE = re.compile(r"\.\s*popover\s*\(")
SWIFT_SETTINGS_RE = re.compile(r"\bSettings\s*\{")
SWIFT_SPLIT_RE = re.compile(r"\bNavigationSplitView\b")
SWIFT_TAB_CALL_RE = re.compile(r"\bTab\s*\(\s*\"([^\"]+)\"")
SWIFT_TAB_ITEM_LABEL_RE = re.compile(r"\.\s*tabItem\s*\{[^}]*?\bLabel\s*\(\s*\"([^\"]+)\"", re.DOTALL)
SWIFT_TAB_ITEM_TEXT_RE = re.compile(r"\.\s*tabItem\s*\{[^}]*?\bText\s*\(\s*\"([^\"]+)\"", re.DOTALL)
SWIFT_TAB_ITEM_RE = re.compile(r"\.\s*tabItem\s*\{")
SWIFT_STRUCT_RE = re.compile(r"\bstruct\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*[^{]*\{")
SWIFT_STRUCT_NAME_RE = re.compile(r"\bstruct\s+([A-Za-z_][A-Za-z0-9_]*)\s*:")
SWIFT_PRESENTED_RE = re.compile(r"(?:isPresented|item)\s*:\s*\$?([A-Za-z_][A-Za-z0-9_.]*)")
SWIFT_VIEW_INIT_RE = re.compile(r"\b([A-Z][A-Za-z0-9_]*)\s*\(")
SWIFT_A11Y_ID_RE = re.compile(r"accessibilityIdentifier\s*\(\s*\"([^\"]+)\"")

WEB_DIALOG_TAG_RE = re.compile(r"<\s*dialog\b([^>]*)>", re.IGNORECASE)
WEB_ROLE_DIALOG_RE = re.compile(r"\brole\s*=\s*[\"'](alertdialog|dialog)[\"']", re.IGNORECASE)
WEB_POPOVER_ATTR_RE = re.compile(r"\bpopover\s*=", re.IGNORECASE)
WEB_DRAWER_TAG_RE = re.compile(r"<\s*(?:ModalDrawer|Drawer)\b([^>]*)>")
WEB_DRAWER_CLASS_RE = re.compile(
    r"\bclass(?:Name)?\s*=\s*[\"'][^\"']*\b(?:modal[-_]?drawer|sheet[-_]?drawer)\b[^\"']*[\"']",
    re.IGNORECASE,
)
WEB_DRAWER_DATA_RE = re.compile(r"\bdata-modal-drawer\b", re.IGNORECASE)
WEB_ATTR_ID_RE = re.compile(
    r"\b(?:id|data-testid|aria-label)\s*=\s*[\"']([^\"']+)[\"']",
    re.IGNORECASE,
)
HTML_COMMENT_RE = re.compile(r"<!--.*?-->", re.DOTALL)
HTML_SCRIPT_RE = re.compile(r"(<script\b[^>]*>)(.*?)(</script\s*>)", re.IGNORECASE | re.DOTALL)
_JSX_ATTR_PREFIX_RE = re.compile(r"\b(?:role|popover|id|data-testid|aria-label|class|className)\s*=\s*$")
_CAMEL_SPLIT_RE = re.compile(r"([a-z0-9])([A-Z])")
_NON_ALNUM_SPLIT_RE = re.compile(r"[^a-zA-Z0-9]+")
_SLUG_CLEAN_RE = re.compile(r"[^a-zA-Z0-9_-]+")
_SLUG_CLEAN_DOTS_RE = re.compile(r"[^a-zA-Z0-9_.-]+")
_BINDING_PREFIX_RE = re.compile(
    r"^(?:isShowing|show|isPresenting|present|presented|isOpen|open|isVisible|is|has)(?=[A-Z])"
)
_LIST_SELECTION_RE = re.compile(r"\bselection\s*:")
_SWIFT_ITEM_ARG_RE = re.compile(r"\bitem\s*:")
_SWIFT_SWITCH_RE = re.compile(r"\bswitch\b")
_SWIFT_SWITCH_CASE_RE = re.compile(r"\bcase\s+\.([A-Za-z_][A-Za-z0-9_]*)\b")
_C_STRING_RE = re.compile(r'"""[\s\S]*?"""|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|`(?:\\.|[^`\\])*`')

_SWIFT_LAYOUT_CONTAINERS = frozenset({
    "VStack", "HStack", "ZStack", "NavigationStack", "NavigationView",
    "Form", "List", "ScrollView", "Group", "Section", "Text", "Button",
    "Label", "Image", "Spacer", "Divider", "Color", "GeometryReader",
    "AsyncImage", "Toggle", "Picker", "ForEach", "EmptyView",
})
_GENERIC_TOKENS = frozenset({
    "view", "sheet", "popover", "modal", "dialog", "alertdialog", "drawer",
    "tab", "panel", "screen", "page", "component", "content", "main", "app",
    "root", "item", "row", "cell", "list", "split", "show", "showing",
    "presented", "visible", "open", "is", "has", "active", "selected",
    "the", "and", "for", "with", "from", "faber", "state", "ui", "model",
})
_EMPTY_STATE_REQUIRED_KINDS = frozenset({"sheet", "popover", "split", "list", "dialog", "drawer"})
_EMPTY_STATE_ROUTE_KEYWORDS = frozenset({"sheet", "popover", "modal", "dialog", "drawer", "workspace", "split"})
_WORKSPACE_ROUTE_KEYWORDS = frozenset({"home", "workspace", "player", "library", "split"})


def _blank_preserving_newlines(text: str) -> str:
    if "\n" not in text:
        return " " * len(text)
    return "".join("\n" if ch == "\n" else " " for ch in text)


def _blank_string_match(match: re.Match[str]) -> str:
    raw = match.group(0)
    if len(raw) >= 2:
        quote = raw[0]
        return quote + _blank_preserving_newlines(raw[1:-1]) + quote
    return _blank_preserving_newlines(raw)


def _strip_c_strings_preserving_newlines(code: str) -> str:
    """Replace string literal contents with spaces while keeping newlines intact."""
    if '"' not in code and "'" not in code and "`" not in code:
        return code
    return _C_STRING_RE.sub(_blank_string_match, code)


def _strip_js_comments_and_strings(source: str, *, keep_jsx_attr_strings: bool = True) -> str:
    """Strip JS/TS comments and string literals, optionally preserving JSX attribute values."""
    no_comments = strip_c_comments(source, nested_block=False)
    if not keep_jsx_attr_strings:
        return _strip_c_strings_preserving_newlines(no_comments)

    out: List[str] = []
    i = 0
    n = len(no_comments)
    while i < n:
        ch = no_comments[i]
        if ch in ('"', "'", "`"):
            quote = ch
            tail = "".join(out[-24:])
            preserve = quote in ('"', "'") and bool(_JSX_ATTR_PREFIX_RE.search(tail))
            out.append(quote)
            i += 1
            while i < n:
                c = no_comments[i]
                if c == "\\" and i + 1 < n:
                    if preserve:
                        out.append(c)
                        out.append(no_comments[i + 1])
                    else:
                        out.append(" ")
                        out.append("\n" if no_comments[i + 1] == "\n" else " ")
                    i += 2
                    continue
                if c == quote:
                    out.append(quote)
                    i += 1
                    break
                out.append(c if (preserve or c == "\n") else " ")
                i += 1
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def _strip_html(source: str) -> str:
    """Strip HTML comments and JS comments/strings inside <script> blocks, preserving lines."""
    text = HTML_COMMENT_RE.sub(lambda m: _blank_preserving_newlines(m.group(0)), source)

    def _clean_script(match: re.Match[str]) -> str:
        open_tag, body, close_tag = match.group(1), match.group(2), match.group(3)
        cleaned = _strip_js_comments_and_strings(body, keep_jsx_attr_strings=False)
        return open_tag + cleaned + close_tag

    return HTML_SCRIPT_RE.sub(_clean_script, text)


def _split_tokens(raw: str) -> List[str]:
    spaced = _CAMEL_SPLIT_RE.sub(r"\1 \2", raw)
    return [tok for tok in _NON_ALNUM_SPLIT_RE.split(spaced.lower()) if tok]


def _distinctive_tokens(raw: str) -> Set[str]:
    return {tok for tok in _split_tokens(raw) if len(tok) >= 2 and tok not in _GENERIC_TOKENS}


def _slug_name(raw: str, fallback: str, *, keep_dots: bool = False) -> str:
    cleaner = _SLUG_CLEAN_DOTS_RE if keep_dots else _SLUG_CLEAN_RE
    cleaned = cleaner.sub("-", raw.strip()).strip("-_.").lower()
    if not cleaned:
        cleaned = cleaner.sub("-", fallback.strip()).strip("-_.").lower()
    return cleaned or "unnamed"


def _strip_binding_prefix(name: str) -> str:
    parts = name.split(".")
    tail = _BINDING_PREFIX_RE.sub("", parts[-1])
    if len(parts) > 1:
        parts[-1] = parts[-1]
        return ".".join(parts)
    return tail or name


def _extract_enclosing_struct(code: str, offset: int, fallback: str) -> str:
    last_name = fallback
    for m in SWIFT_STRUCT_NAME_RE.finditer(code, 0, offset):
        last_name = m.group(1)
    return last_name


def _extract_swift_struct_bodies(swift_sources: Sequence[Tuple[Path, str, str]]) -> Dict[str, str]:
    """Index Swift `struct Name: View { ... }` bodies (already comment-stripped) for 1-hop Settings lookup."""
    bodies: Dict[str, str] = {}
    for _, _, no_comments in swift_sources:
        for m in SWIFT_STRUCT_RE.finditer(no_comments):
            brace_idx = m.end() - 1
            try:
                body, _ = extract_brace_block(no_comments, brace_idx)
            except Exception:
                continue
            bodies[m.group(1)] = body
    return bodies


def _extract_tab_labels_from_body(body_raw: str) -> List[Tuple[str, int]]:
    tabs: List[Tuple[str, int]] = []
    for tm in SWIFT_TAB_CALL_RE.finditer(body_raw):
        tabs.append((tm.group(1), tm.start()))
    for tm in SWIFT_TAB_ITEM_LABEL_RE.finditer(body_raw):
        tabs.append((tm.group(1), tm.start()))
    if not tabs:
        for tm in SWIFT_TAB_ITEM_TEXT_RE.finditer(body_raw):
            tabs.append((tm.group(1), tm.start()))
    return tabs


def _extract_swift_presentation_names(
    code_no_comments: str,
    paren_offset: int,
    fallback: str,
) -> List[Tuple[str, bool]]:
    """Infer one or more SwiftUI surface names from `.sheet(...)` or `.popover(...)`.

    When an `item:` presentation switches over enum cases in its trailing closure,
    return each unique case name in appearance order so distinct modal destinations
    are tracked separately instead of collapsing onto the binding name.
    """
    i = paren_offset
    n = len(code_no_comments)
    depth = 1
    j = i + 1
    while j < n and depth > 0:
        if code_no_comments[j] == "(":
            depth += 1
        elif code_no_comments[j] == ")":
            depth -= 1
        j += 1
    args_text = _strip_c_strings_preserving_newlines(code_no_comments[i + 1 : max(i + 1, j - 1)])

    k = j
    while k < n and code_no_comments[k].isspace():
        k += 1
    if k < n and code_no_comments[k] == "{" and _SWIFT_ITEM_ARG_RE.search(args_text):
        try:
            body, _ = extract_brace_block(code_no_comments, k)
        except Exception:
            body = ""
        body_stripped = _strip_c_strings_preserving_newlines(body)
        if _SWIFT_SWITCH_RE.search(body_stripped):
            cases: List[str] = []
            seen_cases: Set[str] = set()
            for cm in _SWIFT_SWITCH_CASE_RE.finditer(body_stripped):
                case_name = cm.group(1)
                if case_name not in seen_cases:
                    seen_cases.add(case_name)
                    cases.append(case_name)
            if cases:
                return [(case_name, False) for case_name in cases]

    return [_extract_swift_presentation_name(code_no_comments, paren_offset, fallback)]


def _extract_swift_presentation_name(
    code_no_comments: str,
    paren_offset: int,
    fallback: str,
) -> Tuple[str, bool]:
    """Infer a SwiftUI surface name from `.sheet(...)` or `.popover(...)`.

    Returns `(raw_name, is_dotted_binding)` so distinct bindings on the same
    ObservableObject (e.g. `$model.showPatchSheet` vs `$model.showScarSheet`)
    never collapse to `model`.
    """
    i = paren_offset
    n = len(code_no_comments)
    depth = 1
    j = i + 1
    while j < n and depth > 0:
        if code_no_comments[j] == "(":
            depth += 1
        elif code_no_comments[j] == ")":
            depth -= 1
        j += 1
    args_text = code_no_comments[i + 1 : max(i + 1, j - 1)]

    pres_match = SWIFT_PRESENTED_RE.search(args_text)
    raw_binding = pres_match.group(1) if pres_match else None

    # Check trailing closure `{ ... }` for explicit accessibilityIdentifier or concrete View struct.
    k = j
    while k < n and code_no_comments[k].isspace():
        k += 1
    if k < n and code_no_comments[k] == "{":
        try:
            body, _ = extract_brace_block(code_no_comments, k)
        except Exception:
            body = ""
        id_match = SWIFT_A11Y_ID_RE.search(body)
        if id_match:
            return id_match.group(1), False
        # When presented by a dotted binding (e.g. `$model.showPatchSheet`), prefer the binding path
        # so sibling sheets sharing a helper wrapper view remain distinct.
        if raw_binding and "." in raw_binding:
            return _strip_binding_prefix(raw_binding), True
        for vm in SWIFT_VIEW_INIT_RE.finditer(body):
            cand = vm.group(1)
            if cand not in _SWIFT_LAYOUT_CONTAINERS:
                return cand, False

    if raw_binding:
        return _strip_binding_prefix(raw_binding), ("." in raw_binding)
    return fallback, False


def _discover_swift_surfaces(
    fpath: Path,
    rel_path: str,
    no_comments: str,
    struct_bodies: Dict[str, str],
) -> List[Dict[str, Any]]:
    stripped = _strip_c_strings_preserving_newlines(no_comments)
    stem = fpath.stem
    surfaces: List[Dict[str, Any]] = []

    def _add(kind: str, raw_name: str, offset: int, *, keep_dots: bool = False, unnamed_settings: bool = False) -> None:
        line = line_at_offset(stripped, offset)
        slug = _slug_name(raw_name, stem, keep_dots=keep_dots)
        surfaces.append({
            "id": f"{kind}:{slug}",
            "kind": kind,
            "name": slug,
            "path": rel_path,
            "line": line,
            "tokens": sorted(_distinctive_tokens(raw_name) or set(_split_tokens(slug))),
            "unnamedSettings": unnamed_settings,
        })

    for m in SWIFT_SHEET_RE.finditer(stripped):
        paren_idx = stripped.find("(", m.start())
        fallback = _extract_enclosing_struct(stripped, m.start(), stem)
        for name, is_dotted in _extract_swift_presentation_names(no_comments, paren_idx, fallback):
            _add("sheet", name, m.start(), keep_dots=is_dotted)

    for m in SWIFT_POPOVER_RE.finditer(stripped):
        paren_idx = stripped.find("(", m.start())
        fallback = _extract_enclosing_struct(stripped, m.start(), stem)
        for name, is_dotted in _extract_swift_presentation_names(no_comments, paren_idx, fallback):
            _add("popover", name, m.start(), keep_dots=is_dotted)

    for m in SWIFT_SETTINGS_RE.finditer(stripped):
        brace_idx = stripped.find("{", m.start())
        try:
            body_stripped, _ = extract_brace_block(stripped, brace_idx)
            body_raw, _ = extract_brace_block(no_comments, brace_idx)
        except Exception:
            body_stripped, body_raw = "", ""
        tab_names = [(lbl, brace_idx + off) for lbl, off in _extract_tab_labels_from_body(body_raw)]
        if not tab_names:
            # 1-hop lookup into a root view instantiated inside `Settings { FaberSettingsView() }`.
            for vm in SWIFT_VIEW_INIT_RE.finditer(body_stripped):
                cand = vm.group(1)
                if cand in _SWIFT_LAYOUT_CONTAINERS:
                    continue
                target_body = struct_bodies.get(cand)
                if target_body:
                    hop_tabs = _extract_tab_labels_from_body(target_body)
                    if hop_tabs:
                        tab_names = [(lbl, brace_idx + off) for lbl, off in hop_tabs]
                        break
                    # Check `.tabItem` without literal label (target_body is already comment-stripped)
                    hop_items = list(SWIFT_TAB_ITEM_RE.finditer(target_body))
                    if hop_items:
                        tab_names = [(f"tab-{idx}", m.start()) for idx, _ in enumerate(hop_items, start=1)]
                        break
        if tab_names:
            for label, off in tab_names:
                _add("settings", label, off)
        else:
            item_matches = list(SWIFT_TAB_ITEM_RE.finditer(body_stripped))
            if item_matches:
                for idx, im in enumerate(item_matches, start=1):
                    _add("settings", f"tab-{idx}", brace_idx + im.start())
            else:
                _add("settings", stem, m.start(), unnamed_settings=True)

    for m in SWIFT_SPLIT_RE.finditer(stripped):
        _add("split", _extract_enclosing_struct(stripped, m.start(), stem), m.start())

    for call in extract_balanced_calls(stripped, {"List"}):
        if _LIST_SELECTION_RE.search(call.args_text):
            owner = _extract_enclosing_struct(stripped, stripped.find(call.raw), stem)
            surfaces.append({
                "id": f"list:{_slug_name(owner, stem)}",
                "kind": "list",
                "name": _slug_name(owner, stem),
                "path": rel_path,
                "line": call.start_line,
                "tokens": sorted(_distinctive_tokens(owner) or set(_split_tokens(owner))),
                "unnamedSettings": False,
            })

    return surfaces


def _extract_web_attr_name(snippet: str, fallback: str) -> str:
    m = WEB_ATTR_ID_RE.search(snippet)
    if m:
        return m.group(1)
    return fallback


def _discover_web_surfaces(fpath: Path, rel_path: str, source: str) -> List[Dict[str, Any]]:
    ext = fpath.suffix.lower()
    cleaned = _strip_html(source) if ext in (".html", ".htm") else _strip_js_comments_and_strings(source)
    stem = fpath.stem
    surfaces: List[Dict[str, Any]] = []
    seen_line_kind: Set[Tuple[int, str]] = set()

    def _add(kind: str, raw_name: str, offset: int) -> None:
        line = line_at_offset(cleaned, offset)
        if (line, kind) in seen_line_kind:
            return
        seen_line_kind.add((line, kind))
        slug = _slug_name(raw_name, stem)
        surfaces.append({
            "id": f"{kind}:{slug}",
            "kind": kind,
            "name": slug,
            "path": rel_path,
            "line": line,
            "tokens": sorted(_distinctive_tokens(raw_name) or set(_split_tokens(slug))),
            "unnamedSettings": False,
        })

    def _window(start: int, end: int) -> str:
        line_start = cleaned.rfind("\n", 0, start) + 1
        line_end = cleaned.find("\n", end)
        if line_end == -1:
            line_end = len(cleaned)
        return cleaned[line_start:line_end]

    for m in WEB_DIALOG_TAG_RE.finditer(cleaned):
        _add("dialog", _extract_web_attr_name(m.group(1), stem), m.start())

    for m in WEB_ROLE_DIALOG_RE.finditer(cleaned):
        _add("dialog", _extract_web_attr_name(_window(m.start(), m.end()), stem), m.start())

    for m in WEB_POPOVER_ATTR_RE.finditer(cleaned):
        _add("popover", _extract_web_attr_name(_window(m.start(), m.end()), stem), m.start())

    for m in WEB_DRAWER_TAG_RE.finditer(cleaned):
        _add("drawer", _extract_web_attr_name(m.group(1), stem), m.start())

    for m in WEB_DRAWER_CLASS_RE.finditer(cleaned):
        _add("drawer", _extract_web_attr_name(_window(m.start(), m.end()), stem), m.start())

    for m in WEB_DRAWER_DATA_RE.finditer(cleaned):
        _add("drawer", _extract_web_attr_name(_window(m.start(), m.end()), stem), m.start())

    return surfaces


def _load_manifest_doc(root: Path, manifest_dir: Optional[Path]) -> Dict[str, Any]:
    candidates: List[Path] = []
    if manifest_dir is not None:
        candidates.append(manifest_dir / "faber.yaml")
    candidates.append(root / "faber.yaml")
    for p in candidates:
        if p.is_file():
            try:
                parsed = loads_yaml(p.read_text(encoding="utf-8"))
                return parsed if isinstance(parsed, dict) else {}
            except Exception:
                return {}
    return {}


def _target_platforms(manifest: Dict[str, Any]) -> Dict[str, str]:
    """Map target key -> normalized platform name from `faber.yaml`."""
    mapping: Dict[str, str] = {}
    raw_targets = manifest.get("targets")
    if isinstance(raw_targets, dict):
        for tkey, spec in raw_targets.items():
            if not isinstance(tkey, str):
                continue
            plat = str((spec or {}).get("platform") or tkey).strip().lower() if isinstance(spec, dict) else tkey.strip().lower()
            if plat == "harmonyos":
                plat = "harmony"
            mapping[tkey] = plat
    return mapping


def _build_route_index(
    manifest: Dict[str, Any],
    *,
    platform: Optional[str] = None,
) -> Tuple[Dict[str, Dict[str, Any]], Set[str]]:
    norm_plat = platform.strip().lower() if platform else None
    if norm_plat == "harmonyos":
        norm_plat = "harmony"
    target_plats = _target_platforms(manifest)

    def _matches_platform(key: str) -> bool:
        if not norm_plat:
            return True
        resolved = target_plats.get(key, key.strip().lower())
        if resolved == "harmonyos":
            resolved = "harmony"
        return resolved == norm_plat

    raw_routes = manifest.get("routes")
    raw_matrix = manifest.get("matrix")
    matrix_empty_routes: Set[str] = set()
    matrix_populated_routes: Set[str] = set()
    if isinstance(raw_matrix, dict):
        for cell in raw_matrix.values():
            if not isinstance(cell, dict):
                continue
            cell_target = str(cell.get("target") or "").strip()
            if norm_plat and cell_target and not _matches_platform(cell_target):
                continue
            route_id = str(cell.get("route") or "").strip()
            fixture_id = str(cell.get("fixture") or "").strip().lower()
            if route_id and fixture_id == "empty":
                matrix_empty_routes.add(route_id)
            if route_id and fixture_id == "populated":
                matrix_populated_routes.add(route_id)

    routes: Dict[str, Dict[str, Any]] = {}
    if not isinstance(raw_routes, dict):
        return routes, matrix_empty_routes

    for route_id, spec in raw_routes.items():
        if not isinstance(route_id, str) or not isinstance(spec, dict):
            continue
        chunks: List[str] = [route_id, str(spec.get("title") or "")]
        has_empty = route_id in matrix_empty_routes
        has_populated = route_id in matrix_populated_routes
        matched_any_platform_binding = False
        for key, val in spec.items():
            if key == "title" or not isinstance(val, dict):
                continue
            if not _matches_platform(key):
                continue
            matched_any_platform_binding = True
            chunks.append(str(val.get("open") or ""))
            chunks.append(str(val.get("ready") or ""))
            fixtures = val.get("fixtures")
            if isinstance(fixtures, dict):
                fkeys = {str(fk).strip().lower() for fk in fixtures.keys()}
                if "empty" in fkeys:
                    has_empty = True
                if "populated" in fkeys:
                    has_populated = True
        if norm_plat and not matched_any_platform_binding:
            continue
        raw_text = " ".join(chunks)
        routes[route_id] = {
            "id": route_id,
            "tokens": _distinctive_tokens(raw_text) | set(_split_tokens(route_id)),
            "idTokens": set(_split_tokens(route_id)),
            "hasEmpty": has_empty,
            "hasPopulated": has_populated,
            "rawText": raw_text.lower(),
        }
    return routes, matrix_empty_routes


def _surface_matches_route(surface: Dict[str, Any], route: Dict[str, Any]) -> bool:
    kind = surface["kind"]
    route_id_tokens = route["idTokens"]
    surface_tokens = set(surface.get("tokens") or [])
    if kind == "settings":
        # A generic `settings` route only covers an unnamed single Settings root, not distinct tabs.
        if surface.get("unnamedSettings"):
            return "settings" in route_id_tokens or "preferences" in route_id_tokens or bool(surface_tokens & route["tokens"])
        return bool(surface_tokens & (route["tokens"] - {"settings", "preferences"}))
    if kind in ("split", "list"):
        if surface_tokens & route["tokens"]:
            return True
        # Only alias the canonical generated `ContentView` shell to a primary workspace route
        # declaring both `empty` and `populated` fixtures (never mask arbitrary split/list views).
        is_canonical_shell = surface.get("name") == "contentview"
        if is_canonical_shell and route["hasEmpty"] and route["hasPopulated"] and (route_id_tokens & _WORKSPACE_ROUTE_KEYWORDS):
            return True
        return False
    if not surface_tokens:
        return kind in route_id_tokens
    return bool(surface_tokens & route["tokens"])


def scan_surface_coverage(
    target_path: Path,
    *,
    platform: Optional[str] = None,
    faber_cfg: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """Scan source files under `target_path` and compare declared UI surfaces to `faber.yaml`."""
    resolved = target_path.resolve()
    root = resolved if resolved.is_dir() else resolved.parent
    cfg = faber_cfg if faber_cfg is not None else load_faber_yaml_config(root)
    excludes = cfg.get("exclude") or []
    manifest_dir = cfg.get("manifest_dir")

    norm_plat = platform.strip().lower() if platform else None
    if norm_plat == "harmonyos":
        norm_plat = "harmony"

    if norm_plat in ("macos", "ios"):
        allowed_exts: Set[str] = {".swift"}
    elif norm_plat == "web":
        allowed_exts = set(WEB_SURFACE_EXTENSIONS)
    elif norm_plat in ("android", "linux", "windows", "harmony"):
        allowed_exts = set()
    else:
        allowed_exts = {".swift", *WEB_SURFACE_EXTENSIONS}

    files = walk_files(resolved, extra_excludes=excludes, manifest_dir=manifest_dir) if allowed_exts else []
    swift_sources: List[Tuple[Path, str, str]] = []
    web_sources: List[Tuple[Path, str, str]] = []

    for fpath in files:
        if is_test_file(fpath, root=root):
            continue
        ext = fpath.suffix.lower()
        if ext not in allowed_exts:
            continue
        try:
            source = fpath.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        if ext == ".swift" and norm_plat in ("macos", "ios"):
            if not is_swift_file_for_platform(fpath, source, norm_plat, root=root):
                continue
        try:
            rel_path = fpath.resolve().relative_to(root).as_posix()
        except ValueError:
            rel_path = fpath.name
        if ext == ".swift":
            swift_sources.append((fpath, rel_path, strip_c_comments(source, nested_block=True)))
        else:
            web_sources.append((fpath, rel_path, source))

    struct_bodies = _extract_swift_struct_bodies(swift_sources) if swift_sources else {}
    discovered: List[Dict[str, Any]] = []
    seen_ids: Set[str] = set()

    for fpath, rel_path, no_comments in swift_sources:
        for item in _discover_swift_surfaces(fpath, rel_path, no_comments, struct_bodies):
            if item["id"] in seen_ids:
                continue
            seen_ids.add(item["id"])
            discovered.append(item)

    for fpath, rel_path, source in web_sources:
        for item in _discover_web_surfaces(fpath, rel_path, source):
            if item["id"] in seen_ids:
                continue
            seen_ids.add(item["id"])
            discovered.append(item)

    manifest = _load_manifest_doc(root, manifest_dir)
    routes, _ = _build_route_index(manifest, platform=norm_plat)

    covered_ids: List[str] = []
    missing_surfaces: List[str] = []
    missing_empty_states: Set[str] = set()

    for surface in discovered:
        matched_routes = [r for r in routes.values() if _surface_matches_route(surface, r)]
        if matched_routes:
            covered_ids.append(surface["id"])
            if surface["kind"] in _EMPTY_STATE_REQUIRED_KINDS:
                if not any(r["hasEmpty"] for r in matched_routes):
                    missing_empty_states.add(surface["id"])
        else:
            missing_surfaces.append(surface["id"])

    # Also flag declared sheet/popover/workspace routes lacking an `empty` fixture.
    for route_id, rinfo in routes.items():
        if not rinfo["hasEmpty"] and (_distinctive_tokens(route_id) | rinfo["idTokens"]) & _EMPTY_STATE_ROUTE_KEYWORDS:
            missing_empty_states.add(f"route:{route_id}")

    declared_count = len(discovered)
    covered_count = len(covered_ids)
    sheet_count = sum(1 for s in discovered if s["kind"] == "sheet")
    popover_count = sum(1 for s in discovered if s["kind"] == "popover")
    settings_count = sum(1 for s in discovered if s["kind"] == "settings")
    missing_empty_sorted = sorted(missing_empty_states)

    if declared_count == 0 and not missing_empty_sorted:
        status = "FULL"
    elif covered_count == 0:
        status = "UNCOVERED"
    elif missing_surfaces or missing_empty_sorted:
        status = "PARTIAL"
    else:
        status = "FULL"

    return {
        "declaredSurfaces": declared_count,
        "coveredSurfaces": covered_count,
        "sheetCount": sheet_count,
        "popoverCount": popover_count,
        "settingsCount": settings_count,
        "missingSurfaces": sorted(missing_surfaces),
        "missingEmptyStates": missing_empty_sorted,
        "status": status,
    }


def surface_coverage_warning(coverage: Dict[str, Any]) -> Optional[str]:
    """Return a loud WARNING string when sheets/popovers/settings are uncovered or empty states are missing."""
    interactive_count = (
        int(coverage.get("sheetCount") or 0)
        + int(coverage.get("popoverCount") or 0)
        + int(coverage.get("settingsCount") or 0)
    )
    covered = int(coverage.get("coveredSurfaces") or 0)
    missing_surfaces = list(coverage.get("missingSurfaces") or [])
    missing_empty = list(coverage.get("missingEmptyStates") or [])
    parts: List[str] = []
    if interactive_count > 0 and (covered == 0 or any(s.startswith(("sheet:", "popover:", "settings:")) for s in missing_surfaces)):
        uncovered_interactive = [s for s in missing_surfaces if s.startswith(("sheet:", "popover:", "settings:"))]
        if covered == 0:
            parts.append(f"{interactive_count} declared sheet/popover/settings surface(s) with 0 covered in faber.yaml")
        else:
            parts.append(f"uncovered interactive surfaces: {', '.join(uncovered_interactive)}")
    if missing_empty:
        parts.append(f"missing empty-state fixtures for: {', '.join(missing_empty)}")
    if not parts:
        return None
    return f"WARNING: AUD-SURFACE-COVERAGE ({coverage.get('status', 'UNCOVERED')}) — {'; '.join(parts)}"


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber surface-inventory completeness scanner.")
    parser.add_argument("--target", type=Path, required=True, help="Repository or source directory")
    parser.add_argument("--platform", type=str, default=None, help="Optional platform filter")
    parser.add_argument("--require-full", action="store_true", help="Exit 1 when status != FULL")
    parser.add_argument("--json", action="store_true", help="Emit JSON output")
    args = parser.parse_args(argv)

    result = scan_surface_coverage(args.target, platform=args.platform)
    if args.json:
        print(json.dumps(result, indent=2))
    else:
        print(
            f"SURFACE_COVERAGE {result['status']}: "
            f"{result['coveredSurfaces']}/{result['declaredSurfaces']} covered "
            f"(sheets={result['sheetCount']}, popovers={result['popoverCount']}, settings={result['settingsCount']})"
        )
        warn = surface_coverage_warning(result)
        if warn:
            print(warn)
    return 1 if (args.require_full and result["status"] != "FULL") else 0


if __name__ == "__main__":
    raise SystemExit(main())
