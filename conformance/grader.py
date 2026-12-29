#!/usr/bin/env python3
"""Faber Tier 2 measured evidence grader (`conformance/grader.py`).

Three-layer deterministic grading for real-app visual & structural EvidenceBundles
and live `faber inspect` observation payloads:
- Layer 1 (`geometry.py`): Structural & geometry checks (`midY <= 1pt`, `layout.clip`,
  `layout.cjk-truncation`, `layout.cjk-leading`, platform hit targets, `a11y.name.missing`)
- Layer 2 (`color_contrast.py`): WCAG 2.2 AA & APCA `Lc` contrast, flattened pixel sampling,
  and non-blank frame entropy
- Layer 3 (`dhash.py`): Same-OS perceptual dHash baseline diff

Canonical verdict enum: `PASS | FAIL | SKIPPED | INFRA_ERROR | REVIEW_REQUIRED`.
"""

from __future__ import annotations

if __package__ in (None, ""):
    from core_adapter import evaluate
else:
    from .core_adapter import evaluate

import argparse
import json
import math
import sys
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional, Sequence, Tuple

if __package__ in (None, ""):
    _CONFORMANCE_DIR = str(Path(__file__).resolve().parent)
    if _CONFORMANCE_DIR not in sys.path:
        sys.path.insert(0, _CONFORMANCE_DIR)
    from color_contrast import (  # type: ignore[import-not-found]
        HEX_COLOR_RE, RGB_FUNC_RE, Image, _opacity, _sample_flattened_bg_rgb, apca_lc,
        compute_image_entropy, grade_layer2_contrast_and_entropy, is_transparent_color,
        parse_color_rgb, relative_luminance_wcag, wcag_contrast_ratio,
    )
    from dhash import compute_dhash, grade_layer3_dhash, hamming_distance  # type: ignore[import-not-found]
    from geometry import (  # type: ignore[import-not-found]
        CJK_RE, INTERACTIVE_ROLES, TARGET_FLOORS, GeometryNode, GraderFinding, Rect, Verdict,
        _clip_findings, _opt_float, _outside, _overlaps, extract_geometry_from_inspect, grade_layer1_geometry,
    )
    from live_visual_detectors import run_live_visual_detectors  # type: ignore[import-not-found]
else:
    from .color_contrast import (
        HEX_COLOR_RE, RGB_FUNC_RE, Image, _opacity, _sample_flattened_bg_rgb, apca_lc,
        compute_image_entropy, grade_layer2_contrast_and_entropy, is_transparent_color,
        parse_color_rgb, relative_luminance_wcag, wcag_contrast_ratio,
    )
    from .dhash import compute_dhash, grade_layer3_dhash, hamming_distance
    from .geometry import (
        CJK_RE, INTERACTIVE_ROLES, TARGET_FLOORS, GeometryNode, GraderFinding, Rect, Verdict,
        _clip_findings, _opt_float, _outside, _overlaps, extract_geometry_from_inspect, grade_layer1_geometry,
    )
    from .live_visual_detectors import run_live_visual_detectors

EXIT_PASS, EXIT_FAIL, EXIT_USAGE, EXIT_INFRA = 0, 1, 2, 3

__all__ = [
    "CJK_RE", "EXIT_FAIL", "EXIT_INFRA", "EXIT_PASS", "EXIT_USAGE", "GeometryNode", "GraderFinding",
    "HEX_COLOR_RE", "INTERACTIVE_ROLES", "Image", "RGB_FUNC_RE", "Rect", "TARGET_FLOORS", "Verdict",
    "apca_lc", "clean_frame_path", "combine_verdicts", "compute_dhash", "compute_image_entropy",
    "evidence_path", "extract_geometry_from_inspect", "grade_bundle", "grade_inspect_payload",
    "grade_layer1_geometry", "grade_layer2_contrast_and_entropy", "grade_layer3_dhash",
    "hamming_distance", "is_transparent_color", "main", "observation_infra_reason",
    "parse_color_rgb", "relative_luminance_wcag", "wcag_contrast_ratio",
]


