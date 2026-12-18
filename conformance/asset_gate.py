#!/usr/bin/env python3
"""Binary and icon asset gate for `faber audit --assets`.

Measures the same optical floors FaberCore already uses in Icon Studio:
Dock and tray ink must cover 72–86% of the canvas, a menu-bar template
must be a pure alpha mask, 18pt strokes must keep at least 60% of their
ink, Android foreground ink must stay inside the 66/108dp safe circle,
Windows icons must be unplated, HarmonyOS icons must be layered, and
Linux icons must be a scalable hicolor SVG without a baked plate.
"""

from __future__ import annotations

import argparse
import io
import json
import struct
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
    from conformance.analyzers.common import (  # type: ignore[import-not-found]
        is_full_path_excluded,
        load_faber_yaml_config,
        walk_files,
    )
else:
    from .analyzers.common import is_full_path_excluded, load_faber_yaml_config, walk_files

TRIM_ALPHA = 12
INK_MIN = 0.72
INK_MAX = 0.86
STROKE_SURVIVAL_MIN = 0.60
ANDROID_OVERFLOW_MAX = 0.02
WEB_COVERAGE_MIN = 0.35
PLATFORMS = ("macos", "ios", "windows", "android", "harmonyos", "linux", "web")

try:
    from PIL import Image
except ImportError:  # pragma: no cover - exercised only when Pillow is absent
    Image = None  # type: ignore


def _resample_box():
    resampling = getattr(Image, "Resampling", Image)
    return getattr(resampling, "BOX")


def _require_pillow() -> None:
    if Image is None:
        raise RuntimeError("Pillow is required to measure icon ink.")


def write_png(path: Path, image: "Image.Image") -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    image.save(path, "PNG")


def blank(size: int) -> "Image.Image":
    _require_pillow()
    return Image.new("RGBA", (size, size), (0, 0, 0, 0))


def write_ico(path: Path, image: "Image.Image") -> None:
    """Write a single-frame PNG-compressed ICO."""
    _require_pillow()
    buffer = io.BytesIO()
    image.save(buffer, "PNG")
    payload = buffer.getvalue()
    size = image.size[0]
    width = 0 if size >= 256 else size
    height = 0 if image.size[1] >= 256 else image.size[1]
    header = struct.pack("<HHH", 0, 1, 1)
    entry = struct.pack("<BBBBHHII", width, height, 0, 0, 1, 32, len(payload), 22)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(header + entry + payload)


def _open_rgba(path: Path) -> "Image.Image":
    _require_pillow()
    with Image.open(path) as image:
        return image.convert("RGBA")


def _ico_frame(path: Path) -> "Image.Image":
    data = path.read_bytes()
    if len(data) < 22:
        raise ValueError("ICO header is too short")
    reserved, kind, count = struct.unpack_from("<HHH", data, 0)
    if reserved != 0 or kind not in (1, 2) or count < 1:
        raise ValueError("Not an ICO or CUR file")
    best: Optional[Tuple[int, int, int]] = None
    for index in range(count):
        width, height, _colors, _reserved, _planes, _bits, nbytes, offset = struct.unpack_from(
            "<BBBBHHII", data, 6 + 16 * index
        )
        area = (width or 256) * (height or 256)
        if best is None or area > best[0]:
            best = (area, offset, nbytes)
    assert best is not None
    blob = data[best[1] : best[1] + best[2]]
    if not blob.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError("ICO frame is not PNG-compressed")
    _require_pillow()
    with Image.open(io.BytesIO(blob)) as image:
        return image.convert("RGBA")


def optical_ink_ratio(image: "Image.Image") -> float:
    """Major-axis trimmed ink size divided by the canvas major axis."""
    width, height = image.size
    pixels = image.convert("RGBA").load()
    min_x, min_y, max_x, max_y = width, height, -1, -1
    for y in range(height):
        for x in range(width):
            if pixels[x, y][3] > TRIM_ALPHA:
                min_x = min(min_x, x)
                min_y = min(min_y, y)
                max_x = max(max_x, x)
                max_y = max(max_y, y)
    if max_x < 0 or max(width, height) == 0:
        return 0.0
    return max(max_x - min_x + 1, max_y - min_y + 1) / max(width, height)


