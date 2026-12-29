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
    "button", "axbutton", "link", "axlink", "heading", "axheading",
    "menuitem", "axmenuitem", "tab", "axtab", "text", "statictext",
    "axstatictext", "label", "title", "toolbar", "navigation", "nav",
    "status", "alert", "option", "checkbox", "axcheckbox", "radio",
    "axradiobutton", "switch", "paragraph", "listitem",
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
    "ip", "ipv4", "ipv6", "pdf", "csv", "xml", "wasm", "js", "ts", "tsx", "jsx",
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


def _collect_icon_groups(payload: Dict[str, Any]) -> Tuple[Dict[str, List[Dict[str, Any]]], List[Dict[str, Any]]]:
    groups: Dict[str, List[Dict[str, Any]]] = {}
    all_icons: List[Dict[str, Any]] = []

    def _walk(items: Sequence[Any], parent_key: str) -> None:
        for idx, item in enumerate(items):
            if not isinstance(item, dict):
                continue
            item_id = str(item.get("ref") or item.get("id") or item.get("element_id") or item.get("identifier") or f"{parent_key}/{idx}")
            explicit_parent = str(item.get("parentRef") or item.get("parent_ref") or item.get("parentId") or item.get("containerId") or item.get("rowGroup") or item.get("row_group") or "").strip()
            group_key = explicit_parent or parent_key
            if _is_icon_element(item):
                rect = _norm_rect(item.get("rect") or item.get("frame") or item.get("bounds") or item)
                if rect is not None:
                    entry = {
                        "id": item_id,
                        "rect": rect,
                        "naturalWidth": item.get("naturalWidth") or item.get("natural_width"),
                        "naturalHeight": item.get("naturalHeight") or item.get("natural_height"),
                    }
                    groups.setdefault(group_key, []).append(entry)
                    all_icons.append(entry)
            children = item.get("children")
            if isinstance(children, list) and children:
                _walk(children, item_id)

    raw_nodes = payload.get("nodes")
    if raw_nodes is None:
        raw_nodes = payload.get("elements") or []
    if isinstance(raw_nodes, list):
        _walk(raw_nodes, "__root__")
    return groups, all_icons


def detect_icon_geometry(
    payload: Dict[str, Any],
    *,
    cell_id: str = "",
    max_ratio_spread: float = 1.5,
    max_box_size_spread: float = 0.35,
) -> Tuple[List[GraderFinding], Dict[str, Any]]:
    """Detect aspect-ratio distortion or mismatched sibling bounding-box sizes across icon/thumbnail elements."""
    groups, all_icons = _collect_icon_groups(payload)
    findings: List[GraderFinding] = []
    group_reports: List[Dict[str, Any]] = []

    # Intrinsic natural-vs-rendered aspect ratio distortion
    for icon in all_icons:
        nw, nh = icon.get("naturalWidth"), icon.get("naturalHeight")
        try:
            if nw is not None and nh is not None and float(nw) > 0 and float(nh) > 0:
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

    return findings, {
        "status": "FAIL" if findings else ("PASS" if all_icons else "SKIPPED"),
        "iconsInspected": len(all_icons),
        "groupsChecked": len(group_reports),
        "groups": group_reports,
    }


def _collect_visible_labels(payload: Dict[str, Any], semantic_tree: Optional[Dict[str, Any]] = None) -> List[Tuple[str, str]]:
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

    def _walk_raw(items: Sequence[Any], prefix: str) -> None:
        for idx, item in enumerate(items):
            if not isinstance(item, dict):
                continue
            if item.get("visible") is False or item.get("hidden") is True:
                continue
            role = str(item.get("role") or item.get("tag") or "").strip().lower()
            elem_id = str(item.get("ref") or item.get("id") or item.get("identifier") or item.get("element_id") or f"{prefix}[{idx}]/{role}")
            if role in LABEL_ROLES or not role:
                for field in ("name", "ariaLabel", "aria_label", "accessibilityLabel", "title", "label", "text"):
                    val = item.get(field)
                    if isinstance(val, str) and val.strip():
                        _add(elem_id, val)
            children = item.get("children")
            if isinstance(children, list):
                _walk_raw(children, elem_id)

    raw_nodes = payload.get("nodes")
    if raw_nodes is None:
        raw_nodes = payload.get("elements") or []
    if isinstance(raw_nodes, list):
        _walk_raw(raw_nodes, "node")

    if isinstance(semantic_tree, dict):
        _walk_raw(semantic_tree.get("children") or [], "tree")

    return labels


def _is_untranslated_english_ui(text: str, allowlist: Set[str]) -> bool:
    if not text or CJK_RE.search(text):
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
    # Single-word common English UI labels (e.g. "Settings", "Save", "Cancel", "Play")
    if any(w in COMMON_ENGLISH_UI_WORDS for w in lower_words):
        return True

    # Multi-word English UI phrase (>= 2 alphabetic words of length >= 2)
    substantive = [w for w in non_allowed if len(w) >= 2]
    if len(substantive) >= 2:
        return True

    return False


def detect_untranslated_zh(
    payload: Dict[str, Any],
    *,
    locale: Optional[str] = None,
    semantic_tree: Optional[Dict[str, Any]] = None,
    cell_id: str = "",
    allowlist: Optional[Sequence[str]] = None,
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

    labels = _collect_visible_labels(payload, semantic_tree=semantic_tree)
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
) -> Tuple[List[GraderFinding], Dict[str, Any]]:
    """Run VIS-BLANK-TILE, VIS-ICON-GEOMETRY, and I18N-UNTRANSLATED-ZH deterministically."""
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
    icon_findings, icon_meta = detect_icon_geometry(payload, cell_id=cell_id)
    i18n_findings, i18n_meta = detect_untranslated_zh(
        payload,
        locale=str(resolved_locale) if resolved_locale is not None else None,
        semantic_tree=semantic_tree,
        cell_id=cell_id,
    )

    return (
        blank_findings + icon_findings + i18n_findings,
        {
            "blankTile": blank_meta,
            "iconGeometry": icon_meta,
            "i18nZh": i18n_meta,
        },
    )
