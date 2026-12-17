#!/usr/bin/env python3
"""Faber Tier 2 measured evidence grader (`conformance/grader.py`).

Three-layer deterministic grading for real-app visual & structural EvidenceBundles
and live `faber inspect` observation payloads:
- Layer 1: Structural & geometry checks (`midY <= 1pt` row alignment, `layout.clip`,
  `layout.cjk-truncation`, `layout.cjk-leading`, platform hit targets, `a11y.name.missing`)
- Layer 2: WCAG 2.2 AA contrast (`contrast.wcag-aa.text|ui`), APCA `Lc` (`contrast.apca.text|ui`),
  flattened pixel background sampling (`contrast.unverifiable` on noisy photos), and non-blank entropy
- Layer 3: Same-OS perceptual dHash baseline diff

Canonical verdict enum: `PASS | FAIL | SKIPPED | INFRA_ERROR | REVIEW_REQUIRED`.
"""

from __future__ import annotations

import argparse
import json
import math
import re
import statistics
import sys
from dataclasses import asdict, dataclass, field
from enum import Enum
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional, Sequence, Tuple

try:
    from PIL import Image
except ImportError:  # pragma: no cover - Pillow is optional fallback
    Image = None  # type: ignore[assignment]

EXIT_PASS = 0
EXIT_FAIL = 1
EXIT_USAGE = 2
EXIT_INFRA = 3

CJK_RE = re.compile(r"[\u4e00-\u9fff\u3040-\u30ff\uac00-\ud7af]")
HEX_COLOR_RE = re.compile(r"^#?([0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$")
RGB_FUNC_RE = re.compile(
    r"rgba?\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})(?:\s*,\s*([\d.]+))?\s*\)",
    re.IGNORECASE,
)

INTERACTIVE_ROLES = frozenset({
    "button",
    "link",
    "a",
    "menuitem",
    "menuitemcheckbox",
    "menuitemradio",
    "tab",
    "checkbox",
    "radio",
    "switch",
    "combobox",
    "slider",
    "spinbutton",
    "textbox",
    "searchbox",
    "input",
    "select",
    "textarea",
    "option",
    "axbutton",
    "axlink",
    "axcheckbox",
    "axradiobutton",
    "axtextfield",
    "gtkbutton",
    "gtktogglebutton",
    "splitbutton",
    "push button",
})


class Verdict(str, Enum):
    PASS = "PASS"
    FAIL = "FAIL"
    SKIPPED = "SKIPPED"
    INFRA_ERROR = "INFRA_ERROR"
    REVIEW_REQUIRED = "REVIEW_REQUIRED"


@dataclass(frozen=True)
class GraderFinding:
    layer: int
    code: str
    severity: str  # "FAIL" | "REVIEW_REQUIRED" | "INFO"
    message: str
    cell_id: str = ""
    element_id: str = ""
    metrics: Dict[str, Any] = field(default_factory=dict)
    confidence: str = "measured"
    legacy_alias: Optional[str] = None

    def to_dict(self) -> Dict[str, Any]:
        payload = asdict(self)
        if payload.get("legacy_alias") is None:
            payload.pop("legacy_alias", None)
        return payload


@dataclass(frozen=True)
class Rect:
    x: float
    y: float
    width: float
    height: float

    @property
    def right(self) -> float:
        return self.x + self.width

    @property
    def bottom(self) -> float:
        return self.y + self.height

    @property
    def mid_x(self) -> float:
        return self.x + self.width / 2.0

    @property
    def mid_y(self) -> float:
        return self.y + self.height / 2.0

    @classmethod
    def from_dict(cls, data: Dict[str, Any]) -> "Rect":
        rect = cls(
            x=float(data.get("x", 0.0)),
            y=float(data.get("y", 0.0)),
            width=float(data.get("width", data.get("w", 0.0))),
            height=float(data.get("height", data.get("h", 0.0))),
        )
        if (rect.width < 0 or rect.height < 0 or
                not all(math.isfinite(v) for v in (rect.x, rect.y, rect.right, rect.bottom))):
            raise ValueError("Non-finite geometry or negative size")
        return rect


@dataclass
class GeometryNode:
    element_id: str
    role: str
    rect: Rect
    text: str = ""
    full_text: Optional[str] = None
    row_group: Optional[str] = None
    container: Optional[Rect] = None
    scroll_width: Optional[float] = None
    client_width: Optional[float] = None
    scroll_height: Optional[float] = None
    client_height: Optional[float] = None
    truncated: bool = False
    visible: bool = True
    font_size_pt: Optional[float] = None
    line_height_pt: Optional[float] = None
    fg_color: Optional[str] = None
    bg_color: Optional[str] = None
    is_large_text: bool = False
    is_ui_component: bool = False
    name: Optional[str] = None
    hit_rect: Optional[Rect] = None
    enabled: bool = True
    interactive: Optional[bool] = None
    is_inline: bool = False
    a11y_checked: bool = False
    parent_ref: Optional[str] = None
    widget_type: str = ""
    scrolls_x: bool = False
    scrolls_y: bool = False
    clips_y: bool = False
    decorative: bool = False
    allows_overlap: bool = False
    ignores_safe_area: bool = False
    custom_min_height: bool = False
    adwaita_default_height: Optional[float] = None
    allocated_height: Optional[float] = None
    has_bounds: bool = True

    @property
    def actionable(self) -> bool:
        return self.interactive if self.interactive is not None else self.role.lower() in INTERACTIVE_ROLES

    @classmethod
    def from_dict(
        cls,
        data: Dict[str, Any],
        *,
        a11y_checked: bool = False,
        inherited_container: Optional[Rect] = None,
    ) -> "GeometryNode":
        rect_data = next((data[k] for k in ("rect", "frame", "bounds") if data.get(k) is not None), data)
        hit_data = data.get("hit", data.get("hitRect"))
        container_data = data.get("container", data.get("parentRect"))
        for box in (rect_data if rect_data is not data else None, hit_data, container_data):
            if box is not None and (not isinstance(box, dict) or
                                    not ("width" in box or "w" in box) or not ("height" in box or "h" in box)):
                raise ValueError("Expected width and height for the supplied rectangle")
        resolved_container = (
            Rect.from_dict(container_data) if isinstance(container_data, dict) else inherited_container
        )

        raw_text = str(data.get("text") or data.get("title") or data.get("label") or "")
        has_explicit_name = any(
            k in data for k in ("name", "ariaLabel", "aria_label", "accessibilityLabel", "alt")
        )
        resolved_name: Optional[str] = None
        if has_explicit_name or a11y_checked:
            resolved_name = str(
                data.get("name")
                or data.get("ariaLabel")
                or data.get("aria_label")
                or data.get("accessibilityLabel")
                or data.get("alt")
                or data.get("title")
                or data.get("label")
                or data.get("text")
                or ""
            ).strip()

        if data.get("name") is not None:
            # An explicit empty AX name is evidence. Never substitute visual copy.
            resolved_name = str(data["name"]).strip()
        raw_interactive = data.get("interactive")
        font_size = _opt_float(data.get("fontSizePt", data.get("font_size_pt")))
        bold = data.get("bold") or (_opt_float(data.get("fontWeight")) or 0) >= 700
        large_text = font_size is not None and font_size >= (14 if bold else 18)
        overflow_x = data.get("overflowX", data.get("overflow"))
        overflow_y = data.get("overflowY", data.get("overflow"))
        active_style = data.get("activeStyle") or {}
        if not isinstance(active_style, dict):
            active_style = {}
        interactive_flag: Optional[bool] = bool(raw_interactive) if raw_interactive is not None else None

        return cls(
            element_id=str(
                data.get("ref")
                or data.get("id")
                or data.get("element_id")
                or data.get("identifier")
                or data.get("nativeId")
                or "unknown"
            ),
            role=str(data.get("role") or data.get("tag") or "element"),
            rect=Rect.from_dict(rect_data),
            text=raw_text,
            full_text=str(data.get("fullText") or data.get("full_text") or "") or None,
            row_group=str(data.get("rowGroup") or data.get("row_group") or "").strip() or None,
            container=resolved_container,
            scroll_width=_opt_float(data.get("scrollWidth", data.get("scroll_width"))),
            client_width=_opt_float(data.get("clientWidth", data.get("client_width"))),
            scroll_height=_opt_float(data.get("scrollHeight", data.get("scroll_height"))),
            client_height=_opt_float(data.get("clientHeight", data.get("client_height"))),
            truncated=bool(data.get("truncated", False)),
            visible=bool(data.get("visible", True)) and not data.get("hidden", False),
            font_size_pt=font_size,
            line_height_pt=_opt_float(data.get("lineHeightPt", data.get("line_height_pt"))),
            fg_color=active_style.get("fgColor") or data.get("fgColor") or data.get("fg_color") or data.get("color") or data.get("foregroundColor"),
            bg_color=active_style.get("bgColor") or data.get("bgColor") or data.get("bg_color") or data.get("backgroundColor") or data.get("background"),
            is_large_text=bool(data.get("isLargeText", data.get("is_large_text", large_text))),
            is_ui_component=bool(data.get("isUIComponent", data.get("is_ui_component", False))),
            name=resolved_name,
            hit_rect=Rect.from_dict(hit_data) if isinstance(hit_data, dict) else None,
            enabled=bool(data.get("enabled", True)),
            interactive=interactive_flag,
            is_inline=bool(data.get("isInline", data.get("inline", False))),
            a11y_checked=a11y_checked or has_explicit_name,
            parent_ref=str(data.get("parentRef") or data.get("parent_ref") or data.get("parentId") or "") or None,
            widget_type=str(data.get("widgetType") or data.get("widgetClass") or data.get("role") or "").lower(),
            scrolls_x=bool(data.get("scrollable")) or overflow_x in ("auto", "scroll"),
            scrolls_y=bool(data.get("scrollable")) or overflow_y in ("auto", "scroll"),
            clips_y=overflow_y in ("hidden", "clip"),
            decorative=data.get("alt") == "" or data.get("decorative") is True or
                str(data.get("ariaHidden", data.get("aria-hidden", ""))).lower() == "true",
            allows_overlap=bool(data.get("allowsOverlap") or data.get("layered")),
            ignores_safe_area=bool(data.get("ignoresSafeArea")),
            custom_min_height=(data.get("customMinHeight") is not None and data.get("customMinHeight") is not False)
                or data.get("cssMinHeight") is not None,
            adwaita_default_height=_opt_float(data.get("adwaitaDefaultHeight", data.get("adwaitaDefaultHeightPx"))),
            allocated_height=_opt_float(data.get("allocatedHeight", data.get("allocatedHeightPx"))),
            has_bounds=("width" in rect_data or "w" in rect_data) and ("height" in rect_data or "h" in rect_data),
        )


