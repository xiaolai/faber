#!/usr/bin/env python3
"""Deterministic live visual geometry & i18n detectors (`conformance/live_visual_detectors.py`).

Implements:
- `VIS-BLANK-TILE`: detects blank/black content regions via Shannon entropy & variance
  when `fixtureState == "populated"`.
- `VIS-ICON-GEOMETRY`: detects aspect-ratio distortion (> 1.5x) or mismatched sibling
  bounding boxes (> 35%) across icon/thumbnail elements sharing a container.
- `I18N-UNTRANSLATED-ZH`: detects raw untranslated English UI strings when captured
  under `locale: zh-Hans` (or `zh*`).
"""

from __future__ import annotations

import math
import re
import statistics
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Set, Tuple

try:
    from PIL import Image, ImageStat
except ImportError:  # pragma: no cover
    Image = None  # type: ignore[assignment]
    ImageStat = None  # type: ignore[assignment]

if __package__ in (None, ""):
    from geometry import CJK_RE, GraderFinding, Rect  # type: ignore[import-not-found]
else:
    from .geometry import CJK_RE, GraderFinding, Rect

ICON_ROLES = frozenset({
    "image", "img", "icon", "thumbnail", "aximage", "graphics-symbol", "graphicssymbol",
})
LABEL_ROLES = frozenset({
    "button", "axbutton", "link", "axlink", "a", "heading", "axheading",
    "h1", "h2", "h3", "h4", "h5", "h6",
    "menuitem", "axmenuitem", "tab", "axtab", "text", "statictext",
    "axstatictext", "span", "label", "title", "toolbar", "navigation", "nav",
    "status", "alert", "option", "checkbox", "axcheckbox", "radio",
    "axradiobutton", "switch", "paragraph", "p", "listitem", "li",
    "td", "th", "dt", "dd", "figcaption", "summary", "legend", "caption",
})

SIDEBAR_CONTAINER_ROLES = frozenset({
    "sidebar", "navigation", "nav", "list", "tree", "outline", "axoutline", "axlist",
})

EMPTY_STATE_KEYWORDS = (
    "no items", "no results", "nothing here", "nothing selected",
    "no selection", "no tracks", "no files", "no notes", "no matches",
    "暂无", "无内容", "未选择", "没有内容", "没有结果",
)
EMPTY_STATE_ID_TOKEN_RE = re.compile(r"(?:^|[._-])(?:empty[-_]?state|contentunavailable|empty)$", re.IGNORECASE)
NOT_EMPTY_GUARD_RE = re.compile(r"不能为空|不得为空|不可为空|non[-_]?empty|not\s+empty", re.IGNORECASE)

DISMISS_PRIMARY_LABELS = frozenset({
    "done", "close", "cancel", "finish", "ok", "save", "apply",
    "完成", "关闭", "取消", "保存", "应用",
})

DEFAULT_BRAND_ALLOWLIST = frozenset({
    "faber", "macos", "ios", "ipados", "android", "windows", "linux", "harmonyos",
    "harmony", "web", "swift", "swiftui", "appkit", "uikit", "xcode", "webkit",
    "chromium", "chrome", "safari", "firefox", "playwright", "github", "gitlab",
    "docker", "lima", "tart", "qemu", "utm", "gtk", "gtk4", "adwaita", "libadwaita",
    "winui", "compose", "arkts", "arkui", "api", "url", "uri", "json", "yaml",
    "html", "css", "svg", "png", "jpg", "jpeg", "webp", "pdf", "ico", "icns",
    "dmg", "ipa", "apk", "hap", "msix", "http", "https", "ssh", "usb", "cli",
    "mcp", "hig", "cjk", "ime", "id", "ids", "ui", "ux", "ok", "ai", "gpt",
    "claude", "gemini", "grok", "codex", "wi-fi", "wifi", "bluetooth", "rgb",
    "hex", "wcag", "apca", "utf-8", "utf8", "sqlite", "cas", "sdk", "dom", "ax",
    "aria", "pro", "max", "mini", "hd", "uhd", "4k", "8k", "kb", "mb", "gb",
    "tb", "ms", "px", "pt", "dp", "vp", "fps", "hz", "khz", "db", "cpu", "gpu",
    "ram", "os", "vm", "vms", "lan", "wan", "dns", "tls", "ssl", "tcp", "udp",
    "ip", "ipv4", "ipv6", "csv", "xml", "wasm", "js", "ts", "tsx", "jsx",
    "py", "rs", "kt", "cs", "xaml", "ets", "md", "txt", "zip", "tar", "gz",
})

