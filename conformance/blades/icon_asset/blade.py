#!/usr/bin/env python3
"""Icon & Asset Blade (`faber.icon-asset`): wraps asset_gate.py (#2745 fixed) + dry-run layer patches.

Enforces magic-byte & structural sniffing matching `core/blade-abi` (`INV_CAPABILITY_FAIL_CLOSED`):
extensions and filenames never grant trust on their own.
"""

from __future__ import annotations

import json
import os
import shutil
import struct
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

_ROOT = Path(__file__).resolve().parents[3]
if str(_ROOT) not in sys.path:
    sys.path.insert(0, str(_ROOT))

from conformance import asset_gate
from conformance.blades.protocol import (
    BladeError,
    build_receipt,
    build_review_view,
    is_safe_input_file,
    read_header,
    run_stdio_blade,
    stage_b_scar_check,
)

MANIFEST = json.loads((Path(__file__).with_name("blade.json")).read_text(encoding="utf-8"))

_PNG_MAGIC = b"\x89PNG\r\n\x1a\n"
_ICNS_MAGIC = b"icns"
_ICO_MAGIC = b"\x00\x00\x01\x00"
_EXEC_MAGICS = (
    b"\x7fELF",
    b"\xfe\xed\xfa\xce",
    b"\xfe\xed\xfa\xcf",
    b"\xcf\xfa\xed\xfe",
    b"\xca\xfe\xba\xbe",
    b"MZ",
    b"#!",
)
_POLYGLOT_MARKERS = (b"%PDF-", b"PK\x03\x04", b"<script", b"<SCRIPT")


def _has_forbidden_header_markers(head: bytes) -> bool:
    if any(head.startswith(sig) for sig in _EXEC_MAGICS):
        return True
    if any(marker in head for marker in _POLYGLOT_MARKERS):
        return True
    return False


def _sniff_png(path: Path) -> bool:
    head = read_header(path, 4096)
    if len(head) < 24 or _has_forbidden_header_markers(head):
        return False
    if not head.startswith(_PNG_MAGIC):
        return False
    ihdr_len = struct.unpack(">I", head[8:12])[0]
    if ihdr_len != 13 or head[12:16] != b"IHDR":
        return False
    width, height = struct.unpack(">II", head[16:24])
    return width > 0 and height > 0


def _sniff_icns(path: Path) -> bool:
    head = read_header(path, 4096)
    if len(head) < 8 or _has_forbidden_header_markers(head):
        return False
    if not head.startswith(_ICNS_MAGIC):
        return False
    declared_len = struct.unpack(">I", head[4:8])[0]
    actual_size = path.stat().st_size
    return 8 <= declared_len <= actual_size


def _sniff_ico(path: Path) -> bool:
    head = read_header(path, 4096)
    if len(head) < 22 or _has_forbidden_header_markers(head):
        return False
    if not head.startswith(_ICO_MAGIC):
        return False
    count = struct.unpack("<H", head[4:6])[0]
    return count >= 1 and path.stat().st_size >= 6 + 16 * count


def _sniff_svg(path: Path) -> bool:
    head = read_header(path, 4096)
    if not head or _has_forbidden_header_markers(head):
        return False
    try:
        text = head.decode("utf-8-sig").lstrip()
    except UnicodeDecodeError:
        return False
    lower = text.lower()
    if "javascript:" in lower:
        return False
    if lower.startswith("<svg"):
        return True
    if lower.startswith(("<?xml", "<!--", "<!doctype")) and "<svg" in lower:
        return True
    return False


def _sniff_icon_image_file(path: Path) -> Optional[str]:
    """Return canonical media type if `path` passes magic-byte sniffing, else None."""
    if path.is_symlink() or not path.is_file():
        return None
    if _sniff_png(path):
        return "image/png"
    if _sniff_icns(path):
        return "image/icns"
    if _sniff_ico(path):
        return "image/vnd.microsoft.icon"
    if _sniff_svg(path):
        return "image/svg+xml"
    return None