def _opt_float(val: Any) -> Optional[float]:
    if val is None:
        return None
    try:
        number = float(val)
        return number if math.isfinite(number) else None
    except (TypeError, ValueError):
        return None


def extract_geometry_from_inspect(
    payload: Dict[str, Any],
) -> Tuple[List[GeometryNode], Optional[Rect], Dict[str, Any]]:
    """Extract GeometryNodes, viewport, and metadata from a `faber inspect` or `domBounds` payload."""
    platform = str(payload.get("platform") or payload.get("os") or "web")
    frame_obj = payload.get("frame") if isinstance(payload.get("frame"), dict) else {}

    viewport: Optional[Rect] = None
    vp_data = payload.get("viewport") or frame_obj.get("viewport")
    if isinstance(vp_data, dict):
        viewport = Rect.from_dict(vp_data)
    elif frame_obj.get("logicalWidth") and frame_obj.get("logicalHeight"):
        viewport = Rect(0.0, 0.0, float(frame_obj["logicalWidth"]), float(frame_obj["logicalHeight"]))

    to_px = payload.get("toPx", frame_obj.get("toPx", [1.0, 0.0, 0.0, 1.0, 0.0, 0.0]))
    raw_nodes = payload.get("nodes")
    if raw_nodes is None:
        raw_nodes = payload.get("elements") or []

    nodes: List[GeometryNode] = []

    def _walk(items: Sequence[Any], parent: Optional[GeometryNode]) -> None:
        for item in items:
            if not isinstance(item, dict) or not any(k in item for k in ("role", "tag", "bounds", "frame", "rect", "width", "w")):
                raise ValueError("Invalid accessibility node")
            node = GeometryNode.from_dict(item, a11y_checked=True)
            if node.allocated_height is not None and node.allocated_height < 0:
                raise ValueError("Negative button allocation")
            if node.element_id == "unknown":
                node.element_id = f"node-{len(nodes) + 1}"
            if parent is not None:
                node.parent_ref = parent.element_id
            if node.adwaita_default_height is None:
                node.adwaita_default_height = _opt_float(payload.get("adwaitaDefaultHeightPx"))
            nodes.append(node)
            children = item.get("children")
            if isinstance(children, list) and children:
                _walk(children, node)

    if not isinstance(raw_nodes, list):
        raise ValueError("Expected a list of geometry nodes")
    _walk(raw_nodes, None)

    # Swift InspectObservation is a flat ref graph. Legacy DOM probes may
    # nest children. Resolve both before grading, independent of input order.
    by_id = {node.element_id: node for node in nodes}
    for node in nodes:
        parent = by_id.get(node.parent_ref)
        if parent and parent.has_bounds and parent.rect.width > 0 and parent.rect.height > 0 and node.container is None:
            node.container = parent.rect
        seen = {node.element_id}
        while parent and parent.element_id not in seen:
            seen.add(parent.element_id)
            # AT-SPI applications and grouping nodes can have no component
            # extents. Their visible children remain independently measurable.
            if not parent.visible and (not parent.has_bounds or (parent.rect.width > 0 and parent.rect.height > 0)):
                node.visible = False
                break
            parent = by_id.get(parent.parent_ref)

    meta = {
        "platform": platform,
        "consistency": payload.get("consistency", frame_obj.get("consistency")),
        "settle": payload.get("settle", frame_obj.get("settle")),
        "settled": payload.get("settled", frame_obj.get("settled")),
        "status": payload.get("status"),
        "toPx": to_px,
    }
    return nodes, viewport, meta


# ---------------------------------------------------------------------------
# Color parsing, WCAG 2.2 AA, APCA Lc & Flattened Pixel Background Sampling
# ---------------------------------------------------------------------------


def _opacity(color: Optional[str]) -> float:
    if not color or color.strip().lower() in ("transparent", "none"):
        return 0.0
    match = RGB_FUNC_RE.fullmatch(color.strip())
    if match and match[4] is not None:
        return max(0.0, min(1.0, float(match[4])))
    match = HEX_COLOR_RE.fullmatch(color.strip())
    if match and len(match[1]) == 8:
        return int(match[1][6:], 16) / 255.0
    return 1.0


def is_transparent_color(color: Optional[str]) -> bool:
    return _opacity(color) <= 0.01


def parse_color_rgb(color: str) -> Tuple[int, int, int]:
    """Parse `#RGB`, `#RRGGBB`, `#RRGGBBAA`, or `rgb(r, g, b)` into `(r, g, b)` 0..255."""
    s = color.strip()
    m_hex = HEX_COLOR_RE.match(s)
    if m_hex:
        h = m_hex.group(1)
        if len(h) == 3:
            return (int(h[0] * 2, 16), int(h[1] * 2, 16), int(h[2] * 2, 16))
        return (int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16))
    m_rgb = RGB_FUNC_RE.fullmatch(s)
    if m_rgb and all(int(m_rgb[i]) <= 255 for i in (1, 2, 3)):
        return (int(m_rgb.group(1)), int(m_rgb.group(2)), int(m_rgb.group(3)))
    raise ValueError(f"Unsupported color format: {color!r}")


def relative_luminance_wcag(rgb: Tuple[int, int, int]) -> float:
    """WCAG 2.2 relative luminance."""
    def _lin(c: int) -> float:
        v = max(0.0, min(1.0, c / 255.0))
        return v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4

    r, g, b = rgb
    return 0.2126 * _lin(r) + 0.7152 * _lin(g) + 0.0722 * _lin(b)