COMMON_ENGLISH_UI_WORDS = frozenset({
    "settings", "preferences", "save", "cancel", "delete", "remove", "edit",
    "open", "close", "play", "pause", "stop", "next", "previous", "prev",
    "back", "forward", "home", "search", "filter", "sort", "refresh", "reload",
    "retry", "loading", "ready", "error", "warning", "done", "apply", "reset",
    "copy", "paste", "cut", "undo", "redo", "export", "import", "upload",
    "download", "share", "help", "about", "workspace", "library", "inspector",
    "theme", "light", "dark", "system", "file", "files", "view", "window",
    "tools", "account", "profile", "notifications", "details", "overview",
    "dashboard", "untitled", "empty", "add", "create", "update", "rename",
    "duplicate", "archive", "confirm", "dismiss", "submit", "continue", "skip",
    "finish", "browse", "select", "clear", "enable", "disable", "yes", "no",
    "more", "less", "all", "none", "new", "item", "items", "title", "description",
    "name", "status", "version", "history", "bookmarks", "downloads", "extensions",
    "general", "appearance", "privacy", "security", "language", "shortcuts",
    "advanced", "check", "verify", "build", "run", "start", "quit", "exit",
    "menu", "sidebar", "toolbar", "panel", "tab", "tabs", "list", "grid",
    "table", "card", "cards", "track", "tracks", "playlist", "queue", "volume",
    "mute", "unmute", "fullscreen", "zoom", "fit", "login", "logout", "signin",
    "signout", "register", "password", "username", "email", "address", "network",
    "offline", "online", "connected", "disconnected", "pending", "failed",
    "passed", "success", "info", "debug", "log", "logs", "report", "reports",
    "snapshot", "snapshots", "baseline", "diff", "audit", "toggle",
})

URL_RE = re.compile(r"(?:https?://|www\.|mailto:)\S+", re.IGNORECASE)
FILE_EXT_RE = re.compile(r"\b[\w.-]+\.(?:png|jpe?g|webp|svg|ico|icns|json|yaml|yml|toml|html?|css|mjs|cjs|js|jsx|ts|tsx|swift|py|rs|kt|ets|xaml|cs|md|txt|pdf|dmg|ipa|apk|hap|msix|zip|car|icon)\b", re.IGNORECASE)
CODE_TOKEN_RE = re.compile(r"(?:\b[a-z][a-z0-9]*(?:[._:/-][a-z0-9]+){1,}\b|\b[A-Za-z_][A-Za-z0-9_]*::[A-Za-z0-9_:]+\b|#[0-9a-fA-F]{3,8}\b|\bv?\d+(?:\.\d+)+(?:-[A-Za-z0-9.]+)?\b)")
NUMBER_UNIT_RE = re.compile(r"\b\d+(?:[.,:/-]\d+)*(?:%|px|pt|dp|vp|em|rem|ms|s|kb|mb|gb|tb|hz|khz|fps)?\b", re.IGNORECASE)
WORD_RE = re.compile(r"[A-Za-z][A-Za-z'’-]*")


def _norm_rect(raw: Any) -> Optional[Rect]:
    if not isinstance(raw, dict):
        return None
    if not (("width" in raw or "w" in raw) and ("height" in raw or "h" in raw)):
        return None
    try:
        r = Rect.from_dict(raw)
    except (ValueError, TypeError):
        return None
    return r if r.width > 0 and r.height > 0 else None


def detect_blank_tile(
    image_path: Optional[Path],
    *,
    fixture_state: Optional[str] = None,
    content_regions: Optional[Sequence[Dict[str, Any]]] = None,
    to_px: Optional[Sequence[float]] = None,
    cell_id: str = "",
    min_entropy: float = 0.35,
    min_variance: float = 4.0,
) -> Tuple[List[GraderFinding], Dict[str, Any]]:
    """Detect blank/dead content regions when `fixture_state == 'populated'`."""
    state = str(fixture_state or "").strip().lower()
    if state != "populated":
        return [], {"status": "SKIPPED", "reason": f"fixtureState={state or 'unspecified'}", "regionsChecked": 0}
    if image_path is None or not image_path.is_file():
        return [], {"status": "UNMEASURED", "reason": "IMAGE_MISSING", "regionsChecked": 0}
    if Image is None or ImageStat is None:
        return [], {"status": "UNMEASURED", "reason": "IMAGE_DECODER_MISSING", "regionsChecked": 0}

    a, b, c, d, tx, ty = (
        tuple(float(v) for v in to_px[:6])
        if to_px and len(to_px) >= 6
        else (1.0, 0.0, 0.0, 1.0, 0.0, 0.0)
    )

    findings: List[GraderFinding] = []
    region_metrics: List[Dict[str, Any]] = []

    with Image.open(image_path) as img:
        gray = img.convert("L")
        w, h = gray.size
        boxes: List[Tuple[str, Tuple[int, int, int, int]]] = []
        if content_regions:
            for idx, item in enumerate(content_regions):
                if not isinstance(item, dict):
                    continue
                rect = _norm_rect(item.get("rect") or item.get("bounds") or item)
                if rect is None:
                    continue
                corners = [
                    (a * rect.x + c * rect.y + tx, b * rect.x + d * rect.y + ty),
                    (a * rect.right + c * rect.y + tx, b * rect.right + d * rect.y + ty),
                    (a * rect.x + c * rect.bottom + tx, b * rect.x + d * rect.bottom + ty),
                    (a * rect.right + c * rect.bottom + tx, b * rect.right + d * rect.bottom + ty),
                ]
                x0 = max(0, math.floor(min(p[0] for p in corners)))
                y0 = max(0, math.floor(min(p[1] for p in corners)))
                x1 = min(w, math.ceil(max(p[0] for p in corners)))
                y1 = min(h, math.ceil(max(p[1] for p in corners)))
                if x1 > x0 and y1 > y0:
                    boxes.append((str(item.get("id") or item.get("elementId") or f"content-{idx}"), (x0, y0, x1, y1)))
        if not boxes:
            # Default center content region (middle 60% x 60%)
            x0, x1 = int(w * 0.2), max(int(w * 0.2) + 1, int(w * 0.8))
            y0, y1 = int(h * 0.2), max(int(h * 0.2) + 1, int(h * 0.8))
            boxes.append(("main-content-center", (x0, y0, min(w, x1), min(h, y1))))

        for region_id, box in boxes:
            crop = gray.crop(box)
            entropy = float(crop.entropy())
            variance = float(ImageStat.Stat(crop).var[0])
            blank = entropy < min_entropy and variance < min_variance
            region_metrics.append({
                "regionId": region_id,
                "boxPx": list(box),
                "entropy": round(entropy, 4),
                "variance": round(variance, 4),
                "blank": blank,
            })
            if blank:
                findings.append(GraderFinding(
                    layer=2,
                    code="VIS-BLANK-TILE",
                    severity="FAIL",
                    cell_id=cell_id,
                    element_id=region_id,
                    message=(
                        f"Populated content region {region_id!r} appears blank/dead "
                        f"(entropy={entropy:.3f} < {min_entropy:.2f} and variance={variance:.2f} < {min_variance:.1f})."
                    ),
                    metrics={
                        "entropy": round(entropy, 4),
                        "variance": round(variance, 4),
                        "minEntropy": min_entropy,
                        "minVariance": min_variance,
                        "boxPx": list(box),
                    },
                    confidence="measured",
                ))

    return findings, {
        "status": "FAIL" if findings else "PASS",
        "regionsChecked": len(region_metrics),
        "regions": region_metrics,
    }


