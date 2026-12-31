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
import fnmatch
import io
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
from urllib.parse import quote
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
    from conformance.core_adapter import evaluate
    from conformance.analyzers.common import (  # type: ignore[import-not-found]
        is_full_path_excluded,
        load_faber_yaml_config,
        walk_files,
    )
else:
    from .core_adapter import evaluate
    from .analyzers.common import is_full_path_excluded, load_faber_yaml_config, walk_files

PLATFORMS = tuple(evaluate("asset-platforms"))

_MAX_MACHO_BYTES = 512 * 1024 * 1024
_MAX_MACHO_LOAD_CMDS_BYTES = 16 * 1024 * 1024
_MH_EXECUTE = 2
_LC_VERSION_MIN_MACOSX = 0x24
_LC_BUILD_VERSION = 0x32
_PLATFORM_MACOS = 1
_MACHO_MAGICS = frozenset({
    b"\xcf\xfa\xed\xfe",
    b"\xfe\xed\xfa\xcf",
    b"\xce\xfa\xed\xfe",
    b"\xfe\xed\xfa\xce",
    b"\xca\xfe\xba\xbe",
    b"\xca\xfe\xba\xbf",
})
_MACHO_SKIP_DIRS = frozenset({"Intermediates.noindex", "DerivedData", "node_modules", ".git"})
_MACHO_SKIP_SUFFIXES = (".dsym", ".framework")
_SWIFTPM_PRODUCT_SUBDIRS = (
    "arm64-apple-macosx/debug",
    "arm64-apple-macosx/release",
    "x86_64-apple-macosx/debug",
    "x86_64-apple-macosx/release",
    "out/Products/Debug",
    "out/Products/Release",
    "debug",
    "release",
)
_TARGET_OS_RE = re.compile(r"^\s*(\d+)(?:\.(\d+))?")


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
    _require_pillow()
    if blob.startswith(b"\x89PNG\r\n\x1a\n"):
        with Image.open(io.BytesIO(blob)) as image:
            return image.convert("RGBA")
    # Support uncompressed BMP/DIB frames (BITMAPINFOHEADER, >= 40 bytes) inside Windows .ico.
    if len(blob) >= 40:
        header_size, dib_w, dib_h_double, _planes, bpp = struct.unpack_from("<IiiHH", blob, 0)
        if header_size >= 40 and dib_w > 0 and dib_h_double > 0 and bpp in (1, 4, 8, 24, 32):
            try:
                with Image.open(io.BytesIO(data)) as image:
                    return image.convert("RGBA")
            except OSError:
                # Construct standalone BMP header around the DIB payload with halved XOR mask height.
                dib_h = dib_h_double // 2
                colors_used = struct.unpack_from("<I", blob, 32)[0]
                palette_bytes = (colors_used * 4) if (colors_used and bpp <= 8) else ((1 << bpp) * 4 if bpp <= 8 else 0)
                pixel_offset = 14 + header_size + palette_bytes
                bmp = bytearray(b"BM") + struct.pack("<IHHI", 14 + len(blob), 0, 0, pixel_offset) + bytearray(blob)
                struct.pack_into("<i", bmp, 14 + 8, dib_h)
                with Image.open(io.BytesIO(bytes(bmp))) as image:
                    return image.convert("RGBA")
    raise ValueError("ICO frame is neither valid PNG nor supported BMP/DIB")


def _alpha(image: "Image.Image") -> str:
    return "x" + image.convert("RGBA").getchannel("A").tobytes().hex()


def optical_ink_ratio(image: "Image.Image") -> float:
    return evaluate("asset-pixels", "ink", *image.size, _alpha(image))


def template_is_pure(image: "Image.Image") -> bool:
    return evaluate("asset-pixels", "template", *image.size, "x" + image.convert("RGBA").tobytes().hex())


def stroke_survival_18(image: "Image.Image") -> float:
    source = image.convert("RGBA")
    reduced = source.resize((18, 18), _resample_box())
    return evaluate("asset-pixels", "survival", *source.size, _alpha(source), _alpha(reduced))


def android_safe_overflow(image: "Image.Image") -> float:
    sampled = image.convert("RGBA").resize((128, 128), _resample_box())
    return evaluate("asset-pixels", "android", *sampled.size, _alpha(sampled))


def web_ink_coverage(image: "Image.Image") -> float:
    sampled = image.convert("RGBA").resize((16, 16), _resample_box())
    return evaluate("asset-pixels", "web", *sampled.size, _alpha(sampled))


def corners_are_transparent(image: "Image.Image") -> bool:
    return evaluate("asset-pixels", "corners", *image.size, _alpha(image))


