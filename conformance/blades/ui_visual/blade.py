#!/usr/bin/env python3
"""UI & Visual Blade (`faber.ui-visual`): routes visual checks/diffs through the Faber UI-Craft engine."""

from __future__ import annotations

import json
import math
import os
import shutil
import struct
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional

_ROOT = Path(__file__).resolve().parents[3]
if str(_ROOT) not in sys.path:
    sys.path.insert(0, str(_ROOT))

from conformance.blades.protocol import (
    BladeError,
    build_receipt,
    build_review_view,
    check_scar_regex,
    is_safe_input_file,
    read_header,
    run_stdio_blade,
    sha256_bytes,
    sha256_file,
    stage_b_scar_check,
)

MANIFEST = json.loads((Path(__file__).with_name("blade.json")).read_text(encoding="utf-8"))
PNG_MAGIC = b"\x89PNG\r\n\x1a\n"


def _find_faber_bin() -> Optional[str]:
    explicit = os.environ.get("FABER_CLI_BIN", "").strip()
    if explicit:
        explicit_path = os.path.abspath(explicit)
        if Path(explicit_path).is_file() and os.access(explicit_path, os.X_OK):
            return explicit_path
    for cand in (
        _ROOT / ".build" / "debug" / "faber",
        _ROOT / ".build" / "release" / "faber",
        _ROOT / ".build" / "arm64-apple-macosx" / "debug" / "faber",
        _ROOT / ".build" / "arm64-apple-macosx" / "release" / "faber",
        Path.home() / ".local" / "bin" / "faber",
    ):
        if cand.is_file() and os.access(cand, os.X_OK):
            return str(cand)
    return shutil.which("faber")


def _png_dimensions(path: Path) -> tuple[int, int]:
    head = read_header(path, 64)
    if len(head) < 24 or not head.startswith(PNG_MAGIC) or head[12:16] != b"IHDR":
        raise BladeError("invalidMedia", "Not a valid PNG image (magic header mismatch).")
    w, h = struct.unpack(">II", head[16:24])
    return int(w), int(h)


def _run_native_diff(baseline: Path, after: Path) -> Optional[Dict[str, Any]]:
    faber_bin = _find_faber_bin()
    if not faber_bin:
        return None
    try:
        proc = subprocess.run(
            [faber_bin, "diff", str(baseline), str(after), "--json"],
            capture_output=True,
            text=True,
            timeout=10,
        )
        if not proc.stdout.strip():
            return {"_error": True, "detail": (proc.stderr or f"faber diff exited {proc.returncode}").strip()}
        parsed = json.loads(proc.stdout)
        if not isinstance(parsed, dict):
            return {"_error": True, "detail": "faber diff returned non-object JSON."}
        if parsed.get("ok") is False or not isinstance(parsed.get("passed"), bool) or (proc.returncode != 0 and parsed.get("passed") is not False):
            msg = str(parsed.get("message") or parsed.get("error") or proc.stderr or f"faber diff exited {proc.returncode}").strip()
            return {"_error": True, "detail": msg}
        return parsed
    except Exception as exc:
        return {"_error": True, "detail": str(exc)}


def handle_match(params: Dict[str, Any]) -> Dict[str, Any]:
    raw_path = str(params.get("path") or "")
    p = is_safe_input_file(raw_path)
    if p is None or not p.is_file():
        return {"matches": False, "confidence": 0, "mediaType": ""}
    head = read_header(p, 64)
    # Reject polyglot PNG+PDF or PNG+script fail-closed.
    if (
        len(head) >= 24
        and head.startswith(PNG_MAGIC)
        and head[12:16] == b"IHDR"
        and b"%PDF-" not in head
        and b"<script" not in head.lower()
    ):
        return {"matches": True, "confidence": 98, "mediaType": "image/png"}
    return {"matches": False, "confidence": 0, "mediaType": ""}


def _is_number(value: Any) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(float(value))


