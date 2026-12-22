#!/usr/bin/env python3
"""Video Timeline Blade (`faber.video-timeline`): OTIO & scene-graph review with rational time anchors."""

from __future__ import annotations

import copy
import json
import sys
from fractions import Fraction
from pathlib import Path
from typing import Any, Dict, List

_ROOT = Path(__file__).resolve().parents[3]
if str(_ROOT) not in sys.path:
    sys.path.insert(0, str(_ROOT))

from conformance.blades.protocol import (
    BladeError,
    build_receipt,
    build_review_view,
    is_safe_input_file,
    is_valid_json_object_file,
    read_header,
    run_stdio_blade,
    sha256_bytes,
    stage_b_scar_check,
)

MANIFEST = json.loads((Path(__file__).with_name("blade.json")).read_text(encoding="utf-8"))


def _rat(rt: Dict[str, Any] | None) -> Fraction:
    if not isinstance(rt, dict):
        return Fraction(0, 1)
    rate = float(rt.get("rate") or 1.0)
    value = float(rt.get("value") or 0.0)
    # Convert exact integer rate/value cleanly (supports 30000/1001 NTSC rational frame rates).
    if abs(rate - 29.97) < 0.01:
        return Fraction(int(round(value)) * 1001, 30000)
    if abs(rate - 23.976) < 0.01:
        return Fraction(int(round(value)) * 1001, 24000)
    return Fraction(int(round(value * 1000)), int(round(rate * 1000)) or 1000)


def _fps_label(rate: float) -> str:
    if abs(rate - 29.97) < 0.01:
        return "30000/1001"
    if abs(rate - 23.976) < 0.01:
        return "24000/1001"
    r = int(round(rate))
    return f"{max(r, 1)}/1"


def _parse_otio(doc: Dict[str, Any]) -> Dict[str, Any]:
    tracks = (((doc.get("tracks") or {}).get("children")) or [])
    items: List[Dict[str, Any]] = []
    findings: List[Dict[str, Any]] = []
    total_duration = Fraction(0, 1)
    for ti, track in enumerate(tracks):
        tname = str(track.get("name") or f"v{ti+1}")
        tkind = str(track.get("kind") or "Video")
        cursor = Fraction(0, 1)
        for ci, child in enumerate(track.get("children") or []):
            schema = str(child.get("OTIO_SCHEMA") or "Clip.1")
            cid = str(child.get("name") or f"clip-{ci+1}")
            src = child.get("source_range") or {}
            dur_rt = src.get("duration") or {"value": 0, "rate": 24}
            dur = _rat(dur_rt)
            fps = _fps_label(float(dur_rt.get("rate") or 24))
            t0 = cursor
            t1 = cursor + dur
            cursor = t1
            anchor = f"video:{tname}:{cid}:{t0.numerator}/{t0.denominator}..{t1.numerator}/{t1.denominator}@{fps}"
            item: Dict[str, Any] = {
                "kind": "gap" if schema.startswith("Gap") else ("subtitle" if tkind.lower() == "subtitle" else "clip"),
                "track": tname,
                "trackKind": tkind,
                "clipId": cid,
                "startNum": t0.numerator,
                "startDen": t0.denominator,
                "endNum": t1.numerator,
                "endDen": t1.denominator,
                "durationSec": float(dur),
                "fps": fps,
                "anchor": anchor,
            }
            if dur <= 0:
                findings.append({
                    "id": "VIDEO-INVALID-DURATION",
                    "anchor": anchor,
                    "severity": "blocking",
                    "detail": f"Clip/gap '{cid}' has non-positive duration {dur}.",
                })
            if schema.startswith("Gap") and dur > Fraction(3, 2):
                findings.append({
                    "id": "VIDEO-LONG-GAP",
                    "anchor": anchor,
                    "severity": "advisory",
                    "detail": f"Gap '{cid}' lasts {float(dur):.2f}s (> 1.5s threshold).",
                })
            caption = (child.get("metadata") or {}).get("caption")
            if isinstance(caption, str) and caption:
                item["caption"] = caption
                cps = len(caption) / float(dur) if dur > 0 else 999.0
                item["cps"] = round(cps, 2)
                if cps > 20.0:
                    findings.append({
                        "id": "VIDEO-SUBTITLE-CPS",
                        "anchor": anchor,
                        "severity": "blocking",
                        "detail": f"Subtitle '{cid}' runs at {cps:.1f} chars/sec (> 20 CPS max).",
                    })
            items.append(item)
        if cursor > total_duration:
            total_duration = cursor
    return {
        "name": str(doc.get("name") or "Timeline"),
        "trackCount": len(tracks),
        "totalDuration": total_duration,
        "items": items,
        "findings": findings,
    }