def _is_icon_element(item: Dict[str, Any]) -> bool:
    if item.get("visible") is False or item.get("hidden") is True:
        return False
    role = str(item.get("role") or item.get("tag") or "").strip().lower()
    if role in ICON_ROLES:
        return True
    if item.get("isIcon") is True or item.get("isThumbnail") is True:
        return True
    return False


def _node_key(item: Dict[str, Any], fallback: str) -> str:
    return str(
        item.get("ref") or item.get("id") or item.get("element_id")
        or item.get("identifier") or item.get("nativeId") or fallback
    )


def _filter_visible_nodes(
    payload: Dict[str, Any],
    *,
    hidden_ids: Optional[Set[str]] = None,
) -> List[Dict[str, Any]]:
    """Return a flattened list of visible node dicts excluding descendants of hidden containers."""
    hidden = set(hidden_ids or ())
    raw_nodes = payload.get("nodes")
    if raw_nodes is None:
        raw_nodes = payload.get("elements") or []
    if not isinstance(raw_nodes, list):
        return []

    # Build flat visibility map first for parentRef-linked InspectObservation graphs.
    all_items: List[Tuple[Dict[str, Any], str, str]] = []

    def _collect(items: Sequence[Any], parent_id: str, parent_hidden: bool) -> None:
        for idx, item in enumerate(items):
            if not isinstance(item, dict):
                continue
            item_id = _node_key(item, f"{parent_id}/{idx}")
            explicit_parent = str(
                item.get("parentRef") or item.get("parent_ref")
                or item.get("parentId") or item.get("containerId")
                or item.get("rowGroup") or item.get("row_group") or ""
            ).strip()
            resolved_parent = explicit_parent or parent_id
            is_hidden = (
                parent_hidden
                or item.get("visible") is False
                or item.get("hidden") is True
                or item_id in hidden
            )
            all_items.append((item, item_id, resolved_parent if not is_hidden else "__hidden__"))
            if is_hidden:
                hidden.add(item_id)
            children = item.get("children")
            if isinstance(children, list) and children:
                _collect(children, item_id, is_hidden)

    _collect(raw_nodes, "__root__", False)

    by_id: Dict[str, Dict[str, Any]] = {}
    for item, item_id, _ in all_items:
        by_id.setdefault(item_id, item)

    # Propagate hidden status across flat parentRef/containerId/rowGroup links to a fixed point.
    changed = True
    while changed:
        changed = False
        for item, item_id, resolved_parent in all_items:
            if item_id in hidden:
                continue
            parent_ref = str(
                item.get("parentRef") or item.get("parent_ref")
                or item.get("parentId") or item.get("containerId")
                or item.get("rowGroup") or item.get("row_group")
                or resolved_parent or ""
            ).strip()
            parent = by_id.get(parent_ref)
            if parent_ref in hidden or (parent and (parent.get("visible") is False or parent.get("hidden") is True)):
                hidden.add(item_id)
                changed = True

    visible: List[Dict[str, Any]] = []
    for item, item_id, resolved_parent in all_items:
        if item_id in hidden or resolved_parent == "__hidden__":
            continue
        copied = dict(item)
        copied["_faber_id"] = item_id
        copied["_faber_parent"] = resolved_parent
        copied.pop("children", None)
        visible.append(copied)
    return visible


