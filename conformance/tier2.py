"""Tier 2: Visual, accessibility, geometry & runtime evidence gate hook."""

from __future__ import annotations

from collections import Counter
import json
import re
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

from .grader import EXIT_INFRA, grade_bundle, observation_infra_reason
from .guidelines import platform_key
from .rules import ALL_RULES, Finding, make_finding

GALLERY_TITLE_RE = re.compile(r"\b(gallery|storybook|preview|playground|catalog)\b", re.IGNORECASE)
MANDATORY_STATES = ("multi_view", "populated_scrolled", "interactive", "light_mode", "dark_mode")
FABER_ALLOW_TEXT_RE = re.compile(r"^\s*(?:faber-allow:\s*)?([A-Za-z0-9_.-]+)(?:\s+(.*))?$")


def _measured_report(folder: Path, data: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    """Prefer recorded frames over aggregate claims. Keep summary-only receipts readable."""
    if (folder / "capture-manifest.json").is_file():
        return grade_bundle(folder, platform_override=data.get("platform") or data.get("os"))
    states = data.get("states")
    if data.get("cells") or (isinstance(states, dict) and any(isinstance(v, (str, dict)) and v for v in states.values())):
        return grade_bundle(folder, manifest_data=data)
    if any(key in data for key in ("nodes", "elements", "windowSizeDeltaPx", "settledWindowSize")):
        return grade_bundle(folder, manifest_data={**data, "cells": [{"id": "state-matrix"}]})
    return None


def _parse_allow_entries(data: Dict[str, Any]) -> Dict[str, str]:
    allowed: Dict[str, str] = {}
    for key in ("faberAllow", "allow"):
        raw = data.get(key)
        if not isinstance(raw, list):
            continue
        for item in raw:
            if isinstance(item, dict):
                rule = str(item.get("rule") or item.get("ruleId") or item.get("rule_id") or "").strip()
                reason = str(item.get("reason") or item.get("justification") or "explicit faber-allow").strip()
                if rule:
                    allowed[rule] = reason
            elif isinstance(item, str):
                m = FABER_ALLOW_TEXT_RE.match(item.strip())
                if m:
                    allowed[m.group(1)] = (m.group(2) or "explicit faber-allow").strip()
    return allowed


def _load_tier2_baseline(baseline_path: Path) -> Counter[Tuple[str, str, str]]:
    data = json.loads(baseline_path.read_text(encoding="utf-8"))
    if isinstance(data, dict):
        raw_entries = data.get("findings") or data.get("entries") or []
    elif isinstance(data, list):
        raw_entries = data
    else:
        raw_entries = []
    counts: Counter[Tuple[str, str, str]] = Counter()
    for entry in raw_entries:
        if not isinstance(entry, dict):
            continue
        rid = str(entry.get("rule_id") or entry.get("ruleId") or entry.get("code") or entry.get("rule") or "").strip()
        msg = str(entry.get("message") or "").strip()
        if rid:
            counts[(rid, msg, str(entry.get("snippet") or ""))] += 1
    return counts


def evaluate_tier2(
    root: Path,
    *,
    require_tier2: bool = False,
    baseline_path: Optional[Path] = None,
    platform: Optional[str] = None,
) -> Tuple[str, List[Finding], Dict[str, Any]]:
    """Evaluate Tier 2 runtime/visual evidence bundle if present (or fail-closed when required).

    Looks for `<root>/evidence/state-matrix.json`, `<root>/evidence/receipt.json`, or `<root>/state-matrix.json`.
    Returns `(status, findings, metadata)` where status is `"PASS" | "FAIL" | "SKIPPED"`.
    """
    findings: List[Finding] = []
    evidence_file: Path | None = None
    for candidate in (
        root / "evidence" / "state-matrix.json",
        root / "evidence" / "receipt.json",
        root / "state-matrix.json",
    ):
        if candidate.is_file():
            evidence_file = candidate
            break

    if evidence_file is None:
        if require_tier2:
            findings.append(
                make_finding(
                    "VIS-001",
                    "Tier 2 visual/runtime evidence bundle is required (--require-tier2) but no evidence/state-matrix.json was found.",
                    path=str(root),
                )
            )
            return "FAIL", findings, {"evidence_found": False}
        return "SKIPPED", findings, {"evidence_found": False, "reason": "NO_EVIDENCE_BUNDLE"}

    file_str = str(evidence_file)
    try:
        data = json.loads(evidence_file.read_text(encoding="utf-8"))
    except Exception as exc:
        findings.append(make_finding("VIS-001", f"Corrupt Tier 2 evidence JSON: {exc}", path=file_str))
        return "FAIL", findings, {"evidence_found": True}

    if not isinstance(data, dict):
        findings.append(make_finding("VIS-001", "Tier 2 evidence root must be a JSON object.", path=file_str))
        return "FAIL", findings, {"evidence_found": True}

    if platform is not None:
        raw_obs = str(data.get("platform") or data.get("os") or "").strip()
        if raw_obs:
            obs_norm = platform_key(raw_obs.lower())
            if obs_norm != platform:
                mismatch = make_finding(
                    "PROV-002",
                    f"Tier 2 evidence platform '{raw_obs}' does not match requested --platform '{platform}'.",
                    path=file_str,
                    snippet=raw_obs,
                )
                return "FAIL", [mismatch], {"evidence_found": True, "platform_mismatch": True}
        elif require_tier2:
            missing_plat = make_finding(
                "PROV-002",
                f"Tier 2 evidence is missing platform identity required for --platform '{platform}'.",
                path=file_str,
            )
            return "FAIL", [missing_plat], {"evidence_found": True, "platform_mismatch": True}

    reason = observation_infra_reason(data, str(data.get("platform", "")))
    # VIS-003: Zero Gallery-Only Sign-Off
    bundle_id = str(data.get("bundleId") or data.get("applicationId") or "").strip()
    window_title = str(data.get("windowTitle") or "").strip()
    if not bundle_id or GALLERY_TITLE_RE.search(window_title):
        findings.append(
            make_finding(
                "VIS-003",
                f"Gallery/Preview-only sign-off rejected (bundleId={bundle_id!r}, windowTitle={window_title!r}); must capture live production app bundle.",
                path=file_str,
                snippet=f"bundleId={bundle_id!r}, windowTitle={window_title!r}",
            )
        )

    # VIS-001: Mandatory five-state matrix and toggle-on proof for changed preferences
    states = data.get("states")
    if not isinstance(states, dict):
        findings.append(
            make_finding("VIS-001", "Evidence receipt missing 'states' matrix dictionary.", path=file_str)
        )
    else:
        missing = [s for s in MANDATORY_STATES if not states.get(s)]
        if missing:
            findings.append(
                make_finding(
                    "VIS-001",
                    f"Incomplete State-Matrix receipt; missing mandatory states: {missing}.",
                    path=file_str,
                    snippet=f"missing={missing}",
                )
            )
        toggles = data.get("touchedToggles", [])
        if toggles and not states.get("toggle_on"):
            findings.append(
                make_finding(
                    "VIS-001",
                    f"Touched user toggles {toggles} lack 'toggle_on' visual proof in state-matrix.",
                    path=file_str,
                )
            )

    # Reject incomplete or gallery-only matrices on their own evidence.
    # Don't let a secondary missing file mask those independent failures.
    measured = None if reason or findings else _measured_report(evidence_file.parent, data)
    if measured and measured.get("exitCodeHint") == EXIT_INFRA:
        reason = measured["reason"]
    if reason:
        return "SKIPPED", [], {
            "evidence_found": True, "evidence_file": file_str, "reason": reason, "exit_code": EXIT_INFRA,
        }

    if measured:
        for item in measured["findings"]:
            if item["severity"] == "FAIL":
                findings.append(make_finding(
                    item["code"], item["message"], path=file_str,
                    snippet=f"{item['cell_id']}:{item['element_id']}",
                ))

    # VIS-002: Automated WCAG 2.2 AA contrast (null-safe for BUG-03) & non-blank entropy
    contrast = data.get("contrast")
    if ((not measured or not measured["contrast"]["checkedColorPairs"]) and isinstance(contrast, dict)
            and contrast.get("checkedColorPairs") != 0
            and contrast.get("contrastStatus") != "UNMEASURED"):
        raw_text = contrast.get("minTextRatio")
        raw_ui = contrast.get("minUIRatio")
        if raw_text is not None:
            text_ratio = float(raw_text)
            if text_ratio < 4.5:
                findings.append(
                    make_finding(
                        "VIS-002",
                        f"WCAG 2.2 AA text contrast {text_ratio:.2f}:1 is below 4.5:1 threshold.",
                        path=file_str,
                    )
                )
        if raw_ui is not None:
            ui_ratio = float(raw_ui)
            if ui_ratio < 3.0:
                findings.append(
                    make_finding(
                        "VIS-002",
                        f"WCAG 2.2 AA UI control contrast {ui_ratio:.2f}:1 is below 3.0:1 threshold.",
                        path=file_str,
                    )
                )
    entropy = data.get("minFrameEntropy")
    if not measured and entropy is not None and float(entropy) < 0.5:
        findings.append(
            make_finding(
                "VIS-002",
                f"Blank/collapsed frame detected (entropy={float(entropy):.2f} < 0.50).",
                path=file_str,
            )
        )

    # SDK-002: Traffic-light alignment <=1pt & zero '>>' overflow
    titlebar = data.get("titlebar")
    if isinstance(titlebar, dict):
        delta = float(titlebar.get("trafficLightMidYDeltaPt", 0.0))
        overflow = int(titlebar.get("overflowButtonCount", 0))
        if abs(delta) > 1.0:
            findings.append(
                make_finding(
                    "SDK-002",
                    f"Traffic-light vertical alignment delta {delta:.2f}pt exceeds 1.0pt limit.",
                    path=file_str,
                )
            )
        if overflow > 0:
            findings.append(
                make_finding(
                    "SDK-002",
                    f"Detected {overflow} toolbar '>>' overflow button(s) at default/min width.",
                    path=file_str,
                )
            )

    # GEO-001: Alignment, clipping, overlap
    geometry = data.get("geometry")
    if (not measured or not measured["summary"]["elementsInspected"]) and isinstance(geometry, dict):
        if float(geometry.get("maxSiblingMidYDeltaPt", 0.0)) > 1.0:
            findings.append(make_finding("GEO-001", "Horizontal bar siblings exceed 1.0pt midY alignment.", path=file_str))
        if int(geometry.get("clippedElementCount", 0)) > 0:
            findings.append(make_finding("layout.clip", "Clipped UI elements detected in runtime AX/DOM tree.", path=file_str))
        if int(geometry.get("overlappingSiblingCount", 0)) > 0:
            findings.append(make_finding("layout.sibling-overlap", "Overlapping non-layered sibling controls detected.", path=file_str))

    # GTK restoration uses a two-pixel allowance. Other window probes use one point.
    linux = data.get("platform") == "linux"
    limit = 2.0 if linux else 1.0
    if data.get("relaunchFrameDeltaPt") is not None and abs(float(data["relaunchFrameDeltaPt"])) > limit:
        findings.append(make_finding(
            "linux.window.settle" if linux else "GEO-002",
            f"Window relaunch drift {data['relaunchFrameDeltaPt']} exceeds {limit:g}.", path=file_str,
        ))

    # GEO-003: Aspect ratio optical square <= 0.03
    if data.get("aspectSquareRatio") is not None and abs(float(data["aspectSquareRatio"]) - 1.0) > 0.03:
        findings.append(
            make_finding("GEO-003", f"Optical square distortion {data['aspectSquareRatio']} exceeds +/-0.03.", path=file_str)
        )

    # OPT-001: Icon ink-area & keyline bounds
    icon_metrics = data.get("iconMetrics")
    if isinstance(icon_metrics, dict):
        keyline = icon_metrics.get("appIconSubjectRatio")
        if keyline is not None and not (0.62 <= float(keyline) <= 0.76):
            findings.append(
                make_finding("OPT-001", f"AppIcon optical subject ratio {keyline} outside 0.62..0.76 keyline.", path=file_str)
            )
        dock = icon_metrics.get("dockInkRatio")
        if dock is not None and not (0.72 <= float(dock) <= 0.86):
            findings.append(make_finding("OPT-001", f"Dock ink ratio {dock} outside 0.72..0.86 range.", path=file_str))
        tray = icon_metrics.get("traySubjectHeightRatio")
        if tray is not None and not (0.72 <= float(tray) <= 0.86):
            findings.append(
                make_finding("OPT-001", f"Tray icon subject height ratio {tray} outside 0.72..0.86 range.", path=file_str)
            )

    if (data.get("placeholderCount") or 0) > 0:
        findings.append(Finding("OPT-003", "tier2", "error", "Visible placeholder identity strings detected.", path=file_str))

    # STA-003 / STA-004 / STA-005
    if data.get("composerHitTestPassed") is False:
        findings.append(make_finding("STA-003", "Composer center/bottom-right hit-test failed to focus editor.", path=file_str))
    if data.get("togglePersistencePassed") is False:
        findings.append(make_finding("STA-004", "Settings/appearance toggle snapped back within 3s.", path=file_str))
    if data.get("cmdQHidePassed") is False or data.get("nonTextArrowCursorPassed") is False:
        findings.append(make_finding("STA-005", "Menu-bar Cmd+Q hide or non-text arrow cursor contract failed.", path=file_str))

    # XPL-001 / XPL-002 / XPL-003
    if data.get("adaptiveFixturesPassed") is False:
        findings.append(make_finding("XPL-001", "Shared adaptive layout fixture matrix failed.", path=file_str))
    if data.get("safeAreaRespected") is False or data.get("hingeAvoidancePassed") is False:
        findings.append(make_finding("layout.safe-area", "Controls overlap system chrome or a hinge.", path=file_str))
    if data.get("parityLedgerAligned") is False:
        findings.append(make_finding("XPL-003", "Bidirectional feature-parity-ledger.json is out of sync.", path=file_str))

    # Apply inline `faber-allow:` suppressions (recording muted findings with reason)
    allow_map = _parse_allow_entries(data)
    suppressed: List[Dict[str, Any]] = []
    after_allow: List[Finding] = []
    for f in findings:
        spec = ALL_RULES.get(f.rule_id)
        candidates = [f.rule_id]
        if spec and spec.legacy_alias:
            candidates.append(spec.legacy_alias)
        if spec and spec.canonical_id:
            candidates.append(spec.canonical_id)
        matched_reason = next((allow_map[c] for c in candidates if c in allow_map), None)
        if matched_reason is not None:
            suppressed.append({"rule_id": f.rule_id, "reason": matched_reason, "path": f.path, "message": f.message})
            continue
        after_allow.append(f)

    # Apply optional baseline ratchet
    baseline_suppressed = 0
    if baseline_path is not None and baseline_path.is_file():
        budget = _load_tier2_baseline(baseline_path)
        ratcheted: List[Finding] = []
        for f in after_allow:
            key = (f.rule_id, f.message.strip(), f.snippet)
            if budget[key] > 0:
                budget[key] -= 1
                baseline_suppressed += 1
                continue
            ratcheted.append(f)
        after_allow = ratcheted

    status = "FAIL" if after_allow else "PASS"
    return status, after_allow, {
        "evidence_found": True,
        "evidence_file": file_str,
        "suppressed": suppressed,
        "baseline_suppressed": baseline_suppressed,
        **({"contrast": measured["contrast"], "summary": measured["summary"]} if measured else {}),
    }