def wcag_contrast_ratio(fg: str | Tuple[int, int, int], bg: str | Tuple[int, int, int]) -> float:
    """Compute WCAG 2.2 contrast ratio in `[1.0, 21.0]`."""
    fg_rgb = parse_color_rgb(fg) if isinstance(fg, str) else fg
    bg_rgb = parse_color_rgb(bg) if isinstance(bg, str) else bg
    l1 = relative_luminance_wcag(fg_rgb)
    l2 = relative_luminance_wcag(bg_rgb)
    lighter, darker = (l1, l2) if l1 >= l2 else (l2, l1)
    return (lighter + 0.05) / (darker + 0.05)


def apca_lc(fg: str | Tuple[int, int, int], bg: str | Tuple[int, int, int]) -> float:
    """Compute APCA W3 0.0.98G-4g signed lightness contrast `Lc` (`-108..+106`).

    Positive `Lc` = dark text on light background (BoW).
    Negative `Lc` = light text on dark background (WoB).
    """
    fg_rgb = parse_color_rgb(fg) if isinstance(fg, str) else fg
    bg_rgb = parse_color_rgb(bg) if isinstance(bg, str) else bg

    def _y_apca(rgb: Tuple[int, int, int]) -> float:
        r, g, b = (max(0.0, min(1.0, c / 255.0)) for c in rgb)
        y = 0.2126729 * (r ** 2.4) + 0.7151522 * (g ** 2.4) + 0.0721750 * (b ** 2.4)
        if y < 0.022:
            y += (0.022 - y) ** 1.414
        return y

    y_txt = _y_apca(fg_rgb)
    y_bg = _y_apca(bg_rgb)

    if abs(y_bg - y_txt) < 0.0005:
        return 0.0

    if y_bg > y_txt:
        sapc = ((y_bg ** 0.56) - (y_txt ** 0.57)) * 1.14
        if sapc < 0.1:
            return 0.0
        return (sapc - 0.027) * 100.0
    else:
        sapc = ((y_bg ** 0.65) - (y_txt ** 0.62)) * 1.14
        if sapc > -0.1:
            return 0.0
        return (sapc + 0.027) * 100.0


def _sample_flattened_bg_rgb(
    image: Any,
    rect: Rect,
    to_px: Optional[Sequence[float]] = None,
    *,
    variance_threshold: float = 35.0,
) -> Tuple[Optional[Tuple[int, int, int]], bool]:
    """Sample flattened background pixels around/inside `rect` in `image`.

    Returns `(rgb, unverifiable)` where `unverifiable=True` when background luminance variance
    exceeds `variance_threshold` (e.g. hero photography / busy texture).
    """
    if image is None or rect.width <= 0 or rect.height <= 0:
        return None, False
    a, b, c, d, tx, ty = (
        tuple(float(v) for v in to_px[:6])
        if to_px and len(to_px) >= 6
        else (1.0, 0.0, 0.0, 1.0, 0.0, 0.0)
    )
    corners = [
        (a * rect.x + c * rect.y + tx, b * rect.x + d * rect.y + ty),
        (a * rect.right + c * rect.y + tx, b * rect.right + d * rect.y + ty),
        (a * rect.x + c * rect.bottom + tx, b * rect.x + d * rect.bottom + ty),
        (a * rect.right + c * rect.bottom + tx, b * rect.right + d * rect.bottom + ty),
    ]
    img_w, img_h = image.size
    # Intersect first: a fully offscreen box has no pixels to measure.
    x0 = max(0, math.floor(min(p[0] for p in corners)))
    y0 = max(0, math.floor(min(p[1] for p in corners)))
    x1 = min(img_w, math.ceil(max(p[0] for p in corners)))
    y1 = min(img_h, math.ceil(max(p[1] for p in corners)))
    if x1 <= x0 or y1 <= y0:
        return None, False

    # Bound CPU and memory per node. Nearest-neighbor avoids averaging a
    # patterned surface into a deceptively flat synthetic color.
    crop = image.resize((min(97, x1 - x0), min(97, y1 - y0)), Image.Resampling.NEAREST, box=(x0, y0, x1, y1))
    if "A" in crop.getbands() and crop.getchannel("A").getextrema()[0] < 255:
        return None, True
    crop = crop.convert("RGB")
    get_data = getattr(crop, "get_flattened_data", None) or crop.getdata
    pixels = list(get_data())
    channels = list(zip(*pixels))
    medians = tuple(int(statistics.median(column)) for column in channels)
    # Ignore isolated glyph strokes on an otherwise flat background. A
    # busy photograph or checkerboard has no dominant background cluster.
    stable = sum(max(abs(c - m) for c, m in zip(pixel, medians)) <= 10 for pixel in pixels)
    if stable < 0.7 * len(pixels) and any(statistics.pstdev(col) > variance_threshold for col in channels):
        return None, True
    return medians, False


# ---------------------------------------------------------------------------
# Layer 1: Structural & Geometry checks
# ---------------------------------------------------------------------------


# WorkbenchMetrics uses guest logical units. Image scale is applied only
# when sampling pixels. Linux buttons have a separate allocation rule.
TARGET_FLOORS = {"macos": (28, "pt"), "windows": (28, "DIP"), "ios": (44, "pt"),
                 "android": (48, "dp"), "harmony": (48, "vp"), "web": (24, "CSS px")}


def _outside(rect: Rect, box: Rect, epsilon: float, scroll_x: bool = False, scroll_y: bool = False) -> bool:
    return (
        not scroll_x and (rect.x < box.x - epsilon or rect.right > box.right + epsilon)
        or not scroll_y and (rect.y < box.y - epsilon or rect.bottom > box.bottom + epsilon)
    )


def _overlaps(a: Rect, b: Rect, epsilon: float) -> bool:
    return (min(a.right, b.right) - max(a.x, b.x) > epsilon and
            min(a.bottom, b.bottom) - max(a.y, b.y) > epsilon)


def _clip_findings(
    nodes: Sequence[GeometryNode], viewport: Optional[Rect], platform: str, cell_id: str, epsilon: float,
    work_area: Optional[Rect],
) -> List[GraderFinding]:
    """Emit only the outermost clip in each branch, even for flat, unordered AX snapshots."""
    by_ref = {node.element_id: node for node in nodes}
    # A legacy container rect identifies its parent only when unambiguous.
    by_rect: Dict[Rect, Optional[GeometryNode]] = {}
    for node in nodes:
        if node.has_bounds:
            by_rect[node.rect] = None if node.rect in by_rect else node

    def ancestors(node: GeometryNode) -> Iterable[GeometryNode]:
        seen = {id(node)}
        while True:
            parent = by_ref.get(node.parent_ref) if node.parent_ref else by_rect.get(node.container)
            if parent is None or id(parent) in seen:
                return
            seen.add(id(parent))
            yield parent
            node = parent

    candidates: Dict[int, GraderFinding] = {}
    for node in nodes:
        rect = node.rect
        parents = list(ancestors(node))
        scroll_x = any(p.scrolls_x for p in parents)
        scroll_y = any(p.scrolls_y for p in parents)
        popover = platform == "linux" and (node.widget_type or node.role.lower()) in (
            "popover", "gtkpopover", "gtkpopovermenu",
        )
        bounds = work_area if popover and work_area else viewport
        reason = None
        metrics: Dict[str, Any] = {"rect": asdict(rect)}
        if node.has_bounds and bounds and _outside(rect, bounds, epsilon, scroll_x and not popover, scroll_y and not popover):
            reason = "overflows the viewport"
            metrics["viewport"] = asdict(bounds)
        elif node.has_bounds and node.container and not popover and _outside(
            rect, node.container, epsilon, bool(parents and parents[0].scrolls_x), bool(parents and parents[0].scrolls_y),
        ):
            reason = "clips outside its parent container"
            metrics["container"] = asdict(node.container)
        elif (not node.scrolls_x and node.scroll_width is not None and node.client_width is not None
              and node.scroll_width > node.client_width + epsilon):
            reason = "has unintended horizontal overflow"
            metrics.update(scrollWidth=node.scroll_width, clientWidth=node.client_width)
        elif (node.clips_y and not node.scrolls_y and node.scroll_height is not None and node.client_height is not None
              and node.scroll_height > node.client_height + epsilon):
            reason = "has clipped vertical content"
            metrics.update(scrollHeight=node.scroll_height, clientHeight=node.client_height)
        if reason:
            candidates[id(node)] = GraderFinding(
                1, "linux.popover.containment" if popover else "layout.clip", "FAIL",
                f"Element {node.element_id!r} {reason}.", cell_id, node.element_id, metrics,
                legacy_alias=None if popover else "CLIP-001",
            )
    return [
        candidates[id(node)] for node in nodes if id(node) in candidates and not any(
            id(parent) in candidates and candidates[id(parent)].code == candidates[id(node)].code
            for parent in ancestors(node)
        )
    ]