def _icon_kind(item: Dict[str, Any]) -> str:
    role = str(item.get("role") or item.get("tag") or "").strip().lower()
    if item.get("isThumbnail") is True or role == "thumbnail":
        return "thumbnail"
    return "icon"


def _collect_icon_groups(
    payload: Dict[str, Any],
    *,
    hidden_ids: Optional[Set[str]] = None,
) -> Tuple[Dict[str, List[Dict[str, Any]]], List[Dict[str, Any]]]:
    groups: Dict[str, List[Dict[str, Any]]] = {}
    all_icons: List[Dict[str, Any]] = []
    for item in _filter_visible_nodes(payload, hidden_ids=hidden_ids):
        if _is_icon_element(item):
            rect = _norm_rect(item.get("rect") or item.get("frame") or item.get("bounds") or item)
            if rect is not None:
                kind = _icon_kind(item)
                entry = {
                    "id": item["_faber_id"],
                    "kind": kind,
                    "rect": rect,
                    "naturalWidth": item.get("naturalWidth") or item.get("natural_width"),
                    "naturalHeight": item.get("naturalHeight") or item.get("natural_height"),
                }
                # Separate icon vs thumbnail groups so small icons and large previews do not collide.
                groups.setdefault(f"{item['_faber_parent']}:{kind}", []).append(entry)
                all_icons.append(entry)
    return groups, all_icons


def detect_icon_geometry(
    payload: Dict[str, Any],
    *,
    cell_id: str = "",
    max_ratio_spread: float = 1.5,
    max_box_size_spread: float = 0.35,
    hidden_ids: Optional[Set[str]] = None,
) -> Tuple[List[GraderFinding], Dict[str, Any]]:
    """Detect aspect-ratio distortion or mismatched sibling bounding-box sizes across icon/thumbnail elements."""
    groups, all_icons = _collect_icon_groups(payload, hidden_ids=hidden_ids)
    findings: List[GraderFinding] = []
    group_reports: List[Dict[str, Any]] = []
    intrinsic_checked = 0

    # Intrinsic natural-vs-rendered aspect ratio distortion
    for icon in all_icons:
        nw, nh = icon.get("naturalWidth"), icon.get("naturalHeight")
        try:
            if nw is not None and nh is not None and float(nw) > 0 and float(nh) > 0:
                intrinsic_checked += 1
                nat_ratio = float(nw) / float(nh)
                ren_ratio = icon["rect"].width / icon["rect"].height
                distortion = max(nat_ratio / ren_ratio, ren_ratio / nat_ratio)
                if distortion > max_ratio_spread:
                    findings.append(GraderFinding(
                        layer=1,
                        code="VIS-ICON-GEOMETRY",
                        severity="FAIL",
                        cell_id=cell_id,
                        element_id=icon["id"],
                        message=(
                            f"Icon/image {icon['id']!r} aspect ratio distorted {distortion:.2f}x "
                            f"(rendered {ren_ratio:.2f} vs natural {nat_ratio:.2f} > {max_ratio_spread:.2f}x)."
                        ),
                        metrics={
                            "distortion": round(distortion, 3),
                            "renderedRatio": round(ren_ratio, 3),
                            "naturalRatio": round(nat_ratio, 3),
                        },
                        confidence="measured",
                    ))
        except (TypeError, ValueError, ZeroDivisionError):
            continue

    # Sibling consistency within each container/parent group
    for group_key, members in groups.items():
        if len(members) < 2:
            continue
        ratios = [m["rect"].width / m["rect"].height for m in members]
        dims = [max(m["rect"].width, m["rect"].height) for m in members]
        min_ratio = min(ratios)
        max_ratio = max(ratios)
        ratio_spread = (max_ratio / min_ratio) if min_ratio > 0 else float("inf")
        median_dim = statistics.median(dims)
        size_spread = ((max(dims) - min(dims)) / median_dim) if median_dim > 0 else 0.0

        ratio_bad = ratio_spread > max_ratio_spread
        size_bad = size_spread > max_box_size_spread
        group_reports.append({
            "container": group_key,
            "count": len(members),
            "ratioSpread": round(ratio_spread, 3),
            "boxSizeSpread": round(size_spread, 3),
            "failed": ratio_bad or size_bad,
        })
        if ratio_bad or size_bad:
            reasons: List[str] = []
            if ratio_bad:
                reasons.append(f"aspect-ratio spread {ratio_spread:.2f}x > {max_ratio_spread:.2f}x")
            if size_bad:
                reasons.append(f"box-size variance {size_spread * 100:.1f}% > {max_box_size_spread * 100:.1f}%")
            findings.append(GraderFinding(
                layer=1,
                code="VIS-ICON-GEOMETRY",
                severity="FAIL",
                cell_id=cell_id,
                element_id=group_key,
                message=f"Sibling icons in {group_key!r} have inconsistent geometry: {'; '.join(reasons)}.",
                metrics={
                    "container": group_key,
                    "memberIds": [m["id"] for m in members],
                    "ratioSpread": round(ratio_spread, 3),
                    "boxSizeSpread": round(size_spread, 3),
                    "maxRatioSpread": max_ratio_spread,
                    "maxBoxSizeSpread": max_box_size_spread,
                },
                confidence="measured",
            ))

    if findings:
        status = "FAIL"
    elif not all_icons:
        status = "SKIPPED"
    elif not group_reports and intrinsic_checked == 0:
        status = "UNMEASURED"
    else:
        status = "PASS"

    return findings, {
        "status": status,
        "iconsInspected": len(all_icons),
        "intrinsicChecked": intrinsic_checked,
        "groupsChecked": len(group_reports),
        "groups": group_reports,
    }


