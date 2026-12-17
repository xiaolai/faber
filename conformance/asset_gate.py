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


def discover(root: Path) -> Dict[str, List[Path]]:
    found: Dict[str, List[Path]] = {name: [] for name in PLATFORMS}
    found["tray"] = []
    if not root.is_dir():
        return found
    for path in sorted(root.rglob("*")):
        if not path.is_file():
            continue
        rel = _rel(path, root)
        name = path.name.lower()
        if name.endswith(".ico"):
            found["windows"].append(path)
        elif "hicolor" in rel and name.endswith(".svg"):
            found["linux"].append(path)
        elif name == "favicon.png" or (name.endswith(".png") and "/web/" in f"/{rel}"):
            found["web"].append(path)
        elif name.endswith(".png") and "foreground" in name and any(token in rel for token in ("android", "mipmap", "adaptive")):
            found["android"].append(path)
        elif "harmony" in rel and (name in {"foreground.png", "background.png", "layered_image.json"}):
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
        elif path.parent.name.endswith(".icon") and name == "icon.json":
            found["macos"].append(path)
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
    foreground = _first_png(icon_json.parent)
    if foreground is None:
        _check(checks, check_id=check_id, platform=platform, path=icon_json, ok=False, detail="icon bundle has no foreground PNG.")
        return
    ratio = optical_ink_ratio(_open_rgba(foreground))
    _check(
        checks, check_id=check_id, platform=platform, path=foreground,
        ok=_ink_ok(ratio), metric=ratio,
        detail=f"optical ink {ratio:.3f} {'is inside' if _ink_ok(ratio) else 'is outside'} 0.72...0.86",
    )


def _first_png(directory: Path) -> Optional[Path]:
    preferred = sorted(directory.rglob("foreground.png"))
    if preferred:
        return preferred[0]
    pngs = [path for path in sorted(directory.rglob("*.png")) if "bezel" not in path.name.lower()]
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
            if isinstance(payload, dict) and payload.get("foreground") and payload.get("background"):
                fg = directory / str(payload["foreground"])
                bg = directory / str(payload["background"])
                ok = fg.is_file() and bg.is_file() and fg.stat().st_size > 0 and bg.stat().st_size > 0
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
        if path.suffix.lower() != ".png":
            continue
        coverage = web_ink_coverage(_open_rgba(path))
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