def grade_layer1_geometry(
    nodes: Sequence[GeometryNode],
    viewport: Optional[Rect] = None,
    *,
    cell_id: str = "",
    platform: Optional[str] = None,
    midy_tolerance_pt: float = 1.0,
    clip_epsilon_pt: float = 0.5,
    min_cjk_line_height_ratio: float = 1.35,
    min_web_target_px: float = 24.0,
    safe_area: Optional[Rect] = None,
    work_area: Optional[Rect] = None,
    occlusions: Sequence[Rect] = (),
    input_mode: Optional[str] = None,
) -> List[GraderFinding]:
    """Use declared rows and measured target rectangles, never y-cluster or infer glyph hit areas."""
    visible = [node for node in nodes if node.visible]
    os_id = "harmony" if platform == "harmonyos" else (platform or "web")
    findings = _clip_findings(visible, viewport, os_id, cell_id, clip_epsilon_pt, work_area)
    rows: Dict[str, List[GeometryNode]] = {}
    for node in visible:
        role = node.role.lower()
        widget = node.widget_type or role
        if node.row_group and node.has_bounds and not (os_id == "linux" and widget == "adwwindowtitle"):
            rows.setdefault(node.row_group, []).append(node)

        if node.enabled and node.actionable and not node.is_inline:
            # DOM controls expose their border box as the action surface.
            # Native AX labels may only supply glyph bounds. GTK supplies
            # allocated button height separately from the clickable region.
            hit = node.hit_rect
            if os_id == "web" and hit is None and node.has_bounds:
                hit = node.rect
            if os_id == "linux" and (role == "button" or widget in ("gtkbutton", "gtktogglebutton", "push button")):
                height = node.allocated_height
                if height is None and node.has_bounds:
                    height = node.rect.height
                floor = max(24.0, node.adwaita_default_height or 0.0) if node.custom_min_height else 24.0
                if height is not None and height < floor:
                    findings.append(GraderFinding(
                        1, "linux.target.hit-area", "FAIL",
                        f"Allocated button height {height:g}px is below {floor:g}px.",
                        cell_id, node.element_id, {"height": height, "minHeightPx": floor},
                    ))
            elif hit and os_id in TARGET_FLOORS:
                floor, unit = TARGET_FLOORS[os_id]
                if os_id == "web":
                    floor = min_web_target_px
                elif os_id == "windows" and input_mode == "touch":
                    floor = 40
                if min(hit.width, hit.height) < floor - 1e-6:
                    findings.append(GraderFinding(
                        1, f"{os_id}.target.hit-area", "FAIL",
                        f"Target {node.element_id!r} is {hit.width:g}×{hit.height:g} {unit}, below {floor:g}×{floor:g}.",
                        cell_id, node.element_id,
                        {"width": hit.width, "height": hit.height, "minTargetPx": floor, "unit": unit},
                    ))
            if hit and not node.ignores_safe_area and (
                (safe_area and _outside(hit, safe_area, clip_epsilon_pt)) or
                any(_overlaps(hit, blocked, clip_epsilon_pt) for blocked in occlusions)
            ):
                findings.append(GraderFinding(
                    1, "layout.safe-area", "FAIL", f"Target {node.element_id!r} intersects system chrome or a hinge.",
                    cell_id, node.element_id, {"hit": asdict(hit)},
                ))

        if (node.a11y_checked or node.name is not None or platform is not None) and node.enabled:
            if (node.actionable or role in ("img", "image")) and not node.decorative:
                if not (node.name if node.name is not None else node.text).strip():
                    findings.append(GraderFinding(
                        1, "a11y.name.missing", "FAIL",
                        f"Interactive/media element {node.element_id!r} ({node.role}) is missing an accessible name.",
                        cell_id, node.element_id, {"role": node.role},
                    ))

        text = node.text or node.name or ""
        if not (CJK_RE.search(text) or (node.full_text and CJK_RE.search(node.full_text))):
            continue
        nav_title = role in ("navigationtitle", "navigation-title", "heading", "adwwindowtitle", "navtitle")
        truncated = (
            node.truncated or (node.full_text is not None and node.full_text != text)
            or (not node.scrolls_x and node.scroll_width is not None and node.client_width is not None
                and node.scroll_width > node.client_width + clip_epsilon_pt)
            or (not node.scrolls_y and node.scroll_height is not None and node.client_height is not None
                and node.scroll_height > node.client_height + clip_epsilon_pt)
        )
        if truncated and not (nav_title and node.name):
            findings.append(GraderFinding(
                1, "layout.cjk-truncation", "FAIL", f"CJK text truncated in {node.element_id!r}: {text!r}.",
                cell_id, node.element_id, {"text": text, "truncated": node.truncated}, legacy_alias="CJK-001",
            ))
        if node.font_size_pt and node.font_size_pt > 0 and node.line_height_pt is not None:
            ratio = node.line_height_pt / node.font_size_pt
            if ratio < min_cjk_line_height_ratio:
                findings.append(GraderFinding(
                    1, "layout.cjk-leading", "FAIL",
                    f"CJK line-height ratio {ratio:.2f}x in {node.element_id!r} is below {min_cjk_line_height_ratio:.2f}x.",
                    cell_id, node.element_id, {"line_height_ratio": round(ratio, 3)}, legacy_alias="CJK-002",
                ))

    for group_name, members in sorted(rows.items()):
        if len(members) < 2:
            continue
        centers = [member.rect.mid_y for member in members]
        spread = max(centers) - min(centers)
        if spread > midy_tolerance_pt + 1e-6:
            findings.append(GraderFinding(
                1, "layout.row-alignment" if platform else "GEO-001", "FAIL",
                f"Row group {group_name!r} midY spread {spread:.2f} exceeds {midy_tolerance_pt:.1f}.",
                cell_id, group_name, {"row_group": group_name, "midy_spread_pt": round(spread, 3)},
                legacy_alias="GEO-001" if platform else None,
            ))
        controls = sorted((m for m in members if m.actionable and not m.allows_overlap), key=lambda m: m.rect.x)
        for index, left in enumerate(controls):
            for right in controls[index + 1:]:
                if right.rect.x >= left.rect.right:
                    break
                if left.parent_ref == right.parent_ref and _overlaps(left.rect, right.rect, clip_epsilon_pt):
                    findings.append(GraderFinding(
                        1, "layout.sibling-overlap", "FAIL",
                        f"Controls {left.element_id!r} and {right.element_id!r} overlap in row {group_name!r}.",
                        cell_id, left.element_id, {"sibling": right.element_id, "row_group": group_name},
                    ))
    return findings


# ---------------------------------------------------------------------------
# Layer 2: Contrast (WCAG 2.2 AA + APCA Lc) & Non-blank Image Entropy
# ---------------------------------------------------------------------------


def compute_image_entropy(image_path: Path) -> float:
    """Compute Shannon entropy (bits, 0.0..8.0) of a PNG/image's grayscale luminance histogram."""
    if Image is None:
        raise RuntimeError("Pillow (PIL) is required to compute image entropy.")
    with Image.open(image_path) as img:
        return img.convert("L").entropy()


