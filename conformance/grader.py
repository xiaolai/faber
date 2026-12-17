#!/usr/bin/env python3
"""Faber Layer 3 Evidence Grader (`conformance/grader.py`).

Three-layer deterministic grading for real-app visual & structural EvidenceBundles
and live `faber inspect` observation payloads:
- Layer 1: Structural & geometry checks (`midY <= 1pt` row alignment, `layout.clip`,
  `layout.cjk-truncation`, `layout.cjk-leading`, `web.target.hit-area`, `a11y.name.missing`)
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
        return cls(
            x=float(data.get("x", 0.0)),
            y=float(data.get("y", 0.0)),
            width=float(data.get("width", data.get("w", 0.0))),
            height=float(data.get("height", data.get("h", 0.0))),
        )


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

    @classmethod
    def from_dict(
        cls,
        data: Dict[str, Any],
        *,
        a11y_checked: bool = False,
        inherited_container: Optional[Rect] = None,
    ) -> "GeometryNode":
        rect_data = data.get("rect") or data.get("frame") or data.get("bounds") or data
        hit_data = data.get("hit")
        container_data = data.get("container") or data.get("parentRect")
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

        raw_interactive = data.get("interactive")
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
            full_text=data.get("fullText") if data.get("fullText") is not None else data.get("full_text"),
            row_group=data.get("rowGroup") or data.get("row_group"),
            container=resolved_container,
            scroll_width=_opt_float(data.get("scrollWidth", data.get("scroll_width"))),
            client_width=_opt_float(data.get("clientWidth", data.get("client_width"))),
            scroll_height=_opt_float(data.get("scrollHeight", data.get("scroll_height"))),
            client_height=_opt_float(data.get("clientHeight", data.get("client_height"))),
            truncated=bool(data.get("truncated", False)),
            visible=bool(data.get("visible", True)),
            font_size_pt=_opt_float(data.get("fontSizePt", data.get("font_size_pt"))),
            line_height_pt=_opt_float(data.get("lineHeightPt", data.get("line_height_pt"))),
            fg_color=data.get("fgColor") or data.get("fg_color") or data.get("color") or data.get("foregroundColor"),
            bg_color=data.get("bgColor") or data.get("bg_color") or data.get("backgroundColor") or data.get("background"),
            is_large_text=bool(data.get("isLargeText", data.get("is_large_text", False))),
            is_ui_component=bool(data.get("isUIComponent", data.get("is_ui_component", False))),
            name=resolved_name,
            hit_rect=Rect.from_dict(hit_data) if isinstance(hit_data, dict) else None,
            enabled=bool(data.get("enabled", True)),
            interactive=interactive_flag,
            is_inline=bool(data.get("isInline", data.get("inline", False))),
            a11y_checked=a11y_checked or has_explicit_name,
        )


def _opt_float(val: Any) -> Optional[float]:
    if val is None:
        return None
    try:
        return float(val)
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

    to_px = payload.get("toPx") or frame_obj.get("toPx") or [1.0, 0.0, 0.0, 1.0, 0.0, 0.0]
    raw_nodes = payload.get("nodes")
    if raw_nodes is None:
        raw_nodes = payload.get("elements") or []

    nodes: List[GeometryNode] = []

    def _walk(items: Sequence[Any], parent_rect: Optional[Rect]) -> None:
        for item in items:
            if not isinstance(item, dict):
                continue
            node = GeometryNode.from_dict(item, a11y_checked=True, inherited_container=parent_rect)
            nodes.append(node)
            children = item.get("children")
            if isinstance(children, list) and children:
                _walk(children, node.rect)

    if isinstance(raw_nodes, list):
        _walk(raw_nodes, None)

    meta = {
        "platform": platform,
        "consistency": payload.get("consistency"),
        "settle": payload.get("settle"),
        "settled": payload.get("settled", frame_obj.get("settled")),
        "status": payload.get("status"),
        "toPx": to_px,
    }
    return nodes, viewport, meta


# ---------------------------------------------------------------------------
# Color parsing, WCAG 2.2 AA, APCA Lc & Flattened Pixel Background Sampling
# ---------------------------------------------------------------------------


def is_transparent_color(color: Optional[str]) -> bool:
    if not color:
        return True
    s = color.strip().lower()
    if s in ("transparent", "none", ""):
        return True
    m_rgb = RGB_FUNC_RE.match(s)
    if m_rgb and m_rgb.group(4) is not None:
        try:
            return float(m_rgb.group(4)) <= 0.01
        except ValueError:
            return False
    m_hex = HEX_COLOR_RE.match(s)
    if m_hex and len(m_hex.group(1)) == 8:
        return int(m_hex.group(1)[6:8], 16) <= 2
    return False


def parse_color_rgb(color: str) -> Tuple[int, int, int]:
    """Parse `#RGB`, `#RRGGBB`, `#RRGGBBAA`, or `rgb(r, g, b)` into `(r, g, b)` 0..255."""
    s = color.strip()
    m_hex = HEX_COLOR_RE.match(s)
    if m_hex:
        h = m_hex.group(1)
        if len(h) == 3:
            return (int(h[0] * 2, 16), int(h[1] * 2, 16), int(h[2] * 2, 16))
        return (int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16))
    m_rgb = RGB_FUNC_RE.match(s)
    if m_rgb:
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
    x0 = max(0, min(img_w - 1, int(math.floor(min(p[0] for p in corners)))))
    y0 = max(0, min(img_h - 1, int(math.floor(min(p[1] for p in corners)))))
    x1 = max(x0 + 1, min(img_w, int(math.ceil(max(p[0] for p in corners)))))
    y1 = max(y0 + 1, min(img_h, int(math.ceil(max(p[1] for p in corners)))))
    if x1 <= x0 or y1 <= y0:
        return None, False

    rgb_img = image.convert("RGB") if image.mode != "RGB" else image
    crop = rgb_img.crop((x0, y0, x1, y1))
    get_data = getattr(crop, "get_flattened_data", None) or crop.getdata
    pixels = list(get_data())
    if not pixels:
        return None, False

    lums = [0.2126 * p[0] + 0.7152 * p[1] + 0.0722 * p[2] for p in pixels]
    if len(lums) >= 2 and statistics.pstdev(lums) > variance_threshold:
        return None, True

    rs = sorted(p[0] for p in pixels)
    gs = sorted(p[1] for p in pixels)
    bs = sorted(p[2] for p in pixels)
    mid = len(pixels) // 2
    return (int(rs[mid]), int(gs[mid]), int(bs[mid])), False


# ---------------------------------------------------------------------------
# Layer 1: Structural & Geometry checks
# ---------------------------------------------------------------------------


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
) -> List[GraderFinding]:
    """Evaluate Layer 1 structural/geometry invariants."""
    findings: List[GraderFinding] = []
    visible_nodes = [n for n in nodes if n.visible]

    # 1a. Horizontal row midY alignment (<= 1pt)
    rows: Dict[str, List[GeometryNode]] = {}
    for node in visible_nodes:
        if node.row_group:
            rows.setdefault(node.row_group, []).append(node)

    for group_name, members in sorted(rows.items()):
        if len(members) < 2:
            continue
        mid_ys = [m.rect.mid_y for m in members]
        spread = max(mid_ys) - min(mid_ys)
        if spread > midy_tolerance_pt + 1e-6:
            findings.append(
                GraderFinding(
                    layer=1,
                    code="GEO-001",
                    severity="FAIL",
                    cell_id=cell_id,
                    element_id=group_name,
                    message=(
                        f"Row group {group_name!r} midY spread {spread:.2f}pt exceeds "
                        f"{midy_tolerance_pt:.1f}pt tolerance."
                    ),
                    metrics={"row_group": group_name, "midy_spread_pt": round(spread, 3)},
                    confidence="measured",
                )
            )

    # Track clipped ancestor rects to collapse duplicate child `layout.clip` findings
    clipped_ancestor_rects: List[Rect] = []

    def _rect_matches_clipped_ancestor(container: Optional[Rect]) -> bool:
        if container is None:
            return False
        for anc in clipped_ancestor_rects:
            if (
                abs(container.x - anc.x) <= 0.5
                and abs(container.y - anc.y) <= 0.5
                and abs(container.width - anc.width) <= 0.5
                and abs(container.height - anc.height) <= 0.5
            ):
                return True
        return False

    # 1b. Clipping & overflow (`layout.clip`, legacy alias CLIP-001) + interactive target + a11y name + CJK
    for node in visible_nodes:
        r = node.rect
        if r.width < 0 or r.height < 0:
            if not _rect_matches_clipped_ancestor(node.container):
                findings.append(
                    GraderFinding(
                        layer=1,
                        code="layout.clip",
                        severity="FAIL",
                        cell_id=cell_id,
                        element_id=node.element_id,
                        message=f"Negative bounds for {node.element_id!r}: {r.width}x{r.height}.",
                        confidence="measured",
                        legacy_alias="CLIP-001",
                    )
                )
                clipped_ancestor_rects.append(r)
            continue

        node_clipped = False
        if not _rect_matches_clipped_ancestor(node.container):
            if viewport is not None and (
                r.x < viewport.x - clip_epsilon_pt
                or r.y < viewport.y - clip_epsilon_pt
                or r.right > viewport.right + clip_epsilon_pt
                or r.bottom > viewport.bottom + clip_epsilon_pt
            ):
                findings.append(
                    GraderFinding(
                        layer=1,
                        code="layout.clip",
                        severity="FAIL",
                        cell_id=cell_id,
                        element_id=node.element_id,
                        message=(
                            f"Element {node.element_id!r} overflows viewport "
                            f"({r.x:.1f},{r.y:.1f},{r.width:.1f},{r.height:.1f} vs "
                            f"{viewport.width:.1f}x{viewport.height:.1f})."
                        ),
                        metrics={"rect": asdict(r), "viewport": asdict(viewport)},
                        confidence="measured",
                        legacy_alias="CLIP-001",
                    )
                )
                node_clipped = True
            elif node.container is not None and (
                r.x < node.container.x - clip_epsilon_pt
                or r.y < node.container.y - clip_epsilon_pt
                or r.right > node.container.right + clip_epsilon_pt
                or r.bottom > node.container.bottom + clip_epsilon_pt
            ):
                findings.append(
                    GraderFinding(
                        layer=1,
                        code="layout.clip",
                        severity="FAIL",
                        cell_id=cell_id,
                        element_id=node.element_id,
                        message=f"Element {node.element_id!r} clips outside its parent container.",
                        metrics={"rect": asdict(r), "container": asdict(node.container)},
                        confidence="measured",
                        legacy_alias="CLIP-001",
                    )
                )
                node_clipped = True
            elif (
                node.scroll_width is not None
                and node.client_width is not None
                and node.scroll_width > node.client_width + clip_epsilon_pt
            ):
                findings.append(
                    GraderFinding(
                        layer=1,
                        code="layout.clip",
                        severity="FAIL",
                        cell_id=cell_id,
                        element_id=node.element_id,
                        message=(
                            f"Horizontal overflow in {node.element_id!r}: "
                            f"scrollWidth={node.scroll_width:.1f} > clientWidth={node.client_width:.1f}."
                        ),
                        metrics={"scrollWidth": node.scroll_width, "clientWidth": node.client_width},
                        confidence="measured",
                        legacy_alias="CLIP-001",
                    )
                )
                node_clipped = True

        if node_clipped:
            clipped_ancestor_rects.append(r)

        # Interactive control hit-area & accessible name checks
        role_low = node.role.lower()
        is_interactive = node.interactive is True or (
            node.interactive is None and role_low in INTERACTIVE_ROLES
        )

        if platform in (None, "web") and node.enabled and is_interactive and not node.is_inline:
            hit = node.hit_rect or node.rect
            if hit.width < min_web_target_px - 1e-6 or hit.height < min_web_target_px - 1e-6:
                findings.append(
                    GraderFinding(
                        layer=1,
                        code="web.target.hit-area",
                        severity="FAIL",
                        cell_id=cell_id,
                        element_id=node.element_id,
                        message=(
                            f"Interactive target {node.element_id!r} hit area {hit.width:.1f}x{hit.height:.1f} "
                            f"is below {min_web_target_px:.0f}x{min_web_target_px:.0f} CSS px floor."
                        ),
                        metrics={"width": hit.width, "height": hit.height, "minTargetPx": min_web_target_px},
                        confidence="measured",
                    )
                )

        if (platform is not None or node.a11y_checked or node.name is not None) and node.enabled:
            if is_interactive or role_low == "img":
                resolved_name = (node.name if node.name is not None else node.text).strip()
                if not resolved_name:
                    findings.append(
                        GraderFinding(
                            layer=1,
                            code="a11y.name.missing",
                            severity="FAIL",
                            cell_id=cell_id,
                            element_id=node.element_id,
                            message=f"Interactive/media element {node.element_id!r} ({node.role}) is missing an accessible name.",
                            metrics={"role": node.role},
                            confidence="measured",
                        )
                    )

        # 1c. Zero CJK truncation (`layout.cjk-truncation`) & CJK vertical breathing room (`layout.cjk-leading`)
        has_cjk = bool(CJK_RE.search(node.text) or (node.full_text and CJK_RE.search(node.full_text)))
        if has_cjk:
            is_clipped_text = (
                node.truncated
                or (node.full_text is not None and node.full_text != node.text)
                or node.text.rstrip().endswith(("…", "..."))
                or (
                    node.scroll_width is not None
                    and node.client_width is not None
                    and node.scroll_width > node.client_width + clip_epsilon_pt
                )
                or (
                    node.scroll_height is not None
                    and node.client_height is not None
                    and node.scroll_height > node.client_height + clip_epsilon_pt
                )
            )
            if is_clipped_text:
                findings.append(
                    GraderFinding(
                        layer=1,
                        code="layout.cjk-truncation",
                        severity="FAIL",
                        cell_id=cell_id,
                        element_id=node.element_id,
                        message=f"CJK text truncated or clipped in {node.element_id!r}: {node.text!r}.",
                        metrics={"text": node.text, "truncated": node.truncated},
                        confidence="measured",
                        legacy_alias="CJK-001",
                    )
                )
            if node.font_size_pt and node.line_height_pt and node.font_size_pt > 0:
                ratio = node.line_height_pt / node.font_size_pt
                if ratio < min_cjk_line_height_ratio:
                    findings.append(
                        GraderFinding(
                            layer=1,
                            code="layout.cjk-leading",
                            severity="FAIL",
                            cell_id=cell_id,
                            element_id=node.element_id,
                            message=(
                                f"CJK line-height ratio {ratio:.2f}x in {node.element_id!r} "
                                f"is below {min_cjk_line_height_ratio:.2f}x minimum."
                            ),
                            metrics={"line_height_ratio": round(ratio, 3)},
                            confidence="measured",
                            legacy_alias="CJK-002",
                        )
                    )

    return findings


# ---------------------------------------------------------------------------
# Layer 2: Contrast (WCAG 2.2 AA + APCA Lc) & Non-blank Image Entropy
# ---------------------------------------------------------------------------


def compute_image_entropy(image_path: Path) -> float:
    """Compute Shannon entropy (bits, 0.0..8.0) of a PNG/image's grayscale luminance histogram."""
    if Image is None:
        raise RuntimeError("Pillow (PIL) is required to compute image entropy.")
    with Image.open(image_path) as img:
        gray = img.convert("L")
        hist = gray.histogram()
    total = sum(hist)
    if total == 0:
        return 0.0
    entropy = 0.0
    for count in hist:
        if count > 0:
            p = count / total
            entropy -= p * math.log2(p)
    return entropy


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
    unverifiable_count = 0
    any_contrast_fail = False

    opened_image = None
    if image_path is not None and image_path.is_file() and Image is not None:
        opened_image = Image.open(image_path)

    try:
        for node in nodes:
            if not node.visible or not node.fg_color:
                continue

            resolved_bg: str | Tuple[int, int, int] | None = None
            if not is_transparent_color(node.bg_color):
                resolved_bg = node.bg_color
            elif opened_image is not None:
                sampled_rgb, unverifiable = _sample_flattened_bg_rgb(opened_image, node.rect, to_px=to_px)
                if unverifiable:
                    unverifiable_count += 1
                    continue
                resolved_bg = sampled_rgb

            if resolved_bg is None:
                continue

            try:
                ratio = wcag_contrast_ratio(node.fg_color, resolved_bg)
                lc = apca_lc(node.fg_color, resolved_bg)
            except ValueError:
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

            bg_label = (
                f"rgb({resolved_bg[0]}, {resolved_bg[1]}, {resolved_bg[2]})"
                if isinstance(resolved_bg, tuple)
                else resolved_bg
            )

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

    entropy_val: Optional[float] = None
    if image_path is not None:
        if not image_path.is_file():
            findings.append(
                GraderFinding(
                    layer=2,
                    code="VIS-002",
                    severity="FAIL",
                    cell_id=cell_id,
                    message=f"Captured image missing: {image_path}",
                    confidence="measured",
                )
            )
        elif Image is not None:
            entropy_val = compute_image_entropy(image_path)
            if entropy_val < min_entropy:
                findings.append(
                    GraderFinding(
                        layer=2,
                        code="VIS-002",
                        severity="FAIL",
                        cell_id=cell_id,
                        message=(
                            f"Captured frame appears blank/solid: entropy={entropy_val:.3f} "
                            f"< {min_entropy:.2f} bits."
                        ),
                        metrics={"entropy": round(entropy_val, 4)},
                        confidence="measured",
                    )
                )

    contrast_status = "UNMEASURED" if checked_pairs == 0 else ("FAIL" if any_contrast_fail else "PASS")
    metrics = {
        "checkedColorPairs": checked_pairs,
        "checkedTextPairs": checked_text_pairs,
        "checkedUIPairs": checked_ui_pairs,
        "unverifiableCount": unverifiable_count,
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


def _is_unsettled_inspect(meta: Dict[str, Any]) -> bool:
    consistency = str(meta.get("consistency") or "").lower()
    settle = str(meta.get("settle") or "").lower()
    status = str(meta.get("status") or "").upper()
    settled = meta.get("settled")
    return (
        consistency == "unstable"
        or settle == "timeout"
        or settled is False
        or status == "UNSETTLED"
    )


def grade_inspect_payload(
    payload: Dict[str, Any],
    *,
    image_path: Optional[Path] = None,
    baseline_image: Optional[Path] = None,
    baseline_os: Optional[str] = None,
    platform_override: Optional[str] = None,
    midy_tolerance_pt: float = 1.0,
    min_entropy: float = 0.5,
) -> Dict[str, Any]:
    """Grade a single `faber inspect` or raw geometry observation payload."""
    nodes, viewport, meta = extract_geometry_from_inspect(payload)
    platform = platform_override or str(meta.get("platform") or "web")

    if _is_unsettled_inspect(meta):
        return {
            "verdict": Verdict.SKIPPED.value,
            "reason": "UNSETTLED_FRAME",
            "exitCodeHint": EXIT_INFRA,
            "platform": platform,
            "consistency": meta.get("consistency"),
            "settle": meta.get("settle"),
            "summary": {
                "totalCells": 0,
                "passedCells": 0,
                "failedCells": 0,
                "reviewCells": 0,
                "findingCount": 0,
                "elementsInspected": len(nodes),
            },
            "contrast": {
                "contrastStatus": "UNMEASURED",
                "checkedColorPairs": 0,
                "minTextRatio": None,
                "minUIRatio": None,
            },
            "minFrameEntropy": None,
            "cells": [],
            "findings": [],
        }

    cell_id = str(payload.get("snapshot") or payload.get("cellId") or "inspect-frame")
    l1_findings = grade_layer1_geometry(
        nodes,
        viewport,
        cell_id=cell_id,
        platform=platform,
        midy_tolerance_pt=midy_tolerance_pt,
    )
    l2_findings, l2_metrics = grade_layer2_contrast_and_entropy(
        nodes,
        image_path,
        cell_id=cell_id,
        to_px=meta.get("toPx"),
        min_entropy=min_entropy,
    )

    l3_verdict = Verdict.SKIPPED
    l3_findings: List[GraderFinding] = []
    l3_meta: Dict[str, Any] = {"reason": "NO_BASELINE"}
    if baseline_image is not None and image_path is not None and image_path.is_file():
        l3_verdict, l3_findings, l3_meta = grade_layer3_dhash(
            image_path,
            baseline_image,
            candidate_os=platform,
            baseline_os=baseline_os or platform,
            cell_id=cell_id,
        )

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


def grade_bundle(
    bundle_dir: Path,
    *,
    baseline_dir: Optional[Path] = None,
    midy_tolerance_pt: float = 1.0,
    min_entropy: float = 0.5,
    max_pass_dhash: int = 6,
    max_review_dhash: int = 12,
) -> Dict[str, Any]:
    """Grade all cells inside an immutable EvidenceBundle directory."""
    manifest_path = bundle_dir / "capture-manifest.json"
    if not manifest_path.is_file():
        manifest_path = bundle_dir / "receipt.json"
    if not manifest_path.is_file():
        return {
            "verdict": Verdict.INFRA_ERROR.value,
            "exitCodeHint": EXIT_INFRA,
            "bundleDir": str(bundle_dir),
            "contrast": {
                "contrastStatus": "UNMEASURED",
                "checkedColorPairs": 0,
                "minTextRatio": None,
                "minUIRatio": None,
            },
            "findings": [
                GraderFinding(
                    layer=1,
                    code="INFRA-MANIFEST-MISSING",
                    severity="FAIL",
                    message=f"No capture-manifest.json or receipt.json in {bundle_dir}.",
                ).to_dict()
            ],
            "cells": [],
        }

    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    if manifest.get("status") == "SKIPPED" or manifest.get("verdict") == Verdict.SKIPPED.value:
        return {
            "verdict": Verdict.SKIPPED.value,
            "reason": manifest.get("reason", "UNSUPPORTED_ENV"),
            "bundleDir": str(bundle_dir),
            "contrast": {
                "contrastStatus": "UNMEASURED",
                "checkedColorPairs": 0,
                "minTextRatio": None,
                "minUIRatio": None,
            },
            "findings": [],
            "cells": [],
        }

    candidate_os = str(manifest.get("platform") or manifest.get("os") or "unknown")
    baseline_os: Optional[str] = None
    if baseline_dir is not None:
        base_meta = baseline_dir / "baseline.json"
        if base_meta.is_file():
            try:
                baseline_os = str(json.loads(base_meta.read_text(encoding="utf-8")).get("platform") or "")
            except Exception:
                baseline_os = None
        if not baseline_os:
            baseline_os = candidate_os

    cells_data = manifest.get("cells", [])
    all_findings: List[GraderFinding] = []
    cell_reports: List[Dict[str, Any]] = []
    cell_verdicts: List[Verdict] = []

    min_text_ratio: Optional[float] = None
    min_ui_ratio: Optional[float] = None
    total_color_pairs = 0
    any_contrast_fail = False
    min_frame_entropy: Optional[float] = None

    for cell in cells_data:
        cell_id = str(cell.get("id") or cell.get("cell_id") or "cell")
        image_rel = cell.get("image") or cell.get("screenshot")
        geom_rel = cell.get("geometry") or cell.get("axTree") or cell.get("domBounds")

        image_path = (bundle_dir / image_rel) if image_rel else None
        geom_path = (bundle_dir / geom_rel) if geom_rel else None

        nodes: List[GeometryNode] = []
        viewport: Optional[Rect] = None
        to_px: Optional[Sequence[float]] = None
        if geom_path and geom_path.is_file():
            gdata = json.loads(geom_path.read_text(encoding="utf-8"))
            if _is_unsettled_inspect({**gdata, **cell}):
                cell_verdicts.append(Verdict.SKIPPED)
                cell_reports.append(
                    {
                        "cellId": cell_id,
                        "verdict": Verdict.SKIPPED.value,
                        "reason": "UNSETTLED_FRAME",
                        "layer1Issues": 0,
                        "layer2Metrics": {
                            "checkedColorPairs": 0,
                            "contrastStatus": "UNMEASURED",
                            "minTextRatio": None,
                            "minUIRatio": None,
                            "minApcaAbsLc": None,
                            "entropy": None,
                        },
                        "layer3": {"verdict": Verdict.SKIPPED.value, "reason": "UNSETTLED_FRAME"},
                    }
                )
                continue
            nodes, viewport, gmeta = extract_geometry_from_inspect(
                {**gdata, "platform": gdata.get("platform") or candidate_os}
            )
            to_px = gmeta.get("toPx")

        l1_findings = grade_layer1_geometry(
            nodes,
            viewport,
            cell_id=cell_id,
            platform=candidate_os if candidate_os != "unknown" else None,
            midy_tolerance_pt=midy_tolerance_pt,
        )
        l2_findings, l2_metrics = grade_layer2_contrast_and_entropy(
            nodes,
            image_path,
            cell_id=cell_id,
            to_px=to_px,
            min_entropy=min_entropy,
        )

        total_color_pairs += int(l2_metrics.get("checkedColorPairs") or 0)
        if l2_metrics.get("contrastStatus") == "FAIL":
            any_contrast_fail = True
        if l2_metrics["minTextRatio"] is not None:
            min_text_ratio = (
                l2_metrics["minTextRatio"]
                if min_text_ratio is None
                else min(min_text_ratio, l2_metrics["minTextRatio"])
            )
        if l2_metrics["minUIRatio"] is not None:
            min_ui_ratio = (
                l2_metrics["minUIRatio"]
                if min_ui_ratio is None
                else min(min_ui_ratio, l2_metrics["minUIRatio"])
            )
        if l2_metrics["entropy"] is not None:
            min_frame_entropy = (
                l2_metrics["entropy"]
                if min_frame_entropy is None
                else min(min_frame_entropy, l2_metrics["entropy"])
            )

        l3_verdict = Verdict.SKIPPED
        l3_findings: List[GraderFinding] = []
        l3_meta: Dict[str, Any] = {"reason": "NO_BASELINE"}
        if baseline_dir is not None and image_path is not None and image_path.is_file():
            base_img = baseline_dir / f"{cell_id}.png"
            l3_verdict, l3_findings, l3_meta = grade_layer3_dhash(
                image_path,
                base_img,
                candidate_os=candidate_os,
                baseline_os=baseline_os,
                cell_id=cell_id,
                max_pass_distance=max_pass_dhash,
                max_review_distance=max_review_dhash,
            )

        cell_findings = l1_findings + l2_findings + l3_findings
        all_findings.extend(cell_findings)

        if any(f.severity == "FAIL" for f in cell_findings):
            cv = Verdict.FAIL
        elif l3_verdict == Verdict.REVIEW_REQUIRED or any(
            f.severity == "REVIEW_REQUIRED" for f in cell_findings
        ):
            cv = Verdict.REVIEW_REQUIRED
        else:
            cv = Verdict.PASS

        cell_verdicts.append(cv)
        cell_reports.append(
            {
                "cellId": cell_id,
                "verdict": cv.value,
                "layer1Issues": len(l1_findings),
                "layer2Metrics": l2_metrics,
                "layer3": {"verdict": l3_verdict.value, **l3_meta},
            }
        )

    overall = combine_verdicts(cell_verdicts)
    contrast_status = "UNMEASURED" if total_color_pairs == 0 else ("FAIL" if any_contrast_fail else "PASS")
    return {
        "verdict": overall.value,
        "platform": candidate_os,
        "bundleDir": str(bundle_dir),
        "summary": {
            "totalCells": len(cell_reports),
            "passedCells": sum(1 for c in cell_reports if c["verdict"] == Verdict.PASS.value),
            "failedCells": sum(1 for c in cell_reports if c["verdict"] == Verdict.FAIL.value),
            "reviewCells": sum(1 for c in cell_reports if c["verdict"] == Verdict.REVIEW_REQUIRED.value),
            "findingCount": len(all_findings),
        },
        "contrast": {
            "contrastStatus": contrast_status,
            "checkedColorPairs": total_color_pairs,
            "minTextRatio": round(min_text_ratio, 3) if min_text_ratio is not None else None,
            "minUIRatio": round(min_ui_ratio, 3) if min_ui_ratio is not None else None,
        },
        "minFrameEntropy": round(min_frame_entropy, 4) if min_frame_entropy is not None else None,
        "cells": cell_reports,
        "findings": [f.to_dict() for f in all_findings],
    }


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber Layer 3 Evidence Grader")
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
        payload = json.loads(args.geometry_json.read_text(encoding="utf-8"))
        base_img = args.baseline if (args.baseline and args.baseline.is_file()) else None
        report = grade_inspect_payload(
            payload,
            image_path=args.image,
            baseline_image=base_img,
            platform_override=args.platform,
            midy_tolerance_pt=args.midy_tolerance,
            min_entropy=args.min_entropy,
        )
    elif args.bundle_dir is not None:
        report = grade_bundle(
            args.bundle_dir,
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