def _pixels(image: "Image.Image"):
    image = image.convert("RGBA")
    reader = getattr(image, "get_flattened_data", None)
    return list(reader() if reader else image.getdata())


def template_is_pure(image: "Image.Image") -> bool:
    pixels = _pixels(image)
    saw_ink = False
    for red, green, blue, alpha in pixels:
        if alpha > TRIM_ALPHA:
            saw_ink = True
            if red != green or red != blue:
                return False
    return saw_ink


def stroke_survival_18(image: "Image.Image") -> float:
    """Share of opaque ink that remains at alpha >= 64 after an 18px box downsample."""
    source = image.convert("RGBA")
    width, height = source.size
    if width == 0 or height == 0:
        return 1.0
    reduced = source.resize((18, 18), _resample_box())
    src = _pixels(source)
    dst = _pixels(reduced)
    total = 0
    live = 0
    for y in range(height):
        low_y = min(17, (y * 18) // height)
        row = y * width
        for x in range(width):
            if src[row + x][3] >= 128:
                total += 1
                low_x = min(17, (x * 18) // width)
                if dst[low_y * 18 + low_x][3] >= 64:
                    live += 1
    if total == 0:
        return 1.0
    return live / total


def android_safe_overflow(image: "Image.Image") -> float:
    """Fraction of ink outside the centered 66/108dp circle, sampled at 128px."""
    sampled = image.convert("RGBA").resize((128, 128), _resample_box())
    pixels = sampled.load()
    radius = (66.0 / 108.0) * 0.5 * 128.0
    limit = radius * radius
    total = 0
    outside = 0
    for y in range(128):
        dy = (y + 0.5) - 64.0
        for x in range(128):
            if pixels[x, y][3] > TRIM_ALPHA:
                total += 1
                dx = (x + 0.5) - 64.0
                if dx * dx + dy * dy > limit:
                    outside += 1
    if total == 0:
        return 1.0
    return outside / total


def web_ink_coverage(image: "Image.Image") -> float:
    small = image.convert("RGBA").resize((16, 16), _resample_box())
    pixels = small.load()
    min_x, min_y, max_x, max_y = 16, 16, -1, -1
    for y in range(16):
        for x in range(16):
            if pixels[x, y][3] > TRIM_ALPHA:
                min_x = min(min_x, x)
                min_y = min(min_y, y)
                max_x = max(max_x, x)
                max_y = max(max_y, y)
    if max_x < 0:
        return 0.0
    return ((max_x - min_x + 1) * (max_y - min_y + 1)) / 256.0


def corners_are_transparent(image: "Image.Image") -> bool:
    pixels = image.convert("RGBA").load()
    width, height = image.size
    points = ((0, 0), (width - 1, 0), (0, height - 1), (width - 1, height - 1))
    return all(pixels[x, y][3] <= TRIM_ALPHA for x, y in points)


def svg_is_plated(text: str) -> bool:
    import re

    view = re.search(r'viewBox=["\']\s*0(?:\.0)?\s+0(?:\.0)?\s+([\d.]+)\s+([\d.]+)', text)
    canvas = float(view.group(1)) if view else 0.0
    if canvas <= 0:
        sized = re.search(r'\bwidth=["\']([\d.]+)', text)
        canvas = float(sized.group(1)) if sized else 100.0
    for match in re.finditer(r"<rect\b([^>]*)>", text):
        attrs = match.group(1)
        def number(name: str) -> float:
            found = re.search(rf'\b{name}=["\']([\d.]+)', attrs)
            return float(found.group(1)) if found else 0.0
        if number("width") >= canvas * 0.9 and number("height") >= canvas * 0.9 and number("rx") >= canvas * 0.08:
            return True
    return False


def svg_is_scalable(text: str) -> bool:
    return "viewBox=" in text or ("width=" in text and "height=" in text)


def _check(
    checks: List[Dict[str, Any]],
    *,
    check_id: str,
    platform: str,
    path: Path,
    ok: bool,
    detail: str,
    metric: Optional[float] = None,
) -> None:
    item: Dict[str, Any] = {
        "id": check_id,
        "platform": platform,
        "status": "PASS" if ok else "FAIL",
        "path": str(path),
        "detail": detail,
    }
    if metric is not None:
        item["metric"] = round(metric, 4)
    checks.append(item)


def _rel(path: Path, root: Path) -> str:
    return path.relative_to(root).as_posix().lower()


def _inside_icon_bundle(path: Path, root: Path) -> bool:
    try:
        parts = path.relative_to(root).parts[:-1]
    except ValueError:
        parts = path.parts[:-1]
    return any(part.lower().endswith(".icon") for part in parts)


def _is_background_name(name: str) -> bool:
    low = name.lower()
    stem = Path(low).stem
    return (
        "background" in low
        or stem == "bg"
        or stem.startswith(("bg_", "bg-"))
        or stem.endswith(("_bg", "-bg"))
    )


def _icon_bundle_platforms(icon_json: Path) -> Tuple[bool, bool]:
    """Return (supports_macos, supports_ios) from an Apple .icon bundle's icon.json."""
    try:
        payload = json.loads(icon_json.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return (True, True)
    if not isinstance(payload, dict):
        return (True, True)
    sp = payload.get("supported-platforms")
    if not isinstance(sp, dict):
        return (True, True)
    squares = sp.get("squares")
    if squares == "shared" or squares is None:
        return (True, True)
    if isinstance(squares, list):
        lowered = {str(item).lower() for item in squares}
        return ("macos" in lowered, "ios" in lowered)
    if isinstance(squares, str):
        low = squares.lower()
        return ("macos" in low or low == "shared", "ios" in low or low == "shared")
    return (True, True)


def _is_web_icon_path(rel: str, name: str) -> bool:
    ext = Path(name).suffix.lower()
    if ext not in {".png", ".ico", ".svg"}:
        return False
    if name in {"favicon.png", "favicon.ico", "favicon.svg"} or name.startswith("apple-touch-icon"):
        return True
    rel_slash = f"/{rel}"
    if any(seg in rel_slash for seg in ("/public/icons/", "/public/brand/", "/static/icons/", "/static/brand/")):
        return True
    if ext != ".ico" and (rel.startswith(("app/icon", "src/app/icon", "web/app/icon", "web/src/app/icon"))):
        return True
    if "/web/" in rel_slash and ext == ".png":
        return True
    if rel.startswith(("public/", "static/")) and any(
        tok in name for tok in ("favicon", "icon", "apple-touch-icon", "maskable", "pwa", "logo")
    ):
        return True
    return False


def _is_harmony_icon_path(rel: str, name: str) -> bool:
    if name == "layered_image.json":
        return True
    if name not in {"foreground.png", "background.png", "app_icon.png", "app_icon_512.png"}:
        return False
    rel_slash = f"/{rel}"
    return (
        "harmony" in rel
        or "/appscope/resources/base/media/" in rel_slash
        or "/entry/src/main/resources/base/media/" in rel_slash
        or "/resources/base/media/" in rel_slash
    )


def _manifest_web_icons(manifest_path: Path, root: Path) -> List[Path]:
    icons: List[Path] = []
    try:
        payload = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return icons
    if not isinstance(payload, dict) or not isinstance(payload.get("icons"), list):
        return icons
    search_bases = [manifest_path.parent, root / "public", root]
    for entry in payload["icons"]:
        if not isinstance(entry, dict):
            continue
        src = entry.get("src")
        if not isinstance(src, str) or not src.strip():
            continue
        cleaned = src.strip().lstrip("/")
        for base in search_bases:
            candidate = (base / cleaned).resolve()
            if candidate.is_file():
                icons.append(candidate)
                break
    return icons


def discover(root: Path) -> Dict[str, List[Path]]:
    found: Dict[str, List[Path]] = {name: [] for name in PLATFORMS}
    found["tray"] = []
    if not root.is_dir():
        return found
    root_resolved = root.resolve()
    cfg = load_faber_yaml_config(root_resolved)
    web_seen: set[Path] = set()

    def add_web(p: Path) -> None:
        resolved = p.resolve()
        if resolved not in web_seen:
            web_seen.add(resolved)
            found["web"].append(p)

    for path in walk_files(root_resolved, extra_excludes=cfg["exclude"], manifest_dir=cfg["manifest_dir"]):
        rel = _rel(path, root_resolved)
        name = path.name.lower()
        if name in {"manifest.webmanifest", "manifest.json"}:
            for icon_path in _manifest_web_icons(path, root_resolved):
                if not is_full_path_excluded(icon_path, root_resolved, cfg["exclude"], cfg["manifest_dir"]):
                    add_web(icon_path)
            continue
        if path.parent.name.lower().endswith(".icon") and name == "icon.json":
            has_macos, has_ios = _icon_bundle_platforms(path)
            if has_macos:
                found["macos"].append(path)
            if has_ios:
                found["ios"].append(path)
            continue
        if _inside_icon_bundle(path, root_resolved):
            if name.endswith(".png") and ("tray" in name or "menubar" in name):
                found["tray"].append(path)
            continue
        if _is_web_icon_path(rel, name):
            add_web(path)
        elif name.endswith(".ico"):
            found["windows"].append(path)
        elif "hicolor" in rel and name.endswith(".svg"):
            found["linux"].append(path)
        elif name.endswith(".png") and "foreground" in name and any(token in rel for token in ("android", "mipmap", "adaptive")):
            found["android"].append(path)
        elif _is_harmony_icon_path(rel, name):
            found["harmonyos"].append(path)
        elif name.endswith(".png") and ("/ios/" in f"/{rel}" or "appiconset" in rel):
            found["ios"].append(path)
        elif name.endswith(".png") and (name in {"dock.png", "appicon.png"} or "/macos/" in f"/{rel}" or name.startswith("dock")):
            if "tray" in name or "menubar" in name:
                found["tray"].append(path)
            else:
                found["macos"].append(path)
        elif name.endswith(".png") and ("tray" in name or "menubar" in name):
            found["tray"].append(path)
    return found


def _ink_ok(ratio: float) -> bool:
    return INK_MIN <= ratio <= INK_MAX


def audit_assets(root: Path, platform: Optional[str] = None) -> Dict[str, Any]:
    """Audit icon binaries under `root`. Missing families are skipped unless requested."""
    requested = None
    if platform:
        alias = {"harmony": "harmonyos", "apple": "macos", "win": "windows"}
        requested = alias.get(platform, platform)
        if requested not in PLATFORMS:
            raise ValueError(f"Unknown platform '{platform}'")
    if not root.exists() or not root.is_dir():
        return _report(root, "INFRA", [{"id": "ASSETS-UNREADABLE", "platform": requested or "all", "status": "FAIL", "path": str(root), "detail": "Asset root is not a directory."}])

    if Image is None:
        return _report(root, "INFRA", [{"id": "ASSETS-PILLOW", "platform": "all", "status": "FAIL", "path": str(root), "detail": "Pillow is not installed."}])

    found = discover(root)
    checks: List[Dict[str, Any]] = []
    active = [requested] if requested else list(PLATFORMS)

    def want(name: str) -> bool:
        return requested is None or requested == name

    if want("macos"):
        _audit_apple_dock(found["macos"], checks, "macos", "APPLE-DOCK-INK")
        _audit_tray(found["tray"], checks)
    if want("ios"):
        _audit_apple_dock(found["ios"], checks, "ios", "IOS-ICON-INK")
    if want("windows"):
        _audit_windows(found["windows"], checks)
    if want("android"):
        _audit_android(found["android"], checks)
    if want("harmonyos"):
        _audit_harmony(found["harmonyos"], checks)
    if want("linux"):
        _audit_linux(found["linux"], checks)
    if want("web"):
        _audit_web(found["web"], checks)

    for name in active:
        files = found["tray"] if name == "macos" else found[name]
        if requested == name and not files and not (name == "macos" and found["macos"]):
            checks.append({
                "id": f"{name.upper()}-ASSETS-MISSING",
                "platform": name,
                "status": "FAIL",
                "path": str(root),
                "detail": f"No {name} icon assets were found.",
            })

    failures = [item for item in checks if item["status"] == "FAIL"]
    if any(item["id"] == "ASSETS-PILLOW" for item in checks):
        status = "INFRA"
    elif not checks:
        status = "FAIL"
        checks.append({
            "id": "ASSETS-NONE",
            "platform": "all",
            "status": "FAIL",
            "path": str(root),
            "detail": "No recognizable icon assets were found.",
        })
        failures = checks
    else:
        status = "FAIL" if failures else "PASS"
    return _report(root, status, checks)


def _report(root: Path, status: str, checks: List[Dict[str, Any]]) -> Dict[str, Any]:
    exit_code = {"PASS": 0, "FAIL": 1, "INFRA": 3}[status]
    return {
        "schemaVersion": "1.0",
        "status": status,
        "exitCode": exit_code,
        "root": str(root),
        "failureCount": sum(1 for item in checks if item["status"] == "FAIL"),
        "checks": checks,
    }


def _audit_apple_dock(paths: Sequence[Path], checks: List[Dict[str, Any]], platform: str, check_id: str) -> None:
    for path in paths:
        if path.name == "icon.json":
            _audit_icon_bundle(path, checks, platform, check_id)
            continue
        if path.suffix.lower() != ".png":
            continue
        image = _open_rgba(path)
        ratio = optical_ink_ratio(image)
        _check(
            checks, check_id=check_id, platform=platform, path=path,
            ok=_ink_ok(ratio), metric=ratio,
            detail=f"optical ink {ratio:.3f} {'is inside' if _ink_ok(ratio) else 'is outside'} 0.72...0.86",
        )
        if "bezel" in path.name.lower() and "rim" in path.name.lower():
            _check(checks, check_id="APPLE-ICON-BEZEL-RIM", platform=platform, path=path, ok=False, detail="Bezel rim artwork is baked into the icon.")


def _resolve_icon_bundle_foreground(icon_json: Path, groups: List[Any]) -> Tuple[Optional[Path], float]:
    """Resolve the frontmost non-background foreground asset and optional position.scale from icon.json."""
    bundle_dir = icon_json.parent
    excluded_bg_names: set[str] = set()
    for group in groups:
        if not isinstance(group, dict):
            continue
        group_name = str(group.get("name", ""))
        group_is_bg = _is_background_name(group_name)
        layers = group.get("layers")
        if not isinstance(layers, list):
            continue
        for layer in layers:
            if not isinstance(layer, dict):
                continue
            layer_name = str(layer.get("name", ""))
            image_name = layer.get("image-name")
            if not isinstance(image_name, str) or not image_name.strip():
                continue
            if group_is_bg or _is_background_name(layer_name) or _is_background_name(image_name):
                excluded_bg_names.add(Path(image_name).name.lower())
                continue
            if "bezel" in image_name.lower():
                continue
            for candidate in (bundle_dir / "Assets" / image_name, bundle_dir / image_name):
                if candidate.is_file():
                    scale = 1.0
                    pos = layer.get("position")
                    if isinstance(pos, dict) and isinstance(pos.get("scale"), (int, float)):
                        raw_scale = float(pos["scale"])
                        if 0.0 <= raw_scale <= 1.5:
                            scale = raw_scale
                    return candidate, scale
    return _first_png(bundle_dir, excluded_names=excluded_bg_names), 1.0


def _audit_icon_bundle(icon_json: Path, checks: List[Dict[str, Any]], platform: str, check_id: str) -> None:
    try:
        payload = json.loads(icon_json.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        _check(checks, check_id=check_id, platform=platform, path=icon_json, ok=False, detail=f"icon.json is unreadable: {error}")
        return
    groups = payload.get("groups") if isinstance(payload, dict) else None
    if not isinstance(groups, list) or not groups:
        _check(checks, check_id=check_id, platform=platform, path=icon_json, ok=False, detail="icon.json needs ordered groups.")
        return
    names = " ".join(str(group.get("name", "")) for group in groups if isinstance(group, dict)).lower()
    if "bezel" in names or "titanium bezel" in names:
        _check(checks, check_id="APPLE-ICON-BEZEL-RIM", platform=platform, path=icon_json, ok=False, detail="icon.json contains a bezel group.")
    foreground, scale = _resolve_icon_bundle_foreground(icon_json, groups)
    if foreground is None:
        _check(checks, check_id=check_id, platform=platform, path=icon_json, ok=False, detail="icon bundle has no foreground PNG.")
        return
    if foreground.suffix.lower() == ".svg":
        _check(
            checks, check_id=check_id, platform=platform, path=foreground,
            ok=False,
            detail="SVG foreground layer cannot be optically ink-measured without rasterization; provide a raster PNG layer",
        )
        return
    try:
        img = _open_rgba(foreground)
    except OSError as error:
        _check(checks, check_id=check_id, platform=platform, path=foreground, ok=False, detail=f"foreground asset is unreadable: {error}")
        return
    ratio = min(1.0, optical_ink_ratio(img) * scale)
    _check(
        checks, check_id=check_id, platform=platform, path=foreground,
        ok=_ink_ok(ratio), metric=ratio,
        detail=f"optical ink {ratio:.3f} {'is inside' if _ink_ok(ratio) else 'is outside'} 0.72...0.86",
    )


def _first_png(directory: Path, excluded_names: Optional[set[str]] = None) -> Optional[Path]:
    excluded = excluded_names or set()
    preferred = [p for p in sorted(directory.rglob("foreground.png")) if p.name.lower() not in excluded]
    if preferred:
        return preferred[0]
    pngs = [
        path
        for path in sorted(directory.rglob("*.png"))
        if path.name.lower() not in excluded
        and "bezel" not in path.name.lower()
        and not _is_background_name(path.name)
        and "tray" not in path.name.lower()
        and "menubar" not in path.name.lower()
    ]
    return pngs[0] if pngs else None


def _audit_tray(paths: Sequence[Path], checks: List[Dict[str, Any]]) -> None:
    for path in paths:
        image = _open_rgba(path)
        ratio = optical_ink_ratio(image)
        pure = template_is_pure(image)
        survival = stroke_survival_18(image)
        _check(
            checks, check_id="APPLE-TRAY-TEMPLATE", platform="macos", path=path,
            ok=pure, detail="template alpha is monochrome" if pure else "template pixels carry color",
        )
        _check(
            checks, check_id="APPLE-TRAY-18PT", platform="macos", path=path,
            ok=_ink_ok(ratio) and survival >= STROKE_SURVIVAL_MIN, metric=survival,
            detail=f"ink {ratio:.3f}, 18pt survival {survival:.3f} (need ink 0.72...0.86 and survival >= 0.60)",
        )


def _audit_windows(paths: Sequence[Path], checks: List[Dict[str, Any]]) -> None:
    for path in paths:
        try:
            image = _ico_frame(path)
        except (OSError, ValueError) as error:
            _check(checks, check_id="WIN-ICON-UNPLATED", platform="windows", path=path, ok=False, detail=str(error))
            continue
        clear = corners_are_transparent(image)
        _check(
            checks, check_id="WIN-ICON-UNPLATED", platform="windows", path=path,
            ok=clear, detail="corners are transparent" if clear else "opaque corners mean a baked plate",
        )


def _audit_android(paths: Sequence[Path], checks: List[Dict[str, Any]]) -> None:
    for path in paths:
        overflow = android_safe_overflow(_open_rgba(path))
        ok = overflow <= ANDROID_OVERFLOW_MAX
        _check(
            checks, check_id="ANDROID-ADAPTIVE-66", platform="android", path=path,
            ok=ok, metric=overflow,
            detail=f"safe-circle overflow {overflow:.3f} (max 0.02 of the 66/108dp circle)",
        )


def _resolve_harmony_layer(directory: Path, ref: str) -> Optional[Path]:
    ref = ref.strip()
    if ref.startswith("$media:"):
        stem = ref.split(":", 1)[1].strip()
        for ext in (".png", ".svg", ".webp", ".jpg"):
            candidate = directory / f"{stem}{ext}"
            if candidate.is_file() and candidate.stat().st_size > 0:
                return candidate
        return None
    candidate = directory / ref
    return candidate if candidate.is_file() and candidate.stat().st_size > 0 else None


def _audit_harmony(paths: Sequence[Path], checks: List[Dict[str, Any]]) -> None:
    grouped: Dict[Path, List[Path]] = {}
    for path in paths:
        grouped.setdefault(path.parent, []).append(path)
    for directory, files in grouped.items():
        names = {path.name.lower() for path in files}
        layered_json = next((path for path in files if path.name.lower() == "layered_image.json"), None)
        ok = False
        detail = "Need foreground.png and background.png, or layered_image.json naming both layers."
        if layered_json is not None:
            try:
                payload = json.loads(layered_json.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                payload = None
            layer_map = None
            if isinstance(payload, dict):
                if isinstance(payload.get("layered-image"), dict):
                    layer_map = payload["layered-image"]
                elif payload.get("foreground") and payload.get("background"):
                    layer_map = payload
            if isinstance(layer_map, dict) and layer_map.get("foreground") and layer_map.get("background"):
                fg = _resolve_harmony_layer(directory, str(layer_map["foreground"]))
                bg = _resolve_harmony_layer(directory, str(layer_map["background"]))
                ok = fg is not None and bg is not None
                detail = "layered_image.json resolves both layers" if ok else "layered_image.json names a missing layer"
        if not ok and "foreground.png" in names and "background.png" in names:
            ok = True
            detail = "foreground.png and background.png are both present"
        anchor = layered_json or files[0]
        _check(checks, check_id="HARMONY-LAYERED", platform="harmonyos", path=anchor, ok=ok, detail=detail)


def _audit_linux(paths: Sequence[Path], checks: List[Dict[str, Any]]) -> None:
    for path in paths:
        text = path.read_text(encoding="utf-8", errors="replace")
        scalable = svg_is_scalable(text)
        plated = svg_is_plated(text)
        ok = scalable and not plated
        if not scalable:
            detail = "SVG needs a viewBox or width and height"
        elif plated:
            detail = "SVG bakes a full-bleed rounded plate; Linux wants a freeform subject"
        else:
            detail = "scalable hicolor SVG"
        _check(checks, check_id="LINUX-HICOLOR-SVG", platform="linux", path=path, ok=ok, detail=detail)


def _audit_web(paths: Sequence[Path], checks: List[Dict[str, Any]]) -> None:
    for path in paths:
        ext = path.suffix.lower()
        if ext == ".svg":
            text = path.read_text(encoding="utf-8", errors="replace")
            ok = svg_is_scalable(text)
            _check(
                checks, check_id="WEB-FAVICON-SVG", platform="web", path=path,
                ok=ok, detail="scalable SVG icon" if ok else "SVG icon needs a viewBox or width and height",
            )
            continue
        if ext == ".ico":
            try:
                image = _ico_frame(path)
            except ValueError:
                try:
                    image = _open_rgba(path)
                except OSError as error:
                    _check(checks, check_id="WEB-FAVICON-INK", platform="web", path=path, ok=False, detail=str(error))
                    continue
            except OSError as error:
                _check(checks, check_id="WEB-FAVICON-INK", platform="web", path=path, ok=False, detail=str(error))
                continue
        elif ext == ".png":
            try:
                image = _open_rgba(path)
            except OSError as error:
                _check(checks, check_id="WEB-FAVICON-INK", platform="web", path=path, ok=False, detail=str(error))
                continue
        else:
            continue
        coverage = web_ink_coverage(image)
        ok = coverage >= WEB_COVERAGE_MIN
        _check(
            checks, check_id="WEB-FAVICON-INK", platform="web", path=path,
            ok=ok, metric=coverage,
            detail=f"16px ink coverage {coverage:.3f} (need >= 0.35)",
        )


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber 7-OS icon asset gate")
    parser.add_argument("--path", type=Path, required=True)
    parser.add_argument("--platform")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    try:
        report = audit_assets(args.path, args.platform)
    except ValueError as error:
        print(str(error), file=sys.stderr)
        return 2
    if args.json:
        print(json.dumps(report, indent=2, sort_keys=True))
    else:
        print(f"Faber asset gate [{report['status']}] {report['failureCount']} failure(s)")
        for item in report["checks"]:
            if item["status"] != "PASS":
                print(f"  {item['id']}: {item['detail']}")
    return int(report["exitCode"])


if __name__ == "__main__":
    sys.exit(main())
