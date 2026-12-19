"""Prepare bounded, evidence-linked review prompts. No subjective verdicts are inferred."""

from __future__ import annotations

import hashlib
import json
from dataclasses import asdict
from pathlib import Path
from typing import Any, Dict, Iterator, Optional, Tuple

from .core_adapter import evaluate
from .grader import Image, Rect, extract_geometry_from_inspect, observation_infra_reason
from .guidelines import load_platform_patterns, platform_key

MAX_SCREENS = evaluate("rubric-config", False)[0]


def local_artifact(root: Path, value: Any) -> Optional[Path]:
    """Manifest references must stay inside the supplied evidence directory."""
    if not isinstance(value, str) or not value or "://" in value:
        return None
    try:
        file = (root / value).resolve()
        file.relative_to(root.resolve())
        return file if file.is_file() else None
    except (ValueError, OSError, RuntimeError):
        return None


def _read(file: Optional[Path]) -> dict:
    if file:
        try:
            data = json.loads(file.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                return data
        except (OSError, ValueError):
            pass
    return {}


def _usable(data: dict, platform: str) -> bool:
    declared = data.get("platform") or data.get("os")
    return evaluate("rubric-usable", bool(declared), platform_key(declared) == platform,
                    bool(observation_infra_reason(data, platform)))


def _bundle_screens(root: Path, platform: str) -> Iterator[Tuple[str, dict, Optional[Path]]]:
    for name in ("capture-manifest.json", "receipt.json", "state-matrix.json", "evidence/state-matrix.json"):
        manifest = local_artifact(root, name)
        if manifest:
            break
    if not manifest:
        return
    doc = _read(manifest)
    if not _usable(doc, platform):
        return
    base = manifest.parent
    cells = doc.get("cells") or doc.get("screens") or []
    states = doc.get("states")
    if not cells and isinstance(states, dict):
        cells = [dict(value, id=key) if isinstance(value, dict) else {"id": key, "image": value}
                 for key, value in states.items()]
    if not isinstance(cells, list):
        return
    for index, cell in enumerate(cells, 1):
        if not isinstance(cell, dict) or not _usable(cell, platform):
            continue
        image = cell.get("image") or cell.get("png") or cell.get("screenshot")
        frame = local_artifact(base, image)
        if image and not frame:
            continue
        geometry = cell.get("geometry") or cell.get("axTree") or cell.get("domBounds")
        if isinstance(geometry, str):
            geometry = _read(local_artifact(base, geometry))
            if not geometry:
                continue
        data = {**cell, **geometry} if isinstance(geometry, dict) else cell
        if not frame and isinstance(data.get("frame"), dict):
            clean = data["frame"].get("clean")
            if isinstance(clean, dict) and clean.get("image"):
                frame = local_artifact(base, clean["image"])
                if frame is None:
                    continue
        yield str(cell.get("id") or cell.get("cellId") or index), data, frame


def _coordinates(rect: Optional[Rect]) -> tuple:
    return (rect.x, rect.y, rect.width, rect.height) if rect else (0, 0, 0, 0)


def _region(data: dict, file: Optional[Path]) -> Optional[dict]:
    nodes, viewport, _ = extract_geometry_from_inspect(data)
    region: Dict[str, Any] = {"units": "logical"}
    if file is not None:
        if Image is None:
            return None
        with Image.open(file) as frame:
            if frame.format != "PNG":
                return None
            width, height = frame.size
            frame.verify()
        region.update(image=str(file), sha256=hashlib.sha256(file.read_bytes()).hexdigest())
    facts = [file is not None, *_coordinates(viewport)]
    for node in nodes:
        facts.extend((bool(node.visible), *_coordinates(node.rect)))
    selection, *details = evaluate("rubric-layout", *facts)
    if selection == 1:
        node = nodes[details[0]]
        region.update(elementId=node.element_id, bounds=asdict(node.rect), quote=node.role)
    elif selection == 2:
        region.update(bounds=asdict(viewport), quote="viewport")
    elif selection == 3:
        region.update(bounds=asdict(Rect(0, 0, width, height)), units="px", quote="frame")
    elif selection == 4:
        region.update(bounds=asdict(Rect(*details)), quote="visible controls")
    else:
        return None
    return region


def build_rubric(platform: str, metadata: dict, excluded: set, *, inspect: Optional[dict],
                 image: Optional[Path], bundle: Optional[Path], pinned: bool) -> Tuple[dict, list]:
    rules = [rule for key, rule in metadata.items()
             if evaluate("rubric-rule", key == rule["id"], key in excluded, rule.get("tier") == "rubric")]
    # A historical project's lock pins its rules, not the latest pattern prose.
    limit, latest = evaluate("rubric-config", pinned)
    patterns = load_platform_patterns(platform) if latest else []
    checklist = [{"id": p["id"], "prompt": p["summary"], "native": p["recommended_elements"],
                  "avoid": p["anti_patterns"]} for p in patterns]
    shelf: Dict[str, Any] = {
        "platform": platform, "limit": limit, "screens": [], "checklist": checklist,
        "criteria": [{"ruleId": r["id"], "prompt": r["description"], "nativeFix": r["native_fix"],
                      "appliesWhen": r["applies_when"], "skipWhen": r["skip_when"],
                      "officialCitation": r["official_citation"]} for r in rules],
        "truncated": False,
    }
    findings = []
    source = evaluate("rubric-source", bool(rules), inspect is not None, bool(image), bool(bundle))
    if source == 0:
        shelf["reason"] = "NO_RUBRIC_IN_RELEASE"
        return shelf, findings
    if source == 1:
        data = inspect or {}
        candidates = [(str(data.get("snapshot") or data.get("id") or "inspect"), data, image)]
    elif source == 2:
        candidates = _bundle_screens(bundle, platform)
    else:
        candidates = []
    seen = set()
    for screen, data, file in candidates:
        disposition = evaluate("screen", screen in seen, _usable(data, platform), len(seen), limit)
        if disposition == 0:
            continue
        if disposition == 2:
            shelf["truncated"] = True
            break
        try:
            region = _region(data, file)
        except (OSError, ValueError, TypeError, SyntaxError, OverflowError, AttributeError):
            continue
        if not region:
            continue
        seen.add(screen)
        b = region["bounds"]
        citation = (f'{screen} "{region["quote"]}" '
                    f'[{b["x"]:g},{b["y"]:g},{b["width"]:g},{b["height"]:g}] {region["units"]}')
        shelf["screens"].append({"id": screen, "citation": citation, **region})
        for rule in rules:
            findings.append({
                "ruleId": rule["id"], "message": f'{citation} — Review: {rule["description"]}',
                "path": region.get("image", ""), "snippet": citation, "elementId": region.get("elementId", ""),
                "officialCitation": rule["official_citation"], "nativeFix": rule["native_fix"],
            })
    if not seen:
        shelf["reason"] = "NO_REVIEWABLE_SCREENS"
    return shelf, findings
