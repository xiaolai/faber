#!/usr/bin/env python3
"""Pure-stdlib UI surface-inventory completeness scanner (`AUD-SURFACE-COVERAGE`).

Discovers declared UI surfaces across SwiftUI (`.swift`) and Web (`.html`, `.htm`,
`.tsx`, `.jsx`, `.ts`) sources while ignoring comments, string literals, tests,
and `faber.yaml` exclusions, then compares them against `faber.yaml` `routes`,
`fixtures`, and `matrix`.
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
SWIFT_STRUCT_RE = re.compile(r"\bstruct\s+([A-Za-z_][A-Za-z0-9_]*)\s*:")
SWIFT_PRESENTED_RE = re.compile(r"(?:isPresented|item)\s*:\s*\$?([A-Za-z_][A-Za-z0-9_]*)")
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

_GENERIC_TOKENS = frozenset({
    "view", "sheet", "popover", "modal", "dialog", "alertdialog", "drawer",
    "tab", "panel", "screen", "page", "component", "content", "main", "app",
    "root", "item", "row", "cell", "list", "split", "show", "showing",
    "presented", "visible", "open", "is", "has", "active", "selected",
    "the", "and", "for", "with", "from", "faber", "state", "ui",
})
_EMPTY_STATE_REQUIRED_KINDS = frozenset({"sheet", "popover", "split", "list", "dialog", "drawer"})
_EMPTY_STATE_ROUTE_KEYWORDS = frozenset({"sheet", "popover", "modal", "dialog", "drawer", "workspace", "split"})


def _blank_preserving_newlines(text: str) -> str:
    return "".join("\n" if ch == "\n" else " " for ch in text)


def _strip_c_strings_preserving_newlines(code: str) -> str:
    """Replace string literal contents with spaces while keeping newlines intact."""
    out: List[str] = []
    i = 0
    n = len(code)
    while i < n:
        ch = code[i]
        if ch == '"' and code[i : i + 3] == '"""':
            end = code.find('"""', i + 3)
            if end == -1:
                out.append(_blank_preserving_newlines(code[i:]))
                break
            out.append('"' + _blank_preserving_newlines(code[i + 1 : end + 2]) + '"')
            i = end + 3
            continue
        if ch in ('"', "'", "`"):
            quote = ch
            out.append(quote)
            i += 1
            while i < n:
                c = code[i]
                if c == "\\" and i + 1 < n:
                    out.append(" " if c != "\n" else "\n")
                    out.append(" " if code[i + 1] != "\n" else "\n")
                    i += 2
                    continue
                if c == quote:
                    out.append(quote)
                    i += 1
                    break
                out.append("\n" if c == "\n" else " ")
                i += 1
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def _strip_js_comments_and_strings(source: str, *, keep_jsx_attr_strings: bool = True) -> str:
    """Strip JS/TS comments and string literals, optionally preserving JSX attribute values."""
    no_comments = strip_c_comments(source, nested_block=False)
    if not keep_jsx_attr_strings:
        return _strip_c_strings_preserving_newlines(no_comments)

    out: List[str] = []
    i = 0
    n = len(no_comments)
    attr_re = re.compile(r"\b(?:role|popover|id|data-testid|aria-label|class|className)\s*=\s*$")
    while i < n:
        ch = no_comments[i]
        if ch in ('"', "'", "`"):
            quote = ch
            tail = "".join(out[-24:])
            preserve = quote in ('"', "'") and bool(attr_re.search(tail))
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
    spaced = re.sub(r"([a-z0-9])([A-Z])", r"\1 \2", raw)
    return [tok for tok in re.split(r"[^a-zA-Z0-9]+", spaced.lower()) if tok]


def _distinctive_tokens(raw: str) -> Set[str]:
    return {tok for tok in _split_tokens(raw) if len(tok) >= 2 and tok not in _GENERIC_TOKENS}


def _slug_name(raw: str, fallback: str) -> str:
    cleaned = re.sub(r"[^a-zA-Z0-9_-]+", "-", raw.strip()).strip("-_").lower()
    if not cleaned:
        cleaned = re.sub(r"[^a-zA-Z0-9_-]+", "-", fallback.strip()).strip("-_").lower()
    return cleaned or "unnamed"


def _strip_binding_prefix(name: str) -> str:
    cleaned = re.sub(r"^(?:isShowing|show|isPresenting|present|presented|isOpen|open|isVisible|is|has)(?=[A-Z])", "", name)
    return cleaned or name