def handle_match(params: Dict[str, Any]) -> Dict[str, Any]:
    p = is_safe_input_file(str(params.get("path") or ""))
    if p is None or not p.is_file():
        return {"matches": False, "confidence": 0, "mediaType": ""}
    ext = p.suffix.lower()
    if ext == ".otio":
        if not is_valid_json_object_file(p, ("OTIO_SCHEMA",)):
            return {"matches": False, "confidence": 0, "mediaType": ""}
        return {"matches": True, "confidence": 99, "mediaType": "application/vnd.otio+json"}
    if p.name.endswith(".scene.json"):
        if not is_valid_json_object_file(p):
            return {"matches": False, "confidence": 0, "mediaType": ""}
        return {"matches": True, "confidence": 96, "mediaType": "application/vnd.faber.scene+json"}
    head = read_header(p, 32)
    if ext in (".mp4", ".mov") and len(head) >= 12 and head[4:8] == b"ftyp":
        return {"matches": True, "confidence": 94, "mediaType": "video/quicktime" if ext == ".mov" else "video/mp4"}
    return {"matches": False, "confidence": 0, "mediaType": ""}


def handle_inspect(params: Dict[str, Any]) -> Dict[str, Any]:
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    if p is None or not p.is_file():
        return build_receipt(source="faber.video-timeline", status="SKIPPED", findings=[], summary="Timeline file missing.")
    if p.suffix.lower() in (".mp4", ".mov"):
        return build_receipt(
            source="faber.video-timeline",
            status="SKIPPED",
            findings=[],
            summary="ISOBMFF video container verified; deep frame/LUFS inspection skipped without ffprobe.",
        )
    doc = json.loads(p.read_text(encoding="utf-8"))
    parsed = _parse_otio(doc)
    findings = parsed["findings"]
    status = "FAIL" if any(f["severity"] == "blocking" for f in findings) else "PASS"
    return build_receipt(
        source="faber.video-timeline",
        status=status,
        findings=findings,
        summary=f"{parsed['trackCount']} tracks, {float(parsed['totalDuration']):.2f}s",
    )


def handle_render(params: Dict[str, Any]) -> Dict[str, Any]:
    packet = params.get("packet") or {}
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    metrics: List[Dict[str, Any]] = []
    items: List[Dict[str, Any]] = []
    subtitle = "Rational OTIO timeline review"
    if p and p.is_file() and p.suffix.lower() not in (".mp4", ".mov"):
        doc = json.loads(p.read_text(encoding="utf-8"))
        parsed = _parse_otio(doc)
        metrics = [
            {"id": "tracks", "label": "Tracks", "value": str(parsed["trackCount"]), "status": "info"},
            {"id": "clips", "label": "Items", "value": str(len(parsed["items"])), "status": "info"},
            {"id": "dur", "label": "Duration", "value": f"{float(parsed['totalDuration']):.2f}s", "status": "info"},
        ]
        items = parsed["items"][:120]
        subtitle = f"{parsed['name']} · {parsed['trackCount']} tracks · {float(parsed['totalDuration']):.2f}s"
    return build_review_view(
        blade_id=MANIFEST["id"],
        packet_id=str(packet.get("packetId") or "pkt_local"),
        revision_id=str(packet.get("revisionId") or "rev_1"),
        surface="timeline-lanes",
        compare_mode=str(params.get("viewMode") or "playback"),
        title=p.name if p else "Video Timeline",
        subtitle=subtitle,
        metrics=metrics,
        items=items,
        overlays=list(params.get("overlays") or []),
        controls=["play-pause", "scrub", "cut-wipe", "trim-in-out", "set-caption", "promote-scar"],
    )