def detect_floating_sidebar(
    payload: Dict[str, Any],
    *,
    cell_id: str = "",
    min_height: float = 400.0,
    gap_ratio: float = 0.20,
    hidden_ids: Optional[Set[str]] = None,
) -> Tuple[List[GraderFinding], Dict[str, Any]]:
    """Flag tall vertical sidebar/list/pane containers whose children float centered leaving >20% top & bottom gaps."""
    visible = _filter_visible_nodes(payload, hidden_ids=hidden_ids)
    children_by_parent: Dict[str, List[Dict[str, Any]]] = {}
    for node in visible:
        children_by_parent.setdefault(node["_faber_parent"], []).append(node)

    findings: List[GraderFinding] = []
    checked = 0
    for node in visible:
        role = str(node.get("role") or node.get("tag") or "").strip().lower()
        nid = node["_faber_id"]
        is_sidebar_like = (
            role in SIDEBAR_CONTAINER_ROLES
            or "sidebar" in nid.lower()
        )
        if not is_sidebar_like:
            continue
        crect = _norm_rect(node.get("rect") or node.get("frame") or node.get("bounds") or node)
        if crect is None or crect.height < min_height:
            continue
        direct_rects = [
            _norm_rect(ch.get("rect") or ch.get("frame") or ch.get("bounds") or ch)
            for ch in children_by_parent.get(nid, [])
        ]
        bounded = [r for r in direct_rects if r is not None]
        if not bounded:
            continue
        checked += 1
        top_edge = min(r.y for r in bounded)
        bottom_edge = max(r.bottom for r in bounded)
        top_gap = (top_edge - crect.y) / crect.height
        bottom_gap = (crect.bottom - bottom_edge) / crect.height
        if top_gap > gap_ratio and bottom_gap > gap_ratio:
            findings.append(GraderFinding(
                layer=1,
                code="VIS-FLOATING-SIDEBAR",
                severity="FAIL",
                cell_id=cell_id,
                element_id=nid,
                message=(
                    f"Tall container {nid!r} (h={crect.height:.0f}) has floating centered children "
                    f"(topGap={top_gap * 100:.1f}%, bottomGap={bottom_gap * 100:.1f}% > {gap_ratio * 100:.0f}%)."
                ),
                metrics={
                    "containerHeight": round(crect.height, 1),
                    "topGapRatio": round(top_gap, 3),
                    "bottomGapRatio": round(bottom_gap, 3),
                    "childCount": len(bounded),
                },
                confidence="measured",
            ))

    return findings, {
        "status": "FAIL" if findings else ("PASS" if checked else "SKIPPED"),
        "containersChecked": checked,
    }


def _is_empty_state_node(node: Dict[str, Any]) -> bool:
    role = str(node.get("role") or node.get("tag") or "").strip().lower()
    nid = str(node.get("_faber_id") or "").strip()
    if EMPTY_STATE_ID_TOKEN_RE.search(nid):
        return True
    if role in ("contentunavailableview", "empty-state"):
        return True
    combined = " ".join(
        str(node.get(k) or "") for k in ("name", "title", "label", "text", "description")
    ).strip()
    if not combined or NOT_EMPTY_GUARD_RE.search(combined):
        return False
    lowered = combined.lower()
    if "为空" in lowered:
        return True
    return any(kw in lowered for kw in EMPTY_STATE_KEYWORDS)


