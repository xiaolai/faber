#!/usr/bin/env python3
"""Unified cross-OS semantic tree normalization, deterministic YAML emission, and diffing.

Normalizes macOS AX trees (`inspect` / `FaberAuditUITests`) and Web ARIA snapshots
(Playwright `ariaSnapshot()` YAML text or structured dicts) into one canonical,
noise-stripped `.tree.yaml` format using stdlib Python only.
"""

from __future__ import annotations

import argparse
import difflib
import json
import math
import re
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

if __package__ in (None, ""):
    _CONFORMANCE_DIR = str(Path(__file__).resolve().parent)
    if _CONFORMANCE_DIR not in sys.path:
        sys.path.insert(0, _CONFORMANCE_DIR)
    from yaml_compat import loads_yaml  # type: ignore[import-not-found]
else:
    from .yaml_compat import loads_yaml

SCHEMA_VERSION = "1.0"
CANONICAL_STATES = ("selected", "disabled", "expanded", "checked", "pressed", "active", "focused", "unknown")

_INPUT_TYPE_ROLES: Dict[str, str] = {
    "checkbox": "checkbox",
    "radio": "radio",
    "search": "searchbox",
    "range": "slider",
    "button": "button",
    "submit": "button",
    "reset": "button",
    "image": "button",
    "number": "spinbutton",
    "hidden": "hidden",
}

ROLE_ALIASES: Dict[str, str] = {
    "axapplication": "application",
    "axwindow": "window",
    "axgroup": "group",
    "axsplitgroup": "group",
    "axscrollarea": "region",
    "axtoolbar": "toolbar",
    "axbutton": "button",
    "axcheckbox": "checkbox",
    "axradiobutton": "radio",
    "axstatictext": "text",
    "axheading": "heading",
    "axtextfield": "textbox",
    "axtextarea": "textbox",
    "axsearchfield": "searchbox",
    "axcombobox": "combobox",
    "axpopupbutton": "combobox",
    "axlist": "list",
    "axoutline": "tree",
    "axtable": "table",
    "axrow": "row",
    "axcell": "cell",
    "axcolumn": "columnheader",
    "axlink": "link",
    "aximage": "image",
    "axtabgroup": "tablist",
    "axtab": "tab",
    "axmenu": "menu",
    "axmenubar": "menubar",
    "axmenuitem": "menuitem",
    "axpopover": "dialog",
    "axsheet": "dialog",
    "axdialog": "dialog",
    "axslider": "slider",
    "axprogressbar": "progressbar",
    "axbusyindicator": "progressbar",
    "axsplitter": "separator",
    "axdisclosuretriangle": "button",
    "axunknown": "generic",
    "axwebarea": "document",
    "a": "link",
    "h1": "heading",
    "h2": "heading",
    "h3": "heading",
    "h4": "heading",
    "h5": "heading",
    "h6": "heading",
    "nav": "navigation",
    "aside": "complementary",
    "header": "banner",
    "footer": "contentinfo",
    "ul": "list",
    "ol": "list",
    "li": "listitem",
    "p": "paragraph",
    "img": "image",
    "input": "textbox",
    "textarea": "textbox",
    "select": "combobox",
    "div": "generic",
    "span": "text",
    "section": "region",
    "article": "article",
    "main": "main",
    "label": "text",
    "statictext": "text",
}

NOISE_ROLES = frozenset({
    "axscrollbar",
    "scrollbar",
    "axvalueindicator",
    "axgrowarea",
    "axmatte",
    "axlayoutarea",
    "axlayoutitem",
})

ARIA_LINE_RE = re.compile(
    r"^(?P<indent> *)-\s+(?P<role>[A-Za-z][A-Za-z0-9_-]*)"
    r'(?:\s+"(?P<qname>(?:\\.|[^"\\])*)")?'
    r"(?P<attrs>(?:\s+\[[^\]]+\])*)"
    r"(?::(?P<tail>.*))?$"
)
ARIA_TEXT_ITEM_RE = re.compile(r'^(?P<indent> *)-\s+(?:"(?P<qtext>(?:\\.|[^"\\])*)"|(?P<text>.+))$')
ARIA_META_LINE_RE = re.compile(r"^ */[A-Za-z0-9_-]+:")
SAFE_SEGMENT_RE = re.compile(r"[^A-Za-z0-9._-]+")
WHITESPACE_RE = re.compile(r"\s+")
YAML_PLAIN_OK_RE = re.compile(r"^[A-Za-z0-9_./:-]+$")
YAML_RESERVED = frozenset({"null", "Null", "NULL", "true", "True", "TRUE", "false", "False", "FALSE", "~"})