def observation_infra_reason(data: Dict[str, Any], platform: str) -> Optional[str]:
    """Return only evidence-backed blockers. An omitted font probe does not prove a missing font."""
    status = str(data.get("status") or "").upper()
    unstable = (
        data.get("settled") is False
        or str(data.get("consistency", "")).lower() == "unstable"
        or str(data.get("settle", "")).lower() in ("timeout", "unsettled", "unstable")
        or status == "UNSETTLED"
    )
    missing_font = invalid = False
    if platform == "linux":
        available = data.get("availableFonts")
        missing = data.get("missingFonts") or data.get("missing") or []
        if (isinstance(available, list) and "Noto Sans CJK SC" not in available) or (
            isinstance(missing, list) and "Noto Sans CJK SC" in missing
        ):
            missing_font = True
        # Live desktop observations propagate the frame probe through each
        # retained AX node so interactive-only filtering cannot hide a failure.
        pending = [data]
        while pending and not missing_font and not invalid:
            item = pending.pop()
            for key in ("font_cjk_verified", "fontCJKVerified", "notoSansCJKSC"):
                if key in item and not isinstance(item[key], bool):
                    invalid = True
                    break
                if item.get(key) is False:
                    missing_font = True
                    break
            for key in ("nodes", "elements", "children"):
                if isinstance(item.get(key), list):
                    pending.extend(child for child in item[key] if isinstance(child, dict))
    offline = data.get("offline") is True or data.get("online") is False
    blocked = (
        status in ("OFFLINE", "UNSUPPORTED_ENV", "INFRA_ERROR", "SKIPPED")
        or data.get("verdict") in ("INFRA_ERROR", "SKIPPED")
    )
    decision = evaluate("obstacle", unstable, platform == "linux", missing_font, invalid, offline, blocked)
    if decision:
        return ("", "UNSETTLED_FRAME", "linux.font.cjk-missing", "INVALID_FONT_PROBE", "OFFLINE",
                str(data.get("reason") or status or "MISSING_EVIDENCE"))[decision]
    if isinstance(data.get("frame"), dict):
        return observation_infra_reason(data["frame"], platform)
    return None


def _infra_report(reason: str, platform: str, **extra: Any) -> Dict[str, Any]:
    return {
        "verdict": Verdict.SKIPPED.value if reason == "UNSETTLED_FRAME" else Verdict.INFRA_ERROR.value,
        "reason": reason, "exitCodeHint": EXIT_INFRA, "platform": platform,
        "summary": {"totalCells": 0, "passedCells": 0, "failedCells": 0, "reviewCells": 0,
                    "findingCount": 0, "elementsInspected": 0},
        "contrast": {"contrastStatus": "UNMEASURED", "checkedColorPairs": 0,
                     "minTextRatio": None, "minUIRatio": None, "minApcaAbsLc": None},
        "minFrameEntropy": None, "cells": [], "findings": [], **extra,
    }


def _safe_regions(payload: Dict[str, Any], viewport: Optional[Rect]) -> Tuple[Optional[Rect], List[Rect]]:
    frame = payload.get("frame") if isinstance(payload.get("frame"), dict) else {}
    insets = payload.get("safeAreaInsets") or frame.get("safeAreaInsets")
    safe = payload.get("safeArea") or frame.get("safeArea")
    safe_area = Rect.from_dict(safe) if isinstance(safe, dict) else None
    if safe_area is None and viewport and isinstance(insets, dict):
        top, right, bottom, left = (float(insets.get(side, 0)) for side in ("top", "right", "bottom", "left"))
        safe_area = Rect(viewport.x + left, viewport.y + top, viewport.width - left - right, viewport.height - top - bottom)
    chrome = payload.get("chromeBounds") or []
    if isinstance(chrome, dict):
        chrome = [chrome]
    hinge = payload.get("hinge") or frame.get("hinge")
    if isinstance(hinge, dict):
        hinge = hinge.get("occlusionRect", hinge)
    return safe_area, [Rect.from_dict(box) for box in (hinge, payload.get("imeBounds"), *chrome) if isinstance(box, dict)]


def _window_size_delta(payload: Dict[str, Any]) -> Optional[float]:
    delta = _opt_float(payload.get("windowSizeDeltaPx", payload.get("settleDeltaPx")))
    if delta is not None:
        return abs(delta)
    target, actual = payload.get("requestedWindowSize"), payload.get("settledWindowSize")
    if isinstance(target, dict) and isinstance(actual, dict):
        if all(key in size for size in (target, actual) for key in ("width", "height")):
            return max(abs(float(actual[key]) - float(target[key])) for key in ("width", "height"))
    return None


def _platform_key(value: Any) -> Optional[str]:
    if not value:
        return None
    name = str(value).lower()
    return "harmony" if name == "harmonyos" else name


