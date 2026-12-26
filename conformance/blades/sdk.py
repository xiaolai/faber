#!/usr/bin/env python3
"""Faber Plugin SDK & 5-Hook Conformance Harness.

Scaffolds Python (`stdio-jsonrpc`), Rust (`stdio-jsonrpc` / `blade-abi`), and Swift (`FaberPlugin`)
plugins from canonical templates, validates `blade.json` v1 manifests + SHA-256 trust digests,
and runs the 5-hook conformance harness (`match`, `inspect`, `render`, `edit`, `scar`).
"""

from __future__ import annotations

import argparse
import json
import math
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import wave
import zipfile
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

_ROOT = Path(__file__).resolve().parents[2]
if str(_ROOT) not in sys.path:
    sys.path.insert(0, str(_ROOT))

from conformance.blades.protocol import (
    COMPARE_MODES,
    VIEW_SURFACES,
    compute_trust_digest,
    sha256_file,
    validate_blade_manifest,
)

TEMPLATES_DIR = Path(__file__).resolve().with_name("templates")
SUPPORTED_TEMPLATES = ("python", "rust", "swift")
_HEX64_RE = re.compile(r"^[0-9a-f]{64}$")
_TEXT_EXTENSIONS = frozenset({".md", ".markdown", ".mmd", ".diff", ".patch", ".swift", ".rs", ".py", ".ts", ".js", ".go", ".c", ".h"})
_VALID_ID_RE = re.compile(r"^[a-z][a-z0-9._-]{1,63}$")


def normalize_plugin_id(raw_name: str) -> str:
    cleaned = re.sub(r"[^a-z0-9._-]+", "-", raw_name.strip().lower()).strip("._-")
    if not cleaned:
        raise ValueError(f"Invalid plugin name '{raw_name}'.")
    if "." not in cleaned:
        cleaned = f"custom.{cleaned}"
    if not cleaned[0].isalpha():
        cleaned = f"p{cleaned}"
    cleaned = cleaned[:64]
    if not _VALID_ID_RE.match(cleaned):
        raise ValueError(f"Normalized plugin id '{cleaned}' is invalid.")
    return cleaned


def _slug_to_crate(blade_id: str) -> str:
    slug = re.sub(r"[^a-z0-9]+", "-", blade_id.lower()).strip("-")
    if not slug or not slug[0].isalpha():
        slug = f"faber-{slug}"
    return f"{slug}-blade"


def _slug_to_pascal(blade_id: str) -> str:
    parts = [p for p in re.split(r"[^a-zA-Z0-9]+", blade_id) if p]
    name = "".join(p[:1].upper() + p[1:] for p in parts) or "Custom"
    if not name[0].isalpha():
        name = "Plugin" + name
    return f"{name}Plugin"


def validate_manifest_file(path: Path) -> Dict[str, Any]:
    if not path.is_file():
        return {"ok": False, "errors": [f"Missing manifest: {path}"]}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, ValueError) as exc:
        return {"ok": False, "errors": [f"Invalid JSON in manifest: {exc}"]}
    if not isinstance(data, dict):
        return {"ok": False, "errors": ["Manifest root must be a JSON object."]}
    errors = validate_blade_manifest(data)
    trust_digest = compute_trust_digest(path.parent, data)
    return {
        "ok": not errors,
        "id": data.get("id"),
        "uiTier": data.get("uiTier", "tier0_ir"),
        "trustDigest": trust_digest,
        "errors": errors,
    }


def _rewrite_template_text(text: str, replacements: Sequence[Tuple[str, str]]) -> str:
    out = text
    for old, new in replacements:
        out = out.replace(old, new)
    return out


def new_blade(
    name: str,
    dest_dir: Optional[Path] = None,
    *,
    template: str = "python",
    display_name: Optional[str] = None,
    force: bool = False,
    faber_package: Optional[Path] = None,
) -> Dict[str, Any]:
    if template not in SUPPORTED_TEMPLATES:
        return {"ok": False, "errors": [f"Unsupported template '{template}'. Choose one of: {', '.join(SUPPORTED_TEMPLATES)}."], "exitCode": 2}
    try:
        blade_id = normalize_plugin_id(name)
    except ValueError as exc:
        return {"ok": False, "errors": [str(exc)], "exitCode": 2}

    template_dir = TEMPLATES_DIR / template
    if not template_dir.is_dir():
        return {"ok": False, "errors": [f"Template directory missing: {template_dir}"], "exitCode": 3}

    target = dest_dir if dest_dir is not None else (Path.cwd() / blade_id)
    if target.exists() and any(target.iterdir()) and not force:
        return {"ok": False, "errors": [f"Target directory already exists and is non-empty: {target} (pass --force to overwrite)."], "exitCode": 2}
    target.mkdir(parents=True, exist_ok=True)

    label = display_name or f"{blade_id} Plugin"
    crate_name = _slug_to_crate(blade_id)
    swift_module = _slug_to_pascal(blade_id)

    replacements: List[Tuple[str, str]]
    if template == "python":
        replacements = [
            ("template.python", blade_id),
            ("Template Python Plugin", label),
        ]
    elif template == "rust":
        replacements = [
            ("template.rust", blade_id),
            ("template-rust-blade", crate_name),
            ("Template Rust Plugin", label),
        ]
    else:
        resolved_pkg = (faber_package if faber_package is not None else _ROOT).resolve()
        escaped_pkg = str(resolved_pkg).replace("\\", "\\\\").replace('"', '\\"')
        escaped_pkg_name = resolved_pkg.name.replace("\\", "\\\\").replace('"', '\\"')
        replacements = [
            ("template.swift", blade_id),
            ("TemplateSwiftPlugin", swift_module),
            ("Template Swift Plugin", label),
            ('.package(path: "../../../../..")', f'.package(path: "{escaped_pkg}")'),
            ('package: "Faber"', f'package: "{escaped_pkg_name}"'),
        ]

    created_files: List[str] = []
    for src in sorted(template_dir.rglob("*")):
        rel = src.relative_to(template_dir)
        rel_str = str(rel).replace("TemplateSwiftPlugin", swift_module) if template == "swift" else str(rel)
        dst = target / rel_str
        if src.is_dir():
            dst.mkdir(parents=True, exist_ok=True)
            continue
        dst.parent.mkdir(parents=True, exist_ok=True)
        content = src.read_text(encoding="utf-8")
        dst.write_text(_rewrite_template_text(content, replacements), encoding="utf-8")
        if src.suffix == ".py":
            dst.chmod(0o755)
        created_files.append(str(rel_str))

    manifest_check = validate_manifest_file(target / "blade.json")
    if not manifest_check["ok"]:
        return {"ok": False, "errors": manifest_check["errors"], "exitCode": 1}

    return {
        "ok": True,
        "id": blade_id,
        "template": template,
        "dir": str(target),
        "manifest": str(target / "blade.json"),
        "trustDigest": manifest_check.get("trustDigest"),
        "files": created_files,
        "exitCode": 0,
    }