def normalize_role(raw: Any) -> str:
    text = str(raw or "generic").strip().lower()
    if not text:
        return "generic"
    return ROLE_ALIASES.get(text, text)


def _normalize_name(raw: Any) -> str:
    if raw is None:
        return ""
    return WHITESPACE_RE.sub(" ", str(raw)).strip()


def _normalize_id(raw: Any) -> str:
    if raw is None:
        return ""
    return str(raw).strip()


VOLATILE_REF_RE = re.compile(r"^@?(?:e|ref|ax)[-_]?\d+$", re.IGNORECASE)


def _is_volatile_ref(raw: str) -> bool:
    return bool(VOLATILE_REF_RE.fullmatch(raw.strip()))


def _extract_state(node: Dict[str, Any]) -> List[str]:
    states: set[str] = set()
    raw_state = node.get("state")
    if isinstance(raw_state, (list, tuple, set)):
        for item in raw_state:
            s = str(item or "").strip().lower()
            if s in CANONICAL_STATES:
                states.add(s)
    elif isinstance(raw_state, dict):
        for key in CANONICAL_STATES:
            if raw_state.get(key) is True:
                states.add(key)

    if node.get("selected") is True or str(node.get("aria-selected") or "").lower() == "true":
        states.add("selected")
    if node.get("disabled") is True or node.get("enabled") is False or str(node.get("aria-disabled") or "").lower() == "true":
        states.add("disabled")
    if node.get("expanded") is True or str(node.get("aria-expanded") or "").lower() == "true":
        states.add("expanded")
    if node.get("checked") is True or str(node.get("aria-checked") or "").lower() == "true":
        states.add("checked")
    if node.get("pressed") is True or str(node.get("aria-pressed") or "").lower() in ("true", "mixed"):
        states.add("pressed")
    if node.get("active") is True or str(node.get("aria-current") or "").lower() not in ("", "false"):
        states.add("active")
    if node.get("focused") is True or node.get("hasFocus") is True:
        states.add("focused")
    toggle_val = str(node.get("toggleState") if node.get("toggleState") is not None else node.get("toggle_state") or "").strip().lower()
    if toggle_val in ("on", "true", "1", "mixed"):
        states.add("checked")
    elif toggle_val == "unknown":
        states.add("unknown")

    return [s for s in CANONICAL_STATES if s in states]


def compute_bounds_bucket(rect: Any, *, bucket_px: int = 32) -> Optional[str]:
    """Quantize a rect/bounds dict into a coarse bucket string to suppress sub-pixel noise."""
    if not isinstance(rect, dict) or bucket_px <= 0:
        return None
    try:
        x = float(rect.get("x", 0.0))
        y = float(rect.get("y", 0.0))
        w = float(rect.get("width", rect.get("w")))
        h = float(rect.get("height", rect.get("h")))
    except (TypeError, ValueError):
        return None
    if not all(math.isfinite(v) for v in (x, y, w, h)) or w <= 0 or h <= 0:
        return None
    bx = int(round(x / bucket_px))
    by = int(round(y / bucket_px))
    bw = max(1, int(round(w / bucket_px)))
    bh = max(1, int(round(h / bucket_px)))
    return f"x{bx}_y{by}_w{bw}_h{bh}"