def detect_duplicate_empty_state(
    payload: Dict[str, Any],
    *,
    cell_id: str = "",
    hidden_ids: Optional[Set[str]] = None,
) -> Tuple[List[GraderFinding], Dict[str, Any]]:
    """Flag two visible sibling panes simultaneously displaying empty-state views side-by-side."""
    visible = _filter_visible_nodes(payload, hidden_ids=hidden_ids)
    by_id = {n["_faber_id"]: n for n in visible}

    def _pane_ancestor(node: Dict[str, Any]) -> str:
        cur = node
        seen: Set[str] = set()
        while cur and cur["_faber_id"] not in seen:
            seen.add(cur["_faber_id"])
            pref = cur["_faber_parent"]
            if pref in ("__root__", "") or pref not in by_id:
                return cur["_faber_id"]
            parent = by_id[pref]
            prole = str(parent.get("role") or parent.get("tag") or "").lower()
            if prole in ("window", "axwindow", "axsplitgroup", "splitview", "application", "body", "document"):
                # Collapse sibling heading/paragraph nodes sitting directly under the window/document
                # unless `cur` is itself a pane/group container.
                crole = str(cur.get("role") or cur.get("tag") or "").lower()
                if crole in ("group", "axgroup", "region", "complementary", "aside", "sidebar", "main", "section", "pane", "axscrollarea"):
                    return cur["_faber_id"]
                return parent["_faber_id"]
            if prole == "main":
                crole = str(cur.get("role") or cur.get("tag") or "").lower()
                if crole in ("group", "axgroup", "region", "section", "pane", "complementary", "aside"):
                    return cur["_faber_id"]
                return parent["_faber_id"]
            cur = parent
        return node["_faber_id"]

    empty_by_pane: Dict[str, List[Dict[str, Any]]] = {}
    for node in visible:
        if _is_empty_state_node(node):
            empty_by_pane.setdefault(_pane_ancestor(node), []).append(node)

    findings: List[GraderFinding] = []
    # Do not collapse distinct sibling panes inside a split view, but ignore panes that are
    # actually ancestor/descendant of one another so nested empty wrappers count once.
    pane_ids = sorted(empty_by_pane.keys())
    effective_panes: List[str] = []
    pane_set = set(pane_ids)
    for pid in pane_ids:
        cur_p = by_id.get(pid, {}).get("_faber_parent", "")
        has_empty_ancestor = False
        visited: Set[str] = {pid}
        while cur_p and cur_p not in visited:
            visited.add(cur_p)
            if cur_p in pane_set:
                has_empty_ancestor = True
                break
            cur_p = by_id.get(cur_p, {}).get("_faber_parent", "")
        if not has_empty_ancestor:
            effective_panes.append(pid)

    if len(effective_panes) >= 2:
        findings.append(GraderFinding(
            layer=1,
            code="VIS-DUPLICATE-EMPTY-STATE",
            severity="FAIL",
            cell_id=cell_id,
            element_id=",".join(effective_panes[:2]),
            message=(
                f"Duplicate empty-state views rendered simultaneously across {len(effective_panes)} panes: "
                f"{', '.join(effective_panes[:4])}."
            ),
            metrics={"paneIds": effective_panes, "count": len(effective_panes)},
            confidence="measured",
        ))

    return findings, {
        "status": "FAIL" if findings else ("PASS" if visible else "SKIPPED"),
        "emptyPaneCount": len(effective_panes),
        "emptyPaneIds": effective_panes,
    }


_VOLATILE_ACTION_ID_RE = re.compile(r"^(?:dom[-_]?\d+|@?(?:e|ref|ax)[-_]?\d+|__root__.*)$", re.IGNORECASE)


def _explicit_stable_action_id(node: Dict[str, Any]) -> Optional[str]:
    for key in ("element_id", "nativeId", "accessibilityIdentifier", "testId", "dataTestId", "identifier", "id"):
        raw = node.get(key)
        if not isinstance(raw, str):
            continue
        cleaned = raw.strip()
        if not cleaned or "/" in cleaned or _VOLATILE_ACTION_ID_RE.fullmatch(cleaned):
            continue
        return cleaned
    return None


def _collect_dismiss_actions(
    payload: Dict[str, Any],
    viewport_width: float,
    *,
    hidden_ids: Optional[Set[str]] = None,
) -> Tuple[Dict[str, Tuple[str, str, float]], Dict[str, List[Tuple[str, float]]]]:
    by_id: Dict[str, Tuple[str, str, float]] = {}
    by_label: Dict[str, List[Tuple[str, float]]] = {}
    if viewport_width <= 0:
        return by_id, by_label
    for node in _filter_visible_nodes(payload, hidden_ids=hidden_ids):
        role = str(node.get("role") or node.get("tag") or "").strip().lower()
        if role not in ("button", "axbutton", "link", "axlink"):
            continue
        label = str(
            node.get("name") or node.get("ariaLabel") or node.get("accessibilityLabel")
            or node.get("title") or node.get("label") or node.get("text") or ""
        ).strip().lower()
        if label not in DISMISS_PRIMARY_LABELS:
            continue
        rect = _norm_rect(node.get("rect") or node.get("frame") or node.get("bounds") or node)
        if rect is None:
            continue
        norm_x = rect.mid_x / viewport_width
        stable_id = _explicit_stable_action_id(node)
        if stable_id is not None:
            by_id[stable_id] = (stable_id, label, norm_x)
        by_label.setdefault(label, []).append((stable_id or node["_faber_id"], norm_x))
    return by_id, by_label