def _extract_pixel_diff_ratio(native: Dict[str, Any], width: int, height: int) -> Optional[float]:
    raw_ratio = native.get("pixelDiffRatio")
    if _is_number(raw_ratio):
        return max(0.0, float(raw_ratio))
    changed = native.get("changedPixels")
    if _is_number(changed):
        total = native.get("totalPixels")
        if _is_number(total) and float(total) > 0:
            total_pixels = float(total)
        else:
            before_sz = native.get("beforeSize") if isinstance(native.get("beforeSize"), dict) else {}
            after_sz = native.get("afterSize") if isinstance(native.get("afterSize"), dict) else {}
            bw = before_sz.get("width") if _is_number(before_sz.get("width")) else width
            bh = before_sz.get("height") if _is_number(before_sz.get("height")) else height
            aw = after_sz.get("width") if _is_number(after_sz.get("width")) else width
            ah = after_sz.get("height") if _is_number(after_sz.get("height")) else height
            total_pixels = float(max(int(bw), int(aw), 0) * max(int(bh), int(ah), 0))
        return max(0.0, float(changed) / total_pixels) if total_pixels > 0 else 0.0
    raw_percent = native.get("pixelDiffPercent")
    if _is_number(raw_percent):
        return max(0.0, float(raw_percent) / 100.0)
    if native.get("passed") is True:
        return 0.0
    return None


def handle_inspect(params: Dict[str, Any]) -> Dict[str, Any]:
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    if p is None or not p.is_file():
        return build_receipt(source="faber.ui-visual", status="SKIPPED", findings=[], summary="Source PNG missing.")
    w, h = _png_dimensions(p)
    findings: List[Dict[str, Any]] = []
    if w < 16 or h < 16:
        findings.append({
            "id": "UI-TINY-FRAME",
            "anchor": "ui:host:frame@0.0,0.0,1.0,1.0",
            "severity": "blocking",
            "detail": f"Frame {w}x{h} is smaller than 16x16 minimum.",
        })
    base = params.get("baselinePath")
    engine = "python-structural-fallback"
    missing_baseline = not base
    pixel_diff_ratio: Optional[float] = None
    if base:
        bp = is_safe_input_file(str(base))
        if bp and bp.is_file():
            native = _run_native_diff(bp, p)
            if native is not None and native.get("_error"):
                engine = "faber-diff"
                findings.append({
                    "id": "UI-DIFF-ERROR",
                    "anchor": "ui:host:frame@0.0,0.0,1.0,1.0",
                    "severity": "blocking",
                    "detail": f"Canonical faber diff failed: {native['detail']}",
                })
            elif native is not None:
                engine = "faber-diff"
                pixel_diff_ratio = _extract_pixel_diff_ratio(native, w, h)
                changed_pixels = native.get("changedPixels")
                ssim = native.get("ssim")
                ratio_str = f"{pixel_diff_ratio:.6f}" if pixel_diff_ratio is not None else "unknown"
                has_drift = (pixel_diff_ratio is not None and pixel_diff_ratio > 0.0) or (
                    _is_number(changed_pixels) and float(changed_pixels) > 0.0
                )
                if native.get("passed") is False:
                    detail = (
                        f"Native visual diff failed (pixelDiffRatio={ratio_str}, "
                        f"changedPixels={changed_pixels}, ssim={ssim})."
                    )
                    finding: Dict[str, Any] = {
                        "id": "UI-VISUAL-DRIFT",
                        "anchor": "ui:host:frame@0.0,0.0,1.0,1.0",
                        "severity": "blocking",
                        "detail": detail,
                    }
                    if pixel_diff_ratio is not None:
                        finding["pixelDiffRatio"] = pixel_diff_ratio
                    findings.append(finding)
                elif has_drift:
                    detail = (
                        f"Native visual diff reported drift (pixelDiffRatio={ratio_str}, "
                        f"changedPixels={changed_pixels}, ssim={ssim})."
                    )
                    finding = {
                        "id": "UI-VISUAL-DRIFT",
                        "anchor": "ui:host:frame@0.0,0.0,1.0,1.0",
                        "severity": "advisory",
                        "detail": detail,
                    }
                    if pixel_diff_ratio is not None:
                        finding["pixelDiffRatio"] = pixel_diff_ratio
                    findings.append(finding)
    try:
        from PIL import Image, ImageStat  # type: ignore

        with Image.open(p) as im:
            rgba = im.convert("RGBA")
            stat = ImageStat.Stat(rgba)
            if max(stat.stddev[:3]) < 0.5 and stat.mean[3] > 250:
                findings.append({
                    "id": "UI-BLANK-FRAME",
                    "anchor": "ui:host:frame@0.0,0.0,1.0,1.0",
                    "severity": "advisory",
                    "detail": "Captured frame appears visually uniform (possible blank render).",
                })
            if base and engine != "faber-diff":
                bp = is_safe_input_file(str(base))
                if bp and bp.is_file():
                    from conformance import dhash as dhash_mod

                    dist = dhash_mod.hamming_distance(dhash_mod.compute_dhash(bp), dhash_mod.compute_dhash(p))
                    if dist > 0:
                        findings.append({
                            "id": "UI-VISUAL-DRIFT",
                            "anchor": "ui:host:frame@0.0,0.0,1.0,1.0",
                            "severity": "advisory",
                            "detail": f"dHash Hamming distance vs baseline: {dist}.",
                        })
    except Exception:
        pass
    if any(f["severity"] == "blocking" for f in findings):
        status = "FAIL"
    elif engine == "python-structural-fallback":
        status = "SKIPPED"
    else:
        status = "PASS"
    note = f"PNG {w}x{h} ({engine})"
    if engine == "python-structural-fallback":
        note += "; baselinePath required for canonical faber diff" if missing_baseline else "; canonical faber diff unavailable"
    receipt = build_receipt(source="faber.ui-visual", status=status, findings=findings, summary=note, engine=engine)
    if pixel_diff_ratio is not None:
        receipt["pixelDiffRatio"] = pixel_diff_ratio
        digest_input = {k: v for k, v in receipt.items() if k != "digest"}
        receipt["digest"] = sha256_bytes(json.dumps(digest_input, sort_keys=True, separators=(",", ":")).encode("utf-8"))
    return receipt