def _extract_rect(node: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    for key in ("rect", "frame", "bounds"):
        val = node.get(key)
        if isinstance(val, dict) and ("width" in val or "w" in val) and ("height" in val or "h" in val):
            return val
    if ("width" in node or "w" in node) and ("height" in node or "h" in node):
        return node
    return None


def _unescape_yaml_double_quoted(raw: str) -> str:
    try:
        return str(json.loads(f'"{raw}"'))
    except ValueError:
        return raw.replace('\\"', '"').replace("\\\\", "\\")


def parse_aria_snapshot(text: str) -> List[Dict[str, Any]]:
    """Parse Playwright `ariaSnapshot()` YAML text into canonical raw node dictionaries."""
    root_nodes: List[Dict[str, Any]] = []
    stack: List[Tuple[int, Dict[str, Any]]] = []

    for raw_line in text.splitlines():
        if not raw_line.strip() or raw_line.lstrip().startswith("#"):
            continue
        if ARIA_META_LINE_RE.match(raw_line):
            continue
        m = ARIA_LINE_RE.match(raw_line)
        if m:
            indent = len(m.group("indent"))
            role = normalize_role(m.group("role"))
            name = _unescape_yaml_double_quoted(m.group("qname")) if m.group("qname") is not None else ""
            attrs_raw = m.group("attrs") or ""
            tail = (m.group("tail") or "").strip()

            states: List[str] = []
            level_val: Optional[int] = None
            for bracket in re.findall(r"\[([^\]]+)\]", attrs_raw):
                token = bracket.strip().lower()
                if token in CANONICAL_STATES:
                    states.append(token)
                elif token.startswith("checked=") and token.split("=", 1)[1] in ("true", "mixed"):
                    states.append("checked")
                elif token.startswith("pressed=") and token.split("=", 1)[1] in ("true", "mixed"):
                    states.append("pressed")
                elif token.startswith("expanded=true"):
                    states.append("expanded")
                elif token.startswith("selected=true"):
                    states.append("selected")
                elif token.startswith("disabled=true"):
                    states.append("disabled")
                elif token.startswith("active=true") or token.startswith("current="):
                    val = token.split("=", 1)[1]
                    if val not in ("false", ""):
                        states.append("active")
                elif token.startswith("focused=true"):
                    states.append("focused")
                elif token.startswith("level="):
                    try:
                        level_val = int(token.split("=", 1)[1])
                    except ValueError:
                        pass

            if tail and not name:
                if len(tail) >= 2 and tail[0] == '"' and tail[-1] == '"':
                    name = _unescape_yaml_double_quoted(tail[1:-1])
                else:
                    name = tail

            node: Dict[str, Any] = {"role": role}
            if name:
                node["name"] = _normalize_name(name)
            if states:
                node["state"] = [s for s in CANONICAL_STATES if s in set(states)]
            if level_val is not None:
                node["level"] = level_val
            node["children"] = []
        else:
            tm = ARIA_TEXT_ITEM_RE.match(raw_line)
            if not tm:
                continue
            indent = len(tm.group("indent"))
            raw_text = (
                _unescape_yaml_double_quoted(tm.group("qtext"))
                if tm.group("qtext") is not None
                else tm.group("text") or ""
            )
            cleaned = _normalize_name(raw_text)
            if not cleaned or cleaned.startswith("/url:") or cleaned.startswith("ref="):
                continue
            node = {"role": "text", "name": cleaned, "children": []}

        while stack and stack[-1][0] >= indent:
            stack.pop()
        if stack:
            stack[-1][1]["children"].append(node)
        else:
            root_nodes.append(node)
        stack.append((indent, node))

    return root_nodes


def _normalize_single_node(
    raw: Any,
    *,
    include_bounds: bool = False,
    bucket_px: int = 32,
) -> Optional[Dict[str, Any]]:
    if not isinstance(raw, dict):
        return None
    if raw.get("visible") is False or raw.get("hidden") is True:
        return None
    explicit_role = raw.get("role")
    explicit_role_low = str(explicit_role).strip().lower() if explicit_role is not None else ""
    raw_role = explicit_role or raw.get("tag") or raw.get("widgetClass") or "generic"
    raw_role_low = str(raw_role).strip().lower()
    raw_tag_low = str(raw.get("tag") or "").strip().lower()
    input_type = str(raw.get("type") or raw.get("inputType") or "").strip().lower()
    # Preserve explicit ARIA roles (e.g. `role="switch"` on `<input type="checkbox">`).
    has_semantic_explicit_role = bool(explicit_role_low) and explicit_role_low not in {"input", "generic"}
    if not has_semantic_explicit_role and (raw_role_low == "input" or raw_tag_low == "input") and input_type in _INPUT_TYPE_ROLES:
        role = _INPUT_TYPE_ROLES[input_type]
        if role == "hidden":
            return None
    else:
        role = normalize_role(raw_role)
    if role in NOISE_ROLES:
        return None
    raw_level = raw.get("level")
    if raw_level is None and raw_tag_low in {"h1", "h2", "h3", "h4", "h5", "h6"}:
        raw_level = int(raw_tag_low[1])
    elif raw_level is None and raw_role_low in {"h1", "h2", "h3", "h4", "h5", "h6"}:
        raw_level = int(raw_role_low[1])
    elif raw_level is None:
        raw_level = raw.get("aria-level")
    level_val: Optional[int] = None
    if raw_level is not None and not isinstance(raw_level, bool):
        try:
            level_val = int(raw_level)
        except (TypeError, ValueError):
            level_val = None

    name = _normalize_name(
        raw.get("name")
        or raw.get("ariaLabel")
        or raw.get("aria_label")
        or raw.get("accessibilityLabel")
        or raw.get("title")
        or raw.get("label")
        or raw.get("text")
        or ""
    )
    node_id = ""
    for id_key in ("id", "identifier", "accessibilityIdentifier", "testId", "dataTestId", "nativeId", "ref"):
        cand = _normalize_id(raw.get(id_key))
        if cand and not _is_volatile_ref(cand):
            node_id = cand
            break

    states = _extract_state(raw)
    bounds_bucket = (
        compute_bounds_bucket(_extract_rect(raw), bucket_px=bucket_px)
        if include_bounds
        else None
    )

    raw_children = raw.get("children")
    children: List[Dict[str, Any]] = []
    if isinstance(raw_children, list):
        for child in raw_children:
            norm_child = _normalize_single_node(
                child, include_bounds=include_bounds, bucket_px=bucket_px
            )
            if norm_child is not None:
                children.append(norm_child)

    # Collapse empty generic noise wrappers with a single meaningful child
    if role in ("generic", "group") and not name and not node_id and not states and not bounds_bucket:
        if not children:
            return None

    result: Dict[str, Any] = {"role": role}
    if name:
        result["name"] = name
    if node_id:
        result["id"] = node_id
    if level_val is not None:
        result["level"] = level_val
    if states:
        result["state"] = states
    if bounds_bucket:
        result["boundsBucket"] = bounds_bucket
    if children:
        result["children"] = children
    return result


def _reconstruct_parent_ref_hierarchy(raw_nodes: Sequence[Any]) -> List[Dict[str, Any]]:
    """Rebuild nested `children` trees from flat `InspectObservation` arrays carrying `parentRef`."""
    dicts = [item for item in raw_nodes if isinstance(item, dict)]
    if not dicts:
        return []
    has_parent_ref = any(
        isinstance(d.get("parentRef") or d.get("parent_ref") or d.get("parentId"), str)
        and str(d.get("parentRef") or d.get("parent_ref") or d.get("parentId")).strip()
        for d in dicts
    )
    if not has_parent_ref:
        return dicts

    # Deduplicate flat entries against embedded children ONLY from retained canonical nodes,
    # scoped strictly by (parent_key, node_ref_or_identity) so distinct instances sharing
    # `nativeId` (e.g. `@e2` and `@e4` Delete buttons in separate rows) are BOTH retained.
    def _node_keys(node: Dict[str, Any]) -> Tuple[str, ...]:
        return tuple(
            val
            for id_key in ("ref", "id", "element_id", "identifier", "nativeId")
            if (val := _normalize_id(node.get(id_key)))
        )

    def _primary_ref(node: Dict[str, Any]) -> str:
        return _normalize_id(node.get("ref"))

    def _parent_ref(node: Dict[str, Any]) -> str:
        return _normalize_id(node.get("parentRef") or node.get("parent_ref") or node.get("parentId"))

    def _same_node_identity(a: Dict[str, Any], b: Dict[str, Any]) -> bool:
        ra, rb = _primary_ref(a), _primary_ref(b)
        if ra or rb:
            return bool(ra and rb and ra == rb)
        ka, kb = set(_node_keys(a)), set(_node_keys(b))
        return bool(ka and kb and (ka & kb))

    def _clone_tree(item: Dict[str, Any]) -> Dict[str, Any]:
        copied = dict(item)
        raw_ch = item.get("children")
        if isinstance(raw_ch, list):
            copied["children"] = [_clone_tree(ch) for ch in raw_ch if isinstance(ch, dict)]
        else:
            copied["children"] = []
        return copied

    def _collect_retained_embedded(
        node: Dict[str, Any],
        out: List[Tuple[Set[str], Dict[str, Any]]],
    ) -> None:
        parent_keys = set(_node_keys(node))
        for ch in node.get("children") or []:
            out.append((parent_keys, ch))
            _collect_retained_embedded(ch, out)

    def _register_node_keys(target: Dict[str, Any], mapping: Dict[str, Dict[str, Any]]) -> None:
        for val in _node_keys(target):
            if val not in mapping:
                mapping[val] = target

    # 2-pass order-independent deduplication: clone top-level nodes and collect each owner's
    # embedded subtree, then discard flat duplicates matching an embedded child of another
    # surviving canonical owner (root containers without parentRef first so discarded duplicates
    # can never register or suppress via phantom children regardless of input order).
    clones = [_clone_tree(item) for item in dicts]
    embedded_by_owner: List[List[Tuple[Set[str], Dict[str, Any]]]] = []
    for cloned in clones:
        owner_embedded: List[Tuple[Set[str], Dict[str, Any]]] = []
        _collect_retained_embedded(cloned, owner_embedded)
        embedded_by_owner.append(owner_embedded)

    alive = [True] * len(clones)

    def _is_dup_of_alive_owner(idx: int, *, root_owners_only: bool) -> bool:
        item = clones[idx]
        item_pref = _parent_ref(item)
        for j, owner_embedded in enumerate(embedded_by_owner):
            if j == idx or not alive[j]:
                continue
            if root_owners_only and _parent_ref(clones[j]):
                continue
            for emb_parent_keys, emb_node in owner_embedded:
                parent_matches = (item_pref in emb_parent_keys) if item_pref else (not _parent_ref(emb_node))
                if parent_matches and _same_node_identity(item, emb_node):
                    return True
        return False

    for i in range(len(clones)):
        if alive[i] and _is_dup_of_alive_owner(i, root_owners_only=True):
            alive[i] = False
    for i in range(len(clones)):
        if alive[i] and _is_dup_of_alive_owner(i, root_owners_only=False):
            alive[i] = False

    retained_copies: List[Dict[str, Any]] = []
    retained_embedded: List[Tuple[Set[str], Dict[str, Any]]] = []
    for i, ok in enumerate(alive):
        if not ok:
            continue
        retained_copies.append(clones[i])
        retained_embedded.extend(embedded_by_owner[i])

    by_key: Dict[str, Dict[str, Any]] = {}
    # Register retained canonical nodes and their embedded descendants only (never discarded duplicates).
    for _, emb_node in retained_embedded:
        _register_node_keys(emb_node, by_key)
    for node in retained_copies:
        _register_node_keys(node, by_key)

    roots: List[Dict[str, Any]] = []
    attached: set[int] = set()
    for node in retained_copies:
        pref = _parent_ref(node)
        parent = by_key.get(pref) if pref else None
        if parent is None or parent is node:
            roots.append(node)
            continue
        # Cycle guard: walk ancestor chain from parent
        cur: Optional[Dict[str, Any]] = parent
        creates_cycle = False
        seen: set[int] = {id(node)}
        while cur is not None:
            if id(cur) in seen:
                creates_cycle = True
                break
            seen.add(id(cur))
            up_ref = _parent_ref(cur)
            cur = by_key.get(up_ref) if up_ref else None
        if creates_cycle:
            roots.append(node)
            continue
        if id(node) not in attached:
            parent["children"].append(node)
            attached.add(id(node))

    return roots


def normalize_semantic_tree(
    source: Any,
    *,
    platform: str = "web",
    route: str = "",
    state: str = "",
    include_bounds: bool = False,
    bucket_px: int = 32,
) -> Dict[str, Any]:
    """Normalize a macOS AX inspect payload, Web ARIA snapshot string, or node list into canonical form."""
    if isinstance(source, str):
        raw_roots = parse_aria_snapshot(source)
    elif isinstance(source, list):
        raw_roots = _reconstruct_parent_ref_hierarchy(source)
    elif isinstance(source, dict):
        if isinstance(source.get("ariaSnapshot"), str):
            raw_roots = parse_aria_snapshot(source["ariaSnapshot"])
        elif isinstance(source.get("children"), list) and "role" in source:
            raw_roots = [source]
        elif isinstance(source.get("tree"), list):
            raw_roots = _reconstruct_parent_ref_hierarchy(source["tree"])
        elif isinstance(source.get("tree"), dict):
            raw_roots = [source["tree"]]
        elif isinstance(source.get("nodes"), list):
            raw_roots = _reconstruct_parent_ref_hierarchy(source["nodes"])
        elif isinstance(source.get("elements"), list):
            raw_roots = _reconstruct_parent_ref_hierarchy(source["elements"])
        else:
            raw_roots = []
    else:
        raw_roots = []

    children: List[Dict[str, Any]] = []
    for item in raw_roots:
        norm = _normalize_single_node(item, include_bounds=include_bounds, bucket_px=bucket_px)
        if norm is not None:
            children.append(norm)

    doc: Dict[str, Any] = {
        "schemaVersion": SCHEMA_VERSION,
        "platform": str(platform or "web").strip().lower(),
    }
    if route:
        doc["route"] = str(route)
    if state:
        doc["state"] = str(state)
    doc["children"] = children
    return doc


def _format_scalar(value: Any) -> str:
    if value is None:
        return "null"
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return str(value)
    text = str(value)
    if not text or text in YAML_RESERVED:
        return json.dumps(text, ensure_ascii=False)
    if text != text.strip() or not YAML_PLAIN_OK_RE.match(text):
        return json.dumps(text, ensure_ascii=False)
    if re.fullmatch(r"[+-]?(?:\d+|\d+\.\d*|\.\d+)(?:[eE][+-]?\d+)?", text):
        return json.dumps(text, ensure_ascii=False)
    return text


def _emit_node_yaml(node: Dict[str, Any], indent: int, lines: List[str]) -> None:
    pad = " " * indent
    key_pad = " " * (indent + 2)
    lines.append(f"{pad}- role: {_format_scalar(node['role'])}")
    if node.get("name"):
        lines.append(f"{key_pad}name: {_format_scalar(node['name'])}")
    if node.get("id"):
        lines.append(f"{key_pad}id: {_format_scalar(node['id'])}")
    if node.get("level") is not None:
        lines.append(f"{key_pad}level: {int(node['level'])}")
    if node.get("state"):
        state_items = ", ".join(_format_scalar(s) for s in node["state"])
        lines.append(f"{key_pad}state: [{state_items}]")
    if node.get("boundsBucket"):
        lines.append(f"{key_pad}boundsBucket: {_format_scalar(node['boundsBucket'])}")
    children = node.get("children") or []
    if children:
        lines.append(f"{key_pad}children:")
        for child in children:
            _emit_node_yaml(child, indent + 4, lines)


def dump_semantic_yaml(tree: Dict[str, Any]) -> str:
    """Emit deterministic canonical YAML (stdlib-only; round-trips via `yaml_compat.loads_yaml`)."""
    lines: List[str] = [
        f"schemaVersion: {_format_scalar(tree.get('schemaVersion', SCHEMA_VERSION))}",
        f"platform: {_format_scalar(tree.get('platform', 'web'))}",
    ]
    if tree.get("route"):
        lines.append(f"route: {_format_scalar(tree['route'])}")
    if tree.get("state"):
        lines.append(f"state: {_format_scalar(tree['state'])}")
    children = tree.get("children") or []
    if not children:
        lines.append("children: []")
    else:
        lines.append("children:")
        for child in children:
            _emit_node_yaml(child, 2, lines)
    return "\n".join(lines) + "\n"


def load_semantic_yaml(path: Path) -> Dict[str, Any]:
    """Load a `.tree.yaml` snapshot using stdlib `yaml_compat.loads_yaml`."""
    parsed = loads_yaml(path.read_text(encoding="utf-8"))
    if not isinstance(parsed, dict):
        raise ValueError(f"Expected mapping in semantic tree snapshot: {path}")
    return parsed


def _sanitize_segment(raw: str, fallback: str) -> str:
    cleaned = SAFE_SEGMENT_RE.sub("-", str(raw or "").strip()).strip("-.")
    return cleaned or fallback


def snapshot_path(project_root: Path, platform: str, route: str, state: str) -> Path:
    """Return canonical `.faber/snapshots/<platform>/<route>/<state>.tree.yaml` path."""
    plat = _sanitize_segment(platform.lower(), "web")
    rt = _sanitize_segment(route, "home")
    st = _sanitize_segment(state, "default")
    return project_root / ".faber" / "snapshots" / plat / rt / f"{st}.tree.yaml"


def diff_semantic_trees(
    expected: Dict[str, Any],
    actual: Dict[str, Any],
    *,
    ignore_bounds: bool = False,
) -> Dict[str, Any]:
    """Compute key/LCS-based structural node/field diff between baseline and current canonical semantic trees."""
    entries: List[Dict[str, Any]] = []

    def _fields(node: Dict[str, Any]) -> Tuple[str, ...]:
        base = ("role", "name", "id", "level", "state")
        return base if ignore_bounds else (*base, "boundsBucket")

    def _node_key(node: Dict[str, Any]) -> Tuple[str, str, str]:
        return (
            str(node.get("role") or "node"),
            str(node.get("id") or ""),
            str(node.get("name") or ""),
        )

    def _compare_pair(exp_node: Dict[str, Any], act_node: Dict[str, Any], node_path: str) -> None:
        for field in _fields(exp_node):
            ev = exp_node.get(field)
            av = act_node.get(field)
            if field == "state":
                ev = list(ev or [])
                av = list(av or [])
            if ev != av:
                entries.append({
                    "kind": "changed",
                    "path": node_path,
                    "field": field,
                    "expected": ev,
                    "actual": av,
                })
        _walk(exp_node.get("children") or [], act_node.get("children") or [], f"{node_path}/children")

    def _walk(exp_list: Sequence[Dict[str, Any]], act_list: Sequence[Dict[str, Any]], prefix: str) -> None:
        exp_keys = [_node_key(n) for n in exp_list]
        act_keys = [_node_key(n) for n in act_list]
        matcher = difflib.SequenceMatcher(None, exp_keys, act_keys, autojunk=False)
        for tag, i1, i2, j1, j2 in matcher.get_opcodes():
            if tag == "equal":
                for off in range(i2 - i1):
                    exp_node = exp_list[i1 + off]
                    act_node = act_list[j1 + off]
                    node_path = f"{prefix}[{i1 + off}]/{exp_node.get('role', 'node')}"
                    _compare_pair(exp_node, act_node, node_path)
            elif tag == "replace":
                # Pair elements within the replaced hunk positionally so small renames diff cleanly.
                span = min(i2 - i1, j2 - j1)
                for off in range(span):
                    exp_node = exp_list[i1 + off]
                    act_node = act_list[j1 + off]
                    node_path = f"{prefix}[{i1 + off}]/{exp_node.get('role', 'node')}"
                    _compare_pair(exp_node, act_node, node_path)
                for idx in range(i1 + span, i2):
                    node = exp_list[idx]
                    entries.append({
                        "kind": "missing",
                        "path": f"{prefix}[{idx}]/{node.get('role', 'node')}",
                        "expected": node,
                        "actual": None,
                    })
                for idx in range(j1 + span, j2):
                    node = act_list[idx]
                    entries.append({
                        "kind": "added",
                        "path": f"{prefix}[{idx}]/{node.get('role', 'node')}",
                        "expected": None,
                        "actual": node,
                    })
            elif tag == "delete":
                for idx in range(i1, i2):
                    node = exp_list[idx]
                    entries.append({
                        "kind": "missing",
                        "path": f"{prefix}[{idx}]/{node.get('role', 'node')}",
                        "expected": node,
                        "actual": None,
                    })
            elif tag == "insert":
                for idx in range(j1, j2):
                    node = act_list[idx]
                    entries.append({
                        "kind": "added",
                        "path": f"{prefix}[{idx}]/{node.get('role', 'node')}",
                        "expected": None,
                        "actual": node,
                    })

    _walk(expected.get("children") or [], actual.get("children") or [], "root")
    return {
        "matched": len(entries) == 0,
        "entryCount": len(entries),
        "entries": entries,
    }


def diff_to_findings(
    diff: Dict[str, Any],
    *,
    cell_id: str = "",
    snapshot_file: Optional[Path] = None,
    source: str = "native",
) -> List[Dict[str, Any]]:
    """Convert non-empty semantic tree diff into `SEM-TREE-DIFF` finding records."""
    if diff.get("matched", True):
        return []
    entries = diff.get("entries") or []
    summary_parts = []
    for entry in entries[:3]:
        kind = entry["kind"]
        if kind == "changed":
            summary_parts.append(
                f"{entry['path']}.{entry['field']}: {entry['expected']!r} -> {entry['actual']!r}"
            )
        else:
            summary_parts.append(f"{kind} {entry['path']}")
    suffix = f" (+{len(entries) - 3} more)" if len(entries) > 3 else ""
    return [{
        "ruleId": "SEM-TREE-DIFF",
        "code": "SEM-TREE-DIFF",
        "source": source,
        "tier": "runtime",
        "severity": "error",
        "confidence": "measured",
        "cellId": cell_id,
        "path": str(snapshot_file) if snapshot_file else "",
        "line": 0,
        "snippet": entries[0]["path"] if entries else "",
        "elementId": entries[0]["path"] if entries else "",
        "message": f"Semantic tree snapshot drifted ({len(entries)} diff(s)): {'; '.join(summary_parts)}{suffix}.",
        "metrics": {"diffCount": len(entries), "entries": entries[:20]},
    }]


def compare_or_update_snapshot(
    project_root: Path,
    platform: str,
    route: str,
    state: str,
    current_tree: Dict[str, Any],
    *,
    update_snapshots: bool = False,
    ignore_bounds: bool = False,
) -> Dict[str, Any]:
    """Compare `current_tree` against `.faber/snapshots/<platform>/<route>/<state>.tree.yaml` or update it."""
    path = snapshot_path(project_root, platform, route, state)
    rendered = dump_semantic_yaml(current_tree)
    if update_snapshots:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(rendered, encoding="utf-8")
        return {
            "status": "UPDATED",
            "updated": True,
            "path": str(path),
            "diff": {"matched": True, "entryCount": 0, "entries": []},
        }

    if not path.is_file():
        return {
            "status": "MISSING_BASELINE",
            "updated": False,
            "path": str(path),
            "diff": None,
        }

    baseline_tree = load_semantic_yaml(path)
    diff = diff_semantic_trees(baseline_tree, current_tree, ignore_bounds=ignore_bounds)
    return {
        "status": "PASS" if diff["matched"] else "FAIL",
        "updated": False,
        "path": str(path),
        "diff": diff,
    }


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber unified cross-OS semantic tree snapshot tool")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_norm = sub.add_parser("normalize", help="Normalize AX JSON or ARIA snapshot text to canonical YAML")
    p_norm.add_argument("input", type=Path)
    p_norm.add_argument("--platform", default="web")
    p_norm.add_argument("--route", default="")
    p_norm.add_argument("--state", default="")
    p_norm.add_argument("--include-bounds", action="store_true")
    p_norm.add_argument("--json", action="store_true")

    p_snap = sub.add_parser("snapshot", help="Compare or update a committed .tree.yaml snapshot")
    p_snap.add_argument("--project", type=Path, required=True)
    p_snap.add_argument("--platform", required=True)
    p_snap.add_argument("--route", required=True)
    p_snap.add_argument("--state", required=True)
    p_snap.add_argument("--input", type=Path, required=True)
    p_snap.add_argument("--include-bounds", action="store_true")
    p_snap.add_argument("--ignore-bounds", action="store_true")
    p_snap.add_argument("--update-snapshots", action="store_true")
    p_snap.add_argument("--json", action="store_true")

    p_diff = sub.add_parser("diff", help="Diff two .tree.yaml snapshot files")
    p_diff.add_argument("baseline", type=Path)
    p_diff.add_argument("current", type=Path)
    p_diff.add_argument("--ignore-bounds", action="store_true")
    p_diff.add_argument("--json", action="store_true")

    args = parser.parse_args(argv)
    if args.cmd == "normalize":
        raw_text = args.input.read_text(encoding="utf-8")
        try:
            payload: Any = json.loads(raw_text)
        except ValueError:
            payload = raw_text
        tree = normalize_semantic_tree(
            payload,
            platform=args.platform,
            route=args.route,
            state=args.state,
            include_bounds=args.include_bounds,
        )
        if args.json:
            print(json.dumps(tree, indent=2, ensure_ascii=False))
        else:
            sys.stdout.write(dump_semantic_yaml(tree))
        return 0

    if args.cmd == "snapshot":
        raw_text = args.input.read_text(encoding="utf-8")
        try:
            payload = json.loads(raw_text)
        except ValueError:
            payload = raw_text
        tree = normalize_semantic_tree(
            payload,
            platform=args.platform,
            route=args.route,
            state=args.state,
            include_bounds=args.include_bounds,
        )
        result = compare_or_update_snapshot(
            args.project,
            args.platform,
            args.route,
            args.state,
            tree,
            update_snapshots=args.update_snapshots,
            ignore_bounds=args.ignore_bounds,
        )
        if args.json:
            print(json.dumps(result, indent=2, ensure_ascii=False))
        else:
            print(f"{result['status']}: {result['path']}")
        return 0 if result["status"] in ("PASS", "UPDATED") else 1

    if args.cmd == "diff":
        base = load_semantic_yaml(args.baseline)
        curr = load_semantic_yaml(args.current)
        diff = diff_semantic_trees(base, curr, ignore_bounds=args.ignore_bounds)
        if args.json:
            print(json.dumps(diff, indent=2, ensure_ascii=False))
        else:
            print("MATCH" if diff["matched"] else f"SEM-TREE-DIFF ({diff['entryCount']} differences)")
        return 0 if diff["matched"] else 1

    return 2


if __name__ == "__main__":
    raise SystemExit(main())