def grade_inspect_payload(
    payload: Dict[str, Any], *, image_path: Optional[Path] = None, baseline_image: Optional[Path] = None,
    baseline_os: Optional[str] = None, platform_override: Optional[str] = None, midy_tolerance_pt: float = 1.0,
    min_entropy: float = 0.5, max_pass_dhash: int = 6, max_review_dhash: int = 12,
) -> Dict[str, Any]:
    """Grade a single inspect frame. Never turn unavailable evidence into a design failure."""
    declared = _platform_key(payload.get("platform") or payload.get("os"))
    platform = _platform_key(platform_override) or declared or "web"
    if evaluate("visual-platform", True, bool(declared), declared == platform, False):
        return _infra_report("PLATFORM_MISMATCH", platform)
    blocker = observation_infra_reason(payload, platform)
    if blocker:
        return _infra_report(blocker, platform, consistency=payload.get("consistency"), settle=payload.get("settle"))
    if image_path is not None:
        if not image_path.is_file():
            return _infra_report("IMAGE_MISSING", platform)
        if Image is None:
            return _infra_report("IMAGE_DECODER_MISSING", platform)
    try:
        nodes, viewport, meta = extract_geometry_from_inspect(payload)
        safe_area, occlusions = _safe_regions(payload, viewport)
        occlusions.extend(n.rect for n in nodes if n.visible and n.role == "FoldingFeature" and n.name == "hinge")
        work_area = Rect.from_dict(payload["workArea"]) if isinstance(payload.get("workArea"), dict) else None
        delta = _window_size_delta(payload) if platform == "linux" else None
        transform = meta["toPx"]
        invalid_transform = (
            not isinstance(transform, (tuple, list))
            or len(transform) != 6
            or not all(isinstance(v, (float, int)) and math.isfinite(v) for v in transform)
            or transform[0] * transform[3] == transform[1] * transform[2]
        )
        decision = evaluate("visual-frame", not invalid_transform, bool(nodes), image_path is not None,
                            platform == "linux", delta if delta is not None else "none")
        if decision == 1:
            return _infra_report("INVALID_TRANSFORM", platform)
    except (ValueError, TypeError, KeyError, AttributeError, OverflowError):
        return _infra_report("INVALID_GEOMETRY", platform)
    if decision == 2:
        return _infra_report("NO_LIVE_OBSERVATION", platform)
    cell_id = str(payload.get("snapshot") or payload.get("cellId") or "inspect-frame")
    l1_findings = grade_layer1_geometry(
        nodes,
        viewport,
        cell_id=cell_id,
        platform=platform,
        midy_tolerance_pt=midy_tolerance_pt,
        safe_area=safe_area,
        work_area=work_area,
        occlusions=occlusions,
        input_mode=payload.get("inputMode"),
    )
    if decision == 3:
        l1_findings.append(GraderFinding(
            1, "linux.window.settle", "FAIL", f"Settled window size differs by {delta:g}px, above 2px.",
            cell_id, "window", {"windowSizeDeltaPx": delta},
        ))
    try:
        l2_findings, l2_metrics = grade_layer2_contrast_and_entropy(
            nodes, image_path, cell_id=cell_id, to_px=transform, min_entropy=min_entropy,
        )
    except (OSError, SyntaxError, ValueError, OverflowError):
        return _infra_report("IMAGE_UNREADABLE", platform)
    if image_path is not None and isinstance(payload.get("frame"), dict):
        clean = payload["frame"].get("clean")
        if isinstance(clean, dict) and clean.get("px") and clean["px"] != l2_metrics["imagePx"]:
            return _infra_report("IMAGE_SIZE_MISMATCH", platform)

    hidden_ids = {n.element_id for n in nodes if not n.visible}
    detector_findings, detector_metrics = run_live_visual_detectors(
        payload, image_path=image_path, to_px=transform, cell_id=cell_id, hidden_ids=hidden_ids,
    )
    l2_metrics["liveDetectors"] = detector_metrics

    l3_verdict = Verdict.SKIPPED
    l3_findings: List[GraderFinding] = []
    l3_meta: Dict[str, Any] = {"reason": "NO_BASELINE"}
    if baseline_image is not None and image_path is not None and image_path.is_file():
        try:
            l3_verdict, l3_findings, l3_meta = grade_layer3_dhash(
                image_path, baseline_image, candidate_os=platform, baseline_os=baseline_os or platform,
                cell_id=cell_id, max_pass_distance=max_pass_dhash, max_review_distance=max_review_dhash,
            )
        except (OSError, SyntaxError, ValueError):
            return _infra_report("INVALID_BASELINE", platform)

    findings = l1_findings + l2_findings + detector_findings + l3_findings
    verdict = combine_verdicts([
        Verdict.PASS, l3_verdict,
        *(Verdict(f.severity) for f in findings if f.severity in ("FAIL", "REVIEW_REQUIRED")),
    ])

    return {
        "verdict": verdict.value, "reason": None,
        "exitCodeHint": evaluate("grade-status", False, False, verdict == Verdict.PASS, False),
        "platform": platform, "consistency": meta.get("consistency"), "settle": meta.get("settle"),
        "summary": {
            "totalCells": 1, "passedCells": 1 if verdict == Verdict.PASS else 0,
            "failedCells": 1 if verdict == Verdict.FAIL else 0,
            "reviewCells": 1 if verdict == Verdict.REVIEW_REQUIRED else 0,
            "findingCount": len(findings), "elementsInspected": len(nodes),
        },
        "contrast": {
            k: l2_metrics[k] for k in (
                "contrastStatus", "checkedColorPairs", "minTextRatio", "minUIRatio",
                "minApcaAbsLc", "flattenedPixelPairs", "unverifiableCount", "unverifiable",
            )
        },
        "minFrameEntropy": l2_metrics["entropy"],
        "cells": [{
            "cellId": cell_id, "verdict": verdict.value, "layer1Issues": len(l1_findings),
            "layer2Metrics": l2_metrics, "layer3": {"verdict": l3_verdict.value, **l3_meta},
        }],
        "findings": [f.to_dict() for f in findings],
    }