def handle_edit(params: Dict[str, Any]) -> Dict[str, Any]:
    """Optional reversible dry-run patch on OTIO timelines (`trimInOut`, `setCaption`)."""
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    if p is None or not p.is_file() or p.suffix.lower() in (".mp4", ".mov"):
        raise BladeError("invalidTarget", "Timeline edit requires an .otio or .scene.json document.", exit_code=1)
    base_bytes = p.read_bytes()
    actual_digest = sha256_bytes(base_bytes)
    expected = str(params.get("baseDigest") or "")
    if expected and expected != actual_digest:
        raise BladeError("conflict", f"Stale baseDigest ({expected[:12]} != {actual_digest[:12]}).", exit_code=4)
    doc = json.loads(base_bytes.decode("utf-8"))
    before = copy.deepcopy(doc)
    clip_id = str(params.get("clipId") or "")
    op = str(params.get("op") or "setCaption")
    changed = False
    for track in ((doc.get("tracks") or {}).get("children") or []):
        for child in track.get("children") or []:
            if clip_id and child.get("name") != clip_id:
                continue
            if op == "setCaption":
                child.setdefault("metadata", {})["caption"] = str(params.get("caption") or "")
                summary = f"setCaption on '{child.get('name')}'"
                changed = True
                break
            elif op == "trimInOut":
                dur_val = float(params.get("durationValue") or 0)
                if dur_val <= 0:
                    raise BladeError("invalidRequest", "Trim durationValue must be positive.", exit_code=2)
                child.setdefault("source_range", {}).setdefault("duration", {"rate": 24})["value"] = dur_val
                summary = f"trimInOut '{child.get('name')}' -> {dur_val}"
                changed = True
                break
            else:
                raise BladeError("invalidRequest", f"Unsupported timeline patch op '{op}'.", exit_code=2)
        if changed:
            break
    if not changed:
        raise BladeError("notFound", f"Clip '{clip_id}' not found.", exit_code=1)
    after_text = json.dumps(doc, indent=2) + "\n"
    before_text = json.dumps(before, indent=2) + "\n"
    return {
        "ok": True,
        "valid": True,
        "dryRun": bool(params.get("dryRun", True)),
        "mutatedSource": False,
        "baseDigest": actual_digest,
        "candidateDigest": sha256_bytes(after_text.encode("utf-8")),
        "forwardPatch": {"op": op, "clipId": clip_id, "fullText": after_text},
        "inversePatch": {"op": "restore", "fullText": before_text},
        "previewSummary": summary,
    }


def handle_scar(params: Dict[str, Any]) -> Dict[str, Any]:
    def check_otio(path: Path, rule: Dict[str, Any]) -> bool:
        otio_file = path if path.is_file() else next(
            (x for x in sorted(path.rglob("*")) if x.is_file() and x.suffix in (".otio", ".json")),
            None,
        )
        if not otio_file:
            return False
        parsed = _parse_otio(json.loads(otio_file.read_text(encoding="utf-8")))
        target = rule.get("rule_id")
        return any(f["id"] == target for f in parsed["findings"]) if target else bool(parsed["findings"])

    return stage_b_scar_check(params.get("issue") or {}, params.get("fixtureBundle") or {}, check_otio)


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