def grade_layer2_contrast_and_entropy(
    nodes: Sequence[GeometryNode],
    image_path: Optional[Path] = None,
    *,
    cell_id: str = "",
    to_px: Optional[Sequence[float]] = None,
    min_entropy: float = 0.5,
    wcag_text_min: float = 4.5,
    wcag_large_or_ui_min: float = 3.0,
    apca_text_min: float = 60.0,
    apca_large_or_ui_min: float = 45.0,
) -> Tuple[List[GraderFinding], Dict[str, Any]]:
    """Evaluate Layer 2 WCAG 2.2 AA, APCA Lc contrast, and non-blank frame entropy."""
    findings: List[GraderFinding] = []
    min_wcag_text: Optional[float] = None
    min_wcag_ui: Optional[float] = None
    min_apca: Optional[float] = None
    checked_pairs = 0
    checked_text_pairs = 0
    checked_ui_pairs = 0
    skipped_samples: List[Dict[str, str]] = []
    sampled_count = 0
    any_contrast_fail = False

    opened_image = None
    image_size = None
    if image_path is not None and image_path.is_file() and Image is not None:
        opened_image = Image.open(image_path)
        image_size = list(opened_image.size)

    try:
        entropy_val = opened_image.convert("L").entropy() if opened_image is not None else None
        for node in nodes:
            if not node.visible or not node.enabled or not isinstance(node.fg_color, str):
                continue
            try:
                alpha = _opacity(node.fg_color)
                if alpha <= 0:
                    continue
                fg = parse_color_rgb(node.fg_color)
                if isinstance(node.bg_color, str) and _opacity(node.bg_color) == 1:
                    resolved_bg = parse_color_rgb(node.bg_color)
                elif opened_image is not None:
                    # A partially transparent style has already been composited
                    # in the captured frame. Do not flatten it a second time.
                    resolved_bg, noisy = _sample_flattened_bg_rgb(opened_image, node.rect, to_px=to_px)
                    if resolved_bg is None:
                        skipped_samples.append({"code": "contrast.unverifiable", "elementId": node.element_id,
                                                "reason": "HIGH_VARIANCE" if noisy else "NO_VISIBLE_PIXELS"})
                        continue
                    sampled_count += 1
                else:
                    continue

                if alpha < 1:
                    fg = tuple(round(c * alpha + bg * (1 - alpha)) for c, bg in zip(fg, resolved_bg))
                ratio = wcag_contrast_ratio(fg, resolved_bg)
                lc = apca_lc(fg, resolved_bg)
            except ValueError:
                skipped_samples.append({"code": "contrast.unverifiable", "elementId": node.element_id,
                                        "reason": "UNSUPPORTED_COLOR"})
                continue

            checked_pairs += 1
            abs_lc = abs(lc)
            min_apca = abs_lc if min_apca is None else min(min_apca, abs_lc)

            is_large_or_ui = node.is_large_text or node.is_ui_component
            wcag_req = wcag_large_or_ui_min if is_large_or_ui else wcag_text_min
            apca_req = apca_large_or_ui_min if is_large_or_ui else apca_text_min

            if is_large_or_ui:
                checked_ui_pairs += 1
                min_wcag_ui = ratio if min_wcag_ui is None else min(min_wcag_ui, ratio)
            else:
                checked_text_pairs += 1
                min_wcag_text = ratio if min_wcag_text is None else min(min_wcag_text, ratio)

            bg_label = f"rgb({resolved_bg[0]}, {resolved_bg[1]}, {resolved_bg[2]})"

            if ratio < wcag_req:
                any_contrast_fail = True
                wcag_code = "contrast.wcag-aa.ui" if is_large_or_ui else "contrast.wcag-aa.text"
                findings.append(
                    GraderFinding(
                        layer=2,
                        code=wcag_code,
                        severity="FAIL",
                        cell_id=cell_id,
                        element_id=node.element_id,
                        message=(
                            f"WCAG 2.2 AA contrast {ratio:.2f}:1 < {wcag_req:.1f}:1 "
                            f"for {node.element_id!r} ({node.fg_color} on {bg_label})."
                        ),
                        metrics={"wcag_ratio": round(ratio, 3), "apca_lc": round(lc, 2)},
                        confidence="measured",
                    )
                )
            if abs_lc < apca_req:
                any_contrast_fail = True
                apca_code = "contrast.apca.ui" if is_large_or_ui else "contrast.apca.text"
                findings.append(
                    GraderFinding(
                        layer=2,
                        code=apca_code,
                        severity="FAIL",
                        cell_id=cell_id,
                        element_id=node.element_id,
                        message=(
                            f"APCA |Lc|={abs_lc:.1f} < {apca_req:.1f} "
                            f"for {node.element_id!r} ({node.fg_color} on {bg_label})."
                        ),
                        metrics={"wcag_ratio": round(ratio, 3), "apca_lc": round(lc, 2)},
                        confidence="measured",
                    )
                )
    finally:
        if opened_image is not None:
            opened_image.close()

    if entropy_val is not None and entropy_val < min_entropy:
        findings.append(GraderFinding(
            2, "VIS-002", "FAIL",
            f"Captured frame appears blank/solid: entropy={entropy_val:.3f} < {min_entropy:.2f} bits.",
            cell_id, metrics={"entropy": round(entropy_val, 4)},
        ))

    contrast_status = "UNMEASURED" if checked_pairs == 0 else ("FAIL" if any_contrast_fail else "PASS")
    metrics = {
        "checkedColorPairs": checked_pairs,
        "checkedTextPairs": checked_text_pairs,
        "checkedUIPairs": checked_ui_pairs,
        "unverifiableCount": len(skipped_samples),
        "unverifiable": skipped_samples,
        "flattenedPixelPairs": sampled_count,
        "imagePx": image_size,
        "contrastStatus": contrast_status,
        "minTextRatio": round(min_wcag_text, 3) if min_wcag_text is not None else None,
        "minUIRatio": round(min_wcag_ui, 3) if min_wcag_ui is not None else None,
        "minApcaAbsLc": round(min_apca, 2) if min_apca is not None else None,
        "entropy": round(entropy_val, 4) if entropy_val is not None else None,
    }
    return findings, metrics


# ---------------------------------------------------------------------------
# Layer 3: Same-OS Perceptual dHash Baseline Diff
# ---------------------------------------------------------------------------


def compute_dhash(image_path: Path, hash_size: int = 8) -> int:
    """Compute a 64-bit horizontal difference hash (dHash) for an image."""
    if Image is None:
        raise RuntimeError("Pillow (PIL) is required to compute perceptual dHash.")
    with Image.open(image_path) as img:
        resized = img.convert("L").resize((hash_size + 1, hash_size), Image.Resampling.LANCZOS)
        get_data = getattr(resized, "get_flattened_data", None) or resized.getdata
        pixels = list(get_data())
    bits = 0
    stride = hash_size + 1
    for row in range(hash_size):
        row_start = row * stride
        for col in range(hash_size):
            bits <<= 1
            if pixels[row_start + col] > pixels[row_start + col + 1]:
                bits |= 1
    return bits


def hamming_distance(hash_a: int, hash_b: int) -> int:
    return (hash_a ^ hash_b).bit_count()