def _sniff_json_object(path: Path) -> Optional[Dict[str, Any]]:
    if path.is_symlink() or not path.is_file():
        return None
    head = read_header(path, 4096)
    if not head or _has_forbidden_header_markers(head):
        return None
    try:
        raw = path.read_bytes()
    except OSError:
        return None
    if len(raw) > 8 * 1024 * 1024:
        return None
    try:
        text = raw.decode("utf-8")
        doc = json.loads(text)
    except (UnicodeDecodeError, json.JSONDecodeError):
        return None
    if not isinstance(doc, dict):
        return None
    return doc


def _is_valid_icon_composer_json(doc: Dict[str, Any]) -> bool:
    return (
        isinstance(doc.get("groups"), list)
        or "fill" in doc
        or "fill-specializations" in doc
    )


def _is_valid_appiconset_json(doc: Dict[str, Any]) -> bool:
    return isinstance(doc.get("images"), list)


def _is_valid_faber_json(doc: Dict[str, Any]) -> bool:
    return (
        isinstance(doc.get("groups"), list)
        or isinstance(doc.get("project"), dict)
        or isinstance(doc.get("icon"), dict)
    )


def _validate_bundle_assets(bundle_dir: Path, subdir: Optional[str] = None) -> bool:
    """Verify non-hidden asset files inside an icon bundle pass magic-byte sniffing."""
    search_root = bundle_dir / subdir if subdir else bundle_dir
    if not search_root.is_dir():
        return True
    for child in sorted(search_root.iterdir()):
        if child.name.startswith("."):
            continue
        if child.is_symlink():
            return False
        if not child.is_file():
            continue
        if child.name in ("icon.json", "Contents.json", "faber.json"):
            continue
        if _sniff_icon_image_file(child) is None:
            return False
    return True


def _sniff_icon_target(p: Path) -> Tuple[bool, int, str, str]:
    """Magic-byte + structural classification (INV_CAPABILITY_FAIL_CLOSED).

    Returns `(matches, confidence, media_type, reason)`.
    """
    if p.is_dir():
        icon_json = p / "icon.json"
        contents_json = p / "Contents.json"
        faber_json = p / "faber.json"
        if icon_json.exists() or icon_json.is_symlink():
            doc = _sniff_json_object(icon_json)
            if doc is None or not _is_valid_icon_composer_json(doc):
                return False, 0, "", "Invalid or spoofed icon.json inside bundle."
            if not _validate_bundle_assets(p, "Assets"):
                return False, 0, "", "Bundle Assets/ contains invalid, symlinked, or polyglot files."
            return True, 100, "application/vnd.apple.icon", "ok"
        if contents_json.exists() or contents_json.is_symlink():
            doc = _sniff_json_object(contents_json)
            if doc is None or not _is_valid_appiconset_json(doc):
                return False, 0, "", "Invalid or spoofed Contents.json inside appiconset."
            if not _validate_bundle_assets(p):
                return False, 0, "", "appiconset contains invalid, symlinked, or polyglot files."
            return True, 98, "application/vnd.apple.appiconset", "ok"
        if faber_json.exists() or faber_json.is_symlink():
            doc = _sniff_json_object(faber_json)
            if doc is None or not _is_valid_faber_json(doc):
                return False, 0, "", "Invalid or spoofed faber.json inside directory."
            return True, 95, "application/vnd.faber.icon+json", "ok"
        return False, 0, "", "Directory lacks structurally valid icon.json, Contents.json, or faber.json."

    if not p.is_file():
        return False, 0, "", "Target is neither a regular file nor a directory."

    # Single-file binary magic-byte sniffing (never trust extension alone!).
    media = _sniff_icon_image_file(p)
    if media is not None:
        return True, 92 if media != "image/png" else 88, media, "ok"

    # Structural JSON sniffing (rejects bogus/exec/polyglot bytes even when named icon.json).
    doc = _sniff_json_object(p)
    if doc is not None:
        if _is_valid_icon_composer_json(doc):
            return True, 96, "application/vnd.faber.icon+json", "ok"
        if p.name == "faber.json" and _is_valid_faber_json(doc):
            return True, 96, "application/vnd.faber.icon+json", "ok"
        if p.name == "Contents.json" and _is_valid_appiconset_json(doc):
            return True, 94, "application/vnd.apple.appiconset", "ok"
        return False, 0, "", "JSON object does not match icon.json, Contents.json, or faber.json structure."

    return False, 0, "", "File magic bytes rejected fail-closed (not a valid icon image or manifest)."


