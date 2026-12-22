#!/usr/bin/env python3
"""Icon & Asset Blade (`faber.icon-asset`): wraps asset_gate.py (#2745 fixed) + dry-run layer patches."""

from __future__ import annotations

import copy
import json
import sys
from pathlib import Path
from typing import Any, Dict, List

_ROOT = Path(__file__).resolve().parents[3]
if str(_ROOT) not in sys.path:
    sys.path.insert(0, str(_ROOT))

from conformance import asset_gate
from conformance.blades.protocol import (
    BladeError,
    build_receipt,
    build_review_view,
    is_safe_input_file,
    run_stdio_blade,
    sha256_bytes,
    sha256_file,
    stage_b_scar_check,
)

MANIFEST = json.loads((Path(__file__).with_name("blade.json")).read_text(encoding="utf-8"))


def _resolve_icon_json(p: Path) -> Path | None:
    if p.is_file() and p.name in ("icon.json", "faber.json"):
        return p
    if p.is_dir() and (p / "icon.json").is_file():
        return p / "icon.json"
    if p.is_dir() and (p / "faber.json").is_file():
        return p / "faber.json"
    return None


def handle_match(params: Dict[str, Any]) -> Dict[str, Any]:
    p = is_safe_input_file(str(params.get("path") or ""))
    if p is None:
        return {"matches": False, "confidence": 0, "mediaType": ""}
    if p.is_dir() and p.suffix.lower() in (".icon", ".appiconset"):
        return {"matches": True, "confidence": 100, "mediaType": "application/vnd.apple.icon"}
    if p.is_file() and p.name in ("icon.json", "faber.json"):
        return {"matches": True, "confidence": 96, "mediaType": "application/vnd.faber.icon+json"}
    return {"matches": False, "confidence": 0, "mediaType": ""}


def handle_inspect(params: Dict[str, Any]) -> Dict[str, Any]:
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    if p is None:
        return build_receipt(source="faber.icon-asset", status="SKIPPED", findings=[], summary="Icon path missing.")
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
    status = "PASS" if exit_code == 0 else ("SKIPPED" if exit_code == 3 else "FAIL")
    return build_receipt(source="faber.icon-asset", status=status, findings=findings, summary=f"asset_gate exit {exit_code}")


def handle_render(params: Dict[str, Any]) -> Dict[str, Any]:
    packet = params.get("packet") or {}
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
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


def handle_edit(params: Dict[str, Any]) -> Dict[str, Any]:
    """Optional reversible dry-run patch on icon.json / faber.json layer transform."""
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    icon_json = _resolve_icon_json(p) if p else None
    if icon_json is None:
        raise BladeError("invalidTarget", "Icon edit requires an icon.json or faber.json bundle.", exit_code=1)
    base_bytes = icon_json.read_bytes()
    actual_digest = sha256_bytes(base_bytes)
    expected = str(params.get("baseDigest") or "")
    if expected and expected != actual_digest:
        raise BladeError("conflict", f"Stale baseDigest ({expected[:12]} != {actual_digest[:12]}).", exit_code=4)
    op = str(params.get("op") or "setScale")
    value = params.get("value")
    layer_name = str(params.get("layerName") or "")
    doc = json.loads(base_bytes.decode("utf-8"))
    before = copy.deepcopy(doc)
    changed = False
    for group in doc.get("groups") or []:
        for layer in group.get("layers") or []:
            name = str(layer.get("name") or layer.get("image-name") or "")
            if layer_name and name != layer_name:
                continue
            if op == "setScale":
                scale = float(value)
                if not (0.2 <= scale <= 1.5):
                    raise BladeError("invalidRequest", "Scale must be between 0.2 and 1.5.", exit_code=2)
                layer.setdefault("position", {})["scale"] = round(scale, 4)
                changed = True
                break
            elif op == "setOpacity":
                opacity = float(value)
                if not (0.0 <= opacity <= 1.0):
                    raise BladeError("invalidRequest", "Opacity must be between 0.0 and 1.0.", exit_code=2)
                layer["opacity"] = round(opacity, 4)
                changed = True
                break
        if changed:
            break
    if not changed:
        raise BladeError("notFound", f"No matching layer '{layer_name}' for op '{op}'.", exit_code=1)
    after_bytes = (json.dumps(doc, indent=2) + "\n").encode("utf-8")
    before_bytes = (json.dumps(before, indent=2) + "\n").encode("utf-8")
    candidate_digest = sha256_bytes(after_bytes)
    return {
        "ok": True,
        "valid": True,
        "dryRun": bool(params.get("dryRun", True)),
        "mutatedSource": False,
        "baseDigest": actual_digest,
        "candidateDigest": candidate_digest,
        "forwardPatch": {"op": op, "layerName": layer_name, "value": value, "afterText": after_bytes.decode("utf-8")},
        "inversePatch": {"op": "restore", "beforeText": before_bytes.decode("utf-8")},
        "previewSummary": f"{op} on '{layer_name or 'first layer'}' -> {value}",
    }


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