def init_blade(
    blade_id: str,
    dest_dir: Path,
    display_name: Optional[str] = None,
    template: str = "python",
    faber_package: Optional[Path] = None,
) -> Dict[str, Any]:
    """Backward-compatible wrapper around `new_blade`."""
    return new_blade(
        blade_id,
        dest_dir=dest_dir,
        template=template,
        display_name=display_name,
        force=True,
        faber_package=faber_package,
    )


def _resolve_command_cwd(blade_dir: Path, cmd: Sequence[str]) -> Tuple[List[str], Path]:
    entry = str(cmd[-1]) if cmd else ""
    if entry.startswith("/"):
        return list(cmd), blade_dir
    if (blade_dir / entry).exists():
        return list(cmd), blade_dir
    # Handle bundled blades installed under <root>/conformance/blades/<name>
    if len(blade_dir.parents) >= 3 and (blade_dir.parents[2] / entry).exists():
        return list(cmd), blade_dir.parents[2]
    if (_ROOT / entry).exists():
        return list(cmd), _ROOT
    return list(cmd), blade_dir


def _rpc_call(cmd: List[str], cwd: Path, method: str, params: Dict[str, Any], timeout: int = 15) -> Dict[str, Any]:
    req = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}) + "\n"
    proc = subprocess.run(cmd, cwd=str(cwd), input=req, text=True, capture_output=True, timeout=timeout, check=False)
    if proc.returncode != 0:
        raise RuntimeError(f"Blade exited {proc.returncode}: {proc.stderr.strip()}")
    line = next((ln for ln in proc.stdout.splitlines() if ln.strip()), "")
    if not line:
        raise RuntimeError("Empty JSON-RPC response")
    payload = json.loads(line)
    if "error" in payload:
        raise RuntimeError(payload["error"].get("message", "RPC error"))
    return payload["result"]


def _rpc_call_raw(cmd: List[str], cwd: Path, method: str, params: Dict[str, Any], timeout: int = 15) -> Tuple[bool, Dict[str, Any], str]:
    req = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}) + "\n"
    try:
        proc = subprocess.run(cmd, cwd=str(cwd), input=req, text=True, capture_output=True, timeout=timeout, check=False)
    except Exception as exc:
        return False, {}, str(exc)
    if proc.returncode != 0:
        return False, {}, proc.stderr.strip() or f"exit {proc.returncode}"
    line = next((ln for ln in proc.stdout.splitlines() if ln.strip()), "")
    if not line:
        return False, {}, "empty response"
    try:
        payload = json.loads(line)
    except ValueError as exc:
        return False, {}, f"invalid JSON: {exc}"
    if "error" in payload:
        return False, payload["error"], str(payload["error"].get("message") or "RPC error")
    result = payload.get("result")
    return True, result if isinstance(result, dict) else {}, ""


def _write_png(path: Path, size: int = 32, rgba: Tuple[int, int, int, int] = (20, 90, 180, 255)) -> None:
    try:
        from PIL import Image

        Image.new("RGBA", (size, size), rgba).save(path, "PNG")
        return
    except Exception:
        pass
    import zlib

    raw = b"".join(b"\x00" + bytes(rgba) * size for _ in range(size))

    def chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")
    path.write_bytes(png)


def _write_optical_icon_png(path: Path, box: Tuple[int, int, int, int], size: int = 1024) -> None:
    try:
        from PIL import Image, ImageDraw

        img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        ImageDraw.Draw(img).rectangle(box, fill=(20, 90, 180, 255))
        img.save(path, "PNG")
        return
    except Exception:
        pass
    import zlib

    x0, y0, x1, y1 = box
    transparent_px = b"\x00\x00\x00\x00"
    opaque_px = b"\x14\x5a\xb4\xff"
    full_row = b"\x00" + opaque_px * size
    empty_row = b"\x00" + transparent_px * size
    inner_row = b"\x00" + transparent_px * x0 + opaque_px * (x1 - x0) + transparent_px * (size - x1)
    rows = []
    for y in range(size):
        if y0 <= y < y1:
            rows.append(full_row if (x0 == 0 and x1 == size) else inner_row)
        else:
            rows.append(empty_row)

    def chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(b"".join(rows))) + chunk(b"IEND", b""))