def handle_render(params: Dict[str, Any]) -> Dict[str, Any]:
    packet = params.get("packet") or {}
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    w, h = _png_dimensions(p) if (p and p.is_file()) else (0, 0)
    digest = sha256_file(p) if (p and p.is_file()) else str((packet.get("sourceRef") or {}).get("digest") or "")
    size_bytes = p.stat().st_size if (p and p.is_file()) else 0
    return build_review_view(
        blade_id=MANIFEST["id"],
        packet_id=str(packet.get("packetId") or "pkt_local"),
        revision_id=str(packet.get("revisionId") or "rev_1"),
        surface="image",
        compare_mode=str(params.get("viewMode") or "side-by-side"),
        title=p.name if p else "UI Capture",
        subtitle=f"{w}x{h} PNG · read-only visual review",
        metrics=[
            {"id": "dims", "label": "Dimensions", "value": f"{w}×{h}", "status": "info"},
            {"id": "bytes", "label": "Size", "value": f"{size_bytes:,} B", "status": "info"},
            {"id": "mode", "label": "Edit", "value": "Read-only", "status": "info"},
        ],
        items=[{"kind": "image", "digest": digest, "width": w, "height": h, "anchor": "ui:host:frame@0.0,0.0,1.0,1.0"}],
        overlays=list(params.get("overlays") or []),
        controls=["zoom", "pin", "wipe", "overlay", "compare", "promote-scar"],
    )


def handle_edit(_params: Dict[str, Any]) -> Dict[str, Any]:
    raise BladeError("editUnsupported", "UI & Visual blade is strictly read-only; send UI fixes to the agent.", exit_code=1)


def handle_scar(params: Dict[str, Any]) -> Dict[str, Any]:
    return stage_b_scar_check(
        params.get("issue") or {},
        params.get("fixtureBundle") or {},
        lambda path, rule: check_scar_regex(str(rule.get("detect") or ""), path) if rule.get("detect") else False,
    )


if __name__ == "__main__":
    raise SystemExit(
        run_stdio_blade(
            MANIFEST,
            {
                "match": handle_match,
                "inspect": handle_inspect,
                "render": handle_render,
                "edit": handle_edit,
                "scar": handle_scar,
            },
        )
    )
