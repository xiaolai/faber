"""Color parsing, WCAG 2.2 AA & APCA Lc contrast math, and Layer 2 entropy/contrast grading."""

from __future__ import annotations

import math
import re
import statistics
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

try:
    from PIL import Image
except ImportError:  # pragma: no cover - Pillow is optional fallback
    Image = None  # type: ignore[assignment]

if __package__ in (None, ""):
    from geometry import GeometryNode, GraderFinding, Rect  # type: ignore[import-not-found]
else:
    from .geometry import GeometryNode, GraderFinding, Rect

HEX_COLOR_RE = re.compile(r"^#?([0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$")
RGB_FUNC_RE = re.compile(
    r"rgba?\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})(?:\s*,\s*([\d.]+))?\s*\)",
    re.IGNORECASE,
)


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
    stable = sum(max(abs(ch - m) for ch, m in zip(pixel, medians)) <= 10 for pixel in pixels)
    if stable < 0.7 * len(pixels) and any(statistics.pstdev(col) > variance_threshold for col in channels):
        return None, True
    return medians, False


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
                        skipped_samples.append({
                            "code": "contrast.unverifiable",
                            "elementId": node.element_id,
                            "reason": "HIGH_VARIANCE" if noisy else "NO_VISIBLE_PIXELS",
                        })
                        continue
                    sampled_count += 1
                else:
                    continue

                if alpha < 1:
                    fg = tuple(round(c * alpha + bg * (1 - alpha)) for c, bg in zip(fg, resolved_bg))
                ratio = wcag_contrast_ratio(fg, resolved_bg)
                lc = apca_lc(fg, resolved_bg)
            except ValueError:
                skipped_samples.append({
                    "code": "contrast.unverifiable",
                    "elementId": node.element_id,
                    "reason": "UNSUPPORTED_COLOR",
                })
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