def _extract_enclosing_struct(code: str, offset: int, fallback: str) -> str:
    last_name = fallback
    for m in SWIFT_STRUCT_RE.finditer(code, 0, offset):
        last_name = m.group(1)
    return last_name


def _extract_swift_presentation_name(
    code_no_comments: str,
    paren_offset: int,
    fallback: str,
) -> str:
    """Infer a concise SwiftUI surface name from a `.sheet(...)` or `.popover(...)` call."""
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

    # Check trailing closure `{ ... }` for accessibilityIdentifier or first View struct name.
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
            return id_match.group(1)
        for vm in SWIFT_VIEW_INIT_RE.finditer(body):
            cand = vm.group(1)
            if cand not in {
                "VStack", "HStack", "ZStack", "NavigationStack", "NavigationView",
                "Form", "List", "ScrollView", "Group", "Section", "Text", "Button",
                "Label", "Image", "Spacer", "Divider", "Color", "GeometryReader",
                "AsyncImage", "Toggle", "Picker", "ForEach", "EmptyView",
            }:
                return cand

    pres_match = SWIFT_PRESENTED_RE.search(args_text)
    if pres_match:
        return _strip_binding_prefix(pres_match.group(1))
    return fallback


def _discover_swift_surfaces(fpath: Path, rel_path: str, source: str) -> List[Dict[str, Any]]:
    no_comments = strip_c_comments(source, nested_block=True)
    stripped = _strip_c_strings_preserving_newlines(no_comments)
    stem = fpath.stem
    surfaces: List[Dict[str, Any]] = []

    def _add(kind: str, name: str, offset: int) -> None:
        line = line_at_offset(stripped, offset)
        slug = _slug_name(name, stem)
        surfaces.append({
            "id": f"{kind}:{slug}",
            "kind": kind,
            "name": slug,
            "path": rel_path,
            "line": line,
            "tokens": sorted(_distinctive_tokens(name) or set(_split_tokens(slug))),
        })

    for m in SWIFT_SHEET_RE.finditer(stripped):
        paren_idx = stripped.find("(", m.start())
        name = _extract_swift_presentation_name(no_comments, paren_idx, _extract_enclosing_struct(stripped, m.start(), stem))
        _add("sheet", name, m.start())

    for m in SWIFT_POPOVER_RE.finditer(stripped):
        paren_idx = stripped.find("(", m.start())
        name = _extract_swift_presentation_name(no_comments, paren_idx, _extract_enclosing_struct(stripped, m.start(), stem))
        _add("popover", name, m.start())

    for m in SWIFT_SETTINGS_RE.finditer(stripped):
        brace_idx = stripped.find("{", m.start())
        try:
            body_stripped, _ = extract_brace_block(stripped, brace_idx)
            body_raw, _ = extract_brace_block(no_comments, brace_idx)
        except Exception:
            body_stripped, body_raw = "", ""
        tab_names: List[Tuple[str, int]] = []
        for tm in SWIFT_TAB_CALL_RE.finditer(body_raw):
            tab_names.append((tm.group(1), brace_idx + tm.start()))
        for tm in SWIFT_TAB_ITEM_LABEL_RE.finditer(body_raw):
            tab_names.append((tm.group(1), brace_idx + tm.start()))
        if not tab_names:
            for tm in SWIFT_TAB_ITEM_TEXT_RE.finditer(body_raw):
                tab_names.append((tm.group(1), brace_idx + tm.start()))
        if tab_names:
            for label, off in tab_names:
                _add("settings", label, off)
        else:
            item_matches = list(SWIFT_TAB_ITEM_RE.finditer(body_stripped))
            if item_matches:
                for idx, im in enumerate(item_matches, start=1):
                    _add("settings", f"tab-{idx}", brace_idx + im.start())
            else:
                _add("settings", stem, m.start())

    for m in SWIFT_SPLIT_RE.finditer(stripped):
        _add("split", _extract_enclosing_struct(stripped, m.start(), stem), m.start())

    for call in extract_balanced_calls(stripped, {"List"}):
        if re.search(r"\bselection\s*:", call.args_text):
            owner = _extract_enclosing_struct(stripped, stripped.find(call.raw), stem)
            surfaces.append({
                "id": f"list:{_slug_name(owner, stem)}",
                "kind": "list",
                "name": _slug_name(owner, stem),
                "path": rel_path,
                "line": call.start_line,
                "tokens": sorted(_distinctive_tokens(owner) or set(_split_tokens(owner))),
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

    def _add(kind: str, name: str, offset: int) -> None:
        line = line_at_offset(cleaned, offset)
        if (line, kind) in seen_line_kind:
            return
        seen_line_kind.add((line, kind))
        slug = _slug_name(name, stem)
        surfaces.append({
            "id": f"{kind}:{slug}",
            "kind": kind,
            "name": slug,
            "path": rel_path,
            "line": line,
            "tokens": sorted(_distinctive_tokens(name) or set(_split_tokens(slug))),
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


def _build_route_index(manifest: Dict[str, Any]) -> Tuple[Dict[str, Dict[str, Any]], Set[str]]:
    raw_routes = manifest.get("routes")
    raw_matrix = manifest.get("matrix")
    matrix_empty_routes: Set[str] = set()
    if isinstance(raw_matrix, dict):
        for cell in raw_matrix.values():
            if isinstance(cell, dict):
                route_id = str(cell.get("route") or "").strip()
                fixture_id = str(cell.get("fixture") or "").strip().lower()
                if route_id and fixture_id == "empty":
                    matrix_empty_routes.add(route_id)

    routes: Dict[str, Dict[str, Any]] = {}
    if not isinstance(raw_routes, dict):
        return routes, matrix_empty_routes

    for route_id, spec in raw_routes.items():
        if not isinstance(route_id, str) or not isinstance(spec, dict):
            continue
        chunks: List[str] = [route_id, str(spec.get("title") or "")]
        has_empty = route_id in matrix_empty_routes
        for key, val in spec.items():
            if key == "title" or not isinstance(val, dict):
                continue
            chunks.append(str(val.get("open") or ""))
            chunks.append(str(val.get("ready") or ""))
            fixtures = val.get("fixtures")
            if isinstance(fixtures, dict):
                if any(str(fk).strip().lower() == "empty" for fk in fixtures.keys()):
                    has_empty = True
        raw_text = " ".join(chunks)
        routes[route_id] = {
            "id": route_id,
            "tokens": _distinctive_tokens(raw_text) | set(_split_tokens(route_id)),
            "hasEmpty": has_empty,
            "rawText": raw_text.lower(),
        }
    return routes, matrix_empty_routes


def _surface_matches_route(surface: Dict[str, Any], route: Dict[str, Any]) -> bool:
    kind = surface["kind"]
    route_id_tokens = set(_split_tokens(route["id"]))
    surface_tokens = set(surface.get("tokens") or [])
    if kind == "settings":
        if "settings" in route_id_tokens or "preferences" in route_id_tokens:
            return True
        return bool(surface_tokens & route["tokens"])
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

    files = walk_files(resolved, extra_excludes=excludes, manifest_dir=manifest_dir)
    discovered: List[Dict[str, Any]] = []
    seen_ids: Set[str] = set()

    for fpath in files:
        if is_test_file(fpath, root=root):
            continue
        ext = fpath.suffix.lower()
        if ext not in (".swift", *WEB_SURFACE_EXTENSIONS):
            continue
        if platform == "web" and ext == ".swift":
            continue
        if platform in ("macos", "ios") and ext in WEB_SURFACE_EXTENSIONS:
            continue
        try:
            source = fpath.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        if ext == ".swift" and platform in ("macos", "ios"):
            if not is_swift_file_for_platform(fpath, source, platform, root=root):
                continue
        try:
            rel_path = fpath.resolve().relative_to(root).as_posix()
        except ValueError:
            rel_path = fpath.name
        found = (
            _discover_swift_surfaces(fpath, rel_path, source)
            if ext == ".swift"
            else _discover_web_surfaces(fpath, rel_path, source)
        )
        for item in found:
            sid = item["id"]
            if sid in seen_ids:
                continue
            seen_ids.add(sid)
            discovered.append(item)

    manifest = _load_manifest_doc(root, manifest_dir)
    routes, _ = _build_route_index(manifest)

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
        if not rinfo["hasEmpty"] and (_distinctive_tokens(route_id) | set(_split_tokens(route_id))) & _EMPTY_STATE_ROUTE_KEYWORDS:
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
    missing_empty = list(coverage.get("missingEmptyStates") or [])
    parts: List[str] = []
    if interactive_count > 0 and covered == 0:
        parts.append(
            f"{interactive_count} declared sheet/popover/settings surface(s) with 0 covered in faber.yaml"
        )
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
