"""Tier 2: Visual, accessibility, geometry & runtime evidence gate hook."""

from __future__ import annotations

import json
import re
from pathlib import Path
from typing import Any, Dict, List, Tuple

from .rules import Finding, make_finding

GALLERY_TITLE_RE = re.compile(r"\b(gallery|storybook|preview|playground|catalog)\b", re.IGNORECASE)
MANDATORY_STATES = ("multi_view", "populated_scrolled", "interactive", "light_mode", "dark_mode")


def evaluate_tier2(root: Path, *, require_tier2: bool = False) -> Tuple[str, List[Finding], Dict[str, Any]]:
    """Evaluate Tier 2 runtime/visual evidence bundle if present (or fail-closed when required).

    Looks for `<root>/evidence/state-matrix.json` or `<root>/evidence/receipt.json`.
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

    # VIS-001: Mandatory 4-state Light/Dark + toggle-ON matrix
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
        # Check touched user toggles have toggled-ON proof
        toggles = data.get("touchedToggles", [])
        if toggles and not states.get("toggle_on"):
            findings.append(
                make_finding(
                    "VIS-001",
                    f"Touched user toggles {toggles} lack 'toggle_on' visual proof in state-matrix.",
                    path=file_str,
                )
            )

    # VIS-002: Automated WCAG 2.2 AA contrast & non-blank entropy
    contrast = data.get("contrast")
    if isinstance(contrast, dict):
        text_ratio = float(contrast.get("minTextRatio", 21.0))
        ui_ratio = float(contrast.get("minUIRatio", 21.0))
        if text_ratio < 4.5:
            findings.append(
                make_finding(
                    "VIS-002",
                    f"WCAG 2.2 AA text contrast {text_ratio:.2f}:1 is below 4.5:1 threshold.",
                    path=file_str,
                )
            )
        if ui_ratio < 3.0:
            findings.append(
                make_finding(
                    "VIS-002",
                    f"WCAG 2.2 AA UI control contrast {ui_ratio:.2f}:1 is below 3.0:1 threshold.",
                    path=file_str,
                )
            )
    entropy = data.get("minFrameEntropy")
    if entropy is not None and float(entropy) < 0.5:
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
    if isinstance(geometry, dict):
        if float(geometry.get("maxSiblingMidYDeltaPt", 0.0)) > 1.0:
            findings.append(make_finding("GEO-001", "Horizontal bar siblings exceed 1.0pt midY alignment.", path=file_str))
        if int(geometry.get("clippedElementCount", 0)) > 0:
            findings.append(make_finding("GEO-001", "Clipped UI elements detected in runtime AX/DOM tree.", path=file_str))
        if int(geometry.get("overlappingSiblingCount", 0)) > 0:
            findings.append(make_finding("GEO-001", "Overlapping non-layered sibling controls detected.", path=file_str))

    # GEO-002: Window relaunch delta <= 1pt
    if data.get("relaunchFrameDeltaPt") is not None and abs(float(data["relaunchFrameDeltaPt"])) > 1.0:
        findings.append(
            make_finding("GEO-002", f"Window relaunch drift {data['relaunchFrameDeltaPt']}pt exceeds 1.0pt.", path=file_str)
        )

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
        tray = icon_metrics.get("traySubjectHeightRatio")
        if tray is not None and not (0.72 <= float(tray) <= 0.86):
            findings.append(
                make_finding("OPT-001", f"Tray icon subject height ratio {tray} outside 0.72..0.86 range.", path=file_str)
            )

    # STA-003 / STA-004 / STA-005
    if data.get("composerHitTestPassed") is False:
        findings.append(make_finding("STA-003", "Composer center/bottom-right hit-test failed to focus editor.", path=file_str))
    if data.get("togglePersistencePassed") is False:
        findings.append(make_finding("STA-004", "Settings/appearance toggle snapped back within 3s.", path=file_str))
    if data.get("cmdQHidePassed") is False or data.get("nonTextArrowCursorPassed") is False:
        findings.append(make_finding("STA-005", "Menu-bar Cmd+Q hide or non-text arrow cursor contract failed.", path=file_str))

    # XPL-001 / XPL-003
    if data.get("adaptiveFixturesPassed") is False:
        findings.append(make_finding("XPL-001", "Shared adaptive layout fixture matrix failed.", path=file_str))
    if data.get("parityLedgerAligned") is False:
        findings.append(make_finding("XPL-003", "Bidirectional feature-parity-ledger.json is out of sync.", path=file_str))

    status = "FAIL" if findings else "PASS"
    return status, findings, {"evidence_found": True, "evidence_file": file_str}