def detect_jumping_action(
    empty_payload: Dict[str, Any],
    populated_payload: Dict[str, Any],
    *,
    cell_id: str = "",
    left_threshold: float = 0.35,
    right_threshold: float = 0.65,
    empty_hidden_ids: Optional[Set[str]] = None,
    populated_hidden_ids: Optional[Set[str]] = None,
) -> Tuple[List[GraderFinding], Dict[str, Any]]:
    """Flag dismiss/primary action buttons teleporting between opposite horizontal regions (empty vs populated)."""
    def _vp_width(doc: Dict[str, Any]) -> float:
        vp = doc.get("viewport") or (doc.get("frame") or {}).get("viewport")
        if isinstance(vp, dict):
            return float(vp.get("width", vp.get("w", 0.0)) or 0.0)
        return 0.0

    empty_w = _vp_width(empty_payload)
    pop_w = _vp_width(populated_payload)
    if empty_w <= 0 or pop_w <= 0:
        return [], {"status": "UNMEASURED", "reason": "VIEWPORT_MISSING", "actionsChecked": 0}

    empty_by_id, empty_by_label = _collect_dismiss_actions(empty_payload, empty_w, hidden_ids=empty_hidden_ids)
    pop_by_id, pop_by_label = _collect_dismiss_actions(populated_payload, pop_w, hidden_ids=populated_hidden_ids)

    pairs: List[Tuple[str, str, float, str, float]] = []
    paired_labels: Set[str] = set()
    # Pair by stable element ID first
    for eid in sorted(set(empty_by_id) & set(pop_by_id)):
        _, label, ex = empty_by_id[eid]
        _, _, px = pop_by_id[eid]
        pairs.append((label, eid, ex, eid, px))
        paired_labels.add(label)

    # Fall back to label ONLY when unique in both states
    for label in sorted((set(empty_by_label) & set(pop_by_label)) - paired_labels):
        if len(empty_by_label[label]) == 1 and len(pop_by_label[label]) == 1:
            e_id, ex = empty_by_label[label][0]
            p_id, px = pop_by_label[label][0]
            pairs.append((label, e_id, ex, p_id, px))

    findings: List[GraderFinding] = []
    for label, empty_id, ex, pop_id, px in pairs:
        jumped = (ex < left_threshold and px > right_threshold) or (ex > right_threshold and px < left_threshold)
        if jumped:
            findings.append(GraderFinding(
                layer=1,
                code="VIS-JUMPING-ACTION",
                severity="FAIL",
                cell_id=cell_id,
                element_id=pop_id or empty_id,
                message=(
                    f"Primary/dismiss action {label!r} jumped horizontally between empty (x={ex:.2f}) "
                    f"and populated (x={px:.2f}) states."
                ),
                metrics={
                    "label": label,
                    "emptyNormX": round(ex, 3),
                    "populatedNormX": round(px, 3),
                    "emptyElementId": empty_id,
                    "populatedElementId": pop_id,
                },
                confidence="measured",
            ))

    return findings, {
        "status": "FAIL" if findings else ("PASS" if pairs else "SKIPPED"),
        "actionsChecked": len(pairs),
    }


def _collect_visible_labels(
    payload: Dict[str, Any],
    semantic_tree: Optional[Dict[str, Any]] = None,
    *,
    hidden_ids: Optional[Set[str]] = None,
) -> List[Tuple[str, str]]:
    labels: List[Tuple[str, str]] = []
    seen: Set[Tuple[str, str]] = set()

    def _add(elem_id: str, text: Any) -> None:
        cleaned = str(text or "").strip()
        if not cleaned:
            return
        key = (elem_id, cleaned)
        if key not in seen:
            seen.add(key)
            labels.append(key)

    for item in _filter_visible_nodes(payload, hidden_ids=hidden_ids):
        role = str(item.get("role") or item.get("tag") or "").strip().lower()
        elem_id = item["_faber_id"]
        if role in LABEL_ROLES or not role:
            for field in ("name", "ariaLabel", "aria_label", "accessibilityLabel", "title", "label", "text"):
                val = item.get(field)
                if isinstance(val, str) and val.strip():
                    _add(elem_id, val)

    def _walk_tree(items: Sequence[Any], prefix: str) -> None:
        for idx, item in enumerate(items):
            if not isinstance(item, dict):
                continue
            role = str(item.get("role") or "").strip().lower()
            elem_id = str(item.get("id") or f"{prefix}[{idx}]/{role}")
            if role in LABEL_ROLES or not role:
                val = item.get("name")
                if isinstance(val, str) and val.strip():
                    _add(elem_id, val)
            children = item.get("children")
            if isinstance(children, list):
                _walk_tree(children, elem_id)

    if isinstance(semantic_tree, dict):
        _walk_tree(semantic_tree.get("children") or [], "tree")

    return labels


def _is_untranslated_english_ui(text: str, allowlist: Set[str]) -> bool:
    if not text:
        return False
    stripped = URL_RE.sub(" ", text)
    stripped = FILE_EXT_RE.sub(" ", stripped)
    stripped = CODE_TOKEN_RE.sub(" ", stripped)
    stripped = NUMBER_UNIT_RE.sub(" ", stripped)

    words = WORD_RE.findall(stripped)
    if not words:
        return False

    non_allowed = [w for w in words if w.lower() not in allowlist and not (len(w) <= 2 and w.isupper())]
    if not non_allowed:
        return False

    lower_words = [w.lower() for w in non_allowed]
    has_cjk = bool(CJK_RE.search(text))

    # Single-word common English UI labels (caught even inside mixed strings like "Save 保存").
    if any(w in COMMON_ENGLISH_UI_WORDS for w in lower_words):
        return True

    if has_cjk:
        return False

    # Pure non-CJK multi-word phrase (>= 2 alphabetic words of length >= 2):
    # avoid flagging Title-Case proper nouns (e.g. "John Smith", "San Francisco") when no UI word matches.
    substantive = [w for w in non_allowed if len(w) >= 2]
    if len(substantive) >= 2:
        all_title_case = all(w[0].isupper() and w[1:].islower() for w in substantive)
        if all_title_case and len(substantive) <= 3:
            return False
        return True

    return False