def grade_layer3_dhash(
    candidate_image: Path,
    baseline_image: Optional[Path],
    *,
    candidate_os: str,
    baseline_os: Optional[str] = None,
    cell_id: str = "",
    max_pass_distance: int = 6,
    max_review_distance: int = 12,
) -> Tuple[Verdict, List[GraderFinding], Dict[str, Any]]:
    """Compare candidate screenshot against a same-OS baseline using 64-bit dHash."""
    if baseline_image is None or not baseline_image.is_file():
        return Verdict.SKIPPED, [], {"reason": "NO_BASELINE", "candidate_os": candidate_os}

    if baseline_os and baseline_os.lower() != candidate_os.lower():
        finding = GraderFinding(
            layer=3,
            code="VIS-DHASH-OS-MISMATCH",
            severity="REVIEW_REQUIRED",
            cell_id=cell_id,
            message=(
                f"Cross-OS baseline diff refused: candidate_os={candidate_os!r} "
                f"!= baseline_os={baseline_os!r}. Same-OS baseline required."
            ),
            metrics={"candidate_os": candidate_os, "baseline_os": baseline_os},
            confidence="measured",
        )
        return Verdict.REVIEW_REQUIRED, [finding], {
            "reason": "CROSS_OS_MISMATCH",
            "candidate_os": candidate_os,
            "baseline_os": baseline_os,
        }

    cand_hash = compute_dhash(candidate_image)
    base_hash = compute_dhash(baseline_image)
    dist = hamming_distance(cand_hash, base_hash)
    meta = {
        "candidate_dhash": f"{cand_hash:016x}",
        "baseline_dhash": f"{base_hash:016x}",
        "hamming_distance": dist,
        "candidate_os": candidate_os,
        "baseline_os": baseline_os or candidate_os,
    }

    if dist <= max_pass_distance:
        return Verdict.PASS, [], meta
    if dist <= max_review_distance:
        finding = GraderFinding(
            layer=3,
            code="VIS-DHASH-DRIFT",
            severity="REVIEW_REQUIRED",
            cell_id=cell_id,
            message=(
                f"Perceptual dHash drift {dist}/64 exceeds pass threshold {max_pass_distance} "
                f"(within review band <= {max_review_distance})."
            ),
            metrics=meta,
            confidence="measured",
        )
        return Verdict.REVIEW_REQUIRED, [finding], meta

    finding = GraderFinding(
        layer=3,
        code="VIS-DHASH-FAIL",
        severity="FAIL",
        cell_id=cell_id,
        message=(
            f"Perceptual dHash regression {dist}/64 exceeds maximum threshold {max_review_distance}."
        ),
        metrics=meta,
        confidence="measured",
    )
    return Verdict.FAIL, [finding], meta


# ---------------------------------------------------------------------------
# Direct `faber inspect` / `--geometry-json` Grader
# ---------------------------------------------------------------------------


def observation_infra_reason(data: Dict[str, Any], platform: str) -> Optional[str]:
    """Return only evidence-backed blockers. An omitted font probe does not prove a missing font."""
    status = str(data.get("status") or "").upper()
    if (data.get("settled") is False or str(data.get("consistency", "")).lower() == "unstable"
            or str(data.get("settle", "")).lower() in ("timeout", "unsettled", "unstable")
            or status == "UNSETTLED"):
        return "UNSETTLED_FRAME"
    if platform == "linux":
        available = data.get("availableFonts")
        missing = data.get("missingFonts") or data.get("missing") or []
        if ((isinstance(available, list) and "Noto Sans CJK SC" not in available)
                or (isinstance(missing, list) and "Noto Sans CJK SC" in missing)):
            return "linux.font.cjk-missing"
        # Live desktop observations propagate the frame probe through each
        # retained AX node so interactive-only filtering cannot hide a failure.
        pending = [data]
        while pending:
            item = pending.pop()
            for key in ("font_cjk_verified", "fontCJKVerified", "notoSansCJKSC"):
                if key in item and not isinstance(item[key], bool):
                    return "INVALID_FONT_PROBE"
                if item.get(key) is False:
                    return "linux.font.cjk-missing"
            for key in ("nodes", "elements", "children"):
                if isinstance(item.get(key), list):
                    pending.extend(child for child in item[key] if isinstance(child, dict))
    if data.get("offline") is True or data.get("online") is False:
        return "OFFLINE"
    if status in ("OFFLINE", "UNSUPPORTED_ENV", "INFRA_ERROR", "SKIPPED") or data.get("verdict") in ("INFRA_ERROR", "SKIPPED"):
        return str(data.get("reason") or status or "MISSING_EVIDENCE")
    if isinstance(data.get("frame"), dict):
        return observation_infra_reason(data["frame"], platform)
    return None


def _infra_report(reason: str, platform: str, **extra: Any) -> Dict[str, Any]:
    return {
        "verdict": Verdict.SKIPPED.value if reason == "UNSETTLED_FRAME" else Verdict.INFRA_ERROR.value,
        "reason": reason, "exitCodeHint": EXIT_INFRA, "platform": platform,
        "summary": {"totalCells": 0, "passedCells": 0, "failedCells": 0, "reviewCells": 0,
                    "findingCount": 0, "elementsInspected": 0},
        "contrast": {"contrastStatus": "UNMEASURED", "checkedColorPairs": 0,
                     "minTextRatio": None, "minUIRatio": None, "minApcaAbsLc": None},
        "minFrameEntropy": None, "cells": [], "findings": [], **extra,
    }


def _safe_regions(payload: Dict[str, Any], viewport: Optional[Rect]) -> Tuple[Optional[Rect], List[Rect]]:
    frame = payload.get("frame") if isinstance(payload.get("frame"), dict) else {}
    insets = payload.get("safeAreaInsets") or frame.get("safeAreaInsets")
    safe = payload.get("safeArea") or frame.get("safeArea")
    safe_area = Rect.from_dict(safe) if isinstance(safe, dict) else None
    if safe_area is None and viewport and isinstance(insets, dict):
        top, right, bottom, left = (float(insets.get(side, 0)) for side in ("top", "right", "bottom", "left"))
        safe_area = Rect(viewport.x + left, viewport.y + top,
                         viewport.width - left - right, viewport.height - top - bottom)
    chrome = payload.get("chromeBounds") or []
    if isinstance(chrome, dict):
        chrome = [chrome]
    hinge = payload.get("hinge") or frame.get("hinge")
    if isinstance(hinge, dict):
        hinge = hinge.get("occlusionRect", hinge)
    occlusions = [Rect.from_dict(box) for box in (
        hinge, payload.get("imeBounds"), *chrome,
    ) if isinstance(box, dict)]
    return safe_area, occlusions


def _window_size_delta(payload: Dict[str, Any]) -> Optional[float]:
    delta = _opt_float(payload.get("windowSizeDeltaPx", payload.get("settleDeltaPx")))
    if delta is not None:
        return abs(delta)
    target, actual = payload.get("requestedWindowSize"), payload.get("settledWindowSize")
    if isinstance(target, dict) and isinstance(actual, dict):
        if all(key in size for size in (target, actual) for key in ("width", "height")):
            return max(abs(float(actual[key]) - float(target[key])) for key in ("width", "height"))
    return None


def _platform_key(value: Any) -> Optional[str]:
    if not value:
        return None
    name = str(value).lower()
    return "harmony" if name == "harmonyos" else name