def combine_verdicts(verdicts: Iterable[Verdict], *, gap: bool = False) -> Verdict:
    observed = set(verdicts)
    result = evaluate("combine", Verdict.INFRA_ERROR in observed, Verdict.FAIL in observed,
                      Verdict.REVIEW_REQUIRED in observed, Verdict.PASS in observed, gap)
    return (Verdict.SKIPPED, Verdict.PASS, Verdict.REVIEW_REQUIRED, Verdict.FAIL, Verdict.INFRA_ERROR)[result]


def evidence_path(root: Path, name: str) -> Path:
    """Reject paths (including symlinks) escaping an untrusted evidence bundle."""
    try:
        path = (root / name).resolve()
    except RuntimeError as error:
        raise ValueError("Invalid evidence symlink") from error
    if not path.is_relative_to(root.resolve()):
        raise ValueError("Evidence path outside the bundle")
    return path


def clean_frame_path(payload: Dict[str, Any], root: Path) -> Optional[Path]:
    frame = payload.get("frame")
    clean = frame.get("clean") if isinstance(frame, dict) else None
    if isinstance(clean, dict) and isinstance(clean.get("image"), str):
        return evidence_path(root, clean["image"])
    return None


def grade_bundle(
    bundle_dir: Path, *, manifest_data: Optional[Dict[str, Any]] = None,
    platform_override: Optional[str] = None, baseline_dir: Optional[Path] = None,
    midy_tolerance_pt: float = 1.0, min_entropy: float = 0.5,
    max_pass_dhash: int = 6, max_review_dhash: int = 12,
) -> Dict[str, Any]:
    """Grade all cells inside an immutable EvidenceBundle directory."""
    try:
        if manifest_data is not None:
            manifest = dict(manifest_data)
        else:
            manifest_path = evidence_path(bundle_dir, "capture-manifest.json")
            if not manifest_path.is_file():
                manifest_path = evidence_path(bundle_dir, "receipt.json")
            if not manifest_path.is_file():
                manifest_path = evidence_path(bundle_dir, "state-matrix.json")
            if not manifest_path.is_file():
                return _infra_report("INFRA-MANIFEST-MISSING", "unknown", bundleDir=str(bundle_dir))
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        if not isinstance(manifest, dict):
            raise ValueError("Expected a manifest object")
    except (OSError, ValueError):
        return _infra_report("INVALID_MANIFEST", "unknown", bundleDir=str(bundle_dir))

    def platform_of(document: Dict[str, Any]) -> Optional[str]:
        return _platform_key(document.get("platform") or document.get("os"))

    platform = _platform_key(platform_override) or platform_of(manifest) or "unknown"
    if platform_of(manifest) not in (None, platform):
        return _infra_report("PLATFORM_MISMATCH", platform, bundleDir=str(bundle_dir))
    blocker = observation_infra_reason(manifest, platform)
    cells = manifest.pop("cells", [])
    if not cells and isinstance(manifest.get("states"), dict):
        cells = [
            {"id": state, **({"image": value} if isinstance(value, str) else value)}
            for state, value in manifest["states"].items()
            if value and isinstance(value, (dict, str))
        ]
    if blocker or not cells or not isinstance(cells, list):
        return _infra_report(blocker or "NO_LIVE_OBSERVATION", platform, bundleDir=str(bundle_dir))

    baseline_os = platform
    if baseline_dir is not None and (baseline_dir / "baseline.json").is_file():
        try:
            base_meta = json.loads(evidence_path(baseline_dir, "baseline.json").read_text(encoding="utf-8"))
            baseline_os = base_meta.get("platform") or platform
        except (OSError, ValueError, AttributeError):
            return _infra_report("INVALID_BASELINE", platform, bundleDir=str(bundle_dir))

    reports: List[Dict[str, Any]] = []
    cell_reports: List[Dict[str, Any]] = []
    for index, cell in enumerate(cells):
        if not isinstance(cell, dict):
            return _infra_report("INVALID_MANIFEST", platform, bundleDir=str(bundle_dir))
        cell_id = str(cell.get("id") or cell.get("cell_id") or cell.get("cellId") or f"cell-{index + 1}")
        try:
            geometry = cell.get("geometry") or cell.get("axTree") or cell.get("domBounds") or {}
            if isinstance(geometry, str):
                geometry = json.loads(evidence_path(bundle_dir, geometry).read_text(encoding="utf-8"))
            if not isinstance(geometry, dict):
                raise ValueError("Invalid geometry document")
            # A stable cell header cannot override a failed probe or unstable frame.
            reason = observation_infra_reason(cell, platform) or observation_infra_reason(geometry, platform)
            if reason:
                report = _infra_report(reason, platform)
            else:
                observation = {**manifest, **cell, **geometry, "snapshot": cell_id}
                for document in (cell, geometry):
                    declared = platform_of(document)
                    if platform == "unknown" and declared:
                        platform = declared
                    elif evaluate("visual-platform", True, bool(declared), declared == platform, False):
                        return _infra_report("PLATFORM_MISMATCH", platform, bundleDir=str(bundle_dir))
                image = cell.get("image") or cell.get("screenshot") or cell.get("png")
                image_path = evidence_path(bundle_dir, image) if image else clean_frame_path(observation, bundle_dir)
                baseline = evidence_path(baseline_dir, f"{cell_id}.png") if baseline_dir else None
                report = grade_inspect_payload(
                    observation, image_path=image_path, baseline_image=baseline, baseline_os=baseline_os,
                    platform_override=platform if platform != "unknown" else None,
                    midy_tolerance_pt=midy_tolerance_pt, min_entropy=min_entropy,
                    max_pass_dhash=max_pass_dhash, max_review_dhash=max_review_dhash,
                )
        except (OSError, ValueError, TypeError):
            report = _infra_report("INVALID_CELL_EVIDENCE", platform)
        reports.append(report)
        if report["cells"]:
            cell_reports.extend(report["cells"])
        else:
            cell_reports.append({
                "cellId": cell_id, "verdict": report["verdict"], "reason": report["reason"],
                "layer1Issues": 0, "layer2Metrics": report["contrast"],
                "layer3": {"verdict": "SKIPPED", "reason": report["reason"]},
            })

    # An ungradable tile cannot disappear behind a PASS from another tile.
    reason = next((r["reason"] for r in reports if r["exitCodeHint"] == EXIT_INFRA), None)
    overall = combine_verdicts((Verdict(r["verdict"]) for r in reports), gap=bool(reason))
    findings = [finding for report in reports for finding in report["findings"]]
    contrast = [report["contrast"] for report in reports]
    checked = sum(m["checkedColorPairs"] for m in contrast)
    failed = any(m["contrastStatus"] == "FAIL" for m in contrast)
    return {
        "verdict": overall.value, "platform": platform, "bundleDir": str(bundle_dir), "reason": reason,
        "exitCodeHint": evaluate("grade-status", bool(reason), False, overall == Verdict.PASS, False),
        "summary": {
            "totalCells": len(cell_reports),
            "passedCells": sum(1 for c in cell_reports if c["verdict"] == Verdict.PASS.value),
            "failedCells": sum(1 for c in cell_reports if c["verdict"] == Verdict.FAIL.value),
            "reviewCells": sum(1 for c in cell_reports if c["verdict"] == Verdict.REVIEW_REQUIRED.value),
            "elementsInspected": sum(r["summary"]["elementsInspected"] for r in reports),
            "findingCount": len(findings),
        },
        "contrast": {
            "contrastStatus": evaluate("audit-contrast", bool(checked), failed),
            "checkedColorPairs": checked,
            "flattenedPixelPairs": sum(m.get("flattenedPixelPairs", 0) for m in contrast),
            "unverifiableCount": sum(m.get("unverifiableCount", 0) for m in contrast),
            "unverifiable": [
                {**item, "cellId": cell["cellId"]}
                for cell in cell_reports
                for item in cell["layer2Metrics"].get("unverifiable", [])
            ],
            **{
                key: min((m[key] for m in contrast if m[key] is not None), default=None)
                for key in ("minTextRatio", "minUIRatio", "minApcaAbsLc")
            },
        },
        "minFrameEntropy": min((r["minFrameEntropy"] for r in reports if r["minFrameEntropy"] is not None), default=None),
        "cells": cell_reports, "findings": findings,
    }


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber Tier 2 measured evidence grader")
    parser.add_argument("bundle_dir", nargs="?", type=Path, default=None, help="Path to EvidenceBundle directory")
    parser.add_argument(
        "--geometry-json", "--inspect-json", dest="geometry_json", type=Path, default=None,
        help="Path to raw geometry or `faber inspect` observation JSON",
    )
    parser.add_argument("--image", type=Path, default=None, help="Captured frame PNG path for --geometry-json")
    parser.add_argument("--platform", type=str, default=None, help="Platform override (e.g. web, macos)")
    parser.add_argument("--baseline", type=Path, default=None, help="Same-OS baseline PNG or directory")
    parser.add_argument("--midy-tolerance", type=float, default=1.0, help="Row midY tolerance in pt")
    parser.add_argument("--min-entropy", type=float, default=0.5, help="Minimum Shannon entropy (bits)")
    parser.add_argument("--json", action="store_true", help="Output machine-readable JSON")
    args = parser.parse_args(argv)

    if args.geometry_json is not None:
        if not args.geometry_json.is_file():
            err_report = {
                "verdict": Verdict.INFRA_ERROR.value, "reason": "GEOMETRY_JSON_MISSING",
                "exitCodeHint": EXIT_INFRA, "findings": [], "cells": [],
            }
            if args.json:
                print(json.dumps(err_report, indent=2))
            else:
                print(f"Faber Grader: INFRA_ERROR (missing {args.geometry_json})", file=sys.stderr)
            return EXIT_INFRA
        try:
            payload = json.loads(args.geometry_json.read_text(encoding="utf-8"))
            if not isinstance(payload, dict):
                raise ValueError("Expected an observation")
            image_path = args.image or clean_frame_path(payload, args.geometry_json.parent)
        except (OSError, TypeError, ValueError):
            report = _infra_report("INVALID_EVIDENCE", args.platform or "unknown")
            print(json.dumps(report) if args.json else "Faber Grader: Invalid evidence")
            return EXIT_INFRA
        base_img = args.baseline if (args.baseline and args.baseline.is_file()) else None
        report = grade_inspect_payload(
            payload, image_path=image_path, baseline_image=base_img, platform_override=args.platform,
            midy_tolerance_pt=args.midy_tolerance, min_entropy=args.min_entropy,
        )
    elif args.bundle_dir is not None:
        report = grade_bundle(
            args.bundle_dir, platform_override=args.platform, baseline_dir=args.baseline,
            midy_tolerance_pt=args.midy_tolerance, min_entropy=args.min_entropy,
        )
    else:
        parser.error("Provide bundle_dir or --geometry-json <path>")
        return EXIT_USAGE

    if args.json:
        print(json.dumps(report, indent=2))
    else:
        print(f"Faber Grader: {report['verdict']} ({report.get('summary', {}).get('findingCount', 0)} findings)")

    return evaluate("grade-status", report.get("verdict") == Verdict.INFRA_ERROR.value,
                    report.get("reason") == "UNSETTLED_FRAME", report["verdict"] == Verdict.PASS.value,
                    report["verdict"] == Verdict.SKIPPED.value)


if __name__ == "__main__":
    sys.exit(main())