def svg_is_plated(text: str) -> bool:
    import re

    # Ignore non-rendered container subtrees (`<defs>`, `<clipPath>`, `<mask>`).
    visible_svg = re.sub(
        r"<(defs|clipPath|mask)\b[^>]*>[\s\S]*?</\1\s*>",
        "",
        text,
        flags=re.IGNORECASE,
    )
    view = re.search(r'viewBox=["\']\s*0(?:\.0)?\s+0(?:\.0)?\s+([\d.]+)\s+([\d.]+)', visible_svg)
    canvas = float(view.group(1)) if view else 0.0
    if canvas <= 0:
        sized = re.search(r'\bwidth=["\']([\d.]+)', visible_svg)
        canvas = float(sized.group(1)) if sized else 100.0
    for match in re.finditer(r"<rect\b([^>]*)>", visible_svg, re.IGNORECASE):
        attrs = match.group(1)
        # Skip transparent/unfilled rects (`fill="none"`, `fill-opacity="0"`, standalone `opacity="0"` — never `stroke-opacity`).
        fill_m = re.search(r'(?<![A-Za-z0-9_-])fill=["\']([^"\']+)["\']', attrs, re.IGNORECASE)
        if fill_m and fill_m.group(1).strip().lower() in ("none", "transparent"):
            continue
        is_transparent_rect = False
        for op_m in re.finditer(r'(?<![A-Za-z0-9_-])(?:fill-opacity|opacity)=["\']([\d.]+)["\']', attrs, re.IGNORECASE):
            try:
                if float(op_m.group(1)) == 0.0:
                    is_transparent_rect = True
                    break
            except ValueError:
                continue
        if is_transparent_rect:
            continue

        def number(name: str) -> float:
            found = re.search(rf'\b{name}=["\']([\d.]+)', attrs)
            return float(found.group(1)) if found else 0.0

        if evaluate("asset-plate", canvas, number("width"), number("height"), number("rx")):
            return True
    return False


def svg_is_scalable(text: str) -> bool:
    return evaluate("asset-svg", "viewBox=" in text, "width=" in text, "height=" in text, False, False)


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


def _decode_macho_version(value: int) -> Tuple[int, int, int]:
    return ((value >> 16) & 0xFFFF, (value >> 8) & 0xFF, value & 0xFF)


def _parse_macho_slice(fp: Any, offset: int, slice_size: int) -> Optional[Dict[str, Any]]:
    if slice_size < 28:
        return None
    fp.seek(offset)
    magic_bytes = fp.read(4)
    if len(magic_bytes) != 4:
        return None
    if magic_bytes == b"\xcf\xfa\xed\xfe":
        endian, is_64 = "<", True
    elif magic_bytes == b"\xfe\xed\xfa\xcf":
        endian, is_64 = ">", True
    elif magic_bytes == b"\xce\xfa\xed\xfe":
        endian, is_64 = "<", False
    elif magic_bytes == b"\xfe\xed\xfa\xce":
        endian, is_64 = ">", False
    else:
        return None
    hdr_size = 32 if is_64 else 28
    if slice_size < hdr_size:
        return None
    fp.seek(offset)
    hdr = fp.read(hdr_size)
    if len(hdr) != hdr_size:
        return None
    if is_64:
        _magic, cputype, _cpusubtype, filetype, ncmds, sizeofcmds, _flags, _reserved = struct.unpack_from(
            endian + "IIIIIIII", hdr, 0
        )
    else:
        _magic, cputype, _cpusubtype, filetype, ncmds, sizeofcmds, _flags = struct.unpack_from(
            endian + "IIIIIII", hdr, 0
        )
    if filetype != _MH_EXECUTE:
        return None
    if sizeofcmds > slice_size - hdr_size or sizeofcmds > _MAX_MACHO_LOAD_CMDS_BYTES:
        return None
    cmds = fp.read(sizeofcmds)
    if len(cmds) != sizeofcmds:
        return None
    pos = 0
    found_slice: Optional[Dict[str, Any]] = None
    for _ in range(ncmds):
        if pos + 8 > len(cmds):
            return None
        cmd, cmdsize = struct.unpack_from(endian + "II", cmds, pos)
        if cmdsize < 8 or pos + cmdsize > len(cmds):
            return None
        if cmd == _LC_BUILD_VERSION and cmdsize >= 24:
            _cmd, _csize, platform_id, minos, sdk, _ntools = struct.unpack_from(
                endian + "IIIIII", cmds, pos
            )
            if platform_id == _PLATFORM_MACOS:
                found_slice = {
                    "cputype": cputype,
                    "minos": _decode_macho_version(minos),
                    "sdk": _decode_macho_version(sdk),
                    "cmd": "LC_BUILD_VERSION",
                }
        elif cmd == _LC_VERSION_MIN_MACOSX and cmdsize >= 16 and found_slice is None:
            _cmd, _csize, version, sdk = struct.unpack_from(endian + "IIII", cmds, pos)
            found_slice = {
                "cputype": cputype,
                "minos": _decode_macho_version(version),
                "sdk": _decode_macho_version(sdk),
                "cmd": "LC_VERSION_MIN_MACOSX",
            }
        pos += cmdsize
    return found_slice