def grade_inspect_payload(
    payload: Dict[str, Any],
    *,
    image_path: Optional[Path] = None,
    baseline_image: Optional[Path] = None,
    baseline_os: Optional[str] = None,
    platform_override: Optional[str] = None,
    midy_tolerance_pt: float = 1.0,
    min_entropy: float = 0.5,
    max_pass_dhash: int = 6,
    max_review_dhash: int = 12,
) -> Dict[str, Any]:
    """Grade a single inspect frame. Never turn unavailable evidence into a design failure."""
    declared = _platform_key(payload.get("platform") or payload.get("os"))
    platform = _platform_key(platform_override) or declared or "web"
    if declared and declared != platform:
        return _infra_report("PLATFORM_MISMATCH", platform)
    blocker = observation_infra_reason(payload, platform)
    if blocker:
        return _infra_report(blocker, platform, consistency=payload.get("consistency"), settle=payload.get("settle"))
    if image_path is not None:
        if not image_path.is_file():
            return _infra_report("IMAGE_MISSING", platform)
        if Image is None:
            return _infra_report("IMAGE_DECODER_MISSING", platform)
    try:
        nodes, viewport, meta = extract_geometry_from_inspect(payload)
        safe_area, occlusions = _safe_regions(payload, viewport)
        occlusions.extend(n.rect for n in nodes if n.visible and n.role == "FoldingFeature" and n.name == "hinge")
        work_area = Rect.from_dict(payload["workArea"]) if isinstance(payload.get("workArea"), dict) else None
        delta = _window_size_delta(payload) if platform == "linux" else None
        transform = meta["toPx"]
        if (not isinstance(transform, (tuple, list)) or len(transform) != 6
                or not all(isinstance(v, (float, int)) and math.isfinite(v) for v in transform)
                or transform[0] * transform[3] == transform[1] * transform[2]):
            return _infra_report("INVALID_TRANSFORM", platform)
    except (ValueError, TypeError, KeyError, AttributeError, OverflowError):
        return _infra_report("INVALID_GEOMETRY", platform)
    if not nodes and image_path is None and delta is None:
        return _infra_report("NO_LIVE_OBSERVATION", platform)
    cell_id = str(payload.get("snapshot") or payload.get("cellId") or "inspect-frame")
    l1_findings = grade_layer1_geometry(
        nodes,
        viewport,
        cell_id=cell_id,
        platform=platform,
        midy_tolerance_pt=midy_tolerance_pt,
        safe_area=safe_area,
        work_area=work_area,
        occlusions=occlusions,
        input_mode=payload.get("inputMode"),
    )
    if delta is not None and delta > 2:
        l1_findings.append(GraderFinding(
            1, "linux.window.settle", "FAIL", f"Settled window size differs by {delta:g}px, above 2px.",
            cell_id, "window", {"windowSizeDeltaPx": delta},
        ))
    try:
        l2_findings, l2_metrics = grade_layer2_contrast_and_entropy(
            nodes, image_path, cell_id=cell_id, to_px=transform, min_entropy=min_entropy,
        )
    except (OSError, SyntaxError, ValueError, OverflowError):
        return _infra_report("IMAGE_UNREADABLE", platform)
    if image_path is not None and isinstance(payload.get("frame"), dict):
        clean = payload["frame"].get("clean")
        if isinstance(clean, dict) and clean.get("px") and clean["px"] != l2_metrics["imagePx"]:
            return _infra_report("IMAGE_SIZE_MISMATCH", platform)

    l3_verdict = Verdict.SKIPPED
    l3_findings: List[GraderFinding] = []
    l3_meta: Dict[str, Any] = {"reason": "NO_BASELINE"}
    if baseline_image is not None and image_path is not None and image_path.is_file():
        try:
            l3_verdict, l3_findings, l3_meta = grade_layer3_dhash(
                image_path, baseline_image, candidate_os=platform, baseline_os=baseline_os or platform,
                cell_id=cell_id, max_pass_distance=max_pass_dhash, max_review_distance=max_review_dhash,
            )
        except (OSError, SyntaxError, ValueError):
            return _infra_report("INVALID_BASELINE", platform)

    findings = l1_findings + l2_findings + l3_findings
    if any(f.severity == "FAIL" for f in findings):
        verdict = Verdict.FAIL
    elif l3_verdict == Verdict.REVIEW_REQUIRED or any(f.severity == "REVIEW_REQUIRED" for f in findings):
        verdict = Verdict.REVIEW_REQUIRED
    else:
        verdict = Verdict.PASS

    return {
        "verdict": verdict.value,
        "reason": None,
        "exitCodeHint": EXIT_PASS if verdict == Verdict.PASS else EXIT_FAIL,
        "platform": platform,
        "consistency": meta.get("consistency"),
        "settle": meta.get("settle"),
        "summary": {
            "totalCells": 1,
            "passedCells": 1 if verdict == Verdict.PASS else 0,
            "failedCells": 1 if verdict == Verdict.FAIL else 0,
            "reviewCells": 1 if verdict == Verdict.REVIEW_REQUIRED else 0,
            "findingCount": len(findings),
            "elementsInspected": len(nodes),
        },
        "contrast": {
            "contrastStatus": l2_metrics["contrastStatus"],
            "checkedColorPairs": l2_metrics["checkedColorPairs"],
            "minTextRatio": l2_metrics["minTextRatio"],
            "minUIRatio": l2_metrics["minUIRatio"],
            "minApcaAbsLc": l2_metrics["minApcaAbsLc"],
            "flattenedPixelPairs": l2_metrics["flattenedPixelPairs"],
            "unverifiableCount": l2_metrics["unverifiableCount"],
            "unverifiable": l2_metrics["unverifiable"],
        },
        "minFrameEntropy": l2_metrics["entropy"],
        "cells": [
            {
                "cellId": cell_id,
                "verdict": verdict.value,
                "layer1Issues": len(l1_findings),
                "layer2Metrics": l2_metrics,
                "layer3": {"verdict": l3_verdict.value, **l3_meta},
            }
        ],
        "findings": [f.to_dict() for f in findings],
    }


# ---------------------------------------------------------------------------
# Aggregate Bundle Grader
# ---------------------------------------------------------------------------


def combine_verdicts(verdicts: Iterable[Verdict]) -> Verdict:
    """Aggregate verdicts with fail-closed priority: INFRA_ERROR > FAIL > REVIEW_REQUIRED > PASS > SKIPPED."""
    vset = set(verdicts)
    if not vset:
        return Verdict.SKIPPED
    if Verdict.INFRA_ERROR in vset:
        return Verdict.INFRA_ERROR
    if Verdict.FAIL in vset:
        return Verdict.FAIL
    if Verdict.REVIEW_REQUIRED in vset:
        return Verdict.REVIEW_REQUIRED
    if Verdict.PASS in vset:
        return Verdict.PASS
    return Verdict.SKIPPED


def evidence_path(root: Path, name: str) -> Path:
    """Reject paths (including symlinks) escaping an untrusted evidence bundle."""
    try:
        path = (root / name).resolve()
    except RuntimeError as error:
        raise ValueError("Invalid evidence symlink") from error
    if not path.is_relative_to(root.resolve()):
        raise ValueError("Evidence path outside the bundle")
    return path


def clean_frame_path(payload: Dict[str, Any], root: Path) -> Optional[Path]:
    frame = payload.get("frame")
    clean = frame.get("clean") if isinstance(frame, dict) else None
    if isinstance(clean, dict) and isinstance(clean.get("image"), str):
        return evidence_path(root, clean["image"])
    return None