def detect_untranslated_zh(
    payload: Dict[str, Any],
    *,
    locale: Optional[str] = None,
    semantic_tree: Optional[Dict[str, Any]] = None,
    cell_id: str = "",
    allowlist: Optional[Sequence[str]] = None,
    hidden_ids: Optional[Set[str]] = None,
) -> Tuple[List[GraderFinding], Dict[str, Any]]:
    """Flag raw untranslated English UI strings when captured under `zh*` locale."""
    effective_locale = str(locale or payload.get("locale") or payload.get("lang") or "").strip()
    if not effective_locale.lower().startswith("zh"):
        return [], {"status": "SKIPPED", "reason": f"locale={effective_locale or 'unspecified'}", "labelsChecked": 0}

    allowed = set(DEFAULT_BRAND_ALLOWLIST)
    if allowlist:
        allowed.update(w.strip().lower() for w in allowlist if isinstance(w, str) and w.strip())
    extra = payload.get("i18nAllowlist")
    if isinstance(extra, list):
        allowed.update(w.strip().lower() for w in extra if isinstance(w, str) and w.strip())

    labels = _collect_visible_labels(payload, semantic_tree=semantic_tree, hidden_ids=hidden_ids)
    findings: List[GraderFinding] = []
    flagged_texts: Set[str] = set()

    for elem_id, text in labels:
        if text in flagged_texts:
            continue
        if _is_untranslated_english_ui(text, allowed):
            flagged_texts.add(text)
            findings.append(GraderFinding(
                layer=2,
                code="I18N-UNTRANSLATED-ZH",
                severity="FAIL",
                cell_id=cell_id,
                element_id=elem_id,
                message=(
                    f"Untranslated English UI string {text!r} visible under locale {effective_locale!r}."
                ),
                metrics={"locale": effective_locale, "text": text},
                confidence="measured",
            ))

    return findings, {
        "status": "FAIL" if findings else "PASS",
        "locale": effective_locale,
        "labelsChecked": len(labels),
        "untranslatedCount": len(findings),
    }


def run_live_visual_detectors(
    payload: Dict[str, Any],
    *,
    image_path: Optional[Path] = None,
    semantic_tree: Optional[Dict[str, Any]] = None,
    to_px: Optional[Sequence[float]] = None,
    cell_id: str = "",
    locale: Optional[str] = None,
    fixture_state: Optional[str] = None,
    hidden_ids: Optional[Set[str]] = None,
) -> Tuple[List[GraderFinding], Dict[str, Any]]:
    """Run VIS-BLANK-TILE, VIS-ICON-GEOMETRY, I18N-UNTRANSLATED-ZH, VIS-FLOATING-SIDEBAR, and VIS-DUPLICATE-EMPTY-STATE."""
    frame = payload.get("frame") if isinstance(payload.get("frame"), dict) else {}
    resolved_fixture = fixture_state or payload.get("fixtureState") or payload.get("fixture") or frame.get("fixtureState") or frame.get("fixture")
    resolved_locale = locale or payload.get("locale") or payload.get("lang") or frame.get("locale") or frame.get("lang")
    content_regions = payload.get("contentRegions") or frame.get("contentRegions")
    if content_regions is None and isinstance(payload.get("contentRegion"), dict):
        content_regions = [payload["contentRegion"]]

    blank_findings, blank_meta = detect_blank_tile(
        image_path,
        fixture_state=str(resolved_fixture) if resolved_fixture is not None else None,
        content_regions=content_regions if isinstance(content_regions, list) else None,
        to_px=to_px,
        cell_id=cell_id,
    )
    icon_findings, icon_meta = detect_icon_geometry(payload, cell_id=cell_id, hidden_ids=hidden_ids)
    i18n_findings, i18n_meta = detect_untranslated_zh(
        payload,
        locale=str(resolved_locale) if resolved_locale is not None else None,
        semantic_tree=semantic_tree,
        cell_id=cell_id,
        hidden_ids=hidden_ids,
    )
    sidebar_findings, sidebar_meta = detect_floating_sidebar(payload, cell_id=cell_id, hidden_ids=hidden_ids)
    dup_empty_findings, dup_empty_meta = detect_duplicate_empty_state(payload, cell_id=cell_id, hidden_ids=hidden_ids)

    return (
        blank_findings + icon_findings + i18n_findings + sidebar_findings + dup_empty_findings,
        {
            "blankTile": blank_meta,
            "iconGeometry": icon_meta,
            "i18nZh": i18n_meta,
            "floatingSidebar": sidebar_meta,
            "duplicateEmptyState": dup_empty_meta,
        },
    )
