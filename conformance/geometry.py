"""Geometry extraction and Layer 1 layout/accessibility metrics for Faber conformance grading."""

from __future__ import annotations

if __package__ in (None, ""):
    from core_adapter import evaluate
else:
    from .core_adapter import evaluate

import math
import re
from dataclasses import asdict, dataclass, field
from enum import Enum
from typing import Any, Dict, Iterable, List, Optional, Sequence, Tuple

CJK_RE = re.compile(r"[\u4e00-\u9fff\u3040-\u30ff\uac00-\ud7af]")

INTERACTIVE_ROLES = frozenset({
    "button", "link", "a", "menuitem", "menuitemcheckbox", "menuitemradio",
    "tab", "checkbox", "radio", "switch", "combobox", "slider", "spinbutton",
    "textbox", "searchbox", "input", "select", "textarea", "option",
    "axbutton", "axlink", "axcheckbox", "axradiobutton", "axtextfield",
    "gtkbutton", "gtktogglebutton", "splitbutton", "push button",
})

# WorkbenchMetrics uses guest logical units. Image scale is applied only
# when sampling pixels. Linux buttons have a separate allocation rule.
TARGET_FLOORS: Dict[str, Tuple[int, str]] = {
    "macos": (28, "pt"), "windows": (28, "DIP"), "ios": (44, "pt"),
    "android": (48, "dp"), "harmony": (48, "vp"), "web": (24, "CSS px"),
}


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
    def right(self) -> float: return self.x + self.width
    @property
    def bottom(self) -> float: return self.y + self.height
    @property
    def mid_x(self) -> float: return self.x + self.width / 2.0
    @property
    def mid_y(self) -> float: return self.y + self.height / 2.0

    @classmethod
    def from_dict(cls, data: Dict[str, Any]) -> "Rect":
        rect = cls(
            x=float(data.get("x", 0.0)), y=float(data.get("y", 0.0)),
            width=float(data.get("width", data.get("w", 0.0))),
            height=float(data.get("height", data.get("h", 0.0))),
        )
        if rect.width < 0 or rect.height < 0 or not all(
            math.isfinite(v) for v in (rect.x, rect.y, rect.right, rect.bottom)
        ):
            raise ValueError("Non-finite geometry or negative size")
        return rect


def _opt_float(val: Any) -> Optional[float]:
    if val is None:
        return None
    try:
        number = float(val)
        return number if math.isfinite(number) else None
    except (TypeError, ValueError):
        return None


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
        cls, data: Dict[str, Any], *, a11y_checked: bool = False, inherited_container: Optional[Rect] = None,
    ) -> "GeometryNode":
        rect_data = next((data[k] for k in ("rect", "frame", "bounds") if data.get(k) is not None), data)
        hit_data = data.get("hit", data.get("hitRect"))
        container_data = data.get("container", data.get("parentRect"))
        for box in (rect_data if rect_data is not data else None, hit_data, container_data):
            if box is not None and (
                not isinstance(box, dict) or not ("width" in box or "w" in box) or not ("height" in box or "h" in box)
            ):
                raise ValueError("Expected width and height for the supplied rectangle")
        resolved_container = Rect.from_dict(container_data) if isinstance(container_data, dict) else inherited_container
        raw_text = str(data.get("text") or data.get("title") or data.get("label") or "")
        has_explicit_name = any(k in data for k in ("name", "ariaLabel", "aria_label", "accessibilityLabel", "alt"))
        resolved_name: Optional[str] = None
        if has_explicit_name or a11y_checked:
            resolved_name = str(
                data.get("name") or data.get("ariaLabel") or data.get("aria_label")
                or data.get("accessibilityLabel") or data.get("alt")
                or data.get("title") or data.get("label") or data.get("text") or ""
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
        active_style = data.get("activeStyle") if isinstance(data.get("activeStyle"), dict) else {}
        interactive_flag: Optional[bool] = bool(raw_interactive) if raw_interactive is not None else None

        return cls(
            element_id=str(
                data.get("ref") or data.get("id") or data.get("element_id")
                or data.get("identifier") or data.get("nativeId") or "unknown"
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
            fg_color=(active_style.get("fgColor") or data.get("fgColor") or data.get("fg_color")
                      or data.get("color") or data.get("foregroundColor")),
            bg_color=(active_style.get("bgColor") or data.get("bgColor") or data.get("bg_color")
                      or data.get("backgroundColor") or data.get("background")),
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
            decorative=(data.get("alt") == "" or data.get("decorative") is True
                        or str(data.get("ariaHidden", data.get("aria-hidden", ""))).lower() == "true"),
            allows_overlap=bool(data.get("allowsOverlap") or data.get("layered")),
            ignores_safe_area=bool(data.get("ignoresSafeArea")),
            custom_min_height=(
                (data.get("customMinHeight") is not None and data.get("customMinHeight") is not False)
                or data.get("cssMinHeight") is not None
            ),
            adwaita_default_height=_opt_float(data.get("adwaitaDefaultHeight", data.get("adwaitaDefaultHeightPx"))),
            allocated_height=_opt_float(data.get("allocatedHeight", data.get("allocatedHeightPx"))),
            has_bounds=("width" in rect_data or "w" in rect_data) and ("height" in rect_data or "h" in rect_data),
        )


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
            if not isinstance(item, dict) or not any(
                k in item for k in ("role", "tag", "bounds", "frame", "rect", "width", "w")
            ):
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


def _outside(rect: Rect, box: Rect, epsilon: float, scroll_x: bool = False, scroll_y: bool = False) -> bool:
    return evaluate("clip", rect.x, rect.y, rect.right, rect.bottom,
                    box.x, box.y, box.right, box.bottom, epsilon, scroll_x, scroll_y)


def _overlaps(a: Rect, b: Rect, epsilon: float) -> bool:
    return evaluate("overlap", a.x, a.y, a.right, a.bottom,
                    b.x, b.y, b.right, b.bottom, epsilon, False, False)


def _clip_findings(
    nodes: Sequence[GeometryNode], viewport: Optional[Rect], platform: str,
    cell_id: str, epsilon: float, work_area: Optional[Rect],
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
        elif (
            not node.scrolls_x and node.scroll_width is not None and node.client_width is not None
            and node.scroll_width > node.client_width + epsilon
        ):
            reason = "has unintended horizontal overflow"
            metrics.update(scrollWidth=node.scroll_width, clientWidth=node.client_width)
        elif (
            node.clips_y and not node.scrolls_y and node.scroll_height is not None and node.client_height is not None
            and node.scroll_height > node.client_height + epsilon
        ):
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
    nodes: Sequence[GeometryNode], viewport: Optional[Rect] = None, *, cell_id: str = "",
    platform: Optional[str] = None, midy_tolerance_pt: float = 1.0, clip_epsilon_pt: float = 0.5,
    min_cjk_line_height_ratio: float = 1.35, min_web_target_px: float = 24.0,
    safe_area: Optional[Rect] = None, work_area: Optional[Rect] = None,
    occlusions: Sequence[Rect] = (), input_mode: Optional[str] = None,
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
                (safe_area and _outside(hit, safe_area, clip_epsilon_pt))
                or any(_overlaps(hit, blocked, clip_epsilon_pt) for blocked in occlusions)
            ):
                findings.append(GraderFinding(
                    1, "layout.safe-area", "FAIL",
                    f"Target {node.element_id!r} intersects system chrome or a hinge.",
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
            node.truncated
            or (node.full_text is not None and node.full_text != text)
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