def _write_wav(path: Path, *, sample_rate: int = 48000, amplitude: int = 10000) -> None:
    with wave.open(str(path), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sample_rate)
        frames = bytearray()
        for i in range(max(1200, sample_rate // 10)):
            val = int(max(-32768, min(32767, amplitude * math.sin(2.0 * math.pi * 440.0 * i / sample_rate))))
            frames.extend(struct.pack("<h", val))
        wf.writeframes(bytes(frames))


def _write_synthetic_sample(blade_id: str, manifest: Dict[str, Any], blade_dir: Path, tmp_dir: Path) -> Optional[Path]:
    exts = list((manifest.get("match") or {}).get("extensions") or [])
    # Prefer bundled sample.<ext> in the plugin directory.
    for ext in exts:
        cand = blade_dir / f"sample{ext}"
        if cand.is_file():
            return cand

    if blade_id == "faber.ui-visual":
        p = tmp_dir / "sample.png"
        _write_png(p, 64)
        return p
    if blade_id == "faber.icon-asset":
        bundle = tmp_dir / "Sample.icon"
        (bundle / "Assets").mkdir(parents=True, exist_ok=True)
        (bundle / "icon.json").write_text(
            json.dumps(
                {
                    "fill": {"solid": "srgb:1.00000,1.00000,1.00000,1.00000"},
                    "groups": [
                        {
                            "name": "foreground",
                            "layers": [
                                {
                                    "name": "fg",
                                    "image-name": "fg.png",
                                    "glass": False,
                                    "position": {"scale": 0.72, "translation-in-points": [0, 0]},
                                }
                            ],
                            "specular": False,
                            "shadow": {"kind": "none", "opacity": 0.0},
                            "translucency": {"enabled": False, "value": 0.0},
                        }
                    ],
                    "supported-platforms": {"circles": ["watchOS"], "squares": "shared"},
                },
                indent=2,
            ),
            encoding="utf-8",
        )
        _write_png(bundle / "Assets" / "fg.png", 64)
        return bundle
    if blade_id == "faber.doc-v1":
        p = tmp_dir / "sample.md"
        p.write_text("# Conformance Sample\n\n- [ ] Verify dry-run edit\n", encoding="utf-8")
        return p
    if blade_id == "faber.code-diff":
        p = tmp_dir / "sample.diff"
        p.write_text("--- a/Sources/Demo.swift\n+++ b/Sources/Demo.swift\n@@ -1,2 +1,2 @@\n-let x = 1\n+let x = 2\n", encoding="utf-8")
        return p
    if blade_id == "ludus.music-score":
        p = tmp_dir / "sample.musicxml"
        p.write_text(
            '<?xml version="1.0"?><score-partwise version="4.0"><part-list><score-part id="P1"/></part-list>'
            '<part id="P1"><measure number="1"><attributes><divisions>4</divisions></attributes>'
            '<note><pitch><step>C</step><octave>5</octave></pitch><duration>4</duration><voice>1</voice></note>'
            '<sound tempo="120"/></measure></part></score-partwise>',
            encoding="utf-8",
        )
        return p
    if blade_id == "faber.video-timeline":
        p = tmp_dir / "sample.otio"
        p.write_text(
            json.dumps(
                {
                    "OTIO_SCHEMA": "Timeline.1",
                    "name": "Sample",
                    "tracks": {
                        "OTIO_SCHEMA": "Stack.1",
                        "children": [
                            {
                                "OTIO_SCHEMA": "Track.1",
                                "name": "sub",
                                "kind": "Subtitle",
                                "children": [
                                    {
                                        "OTIO_SCHEMA": "Clip.1",
                                        "name": "c1",
                                        "source_range": {"duration": {"value": 48, "rate": 24}},
                                        "metadata": {"caption": "Short line"},
                                    }
                                ],
                            }
                        ],
                    },
                }
            ),
            encoding="utf-8",
        )
        return p
    if blade_id == "faber.media":
        p = tmp_dir / "sample.wav"
        _write_wav(p)
        return p
    return None


def _build_edit_params(blade_id: str, sample_copy: Path, base_digest: str) -> Dict[str, Any]:
    params: Dict[str, Any] = {"sourcePath": str(sample_copy), "baseDigest": base_digest}
    if blade_id == "faber.doc-v1":
        params.update({"nodeId": "p-3", "op": "toggleTask"})
    elif blade_id == "faber.code-diff":
        params.update({"startLine": 1, "endLine": 1, "replacement": "--- a/Sources/Demo.swift\n"})
    elif blade_id == "faber.icon-asset":
        params.update({"op": "setScale", "layerName": "fg", "value": 0.84})
    elif blade_id == "ludus.music-score":
        params.update({"op": "setTempo", "bpm": 108})
    elif blade_id == "faber.video-timeline":
        params.update({"op": "setCaption", "clipId": "c1", "caption": "Updated caption"})
    else:
        params.update({"op": "appendNote", "note": "Conformance dry-run"})
    return params


def _digest_target(sample: Path) -> str:
    if sample.is_dir():
        for name in ("icon.json", "faber.json", "Contents.json"):
            cand = sample / name
            if cand.is_file():
                return sha256_file(cand)
        return "0" * 64
    return sha256_file(sample)


def _snapshot_tree(path: Path) -> Dict[str, str]:
    if path.is_file():
        return {path.name: sha256_file(path)}
    snap: Dict[str, str] = {}
    for child in sorted(path.rglob("*")):
        if child.is_file() and not child.is_symlink():
            snap[str(child.relative_to(path))] = sha256_file(child)
    return snap


def _validate_receipt_shape(blade_id: str, receipt: Dict[str, Any], *, forbid_pass: bool = False) -> Tuple[bool, str]:
    if receipt.get("schema") != "audit-receipt.v2":
        return False, f"Expected schema audit-receipt.v2, got {receipt.get('schema')!r}"
    if receipt.get("source") != blade_id:
        return False, f"Expected source {blade_id!r}, got {receipt.get('source')!r}"
    status = receipt.get("status")
    expected_codes = {"PASS": 0, "FAIL": 1, "SKIPPED": 3}
    if status not in expected_codes:
        return False, f"Invalid receipt status {status!r}"
    if forbid_pass and status == "PASS":
        return False, "Missing/invalid input MUST NOT return PASS"
    if receipt.get("exitCode") != expected_codes[status]:
        return False, f"Status {status} must use exitCode {expected_codes[status]}, got {receipt.get('exitCode')!r}"
    findings = receipt.get("findings")
    if not isinstance(findings, list):
        return False, "findings must be a list"
    for count_key in ("blocking", "advisory"):
        if not isinstance(receipt.get(count_key), int) or isinstance(receipt.get(count_key), bool):
            return False, f"{count_key} must be an integer"
    digest = str(receipt.get("digest") or "")
    if not _HEX64_RE.match(digest):
        return False, f"digest must be 64 lowercase hex chars, got {digest!r}"
    return True, f"status={status} exitCode={receipt['exitCode']}"


def _validate_review_view_shape(blade_id: str, view: Dict[str, Any]) -> Tuple[bool, str]:
    if view.get("schema") != "review-view.v1":
        return False, f"Expected schema review-view.v1, got {view.get('schema')!r}"
    if view.get("bladeId") != blade_id:
        return False, f"Expected bladeId {blade_id!r}, got {view.get('bladeId')!r}"
    if view.get("surface") not in VIEW_SURFACES:
        return False, f"Invalid surface {view.get('surface')!r}"
    if view.get("compareMode") not in COMPARE_MODES:
        return False, f"Invalid compareMode {view.get('compareMode')!r}"
    if not isinstance(view.get("title"), str) or not view["title"].strip():
        return False, "title must be a non-empty string"
    for list_key in ("metrics", "items", "overlays", "controls"):
        if not isinstance(view.get(list_key), list):
            return False, f"{list_key} must be a list"
    return True, f"surface={view['surface']} compareMode={view['compareMode']}"


def _build_scar_bundles(blade_id: str, manifest: Dict[str, Any], blade_dir: Path, tmp_dir: Path) -> Tuple[Path, Path, Path, Dict[str, Any]]:
    fixtures_dir = blade_dir / "fixtures"
    exts = list((manifest.get("match") or {}).get("extensions") or [".custom"])
    ext = exts[0]
    if (fixtures_dir / f"bad{ext}").is_file() and (fixtures_dir / f"good{ext}").is_file() and (fixtures_dir / f"clean{ext}").is_file():
        return (
            fixtures_dir / f"bad{ext}",
            fixtures_dir / f"good{ext}",
            fixtures_dir / f"clean{ext}",
            {"rule_id": "SCAR-CONFORMANCE", "detect": "SCAR_FAIL"},
        )

    scar_dir = tmp_dir / "scar"
    scar_dir.mkdir(parents=True, exist_ok=True)
    if blade_id == "faber.media":
        bad, good, clean = scar_dir / "bad.wav", scar_dir / "good.wav", scar_dir / "clean.wav"
        _write_wav(bad, sample_rate=44100, amplitude=32767)
        _write_wav(good, sample_rate=48000, amplitude=10000)
        _write_wav(clean, sample_rate=48000, amplitude=8000)
        return bad, good, clean, {"rule_id": "MEDIA-NO-CLIP", "requireSampleRate": 48000}
    if blade_id == "ludus.music-score":
        bad, good, clean = scar_dir / "bad.musicxml", scar_dir / "good.musicxml", scar_dir / "clean.musicxml"
        tmpl = (
            '<?xml version="1.0"?><score-partwise version="4.0"><part-list><score-part id="P1"/></part-list>'
            '<part id="P1"><measure number="1"><attributes><divisions>4</divisions></attributes>'
            '<note><pitch><step>C</step><octave>{oct}</octave></pitch><duration>4</duration><voice>1</voice></note>'
            '<sound tempo="120"/></measure></part></score-partwise>'
        )
        bad.write_text(tmpl.format(oct=9), encoding="utf-8")
        good.write_text(tmpl.format(oct=5), encoding="utf-8")
        clean.write_text(tmpl.format(oct=4), encoding="utf-8")
        return bad, good, clean, {"rule_id": "SCORE-RANGE", "maxMidi": 96, "minMidi": 24}
    if blade_id == "faber.video-timeline":
        bad, good, clean = scar_dir / "bad.otio", scar_dir / "good.otio", scar_dir / "clean.otio"

        def make_otio(caption: str) -> str:
            return json.dumps(
                {
                    "OTIO_SCHEMA": "Timeline.1",
                    "name": "Scar",
                    "tracks": {
                        "OTIO_SCHEMA": "Stack.1",
                        "children": [
                            {
                                "OTIO_SCHEMA": "Track.1",
                                "name": "sub",
                                "kind": "Subtitle",
                                "children": [
                                    {
                                        "OTIO_SCHEMA": "Clip.1",
                                        "name": "c1",
                                        "source_range": {"duration": {"value": 24, "rate": 24}},
                                        "metadata": {"caption": caption},
                                    }
                                ],
                            }
                        ],
                    },
                }
            )

        bad.write_text(make_otio("This subtitle is definitely far too long for one single second."), encoding="utf-8")
        good.write_text(make_otio("OK"), encoding="utf-8")
        clean.write_text(make_otio("Clean"), encoding="utf-8")
        return bad, good, clean, {"rule_id": "VIDEO-SUBTITLE-CPS"}
    if blade_id == "faber.icon-asset":
        bad, good, clean = scar_dir / "bad", scar_dir / "good", scar_dir / "clean"
        for root_dir, fill_box in (
            (bad, (0, 0, 1024, 1024)),       # 1.000 optical ink -> fails APPLE-DOCK-INK
            (good, (112, 112, 912, 912)),    # 0.781 optical ink -> passes 0.72..0.86
            (clean, (128, 128, 896, 896)),   # 0.750 optical ink -> passes 0.72..0.86
        ):
            assets_dir = root_dir / "AppIcon.icon" / "Assets"
            assets_dir.mkdir(parents=True, exist_ok=True)
            _write_optical_icon_png(assets_dir / "fg.png", fill_box)
            (root_dir / "AppIcon.icon" / "icon.json").write_text(
                json.dumps(
                    {
                        "fill": {"solid": "srgb:1.00000,1.00000,1.00000,1.00000"},
                        "groups": [{"name": "fg", "layers": [{"name": "fg", "image-name": "fg.png"}]}],
                    }
                ),
                encoding="utf-8",
            )
        return bad, good, clean, {"platform": "macos", "rule_id": "APPLE-DOCK-INK"}

    bad, good, clean = scar_dir / f"bad{ext}", scar_dir / f"good{ext}", scar_dir / f"clean{ext}"
    bad.write_text("SCAR_FAIL defect marker\n", encoding="utf-8")
    good.write_text("clean compliant line\n", encoding="utf-8")
    clean.write_text("ordinary corpus entry\n", encoding="utf-8")
    return bad, good, clean, {"rule_id": "SCAR-CONFORMANCE", "detect": "SCAR_FAIL"}


def _resolve_faber_core_archive(search_root: Path) -> Optional[str]:
    env_archive = os.environ.get("FABER_CORE_ARCHIVE", "").strip()
    if env_archive:
        resolved = os.path.abspath(env_archive)
        if Path(resolved).is_file():
            return resolved
    candidates: List[Path] = []
    for root in [search_root]:
        candidates.extend([
            root / ".build" / "plugins" / "outputs" / root.name.lower() / "FaberNativeBridge" / "destination" / "RustCore" / "runtime-target" / "release" / "libfaber_host_bridge.a",
            root / "core" / "target" / "release" / "libfaber_host_bridge.a",
            root / "core" / "target" / "debug" / "libfaber_host_bridge.a",
        ])
        plugins_dir = root / ".build" / "plugins" / "outputs"
        if plugins_dir.is_dir():
            for match in sorted(plugins_dir.rglob("libfaber_host_bridge.a")):
                if "FaberSpecRegistry" in match.parts:
                    continue
                candidates.append(match)
    for cand in candidates:
        if cand.is_file():
            return str(cand.resolve())
    return None


def _detect_faber_package_from_manifest(pkg_swift: Path) -> Path:
    try:
        text = pkg_swift.read_text(encoding="utf-8", errors="replace")
        m = re.search(r'\.package\s*\(\s*path:\s*"([^"]+)"', text)
        if m:
            raw = m.group(1)
            candidate = Path(raw) if raw.startswith("/") else (pkg_swift.parent / raw).resolve()
            if (candidate / "Package.swift").is_file():
                return candidate
    except OSError:
        pass
    return _ROOT


def _check_swift_plugin_build(blade_dir: Path, manifest: Dict[str, Any]) -> List[Dict[str, Any]]:
    checks = _check_swift_plugin_static(blade_dir, manifest)
    pkg_swift = blade_dir / "Package.swift"
    if not pkg_swift.is_file():
        return checks
    env = os.environ.copy()
    pkg_root = _detect_faber_package_from_manifest(pkg_swift)
    core_archive = _resolve_faber_core_archive(pkg_root)
    if core_archive:
        env["FABER_CORE_ARCHIVE"] = core_archive
    try:
        proc = subprocess.run(
            ["swift", "build", "--package-path", str(blade_dir)],
            env=env,
            capture_output=True,
            text=True,
            timeout=300,
            check=False,
        )
    except Exception as exc:
        checks.append({"name": "swift.build", "hook": "manifest", "status": "FAIL", "detail": str(exc)})
        return checks
    if proc.returncode == 0:
        detail = f"swift build succeeded (FABER_CORE_ARCHIVE={'set' if core_archive else 'plugin-built'})"
        checks.append({"name": "swift.build", "hook": "manifest", "status": "PASS", "detail": detail})
    else:
        tail = (proc.stderr or proc.stdout or f"exit {proc.returncode}").strip().splitlines()
        summary = " | ".join(tail[-6:]) if tail else f"exit {proc.returncode}"
        checks.append({"name": "swift.build", "hook": "manifest", "status": "FAIL", "detail": summary})
    return checks


def _validate_cargo_target_artifact(
    *,
    built_path: Path,
    expected_bin: str,
    raw_target_dir: str,
    blade_dir: Path,
) -> Tuple[bool, str]:
    if "\x00" in raw_target_dir:
        return False, "CARGO_TARGET_DIR contains NUL byte"
    target_dir = Path(raw_target_dir)
    if not target_dir.is_absolute():
        # `cargo build` inherits the process cwd (not blade_dir).
        target_dir = Path.cwd() / target_dir
    try:
        resolved_target = target_dir.resolve(strict=True)
    except OSError as exc:
        return False, f"CARGO_TARGET_DIR '{raw_target_dir}' could not be resolved: {exc}"
    if not resolved_target.is_dir():
        return False, f"CARGO_TARGET_DIR '{resolved_target}' is not a directory"
    if not built_path.is_file():
        return False, f"built Rust artifact does not exist: '{built_path}'"
    try:
        rel = built_path.relative_to(resolved_target)
    except ValueError:
        return (
            False,
            f"built artifact '{built_path}' escapes CARGO_TARGET_DIR '{resolved_target}'",
        )
    valid_layout = (
        (len(rel.parts) == 2 and rel.parts[0] == "release" and rel.parts[1] == expected_bin)
        or (len(rel.parts) == 3 and rel.parts[1] == "release" and rel.parts[2] == expected_bin)
    )
    if not valid_layout:
        return (
            False,
            f"built artifact '{rel.as_posix()}' is not a release binary named '{expected_bin}' under CARGO_TARGET_DIR",
        )
    return True, ""


def _check_rust_plugin_build(blade_dir: Path, manifest: Dict[str, Any]) -> Tuple[Optional[Dict[str, Any]], Optional[str]]:
    cargo_toml = blade_dir / "Cargo.toml"
    cmd = (manifest.get("transport") or {}).get("command") or []
    if not cargo_toml.is_file() or not cmd or not str(cmd[0]).startswith("./target/release/"):
        return None, None
    last_err: List[str] = []
    for flags in (["--release", "--offline"], ["--release"]):
        try:
            proc = subprocess.run(
                ["cargo", "build", *flags, "--message-format=json", "--manifest-path", str(cargo_toml)],
                capture_output=True,
                text=True,
                timeout=300,
                check=False,
            )
        except Exception as exc:
            return {"name": "rust.build", "hook": "manifest", "status": "FAIL", "detail": str(exc)}, None
        if proc.returncode == 0:
            declared_rel = str(cmd[0])
            expected_bin = Path(declared_rel).name
            built_exe: Optional[str] = None
            for line in proc.stdout.splitlines():
                line = line.strip()
                if not line:
                    continue
                try:
                    msg = json.loads(line)
                except ValueError:
                    continue
                if msg.get("reason") == "compiler-artifact":
                    target_info = msg.get("target") or {}
                    target_kinds = target_info.get("kind") or []
                    exe = msg.get("executable")
                    if "bin" in target_kinds and isinstance(exe, str) and exe and Path(exe).is_file():
                        if Path(exe).name == expected_bin or target_info.get("name") == expected_bin:
                            built_exe = str(Path(exe).resolve())
            if not built_exe:
                return {"name": "rust.build", "hook": "manifest", "status": "FAIL", "detail": f"cargo did not emit expected binary '{expected_bin}'"}, None
            # Validate built Rust artifact path cleanly both with and without CARGO_TARGET_DIR.
            built_path = Path(built_exe).resolve()
            raw_target_dir = os.environ.get("CARGO_TARGET_DIR", "")
            if raw_target_dir:
                ok_path, path_err = _validate_cargo_target_artifact(
                    built_path=built_path,
                    expected_bin=expected_bin,
                    raw_target_dir=raw_target_dir,
                    blade_dir=blade_dir,
                )
                if not ok_path:
                    return {"name": "rust.build", "hook": "manifest", "status": "FAIL", "detail": path_err}, None
            else:
                declared_abs = (blade_dir / declared_rel).resolve()
                if declared_abs != built_path:
                    return {
                        "name": "rust.build",
                        "hook": "manifest",
                        "status": "FAIL",
                        "detail": f"manifest command '{declared_rel}' does not match built artifact '{built_exe}'",
                    }, None
            return {"name": "rust.build", "hook": "manifest", "status": "PASS", "detail": f"cargo build {' '.join(flags)} -> {built_path.name}"}, str(built_path)
        last_err = (proc.stderr or proc.stdout or f"exit {proc.returncode}").strip().splitlines()
    summary = " | ".join(last_err[-6:]) if last_err else "cargo build failed"
    return {"name": "rust.build", "hook": "manifest", "status": "FAIL", "detail": summary}, None


def _check_swift_plugin_static(blade_dir: Path, manifest: Dict[str, Any]) -> List[Dict[str, Any]]:
    checks: List[Dict[str, Any]] = []
    swift_files = sorted(blade_dir.rglob("*.swift"))
    pkg_swift = blade_dir / "Package.swift"
    checks.append({"name": "swift.package", "hook": "manifest", "status": "PASS" if pkg_swift.is_file() else "FAIL", "detail": str(pkg_swift.name)})
    source = "\n".join(f.read_text(encoding="utf-8", errors="replace") for f in swift_files if f.name != "Package.swift")
    required_signatures = [
        ("swift.conforms.FaberPlugin", ": FaberPlugin", "match"),
        ("swift.hook.match", "func match(", "match"),
        ("swift.hook.inspect", "func inspect(", "inspect"),
        ("swift.hook.edit", "func executeAction(", "edit"),
        ("swift.hook.scar", "func promoteScar(", "scar"),
    ]
    for name, needle, hook in required_signatures:
        ok = needle in source
        checks.append({"name": name, "hook": hook, "status": "PASS" if ok else "FAIL", "detail": f"Expected '{needle}'"})
    checks.append({"name": "swift.rpc.runtime", "hook": "render", "status": "SKIPPED", "detail": "Compiled Tier-2 Swift plugin executes in-process inside FaberHost."})
    return checks


def _record_hook_summary(checks: List[Dict[str, Any]]) -> Dict[str, str]:
    hooks: Dict[str, str] = {}
    for hook in ("manifest", "match", "inspect", "render", "edit", "scar"):
        scoped = [c["status"] for c in checks if c.get("hook") == hook]
        if not scoped:
            hooks[hook] = "SKIPPED"
        elif any(s == "FAIL" for s in scoped):
            hooks[hook] = "FAIL"
        elif all(s == "SKIPPED" for s in scoped):
            hooks[hook] = "SKIPPED"
        else:
            hooks[hook] = "PASS"
    return hooks


def _resolve_faber_cli_if_present() -> Optional[str]:
    env_bin = os.environ.get("FABER_CLI_BIN")
    if env_bin and Path(env_bin).is_file() and os.access(env_bin, os.X_OK):
        return env_bin
    for cand in (
        _ROOT / ".build" / "debug" / "faber",
        _ROOT / ".build" / "release" / "faber",
        _ROOT / ".build" / "arm64-apple-macosx" / "debug" / "faber",
        Path.home() / ".local" / "bin" / "faber",
    ):
        if cand.is_file() and os.access(cand, os.X_OK):
            return str(cand)
    return shutil.which("faber")


def check_blade(blade_dir: Path, sample_path: Optional[Path] = None) -> Dict[str, Any]:
    """Run the full 5-hook conformance harness against a plugin directory."""
    manifest_path = blade_dir / "blade.json"
    validation = validate_manifest_file(manifest_path)
    if not validation["ok"]:
        checks = [{"name": "manifest.schema", "hook": "manifest", "status": "FAIL", "detail": "; ".join(validation["errors"])}]
        return {
            "schema": "blade-conformance.v1",
            "ok": False,
            "id": validation.get("id"),
            "trustDigest": None,
            "hooks": _record_hook_summary(checks),
            "checks": checks,
            "exitCode": 1,
        }

    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    blade_id = manifest["id"]
    checks: List[Dict[str, Any]] = [
        {"name": "manifest.schema", "hook": "manifest", "status": "PASS", "detail": f"uiTier={manifest.get('uiTier', 'tier0_ir')}"},
    ]

    if manifest["transport"]["kind"] == "builtin":
        trust_digest = compute_trust_digest(blade_dir, manifest, base_root=blade_dir.parents[2] if len(blade_dir.parents) >= 3 else _ROOT)
        checks.append({"name": "manifest.trustDigest", "hook": "manifest", "status": "PASS", "detail": trust_digest or "builtin"})
        checks.extend(_check_swift_plugin_build(blade_dir, manifest))
        hooks = _record_hook_summary(checks)
        ok = all(c["status"] in ("PASS", "SKIPPED") for c in checks)
        return {
            "schema": "blade-conformance.v1",
            "ok": ok,
            "id": blade_id,
            "uiTier": manifest.get("uiTier", "tier2_native"),
            "trustDigest": trust_digest,
            "hooks": hooks,
            "checks": checks,
            "exitCode": 0 if ok else 1,
        }

    rust_build, built_rust_exe = _check_rust_plugin_build(blade_dir, manifest)
    effective_manifest = manifest
    if rust_build is not None:
        checks.append(rust_build)
        if rust_build["status"] == "FAIL":
            trust_digest = compute_trust_digest(blade_dir, manifest, base_root=blade_dir.parents[2] if len(blade_dir.parents) >= 3 else _ROOT)
            checks.append({"name": "manifest.trustDigest", "hook": "manifest", "status": "FAIL", "detail": trust_digest or "build failed"})
            hooks = _record_hook_summary(checks)
            return {
                "schema": "blade-conformance.v1",
                "ok": False,
                "id": blade_id,
                "uiTier": manifest.get("uiTier", "tier0_ir"),
                "trustDigest": trust_digest,
                "hooks": hooks,
                "checks": checks,
                "exitCode": 1,
            }
        if built_rust_exe:
            effective_manifest = dict(manifest)
            eff_transport = dict(manifest["transport"])
            eff_transport["command"] = [built_rust_exe] + list(manifest["transport"]["command"][1:])
            effective_manifest["transport"] = eff_transport

    # Compute trust digest directly on built Rust executable (even when trailing args exist)
    # and execute RPC hooks against that exact artifact.
    if built_rust_exe:
        trust_digest = sha256_file(Path(built_rust_exe))
    else:
        trust_digest = compute_trust_digest(blade_dir, effective_manifest, base_root=blade_dir.parents[2] if len(blade_dir.parents) >= 3 else _ROOT)
    checks.append({"name": "manifest.trustDigest", "hook": "manifest", "status": "PASS" if trust_digest else "FAIL", "detail": trust_digest or "missing transport executable"})

    cmd, cwd = _resolve_command_cwd(blade_dir, effective_manifest["transport"]["command"])
    timeout = max(5, int(manifest["transport"].get("timeoutMs", 10000) / 1000))

    with tempfile.TemporaryDirectory(prefix="faber-plugin-check-") as raw_tmp:
        tmp_dir = Path(raw_tmp)

        # 0. manifest RPC
        ok_m, m_resp, err_m = _rpc_call_raw(cmd, cwd, "manifest", {}, timeout=timeout)
        checks.append(
            {
                "name": "rpc.manifest",
                "hook": "manifest",
                "status": "PASS" if (ok_m and m_resp.get("id") == blade_id) else "FAIL",
                "detail": err_m or f"id={m_resp.get('id')}",
            }
        )

        # 1. match hook — fail-closed traversal & magic-byte spoof rejection (INV_CAPABILITY_FAIL_CLOSED)
        ok_neg, neg_resp, err_neg = _rpc_call_raw(cmd, cwd, "match", {"path": "/nonexistent/../../escape.bin"}, timeout=timeout)
        checks.append(
            {
                "name": "match.traversal_rejected",
                "hook": "match",
                "status": "PASS" if (ok_neg and not neg_resp.get("matches")) else "FAIL",
                "detail": err_neg or f"matches={neg_resp.get('matches')}",
            }
        )

        exts = list((manifest.get("match") or {}).get("extensions") or [".custom"])
        primary_ext = exts[0]
        spoof_cases = [
            ("elf", b"\x7fELF\x02\x01\x01\x00"),
            ("polyglot_png_pdf", b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01%PDF-1.7"),
            ("nul_binary", b"\x00\x01\x02\x03bogus\x00bytes"),
        ]
        if primary_ext.lower() not in _TEXT_EXTENSIONS:
            spoof_cases.append(("bogus_ascii", b"definitely not a valid artifact payload"))

        spoof_failures: List[str] = []
        for label, payload in spoof_cases:
            spoof_file = tmp_dir / f"spoof-{label}{primary_ext}"
            spoof_file.write_bytes(payload)
            ok_s, s_resp, err_s = _rpc_call_raw(cmd, cwd, "match", {"path": str(spoof_file)}, timeout=timeout)
            if not ok_s:
                spoof_failures.append(f"{label}:rpc_error({err_s})")
            elif s_resp.get("matches"):
                spoof_failures.append(f"{label}:falsely_matched")
        checks.append(
            {
                "name": "match.magic_spoof_rejected",
                "hook": "match",
                "status": "PASS" if not spoof_failures else "FAIL",
                "detail": "all spoofs rejected" if not spoof_failures else ", ".join(spoof_failures),
            }
        )

        resolved_sample = sample_path if (sample_path and sample_path.exists()) else _write_synthetic_sample(blade_id, manifest, blade_dir, tmp_dir)
        if resolved_sample is not None:
            ok_pos, pos_resp, err_pos = _rpc_call_raw(cmd, cwd, "match", {"path": str(resolved_sample)}, timeout=timeout)
            pos_ok = ok_pos and bool(pos_resp.get("matches")) and bool(pos_resp.get("mediaType"))
            checks.append(
                {
                    "name": "match.sample_accepted",
                    "hook": "match",
                    "status": "PASS" if pos_ok else "FAIL",
                    "detail": err_pos or f"matches={pos_resp.get('matches')} mediaType={pos_resp.get('mediaType')}",
                }
            )
        else:
            checks.append({"name": "match.sample_accepted", "hook": "match", "status": "SKIPPED", "detail": "No --sample supplied"})

        # 2. inspect hook — honest audit-receipt.v2
        ok_miss, miss_resp, err_miss = _rpc_call_raw(cmd, cwd, "inspect", {"sourcePath": str(tmp_dir / f"missing{primary_ext}")}, timeout=timeout)
        if ok_miss:
            miss_valid, miss_detail = _validate_receipt_shape(blade_id, miss_resp, forbid_pass=True)
        else:
            miss_valid, miss_detail = False, err_miss
        checks.append({"name": "inspect.missing_honest_receipt", "hook": "inspect", "status": "PASS" if miss_valid else "FAIL", "detail": miss_detail})

        if resolved_sample is not None:
            ok_insp, insp_resp, err_insp = _rpc_call_raw(cmd, cwd, "inspect", {"sourcePath": str(resolved_sample)}, timeout=timeout)
            if ok_insp:
                insp_valid, insp_detail = _validate_receipt_shape(blade_id, insp_resp)
            else:
                insp_valid, insp_detail = False, err_insp
            checks.append({"name": "inspect.sample_receipt_v2", "hook": "inspect", "status": "PASS" if insp_valid else "FAIL", "detail": insp_detail})

        # 3. render hook — review-view.v1 IR
        if resolved_sample is not None:
            ok_r, rend_resp, err_r = _rpc_call_raw(
                cmd,
                cwd,
                "render",
                {"sourcePath": str(resolved_sample), "packet": {"packetId": "pkt_conformance", "revisionId": "rev_1"}},
                timeout=timeout,
            )
            if ok_r:
                r_valid, r_detail = _validate_review_view_shape(blade_id, rend_resp)
            else:
                r_valid, r_detail = False, err_r
            checks.append({"name": "render.review_view_v1", "hook": "render", "status": "PASS" if r_valid else "FAIL", "detail": r_detail})
        else:
            checks.append({"name": "render.review_view_v1", "hook": "render", "status": "SKIPPED", "detail": "No --sample supplied"})

        # 4. edit hook — dry-run-first zero silent mutation (INV_ZERO_SILENT_MUTATION)
        caps = manifest.get("capabilities") or {}
        if not caps.get("edit"):
            target_arg = str(resolved_sample) if resolved_sample else str(tmp_dir / f"readonly{primary_ext}")
            before_snap = _snapshot_tree(resolved_sample) if resolved_sample else {}
            ok_e, e_resp, err_e = _rpc_call_raw(cmd, cwd, "edit", {"sourcePath": target_arg}, timeout=timeout)
            after_snap = _snapshot_tree(resolved_sample) if resolved_sample else {}
            readonly_ok = (not ok_e or not e_resp.get("ok", True)) and before_snap == after_snap
            checks.append(
                {
                    "name": "edit.readonly_refuses_mutation",
                    "hook": "edit",
                    "status": "PASS" if readonly_ok else "FAIL",
                    "detail": err_e or "read-only plugin refused edit",
                }
            )
        elif resolved_sample is not None:
            copy_dest = tmp_dir / "edit_copy" / resolved_sample.name
            copy_dest.parent.mkdir(parents=True, exist_ok=True)
            if resolved_sample.is_dir():
                shutil.copytree(resolved_sample, copy_dest)
            else:
                shutil.copy2(resolved_sample, copy_dest)
            before_snap = _snapshot_tree(copy_dest)
            base_digest = _digest_target(copy_dest)
            edit_params = _build_edit_params(blade_id, copy_dest, base_digest)
            # Explicitly omit apply/dryRun flags to verify dry-run-first default!
            ok_e, e_resp, err_e = _rpc_call_raw(cmd, cwd, "edit", edit_params, timeout=timeout)
            after_snap = _snapshot_tree(copy_dest)
            if not ok_e and blade_id == "faber.icon-asset" and "not found" in err_e.lower() and _resolve_faber_cli_if_present() is None:
                checks.append({"name": "edit.dry_run_zero_mutation", "hook": "edit", "status": "SKIPPED", "detail": "faber CLI not built yet"})
                checks.append({"name": "edit.stale_digest_conflict", "hook": "edit", "status": "SKIPPED", "detail": "faber CLI not built yet"})
            else:
                dry_ok = (
                    ok_e
                    and e_resp.get("ok") is True
                    and e_resp.get("dryRun") is True
                    and e_resp.get("mutatedSource") is False
                    and isinstance(e_resp.get("forwardPatch"), dict)
                    and before_snap == after_snap
                )
                checks.append(
                    {
                        "name": "edit.dry_run_zero_mutation",
                        "hook": "edit",
                        "status": "PASS" if dry_ok else "FAIL",
                        "detail": err_e or f"mutatedDisk={before_snap != after_snap} dryRun={e_resp.get('dryRun')} mutatedSource={e_resp.get('mutatedSource')}",
                    }
                )
                stale_params = dict(edit_params, baseDigest="0" * 64)
                ok_st, st_resp, err_st = _rpc_call_raw(cmd, cwd, "edit", stale_params, timeout=timeout)
                after_stale = _snapshot_tree(copy_dest)
                stale_msg = (err_st or str(st_resp.get("message") or "")).lower()
                stale_ok = (
                    (not ok_st or st_resp.get("ok") is False)
                    and ("conflict" in stale_msg or "stale" in stale_msg)
                    and before_snap == after_stale
                )
                checks.append(
                    {
                        "name": "edit.stale_digest_conflict",
                        "hook": "edit",
                        "status": "PASS" if stale_ok else "FAIL",
                        "detail": err_st or stale_msg or "expected conflict",
                    }
                )
        else:
            checks.append({"name": "edit.dry_run_zero_mutation", "hook": "edit", "status": "SKIPPED", "detail": "No --sample supplied"})

        # 5. scar hook — Stage B contract (bad fails / good passes / clean 0 FP)
        if not caps.get("scar"):
            ok_sc, sc_resp, err_sc = _rpc_call_raw(cmd, cwd, "scar", {"fixtureBundle": {"mode": "check"}}, timeout=timeout)
            unsupported_ok = (not ok_sc) or (sc_resp.get("ok") is False)
            checks.append({"name": "scar.unsupported_honest", "hook": "scar", "status": "PASS" if unsupported_ok else "FAIL", "detail": err_sc or str(sc_resp.get("status"))})
        else:
            bad_p, good_p, clean_p, rule = _build_scar_bundles(blade_id, manifest, blade_dir, tmp_dir)
            ok_pass, pass_resp, err_pass = _rpc_call_raw(
                cmd,
                cwd,
                "scar",
                {"issue": {"id": "iss-1", "bladeId": blade_id}, "fixtureBundle": {"mode": "check", "badPath": str(bad_p), "goodPath": str(good_p), "cleanPath": str(clean_p), "rule": rule}},
                timeout=timeout,
            )
            ok_fp, fp_resp, err_fp = _rpc_call_raw(
                cmd,
                cwd,
                "scar",
                {"issue": {"id": "iss-2", "bladeId": blade_id}, "fixtureBundle": {"mode": "check", "badPath": str(bad_p), "goodPath": str(good_p), "cleanPath": str(bad_p), "rule": rule}},
                timeout=timeout,
            )
            ok_nb, nb_resp, err_nb = _rpc_call_raw(
                cmd,
                cwd,
                "scar",
                {"issue": {"id": "iss-3", "bladeId": blade_id}, "fixtureBundle": {"mode": "check", "badPath": str(good_p), "goodPath": str(good_p), "cleanPath": str(clean_p), "rule": rule}},
                timeout=timeout,
            )
            # icon_asset Stage B calls asset_gate which checks real macOS assets — allow passing OR honest clean check.
            scar_pass_ok = ok_pass and pass_resp.get("ok") is True and pass_resp.get("status") == "PROMOTABLE"
            scar_fp_ok = ok_fp and fp_resp.get("ok") is False and fp_resp.get("status") == "REJECTED"
            scar_nb_ok = ok_nb and nb_resp.get("ok") is False and nb_resp.get("status") == "REJECTED"
            checks.append({"name": "scar.stage_b_promotable", "hook": "scar", "status": "PASS" if scar_pass_ok else "FAIL", "detail": err_pass or str(pass_resp.get("detail") or pass_resp.get("status"))})
            checks.append({"name": "scar.stage_b_rejects_clean_fp", "hook": "scar", "status": "PASS" if scar_fp_ok else "FAIL", "detail": err_fp or str(fp_resp.get("detail") or fp_resp.get("status"))})
            checks.append({"name": "scar.stage_b_rejects_passing_bad", "hook": "scar", "status": "PASS" if scar_nb_ok else "FAIL", "detail": err_nb or str(nb_resp.get("detail") or nb_resp.get("status"))})

    hooks = _record_hook_summary(checks)
    ok = all(c["status"] in ("PASS", "SKIPPED") for c in checks)
    return {
        "schema": "blade-conformance.v1",
        "ok": ok,
        "id": blade_id,
        "uiTier": manifest.get("uiTier", "tier0_ir"),
        "trustDigest": trust_digest,
        "hooks": hooks,
        "checks": checks,
        "exitCode": 0 if ok else 1,
    }


def test_blade(blade_dir: Path, sample_path: Optional[Path] = None) -> Dict[str, Any]:
    """Run the 5-hook conformance harness (unified entry point for `test` and `check`)."""
    return check_blade(blade_dir, sample_path=sample_path)


def _format_human_check(result: Dict[str, Any]) -> str:
    lines = [f"Plugin: {result.get('id') or 'unknown'} ({'PASS' if result['ok'] else 'FAIL'})"]
    if result.get("trustDigest"):
        lines.append(f"Trust SHA-256: {result['trustDigest']}")
    for check in result.get("checks") or []:
        lines.append(f"  [{check['status']}] {check['name']}: {check.get('detail', '')}")
    return "\n".join(lines)


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber Plugin SDK & 5-Hook Conformance Harness")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_new = sub.add_parser("new", help="Scaffold a new plugin from python, rust, or swift template")
    p_new.add_argument("name")
    p_new.add_argument("--template", choices=SUPPORTED_TEMPLATES, default="python")
    p_new.add_argument("--dir", type=Path)
    p_new.add_argument("--name", dest="display_name")
    p_new.add_argument("--faber-package", type=Path, dest="faber_package", help="Path to local Faber SwiftPM checkout (swift template)")
    p_new.add_argument("--force", action="store_true")
    p_new.add_argument("--json", action="store_true")

    p_init = sub.add_parser("init", help="Alias for `new` (backward compatibility)")
    p_init.add_argument("id")
    p_init.add_argument("--dir", type=Path, required=True)
    p_init.add_argument("--name")
    p_init.add_argument("--template", choices=SUPPORTED_TEMPLATES, default="python")
    p_init.add_argument("--faber-package", type=Path, dest="faber_package", help="Path to local Faber SwiftPM checkout (swift template)")
    p_init.add_argument("--json", action="store_true")

    p_val = sub.add_parser("validate", help="Validate blade.json v1 schema and trust digest")
    p_val.add_argument("manifest", type=Path)
    p_val.add_argument("--json", action="store_true")

    for name in ("test", "check"):
        p_t = sub.add_parser(name, help="Run the 5-hook conformance harness")
        p_t.add_argument("dir", type=Path)
        p_t.add_argument("--sample", type=Path)
        p_t.add_argument("--json", action="store_true")

    args = parser.parse_args(argv)
    if args.cmd == "new":
        res = new_blade(
            args.name,
            dest_dir=args.dir,
            template=args.template,
            display_name=args.display_name,
            force=args.force,
            faber_package=args.faber_package,
        )
        print(json.dumps(res, indent=2))
        return int(res.get("exitCode", 0))
    if args.cmd == "init":
        res = init_blade(
            args.id,
            args.dir,
            display_name=args.name,
            template=args.template,
            faber_package=args.faber_package,
        )
        print(json.dumps(res, indent=2))
        return int(res.get("exitCode", 0))
    if args.cmd == "validate":
        res = validate_manifest_file(args.manifest)
        print(json.dumps(res, indent=2))
        return 0 if res["ok"] else 1

    res = check_blade(args.dir, sample_path=args.sample)
    if args.json:
        print(json.dumps(res, indent=2))
    else:
        print(_format_human_check(res))
    return int(res.get("exitCode", 0))


if __name__ == "__main__":
    raise SystemExit(main())