def _resolve_icon_json(p: Path) -> Path | None:
    if p.is_file() and _sniff_json_object(p) is not None:
        return p
    if p.is_dir():
        for name, validator in (("icon.json", _is_valid_icon_composer_json), ("faber.json", _is_valid_faber_json)):
            cand = p / name
            doc = _sniff_json_object(cand)
            if doc is not None and validator(doc):
                return cand
    return None


def _run_faber_validate(target: Path) -> Optional[Dict[str, Any]]:
    faber_bin = _resolve_faber_cli()
    if faber_bin is None:
        return None
    if target.name not in ("faber.json", "icon.json") and target.suffix.lower() != ".icon":
        return None
    try:
        proc = subprocess.run([faber_bin, "validate", str(target), "--json"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=15)
    except Exception as exc:
        return {"_error": True, "detail": str(exc)}
    try:
        data = json.loads(proc.stdout) if proc.stdout.strip() else None
    except json.JSONDecodeError:
        return {"_error": True, "detail": (proc.stderr or proc.stdout or f"faber validate exited {proc.returncode}").strip()}
    if not isinstance(data, dict):
        return {"_error": True, "detail": (proc.stderr or f"faber validate exited {proc.returncode} with non-object output").strip()}
    if not isinstance(data.get("valid"), bool) or (proc.returncode != 0 and data.get("valid") is not False):
        msg = str(data.get("message") or data.get("error") or proc.stderr or f"faber validate exited {proc.returncode}").strip()
        return {"_error": True, "detail": msg}
    return data


def handle_match(params: Dict[str, Any]) -> Dict[str, Any]:
    p = is_safe_input_file(str(params.get("path") or ""))
    if p is None:
        return {"matches": False, "confidence": 0, "mediaType": ""}
    ok, conf, media_type, _ = _sniff_icon_target(p)
    return {"matches": ok, "confidence": conf, "mediaType": media_type}


def handle_inspect(params: Dict[str, Any]) -> Dict[str, Any]:
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    if p is None:
        return build_receipt(source="faber.icon-asset", status="SKIPPED", findings=[], summary="Icon path missing.")
    ok, _, _, reason = _sniff_icon_target(p)
    if not ok:
        return build_receipt(
            source="faber.icon-asset",
            status="FAIL",
            findings=[{
                "id": "ICON-MAGIC-REJECTED",
                "anchor": "asset:macos:default@0.0,0.0,1.0,1.0",
                "severity": "blocking",
                "detail": reason,
            }],
            summary=f"Rejected fail-closed: {reason}",
        )
    target_dir = p.parent if p.is_file() else p
    platform = params.get("platform")
    report = asset_gate.audit_assets(target_dir, platform=platform)
    findings: List[Dict[str, Any]] = []
    for chk in report.get("checks", []):
        if chk.get("status") == "FAIL":
            plat = chk.get("platform") or "macos"
            findings.append({
                "id": chk.get("id", "ASSET-FAIL"),
                "anchor": f"asset:{plat}:default@0.0,0.0,1.0,1.0",
                "severity": "blocking",
                "detail": chk.get("detail", ""),
                "metric": chk.get("metric"),
            })
    exit_code = int(report.get("exitCode", 1))
    # Also run real `faber validate --json` when inspecting a project manifest or .icon bundle.
    engine_target = p if (p.name == "faber.json" or p.suffix.lower() == ".icon") else _resolve_icon_json(p)
    engine = "asset-gate"
    if engine_target is not None:
        val = _run_faber_validate(engine_target)
        if val is not None and val.get("_error"):
            engine = "faber-validate"
            findings.append({
                "id": "ICON-ENGINE-ERROR",
                "anchor": "asset:macos:default@0.0,0.0,1.0,1.0",
                "severity": "blocking",
                "detail": f"Canonical faber validate failed: {val['detail']}",
            })
            exit_code = 1
        elif val is not None:
            engine = "faber-validate"
            if val.get("valid") is False:
                for idx, issue in enumerate(val.get("issues") or []):
                    findings.append({
                        "id": f"ICON-ENGINE-{idx + 1}",
                        "anchor": "asset:macos:default@0.0,0.0,1.0,1.0",
                        "severity": "blocking",
                        "detail": str(issue),
                    })
                exit_code = 1
        elif exit_code == 0:
            engine = "python-structural-fallback"
            exit_code = 3
    elif exit_code == 0:
        engine = "python-structural-fallback"
        exit_code = 3
    status = "PASS" if exit_code == 0 else ("SKIPPED" if exit_code == 3 else "FAIL")
    note = f"final exit {exit_code} ({engine})"
    if engine == "python-structural-fallback":
        note += "; canonical faber validate unavailable"
    return build_receipt(source="faber.icon-asset", status=status, findings=findings, summary=note, engine=engine)


def handle_render(params: Dict[str, Any]) -> Dict[str, Any]:
    packet = params.get("packet") or {}
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    if p is not None:
        ok, _, _, reason = _sniff_icon_target(p)
        if not ok:
            raise BladeError("invalidMedia", reason, exit_code=1)
    icon_json = _resolve_icon_json(p) if p else None
    items: List[Dict[str, Any]] = []
    metrics: List[Dict[str, Any]] = []
    if icon_json is not None:
        data = json.loads(icon_json.read_text(encoding="utf-8"))
        groups = data.get("groups") or []
        for gi, group in enumerate(groups):
            for li, layer in enumerate(group.get("layers") or []):
                lname = str(layer.get("name") or layer.get("image-name") or f"layer-{gi}-{li}")
                pos = layer.get("position") or {}
                items.append({
                    "kind": "layer",
                    "groupIndex": gi,
                    "layerIndex": li,
                    "name": lname,
                    "imageName": layer.get("image-name", ""),
                    "scale": pos.get("scale", 1.0),
                    "anchor": f"asset:macos:shared:{lname}@0.0,0.0,1.0,1.0",
                })
        metrics.append({"id": "groups", "label": "Groups", "value": str(len(groups)), "status": "info"})
        metrics.append({"id": "layers", "label": "Layers", "value": str(len(items)), "status": "info"})
        metrics.append({"id": "bundle", "label": "Source", "value": icon_json.name, "status": "pass"})
    return build_review_view(
        blade_id=MANIFEST["id"],
        packet_id=str(packet.get("packetId") or "pkt_local"),
        revision_id=str(packet.get("revisionId") or "rev_1"),
        surface="icon-layers",
        compare_mode=str(params.get("viewMode") or "wipe"),
        title=p.name if p else "Icon Asset",
        subtitle="Apple .icon / faber.json layered optical review",
        metrics=metrics,
        items=items,
        overlays=list(params.get("overlays") or []),
        controls=["wipe", "xray-mask", "scale-nudge", "appearance-toggle", "promote-scar"],
    )


def _resolve_faber_cli() -> Optional[str]:
    """Locate the real `faber` CLI backed by `FaberPluginIconStudio` + `core/icon`."""
    explicit = os.environ.get("FABER_CLI_BIN", "").strip()
    if explicit:
        explicit_path = os.path.abspath(explicit)
        if Path(explicit_path).is_file() and os.access(explicit_path, os.X_OK):
            return explicit_path
    for candidate in (
        _ROOT / ".build" / "out" / "Products" / "Debug" / "faber",
        _ROOT / ".build" / "out" / "Products" / "Release" / "faber",
        _ROOT / ".build" / "debug" / "faber",
        _ROOT / ".build" / "release" / "faber",
        _ROOT / ".build" / "arm64-apple-macosx" / "debug" / "faber",
        _ROOT / ".build" / "arm64-apple-macosx" / "release" / "faber",
        Path.home() / ".local" / "bin" / "faber",
    ):
        if candidate.is_file() and os.access(candidate, os.X_OK):
            return str(candidate)
    return shutil.which("faber")


def _translate_edit_operation(params: Dict[str, Any]) -> Dict[str, Any]:
    op = str(params.get("op") or "setScale")
    layer_name = str(params.get("layerName") or "")
    layer_id = str(params.get("id") or params.get("layerId") or "")
    value = params.get("value")

    if op in ("setScale", "icon.set-scale"):
        raw_val = value if value is not None else params.get("scale")
        payload: Dict[str, Any] = {"op": "transform", "scale": float(raw_val)}
    elif op in ("setOpacity", "icon.set-opacity"):
        raw_val = value if value is not None else params.get("opacity")
        payload = {"op": "transform", "opacity": float(raw_val)}
    elif op in ("transform", "icon.transform", "reset", "delete", "move", "background-texture", "icon.background-texture"):
        normalized_op = op.removeprefix("icon.")
        payload = {"op": normalized_op}
        for key in (
            "scale",
            "offsetX",
            "offsetY",
            "rotationDegrees",
            "opacity",
            "destination",
            "enabled",
            "kind",
            "intensity",
            "assetPath",
            "seed",
            "appearance",
            "platform",
            "resetPlatform",
        ):
            if key in params and params[key] is not None:
                payload[key] = params[key]
    else:
        raise BladeError("invalidRequest", f"Unsupported icon edit op '{op}'.", exit_code=2)

    if layer_id:
        payload["id"] = layer_id
    if layer_name:
        payload["layerName"] = layer_name
    return payload


def handle_edit(params: Dict[str, Any]) -> Dict[str, Any]:
    """Route icon edits strictly through the real `faber icon-edit` engine (`FaberPluginIconStudio` + `core/icon`).

    Dry-run by default (`mutatedSource: False`); never duplicates naive JSON mutation logic in Python.
    """
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    icon_json = _resolve_icon_json(p) if p else None
    if icon_json is None:
        raise BladeError("invalidTarget", "Icon edit requires a structurally valid icon.json or faber.json bundle.", exit_code=1)

    faber_bin = _resolve_faber_cli()
    if faber_bin is None:
        raise BladeError(
            "toolUnavailable",
            "Real Icon Studio engine CLI ('faber') not found; set FABER_CLI_BIN or build 'faber'.",
            exit_code=3,
        )

    expected = str(params.get("baseDigest") or "")
    try:
        op_payload = _translate_edit_operation(params)
    except (TypeError, ValueError) as exc:
        raise BladeError("invalidRequest", f"Invalid edit parameter: {exc}", exit_code=2) from exc

    target_path = str(p if p.is_dir() else icon_json)
    cmd = [faber_bin, "icon-edit", target_path, json.dumps(op_payload), "--preview", "--json"]
    if expected:
        cmd.extend(["--expected-digest", expected])

    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=15)
    if proc.returncode != 0:
        err_text = (proc.stderr or proc.stdout or "faber icon-edit failed").strip()
        if "Stale baseDigest" in err_text or "conflict" in err_text.lower():
            raise BladeError("conflict", err_text, exit_code=4)
        if "No matching layer" in err_text or "Unknown layer" in err_text:
            raise BladeError("notFound", err_text, exit_code=1)
        raise BladeError("invalidRequest", err_text, exit_code=proc.returncode)

    try:
        envelope = json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        raise BladeError("engineError", f"Invalid JSON envelope from 'faber icon-edit': {exc}", exit_code=1) from exc

    envelope["dryRun"] = True
    envelope["mutatedSource"] = False
    return envelope


def handle_scar(params: Dict[str, Any]) -> Dict[str, Any]:
    def check_asset(path: Path, rule: Dict[str, Any]) -> bool:
        platform = str(rule.get("platform") or "macos")
        rule_id = str(rule.get("rule_id") or "")
        report = asset_gate.audit_assets(path, platform=platform)
        failed = {c["id"] for c in report.get("checks", []) if c.get("status") == "FAIL"}
        return rule_id in failed if rule_id else bool(failed)

    return stage_b_scar_check(params.get("issue") or {}, params.get("fixtureBundle") or {}, check_asset)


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