def inspect_macho_macos_sdks(path: Path) -> Optional[List[Dict[str, Any]]]:
    """Parse thin or Universal/Fat Mach-O executables and return macOS SDK slice metadata."""
    try:
        if path.is_symlink() or not path.is_file():
            return None
        file_size = path.stat().st_size
    except OSError:
        return None
    if file_size < 28 or file_size > _MAX_MACHO_BYTES:
        return None
    try:
        with path.open("rb") as fp:
            magic_bytes = fp.read(4)
            if magic_bytes not in _MACHO_MAGICS:
                return None
            if magic_bytes in (b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"):
                is_fat64 = magic_bytes == b"\xca\xfe\xba\xbf"
                fp.seek(0)
                fat_hdr = fp.read(8)
                if len(fat_hdr) != 8:
                    return None
                _magic, nfat_arch = struct.unpack_from(">II", fat_hdr, 0)
                if not (1 <= nfat_arch <= 16):
                    return None
                arch_size = 32 if is_fat64 else 20
                table_end = 8 + nfat_arch * arch_size
                if table_end > file_size:
                    return None
                table = fp.read(nfat_arch * arch_size)
                if len(table) != nfat_arch * arch_size:
                    return None
                slices: List[Dict[str, Any]] = []
                for idx in range(nfat_arch):
                    base = idx * arch_size
                    if is_fat64:
                        _cputype, _cpusubtype, off, sz, _align, _reserved = struct.unpack_from(
                            ">IIQQII", table, base
                        )
                    else:
                        _cputype, _cpusubtype, off, sz, _align = struct.unpack_from(
                            ">IIIII", table, base
                        )
                    if off < table_end or sz < 28 or off + sz > file_size:
                        return None
                    parsed = _parse_macho_slice(fp, off, sz)
                    if parsed is None:
                        return None
                    slices.append(parsed)
                return slices or None
            single = _parse_macho_slice(fp, 0, file_size)
            return [single] if single is not None else None
    except OSError:
        return None


def _is_skipped_macho_path(parts: Sequence[str]) -> bool:
    for part in parts:
        if part in _MACHO_SKIP_DIRS or part.lower().endswith(_MACHO_SKIP_SUFFIXES):
            return True
    return False


def _is_app_macos_binary_rel(parts: Sequence[str]) -> bool:
    n = len(parts)
    if n == 3 and parts[0].lower() == "contents" and parts[1].lower() == "macos":
        return True
    for i in range(n - 3):
        if (
            parts[i].lower().endswith(".app")
            and parts[i + 1].lower() == "contents"
            and parts[i + 2].lower() == "macos"
            and n == i + 4
        ):
            return True
    return False


def _is_macho_candidate(path: Path) -> bool:
    try:
        if path.is_symlink() or not path.is_file():
            return False
        size = path.stat().st_size
        if size < 28 or size > _MAX_MACHO_BYTES:
            return False
        with path.open("rb") as fp:
            return fp.read(4) in _MACHO_MAGICS
    except OSError:
        return False


def _matches_explicit_excludes(
    path: Path,
    root: Path,
    extra_excludes: Sequence[str],
    manifest_dir: Optional[Path] = None,
) -> bool:
    patterns = [
        p[2:] if p.startswith("./") else p
        for raw in extra_excludes
        if (p := raw.strip().strip("/"))
    ]
    if not patterns:
        return False
    resolved = path.resolve()
    candidates = (path, resolved) if resolved != path else (resolved,)
    bases = [root.resolve()]
    if manifest_dir is not None:
        md = manifest_dir.resolve()
        if md not in bases:
            bases.append(md)
    for base in bases:
        for cand_path in candidates:
            try:
                rel = cand_path.relative_to(base)
            except ValueError:
                continue
            rel_parts = rel.parts
            rel_prefixes = ["/".join(rel_parts[:i]) for i in range(1, len(rel_parts) + 1)]
            for p in patterns:
                pat_prefix = p.removesuffix("/**")
                if (
                    p in rel_parts
                    or (pat_prefix and pat_prefix in rel_parts)
                    or any(fnmatch.fnmatch(part, p) for part in rel_parts)
                ):
                    return True
                for candidate in rel_prefixes:
                    if (
                        candidate == p
                        or candidate.startswith(f"{p}/")
                        or fnmatch.fnmatch(candidate, p)
                        or (pat_prefix and (candidate == pat_prefix or candidate.startswith(f"{pat_prefix}/")))
                    ):
                        return True
    return False


def _discover_swiftpm_binaries(root: Path) -> List[Path]:
    found: List[Path] = []
    dot_builds: List[Path] = []
    root_dot_build = root / ".build"
    if root_dot_build.is_dir() and not root_dot_build.is_symlink():
        dot_builds.append(root_dot_build)
    try:
        children = sorted(root.iterdir())
    except OSError:
        children = []
    for child in children:
        if (
            child.is_symlink()
            or not child.is_dir()
            or child.name in _MACHO_SKIP_DIRS
            or child.name.lower().endswith(_MACHO_SKIP_SUFFIXES)
        ):
            continue
        if (child / "Package.swift").is_file():
            child_build = child / ".build"
            if child_build.is_dir() and not child_build.is_symlink():
                dot_builds.append(child_build)
    for dot_build in dot_builds:
        for rel_sub in _SWIFTPM_PRODUCT_SUBDIRS:
            prod_dir = dot_build / rel_sub
            if not prod_dir.is_dir():
                continue
            try:
                entries = sorted(prod_dir.iterdir())
            except OSError:
                continue
            for entry in entries:
                if (
                    entry.suffix == ""
                    and not entry.is_symlink()
                    and entry.is_file()
                    and _is_macho_candidate(entry)
                    and inspect_macho_macos_sdks(entry) is not None
                ):
                    found.append(entry)
    return found


def _discover_build_app_binaries(root: Path) -> List[Path]:
    found: List[Path] = []
    for base_name in ("build", "dist"):
        base = root / base_name
        if not base.is_dir() or base.is_symlink():
            continue
        for dirpath, dirnames, _filenames in os.walk(base, followlinks=False):
            cur = Path(dirpath)
            rel_parts = cur.relative_to(base).parts
            depth = len(rel_parts)
            kept: List[str] = []
            for d in sorted(dirnames):
                child = cur / d
                if child.is_symlink() or d in _MACHO_SKIP_DIRS or d.lower().endswith(_MACHO_SKIP_SUFFIXES):
                    continue
                if d.lower().endswith(".app"):
                    macos_dir = child / "Contents" / "MacOS"
                    if macos_dir.is_dir() and not macos_dir.is_symlink():
                        for entry in sorted(macos_dir.iterdir()):
                            if inspect_macho_macos_sdks(entry) is not None:
                                found.append(entry)
                    continue
                if depth < 2:
                    kept.append(d)
            dirnames[:] = kept
    return found


def discover(root: Path) -> Dict[str, List[Path]]:
    found: Dict[str, List[Path]] = {name: [] for name in PLATFORMS}
    found["tray"] = []
    found["macos_binaries"] = []
    if not root.is_dir():
        return found
    root_resolved = root.resolve()
    cfg = load_faber_yaml_config(root_resolved)
    # Preserve the bundle directory segment (e.g. Tonus.icon/) when --path targets a bundle directly.
    rel_base = (
        root_resolved.parent
        if root_resolved.suffix.lower() in (".icon", ".appiconset")
        else root_resolved
    )
    web_seen: set[Path] = set()
    binary_seen: set[Path] = set()

    def add_web(p: Path) -> None:
        resolved = p.resolve()
        if resolved not in web_seen:
            web_seen.add(resolved)
            found["web"].append(p)

    def add_macos_binary(p: Path) -> None:
        resolved = p.resolve()
        if resolved not in binary_seen:
            binary_seen.add(resolved)
            found["macos_binaries"].append(p)

    for path in walk_files(root_resolved, extra_excludes=cfg["exclude"], manifest_dir=cfg["manifest_dir"]):
        root_rel_parts = path.relative_to(root_resolved).parts
        if not _is_skipped_macho_path(root_rel_parts[:-1]):
            if _is_app_macos_binary_rel(root_rel_parts) or (
                path.suffix == "" and _is_macho_candidate(path)
            ):
                if inspect_macho_macos_sdks(path) is not None:
                    add_macos_binary(path)
        rel = _rel(path, rel_base)
        family = evaluate("asset-family", quote(rel))
        if family == "manifest":
            for icon_path in _manifest_web_icons(path, root_resolved):
                if not is_full_path_excluded(icon_path, root_resolved, cfg["exclude"], cfg["manifest_dir"]):
                    add_web(icon_path)
            continue
        if family == "bundle":
            has_macos, has_ios = _icon_bundle_platforms(path)
            if has_macos:
                found["macos"].append(path)
            if has_ios:
                found["ios"].append(path)
            continue
        if family == "web":
            add_web(path)
        elif family == "ios" and path.parent.suffix.lower() == ".appiconset" and path.suffix.lower() == ".png":
            catalog = _load_appiconset_entries(path.parent)
            if catalog is None:
                found["ios"].append(path)
                continue
            entries = catalog.get(path.name.lower())
            if not entries:
                # Valid Contents.json exists, but this PNG is unreferenced (e.g. leftover export); skip it.
                continue
            if _is_watch_only_appiconset_entries(entries):
                continue
            if _is_mac_only_appiconset_entries(entries):
                found["macos"].append(path)
            else:
                found["ios"].append(path)
                if _has_mac_appiconset_entry(entries):
                    found["macos"].append(path)
        elif family:
            found[family].append(path)

    for bin_path in _discover_build_app_binaries(root_resolved):
        if not _matches_explicit_excludes(bin_path, root_resolved, cfg["exclude"], cfg["manifest_dir"]):
            add_macos_binary(bin_path)
    for bin_path in _discover_swiftpm_binaries(root_resolved):
        if not _matches_explicit_excludes(bin_path, root_resolved, cfg["exclude"], cfg["manifest_dir"]):
            add_macos_binary(bin_path)
    found["macos_binaries"].sort(key=lambda p: str(p.resolve()))
    return found


def _ink_ok(ratio: float) -> bool:
    return evaluate("asset-ink", ratio, "none")


def audit_assets(root: Path, platform: Optional[str] = None) -> Dict[str, Any]:
    """Audit icon binaries under `root`. Missing families are skipped unless requested."""
    requested = None
    if platform:
        alias = evaluate("asset-aliases")
        requested = alias.get(platform, platform)
        if requested not in PLATFORMS:
            raise ValueError(f"Unknown platform '{platform}'")
    if not root.exists() or not root.is_dir():
        return _report(root, True, [{"id": "ASSETS-UNREADABLE", "platform": requested or "all", "status": "FAIL", "path": str(root), "detail": "Asset root is not a directory."}])

    if Image is None:
        return _report(root, True, [{"id": "ASSETS-PILLOW", "platform": "all", "status": "FAIL", "path": str(root), "detail": "Pillow is not installed."}])

    found = discover(root)
    checks: List[Dict[str, Any]] = []
    active = [requested] if requested else list(PLATFORMS)

    def want(name: str) -> bool:
        return requested is None or requested == name

    if want("macos"):
        _audit_apple_dock(found["macos"], checks, "macos", "APPLE-DOCK-INK")
        _audit_tray(found["tray"], checks)
        _audit_macos_sdk_compat(found["macos_binaries"], root, checks)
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

    sdk_compat_active = _macos_sdk_compat_target(root) is not None
    for name in active:
        files = found["tray"] if name == "macos" else found[name]
        if evaluate(
            "asset-missing",
            requested == name,
            bool(files),
            name == "macos",
            bool(found["macos"]) or (sdk_compat_active and bool(found["macos_binaries"])),
        ):
            checks.append({
                "id": f"{name.upper()}-ASSETS-MISSING",
                "platform": name,
                "status": "FAIL",
                "path": str(root),
                "detail": f"No {name} icon assets were found.",
            })

    if not checks:
        checks.append({
            "id": "ASSETS-NONE",
            "platform": "all",
            "status": "FAIL",
            "path": str(root),
            "detail": "No recognizable icon assets were found.",
        })
    return _report(root, False, checks)


def _report(root: Path, infra: bool, checks: List[Dict[str, Any]]) -> Dict[str, Any]:
    failures = sum(1 for item in checks if item["status"] == "FAIL")
    exit_code = evaluate("asset-exit", infra or any(item["id"] == "ASSETS-PILLOW" for item in checks),
                         bool(checks), bool(failures))
    status = {0: "PASS", 1: "FAIL", 3: "INFRA"}[exit_code]
    return {
        "schemaVersion": "1.0",
        "status": status,
        "exitCode": exit_code,
        "root": str(root),
        "failureCount": failures,
        "checks": checks,
    }


def _load_appiconset_entries(appiconset_dir: Path) -> Optional[Dict[str, List[Dict[str, Any]]]]:
    """Map lowercase PNG filenames in an .appiconset to Contents.json entries (None if no valid Contents.json)."""
    contents = appiconset_dir / "Contents.json"
    if not contents.is_file():
        return None
    try:
        payload = json.loads(contents.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    images = payload.get("images") if isinstance(payload, dict) else None
    if not isinstance(images, list):
        return None
    by_name: Dict[str, List[Dict[str, Any]]] = {}
    for entry in images:
        if not isinstance(entry, dict):
            continue
        fname = entry.get("filename")
        if isinstance(fname, str) and fname.strip():
            by_name.setdefault(Path(fname).name.lower(), []).append(entry)
    return by_name


def _is_mac_only_appiconset_entries(entries: Sequence[Dict[str, Any]]) -> bool:
    if not entries:
        return False
    for entry in entries:
        plat = str(entry.get("platform") or "").strip().lower()
        idiom = str(entry.get("idiom") or "").strip().lower()
        if plat == "macos" or (not plat and idiom == "mac"):
            continue
        return False
    return True


def _is_ios_appiconset_entries(entries: Sequence[Dict[str, Any]]) -> bool:
    for entry in entries:
        plat = str(entry.get("platform") or "").strip().lower()
        idiom = str(entry.get("idiom") or "").strip().lower()
        if plat == "ios" or (not plat and idiom in {"iphone", "ipad", "ios-marketing", "universal"}):
            return True
    return False


def _has_mac_appiconset_entry(entries: Sequence[Dict[str, Any]]) -> bool:
    for entry in entries:
        plat = str(entry.get("platform") or "").strip().lower()
        idiom = str(entry.get("idiom") or "").strip().lower()
        if plat == "macos" or (not plat and idiom == "mac"):
            return True
    return False


def _is_watch_only_appiconset_entries(entries: Sequence[Dict[str, Any]]) -> bool:
    if not entries:
        return False
    for entry in entries:
        plat = str(entry.get("platform") or "").strip().lower()
        idiom = str(entry.get("idiom") or "").strip().lower()
        if plat == "watchos" or (not plat and idiom == "watch"):
            continue
        return False
    return True


def _is_ios_only_appiconset_entries(entries: Sequence[Dict[str, Any]]) -> bool:
    if not entries:
        return False
    for entry in entries:
        plat = str(entry.get("platform") or "").strip().lower()
        idiom = str(entry.get("idiom") or "").strip().lower()
        if plat in {"ios", "watchos"} or (not plat and idiom in {"iphone", "ipad", "ios-marketing", "watch"}):
            continue
        return False
    return True


def _is_full_bleed_opaque(image: "Image.Image") -> bool:
    a_min, _a_max = image.getchannel("A").getextrema()
    return a_min == 255


def _audit_apple_dock(paths: Sequence[Path], checks: List[Dict[str, Any]], platform: str, check_id: str) -> None:
    appiconset_cache: Dict[Path, Dict[str, List[Dict[str, Any]]]] = {}
    for path in paths:
        if path.name == "icon.json":
            _audit_icon_bundle(path, checks, platform, check_id)
            continue
        if path.suffix.lower() != ".png":
            continue
        if "bezel" in path.name.lower() and "rim" in path.name.lower():
            _check(checks, check_id="APPLE-ICON-BEZEL-RIM", platform=platform, path=path, ok=False, detail="Bezel rim artwork is baked into the icon.")
        entries: List[Dict[str, Any]] = []
        in_appiconset = path.parent.suffix.lower() == ".appiconset"
        if in_appiconset:
            if path.parent not in appiconset_cache:
                loaded = _load_appiconset_entries(path.parent)
                appiconset_cache[path.parent] = loaded if loaded is not None else {}
            entries = appiconset_cache[path.parent].get(path.name.lower(), [])
            if _is_watch_only_appiconset_entries(entries):
                continue
            if platform == "ios" and _is_mac_only_appiconset_entries(entries):
                continue
            if platform == "macos" and _is_ios_only_appiconset_entries(entries):
                continue
        image = _open_rgba(path)
        ratio = optical_ink_ratio(image)
        if in_appiconset and platform == "ios" and image.size[0] == image.size[1] and _is_full_bleed_opaque(image):
            if not entries or _is_ios_appiconset_entries(entries):
                _check(
                    checks, check_id=check_id, platform=platform, path=path,
                    ok=True, metric=ratio,
                    detail=f"iOS {image.size[0]}x{image.size[1]} full-bleed opaque icon ({ratio:.3f}); OS applies squircle mask",
                )
                continue
        if in_appiconset and max(image.size) <= 64 and (not entries or _is_mac_only_appiconset_entries(entries)):
            _check(
                checks, check_id=check_id, platform=platform, path=path,
                ok=True, metric=ratio,
                detail=f"legacy macOS raster {image.size[0]}x{image.size[1]} skipped from 1024px optical ink band",
            )
            continue
        _check(
            checks, check_id=check_id, platform=platform, path=path,
            ok=_ink_ok(ratio), metric=ratio,
            detail=f"optical ink {ratio:.3f} {'is inside' if _ink_ok(ratio) else 'is outside'} 0.72...0.86",
        )


def _resolve_icon_bundle_foreground_layers(
    icon_json: Path,
    groups: List[Any],
    *,
    warnings: Optional[List[str]] = None,
) -> Tuple[List[Tuple[Path, float, float, Tuple[float, float]]], set[str]]:
    """Collect visible non-background, non-bezel layers in front-to-back icon.json order."""
    bundle_dir = icon_json.parent
    excluded_bg_names: set[str] = set()
    resolved_layers: List[Tuple[Path, float, float, Tuple[float, float]]] = []
    total_groups = len(groups)
    for group_idx, group in enumerate(groups):
        if not isinstance(group, dict):
            continue
        group_hidden = group.get("hidden") is True
        group_name = str(group.get("name", ""))
        group_is_bg = _is_background_name(group_name)
        layers = group.get("layers")
        if not isinstance(layers, list):
            continue
        # Match core/icon/src/artwork.rs faber_icon_bg_group_v1: final plain opaque unpositioned single-layer group.
        if (
            total_groups > 1
            and group_idx == total_groups - 1
            and len(layers) == 1
            and isinstance(layers[0], dict)
            and not group_hidden
            and layers[0].get("hidden") is not True
            and layers[0].get("position") is None
            and not layers[0].get("glass")
            and not group.get("specular")
            and isinstance(layers[0].get("image-name"), str)
            and layers[0]["image-name"].strip()
        ):
            raw_bg_op = layers[0].get("opacity", 1.0)
            bg_op = float(raw_bg_op) if isinstance(raw_bg_op, (int, float)) else 1.0
            if bg_op >= 0.999:
                excluded_bg_names.add(Path(layers[0]["image-name"]).name.lower())
                continue
        for layer in layers:
            if not isinstance(layer, dict):
                continue
            image_name = layer.get("image-name")
            if not isinstance(image_name, str) or not image_name.strip():
                continue
            if group_hidden or layer.get("hidden") is True:
                excluded_bg_names.add(Path(image_name).name.lower())
                continue
            layer_name = str(layer.get("name", ""))
            kind = evaluate("asset-layer", bool(group_is_bg), bool(_is_background_name(layer_name)),
                            bool(_is_background_name(image_name)), "bezel" in image_name.lower())
            if kind == 1:
                excluded_bg_names.add(Path(image_name).name.lower())
                continue
            if kind == 2:
                continue
            for candidate in (bundle_dir / "Assets" / image_name, bundle_dir / image_name):
                if candidate.is_file():
                    scale = 1.0
                    tx = 0.0
                    ty = 0.0
                    pos = layer.get("position")
                    if isinstance(pos, dict):
                        if isinstance(pos.get("scale"), (int, float)):
                            scale = float(pos["scale"])
                        trans = pos.get("translation-in-points") or pos.get("translation")
                        if (
                            isinstance(trans, (list, tuple))
                            and len(trans) >= 2
                            and all(isinstance(v, (int, float)) for v in trans[:2])
                        ):
                            tx = float(trans[0])
                            ty = float(trans[1])
                            if warnings is not None and (abs(tx) > 0.0 or abs(ty) > 0.0):
                                warnings.append(
                                    f"foreground layer '{image_name}' has non-zero translation {[tx, ty]}"
                                )
                    raw_opacity = layer.get("opacity", 1.0)
                    opacity = float(raw_opacity) if isinstance(raw_opacity, (int, float)) else 1.0
                    opacity = max(0.0, min(1.0, opacity))
                    if opacity > 0.0 and scale > 0.0:
                        resolved_layers.append((candidate, scale, opacity, (tx, ty)))
                    else:
                        excluded_bg_names.add(Path(image_name).name.lower())
                    break
    return resolved_layers, excluded_bg_names


def _resolve_icon_bundle_foreground(
    icon_json: Path,
    groups: List[Any],
    *,
    warnings: Optional[List[str]] = None,
) -> Tuple[Optional[Path], float]:
    """Resolve the frontmost visible non-background foreground asset and optional position.scale from icon.json."""
    layers, excluded_bg_names = _resolve_icon_bundle_foreground_layers(icon_json, groups, warnings=warnings)
    if layers:
        first_path, first_scale, _opacity, _trans = layers[0]
        return first_path, first_scale
    return _first_png(icon_json.parent, excluded_names=excluded_bg_names), 1.0


def _rasterize_svg_to_rgba(svg_path: Path, size: int = 1024):
    """Rasterize an SVG layer to a transparent RGBA Pillow image without flattening alpha."""
    with tempfile.TemporaryDirectory() as tmpdir:
        out_png = Path(tmpdir) / "layer.png"
        rsvg = shutil.which("rsvg-convert")
        if rsvg:
            proc = subprocess.run(
                [rsvg, "-w", str(size), "-h", str(size), "-o", str(out_png), str(svg_path)],
                capture_output=True,
                text=True,
                check=False,
            )
            if proc.returncode == 0 and out_png.is_file():
                return _open_rgba(out_png)
        if sys.platform == "darwin" and shutil.which("swift"):
            swift_script = (
                "import AppKit\n"
                "import Foundation\n"
                "let svgURL = URL(fileURLWithPath: CommandLine.arguments[1])\n"
                "let outURL = URL(fileURLWithPath: CommandLine.arguments[2])\n"
                "let sz = Int(CommandLine.arguments[3]) ?? 1024\n"
                "guard let img = NSImage(contentsOf: svgURL),\n"
                "      let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: sz, pixelsHigh: sz, "
                "bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, "
                "colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),\n"
                "      let ctx = NSGraphicsContext(bitmapImageRep: rep) else { exit(2) }\n"
                "NSGraphicsContext.saveGraphicsState()\n"
                "NSGraphicsContext.current = ctx\n"
                "ctx.cgContext.clear(CGRect(x: 0, y: 0, width: sz, height: sz))\n"
                "img.draw(in: NSRect(x: 0, y: 0, width: sz, height: sz), from: .zero, operation: .sourceOver, fraction: 1.0)\n"
                "NSGraphicsContext.restoreGraphicsState()\n"
                "guard let data = rep.representation(using: .png, properties: [:]) else { exit(3) }\n"
                "try data.write(to: outURL)\n"
            )
            proc = subprocess.run(
                ["swift", "-e", swift_script, str(svg_path), str(out_png), str(size)],
                capture_output=True,
                text=True,
                check=False,
            )
            if proc.returncode == 0 and out_png.is_file():
                return _open_rgba(out_png)
            raise OSError(f"macOS NSImage SVG rasterization failed: {proc.stderr.strip() or proc.returncode}")
    raise OSError("No alpha-preserving SVG rasterizer available (install rsvg-convert or run on macOS with swift)")


def _composite_icon_layer(
    canvas: "Image.Image",
    layer_img: "Image.Image",
    *,
    scale: float,
    opacity: float,
    translation: Tuple[float, float],
) -> None:
    if scale <= 0.0 or opacity <= 0.0:
        return
    cw, ch = canvas.size
    img = layer_img.convert("RGBA")
    if img.size != (cw, ch):
        img = img.resize((cw, ch), _resample_box())
    if opacity < 1.0:
        alpha = img.getchannel("A").point(lambda a: int(round(a * opacity)))
        img.putalpha(alpha)
    if scale != 1.0 and scale > 0.0:
        nw = max(1, int(round(cw * scale)))
        nh = max(1, int(round(ch * scale)))
        scaled = img.resize((nw, nh), _resample_box())
        placed = Image.new("RGBA", (cw, ch), (0, 0, 0, 0))
        ox = int(round((cw - nw) / 2.0 + translation[0] * (cw / 1024.0)))
        oy = int(round((ch - nh) / 2.0 + translation[1] * (ch / 1024.0)))
        placed.alpha_composite(scaled, dest=(ox, oy)) if (0 <= ox < cw and 0 <= oy < ch and ox + nw <= cw and oy + nh <= ch) else placed.paste(scaled, (ox, oy))
        img = placed
    elif translation != (0.0, 0.0):
        ox = int(round(translation[0] * (cw / 1024.0)))
        oy = int(round(translation[1] * (ch / 1024.0)))
        shifted = Image.new("RGBA", (cw, ch), (0, 0, 0, 0))
        shifted.paste(img, (ox, oy))
        img = shifted
    canvas.alpha_composite(img)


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
    layer_warnings: List[str] = []
    layers, excluded_bg_names = _resolve_icon_bundle_foreground_layers(icon_json, groups, warnings=layer_warnings)
    if not layers:
        fallback = _first_png(icon_json.parent, excluded_names=excluded_bg_names)
        if fallback is None:
            _check(checks, check_id=check_id, platform=platform, path=icon_json, ok=False, detail="icon bundle has no visible foreground PNG.")
            return
        layers = [(fallback, 1.0, 1.0, (0.0, 0.0))]
    if len(layers) == 1 and layers[0][3] == (0.0, 0.0):
        foreground, scale, opacity, _trans = layers[0]
        try:
            img = _rasterize_svg_to_rgba(foreground) if foreground.suffix.lower() == ".svg" else _open_rgba(foreground)
        except OSError as error:
            _check(checks, check_id=check_id, platform=platform, path=foreground, ok=False, detail=f"foreground asset is unreadable: {error}")
            return
        if opacity < 1.0:
            img.putalpha(img.getchannel("A").point(lambda a: int(round(a * opacity))))
        ratio = evaluate("asset-scale", optical_ink_ratio(img), scale)
        report_path = foreground
        layer_note = ""
    else:
        composite = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
        # icon.json orders groups/layers front-to-back; composite bottom-to-top.
        for layer_path, scale, opacity, translation in reversed(layers):
            try:
                img = _rasterize_svg_to_rgba(layer_path) if layer_path.suffix.lower() == ".svg" else _open_rgba(layer_path)
            except OSError as error:
                _check(checks, check_id=check_id, platform=platform, path=layer_path, ok=False, detail=f"foreground asset is unreadable: {error}")
                return
            _composite_icon_layer(composite, img, scale=scale, opacity=opacity, translation=translation)
        ratio = optical_ink_ratio(composite)
        report_path = icon_json if len(layers) > 1 else layers[0][0]
        layer_note = f" (composited {len(layers)} visible foreground layers)" if len(layers) > 1 else ""
    warn_suffix = f"; note: {'; '.join(layer_warnings)}" if layer_warnings else ""
    _check(
        checks, check_id=check_id, platform=platform, path=report_path,
        ok=_ink_ok(ratio), metric=ratio,
        detail=f"optical ink {ratio:.3f} {'is inside' if _ink_ok(ratio) else 'is outside'} 0.72...0.86{layer_note}{warn_suffix}",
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


def _parse_os_major_minor(value: str) -> Optional[Tuple[int, int]]:
    m = _TARGET_OS_RE.match(value)
    if not m:
        return None
    return (int(m.group(1)), int(m.group(2) or 0))


def _macos_sdk_compat_target(root: Path) -> Optional[str]:
    target_os = load_faber_yaml_config(root.resolve()).get("macos_target_os")
    if isinstance(target_os, str) and target_os.strip():
        target_ver = _parse_os_major_minor(target_os)
        if target_ver is not None and target_ver >= (26, 0):
            return target_os.strip()
    return None


def _audit_macos_sdk_compat(
    binaries: Sequence[Path],
    root: Path,
    checks: List[Dict[str, Any]],
) -> None:
    if not binaries:
        return
    target_label = _macos_sdk_compat_target(root)
    if target_label is None:
        return

    for path in binaries:
        slices = inspect_macho_macos_sdks(path)
        if not slices:
            continue
        min_slice = min(slices, key=lambda s: s["sdk"])
        sdk_major, sdk_minor, sdk_patch = min_slice["sdk"]
        ok = (sdk_major, sdk_minor, sdk_patch) >= (26, 0, 0)
        sdk_str = f"{sdk_major}.{sdk_minor}" if sdk_patch == 0 else f"{sdk_major}.{sdk_minor}.{sdk_patch}"
        cmd = min_slice["cmd"]
        if ok:
            detail = (
                f"{cmd} sdk {sdk_str} >= 26.0 (targetOS {target_label}): "
                f"macOS 26/27 Liquid Glass SDK compatible ({len(slices)} slice(s))"
            )
        else:
            detail = (
                f"{cmd} sdk {sdk_str} < 26.0 (targetOS {target_label}): "
                "macOS 26/27 disables Liquid Glass; update Package.swift to .macOS(.v26) and relink with macOS 26+ SDK"
            )
        _check(
            checks,
            check_id="APPLE-MACOS-SDK-COMPAT",
            platform="macos",
            path=path,
            ok=ok,
            metric=float(f"{sdk_major}.{sdk_minor}"),
            detail=detail,
        )
        checks[-1]["sdkVersion"] = [sdk_major, sdk_minor, sdk_patch]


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
            ok=evaluate("asset-ink", ratio, survival), metric=survival,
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
        ok = evaluate("asset-android", overflow)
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
    results: List[Tuple[bool, bool, Path, str]] = []
    for directory, files in grouped.items():
        names = {path.name.lower() for path in files}
        layered_json = next((path for path in files if path.name.lower() == "layered_image.json"), None)
        ok = False
        has_valid_layered_json = False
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
                has_valid_layered_json = ok
                detail = "layered_image.json resolves both layers" if ok else "layered_image.json names a missing layer"
        if not ok and "foreground.png" in names and "background.png" in names:
            ok = True
            detail = "foreground.png and background.png are both present"
        anchor = layered_json or files[0]
        results.append((has_valid_layered_json, ok, anchor, detail))
    any_valid_layered = any(item[0] for item in results)
    for has_valid_layered_json, ok, anchor, detail in results:
        # When another HarmonyOS media directory ships a valid layered_image.json, do not fail
        # sibling fallback AppScope icon directories that have no layered_image.json.
        is_appscope_fallback = any(part.lower() == "appscope" for part in anchor.parts)
        if any_valid_layered and not ok and is_appscope_fallback and anchor.name.lower() != "layered_image.json":
            continue
        _check(checks, check_id="HARMONY-LAYERED", platform="harmonyos", path=anchor, ok=ok, detail=detail)


def _audit_linux(paths: Sequence[Path], checks: List[Dict[str, Any]]) -> None:
    for path in paths:
        text = path.read_text(encoding="utf-8", errors="replace")
        scalable = svg_is_scalable(text)
        plated = svg_is_plated(text)
        ok = evaluate("asset-svg", scalable, False, False, True, plated)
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
        ok = evaluate("asset-web", coverage)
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