def grade_bundle(
    bundle_dir: Path,
    *,
    manifest_data: Optional[Dict[str, Any]] = None,
    platform_override: Optional[str] = None,
    baseline_dir: Optional[Path] = None,
    midy_tolerance_pt: float = 1.0,
    min_entropy: float = 0.5,
    max_pass_dhash: int = 6,
    max_review_dhash: int = 12,
) -> Dict[str, Any]:
    """Grade all cells inside an immutable EvidenceBundle directory."""
    try:
        if manifest_data is not None:
            manifest = dict(manifest_data)
        else:
            manifest_path = evidence_path(bundle_dir, "capture-manifest.json")
            if not manifest_path.is_file():
                manifest_path = evidence_path(bundle_dir, "receipt.json")
            if not manifest_path.is_file():
                manifest_path = evidence_path(bundle_dir, "state-matrix.json")
            if not manifest_path.is_file():
                return _infra_report("INFRA-MANIFEST-MISSING", "unknown", bundleDir=str(bundle_dir))
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        if not isinstance(manifest, dict):
            raise ValueError("Expected a manifest object")
    except (OSError, ValueError):
        return _infra_report("INVALID_MANIFEST", "unknown", bundleDir=str(bundle_dir))

    def platform_of(document: Dict[str, Any]) -> Optional[str]:
        return _platform_key(document.get("platform") or document.get("os"))

    platform = _platform_key(platform_override) or platform_of(manifest) or "unknown"
    if platform_of(manifest) not in (None, platform):
        return _infra_report("PLATFORM_MISMATCH", platform, bundleDir=str(bundle_dir))
    blocker = observation_infra_reason(manifest, platform)
    cells = manifest.pop("cells", [])
    if not cells and isinstance(manifest.get("states"), dict):
        cells = [
            {"id": state, **({"image": value} if isinstance(value, str) else value)}
            for state, value in manifest["states"].items() if value and isinstance(value, (dict, str))
        ]
    if blocker or not cells or not isinstance(cells, list):
        return _infra_report(blocker or "NO_LIVE_OBSERVATION", platform, bundleDir=str(bundle_dir))

    baseline_os = platform
    if baseline_dir is not None and (baseline_dir / "baseline.json").is_file():
        try:
            base_meta = json.loads(evidence_path(baseline_dir, "baseline.json").read_text(encoding="utf-8"))
            baseline_os = base_meta.get("platform") or platform
        except (OSError, ValueError, AttributeError):
            return _infra_report("INVALID_BASELINE", platform, bundleDir=str(bundle_dir))

    reports: List[Dict[str, Any]] = []
    cell_reports: List[Dict[str, Any]] = []
    for index, cell in enumerate(cells):
        if not isinstance(cell, dict):
            return _infra_report("INVALID_MANIFEST", platform, bundleDir=str(bundle_dir))
        cell_id = str(cell.get("id") or cell.get("cell_id") or cell.get("cellId") or f"cell-{index + 1}")
        try:
            geometry = cell.get("geometry") or cell.get("axTree") or cell.get("domBounds") or {}
            if isinstance(geometry, str):
                geometry = json.loads(evidence_path(bundle_dir, geometry).read_text(encoding="utf-8"))
            if not isinstance(geometry, dict):
                raise ValueError("Invalid geometry document")
            # A stable cell header cannot override a failed probe or unstable frame.
            reason = observation_infra_reason(cell, platform) or observation_infra_reason(geometry, platform)
            if reason:
                report = _infra_report(reason, platform)
            else:
                observation = {**manifest, **cell, **geometry, "snapshot": cell_id}
                for document in (cell, geometry):
                    declared = platform_of(document)
                    if platform == "unknown" and declared:
                        platform = declared
                    elif declared and declared != platform:
                        return _infra_report("PLATFORM_MISMATCH", platform, bundleDir=str(bundle_dir))
                image = cell.get("image") or cell.get("screenshot") or cell.get("png")
                image_path = evidence_path(bundle_dir, image) if image else clean_frame_path(observation, bundle_dir)
                baseline = evidence_path(baseline_dir, f"{cell_id}.png") if baseline_dir else None
                report = grade_inspect_payload(
                    observation, image_path=image_path, baseline_image=baseline, baseline_os=baseline_os,
                    platform_override=platform if platform != "unknown" else None,
                    midy_tolerance_pt=midy_tolerance_pt, min_entropy=min_entropy,
                    max_pass_dhash=max_pass_dhash, max_review_dhash=max_review_dhash,
                )
        except (OSError, ValueError, TypeError):
            report = _infra_report("INVALID_CELL_EVIDENCE", platform)
        reports.append(report)
        if report["cells"]:
            cell_reports.extend(report["cells"])
        else:
            cell_reports.append({"cellId": cell_id, "verdict": report["verdict"], "reason": report["reason"],
                                 "layer1Issues": 0, "layer2Metrics": report["contrast"],
                                 "layer3": {"verdict": "SKIPPED", "reason": report["reason"]}})

    # An ungradable tile cannot disappear behind a PASS from another tile.
    reason = next((r["reason"] for r in reports if r["exitCodeHint"] == EXIT_INFRA), None)
    overall = combine_verdicts(Verdict(r["verdict"]) for r in reports)
    if reason:
        overall = Verdict.SKIPPED if all(r["verdict"] == "SKIPPED" for r in reports) else Verdict.INFRA_ERROR
    findings = [finding for report in reports for finding in report["findings"]]
    contrast = [report["contrast"] for report in reports]
    checked = sum(m["checkedColorPairs"] for m in contrast)
    failed = any(m["contrastStatus"] == "FAIL" for m in contrast)
    return {
        "verdict": overall.value, "platform": platform, "bundleDir": str(bundle_dir), "reason": reason,
        "exitCodeHint": EXIT_INFRA if reason else (EXIT_PASS if overall == Verdict.PASS else EXIT_FAIL),
        "summary": {
            "totalCells": len(cell_reports),
            "passedCells": sum(1 for c in cell_reports if c["verdict"] == Verdict.PASS.value),
            "failedCells": sum(1 for c in cell_reports if c["verdict"] == Verdict.FAIL.value),
            "reviewCells": sum(1 for c in cell_reports if c["verdict"] == Verdict.REVIEW_REQUIRED.value),
            "elementsInspected": sum(r["summary"]["elementsInspected"] for r in reports),
            "findingCount": len(findings),
        },
        "contrast": {
            "contrastStatus": "UNMEASURED" if not checked else ("FAIL" if failed else "PASS"),
            "checkedColorPairs": checked,
            "flattenedPixelPairs": sum(m.get("flattenedPixelPairs", 0) for m in contrast),
            "unverifiableCount": sum(m.get("unverifiableCount", 0) for m in contrast),
            "unverifiable": [{**item, "cellId": cell["cellId"]} for cell in cell_reports
                             for item in cell["layer2Metrics"].get("unverifiable", [])],
            **{key: min((m[key] for m in contrast if m[key] is not None), default=None)
               for key in ("minTextRatio", "minUIRatio", "minApcaAbsLc")},
        },
        "minFrameEntropy": min((r["minFrameEntropy"] for r in reports if r["minFrameEntropy"] is not None), default=None),
        "cells": cell_reports, "findings": findings,
    }


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber Tier 2 measured evidence grader")
    parser.add_argument("bundle_dir", nargs="?", type=Path, default=None, help="Path to EvidenceBundle directory")
    parser.add_argument(
        "--geometry-json",
        "--inspect-json",
        dest="geometry_json",
        type=Path,
        default=None,
        help="Path to raw geometry or `faber inspect` observation JSON",
    )
    parser.add_argument("--image", type=Path, default=None, help="Captured frame PNG path for --geometry-json")
    parser.add_argument("--platform", type=str, default=None, help="Platform override (e.g. web, macos)")
    parser.add_argument("--baseline", type=Path, default=None, help="Same-OS baseline PNG or directory")
    parser.add_argument("--midy-tolerance", type=float, default=1.0, help="Row midY tolerance in pt")
    parser.add_argument("--min-entropy", type=float, default=0.5, help="Minimum Shannon entropy (bits)")
    parser.add_argument("--json", action="store_true", help="Output machine-readable JSON")
    args = parser.parse_args(argv)

    if args.geometry_json is not None:
        if not args.geometry_json.is_file():
            err_report = {
                "verdict": Verdict.INFRA_ERROR.value,
                "reason": "GEOMETRY_JSON_MISSING",
                "exitCodeHint": EXIT_INFRA,
                "findings": [],
                "cells": [],
            }
            if args.json:
                print(json.dumps(err_report, indent=2))
            else:
                print(f"Faber Grader: INFRA_ERROR (missing {args.geometry_json})", file=sys.stderr)
            return EXIT_INFRA
        try:
            payload = json.loads(args.geometry_json.read_text(encoding="utf-8"))
            if not isinstance(payload, dict):
                raise ValueError("Expected an observation")
            image_path = args.image or clean_frame_path(payload, args.geometry_json.parent)
        except (OSError, TypeError, ValueError):
            report = _infra_report("INVALID_EVIDENCE", args.platform or "unknown")
            print(json.dumps(report) if args.json else "Faber Grader: Invalid evidence")
            return EXIT_INFRA
        base_img = args.baseline if (args.baseline and args.baseline.is_file()) else None
        report = grade_inspect_payload(
            payload,
            image_path=image_path,
            baseline_image=base_img,
            platform_override=args.platform,
            midy_tolerance_pt=args.midy_tolerance,
            min_entropy=args.min_entropy,
        )
    elif args.bundle_dir is not None:
        report = grade_bundle(
            args.bundle_dir,
            platform_override=args.platform,
            baseline_dir=args.baseline,
            midy_tolerance_pt=args.midy_tolerance,
            min_entropy=args.min_entropy,
        )
    else:
        parser.error("Provide bundle_dir or --geometry-json <path>")
        return EXIT_USAGE

    if args.json:
        print(json.dumps(report, indent=2))
    else:
        print(f"Faber Grader: {report['verdict']} ({report.get('summary', {}).get('findingCount', 0)} findings)")

    if report.get("verdict") == Verdict.INFRA_ERROR.value or report.get("reason") == "UNSETTLED_FRAME":
        return EXIT_INFRA
    return EXIT_PASS if report["verdict"] in (Verdict.PASS.value, Verdict.SKIPPED.value) else EXIT_FAIL


if __name__ == "__main__":
    sys.exit(main())
