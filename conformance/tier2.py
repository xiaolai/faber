"""Tier 2: Visual, accessibility, geometry & runtime evidence gate hook."""

from __future__ import annotations

from collections import Counter
import hashlib
import json
import re
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

from .core_adapter import evaluate
from .grader import EXIT_INFRA, grade_bundle, observation_infra_reason
from .guidelines import platform_key
from .rules import ALL_RULES, Finding, make_finding

GALLERY_TITLE_RE = re.compile(r"\b(gallery|storybook|preview|playground|catalog)\b", re.IGNORECASE)
MANDATORY_STATES = tuple(evaluate("visual-states"))
FABER_ALLOW_TEXT_RE = re.compile(r"^\s*(?:faber-allow:\s*)?([A-Za-z0-9_.-]+)(?:\s+(.*))?$")


def _failed(metric: str, value: Any) -> bool:
    return evaluate("visual-limit", metric, "none" if value is None else float(value))


def _measured_report(folder: Path, data: Dict[str, Any], blocked: bool, invalid: bool) -> Optional[Dict[str, Any]]:
    states = data.get("states")
    source = evaluate(
        "visual-source", blocked, invalid, (folder / "capture-manifest.json").is_file(), bool(data.get("cells")),
        isinstance(states, dict) and any(isinstance(v, (str, dict)) and v for v in states.values()),
        any(key in data for key in ("nodes", "elements", "windowSizeDeltaPx", "settledWindowSize")),
    )
    if source == 1:
        return grade_bundle(folder, platform_override=data.get("platform") or data.get("os"))
    if source == 2:
        return grade_bundle(folder, manifest_data=data)
    if source == 3:
        return grade_bundle(folder, manifest_data={**data, "cells": [{"id": "state-matrix"}]})
    return None


def _verify_parity_ledger(
    root: Path, evidence_file: Path, data: Dict[str, Any]
) -> Tuple[str, str, Dict[str, Any]]:
    explicit_false = data.get("parityLedgerAligned") is False
    raw_path = data.get("parityLedgerPath")
    ledger_path: Optional[Path] = None
    if raw_path is not None:
        if not isinstance(raw_path, str) or not raw_path.strip():
            return "FAIL", "XPL-003: invalid parityLedgerPath value.", {"ledgerFound": False, "status": "FAIL"}
        candidate = (evidence_file.parent / raw_path).resolve()
        allowed_root = root.resolve()
        try:
            candidate.relative_to(allowed_root)
        except ValueError:
            return "FAIL", "XPL-003: parityLedgerPath escapes evidence root.", {"ledgerFound": False, "status": "FAIL"}
        ledger_path = candidate if candidate.is_file() else None
    else:
        for cand in (
            evidence_file.parent / "feature-parity-ledger.json",
            root / "feature-parity-ledger.json",
            root / "evidence" / "feature-parity-ledger.json",
        ):
            if cand.is_file():
                ledger_path = cand
                break

    ledger_present = ledger_path is not None
    ledger_parsed = False
    ledger_non_empty = False
    digest_ok = True
    all_aligned = False
    detail = "Bidirectional feature-parity-ledger.json is out of sync."
    meta: Dict[str, Any] = {"ledgerFound": ledger_present}

    if explicit_false:
        detail = "XPL-003: state-matrix reported parityLedgerAligned=false."
    elif not ledger_present:
        detail = (
            "XPL-003 UNMEASURED: missing feature-parity-ledger.json receipt "
            "(missing, null, or self-attested parityLedgerAligned is not accepted)."
        )
    elif ledger_path is not None:
        meta["ledgerFile"] = str(ledger_path)
        raw_bytes = ledger_path.read_bytes()
        actual_sha = hashlib.sha256(raw_bytes).hexdigest()
        meta["actualSha256"] = actual_sha
        declared_sha = data.get("parityLedgerSha256")
        if declared_sha is not None:
            if not isinstance(declared_sha, str) or declared_sha.strip().lower() != actual_sha:
                digest_ok = False
                detail = f"XPL-003: feature-parity-ledger.json SHA-256 digest mismatch (actual={actual_sha[:12]})."
        if digest_ok:
            try:
                parsed = json.loads(raw_bytes.decode("utf-8"))
            except Exception as exc:
                detail = f"XPL-003: corrupt feature-parity-ledger.json: {exc}"
            else:
                if isinstance(parsed, dict):
                    raw_entries = parsed.get("entries")
                    if raw_entries is None:
                        raw_entries = parsed.get("features")
                    if raw_entries is None:
                        raw_entries = parsed.get("capabilities")
                    if isinstance(raw_entries, dict):
                        entries: Optional[List[Any]] = list(raw_entries.values())
                    elif isinstance(raw_entries, list):
                        entries = raw_entries
                    else:
                        entries = None
                    if entries is not None:
                        ledger_parsed = True
                        meta["entryCount"] = len(entries)
                        if len(entries) > 0:
                            ledger_non_empty = True
                            bad_items: List[str] = []
                            for idx, item in enumerate(entries):
                                if not isinstance(item, dict):
                                    bad_items.append(f"entry[{idx}]:not-object")
                                    continue
                                item_id = str(item.get("id") or f"entry[{idx}]")
                                aligned = item.get("aligned")
                                item_status = str(item.get("status") or "").strip().upper()
                                if aligned is False or item_status in {
                                    "FAIL", "FAILED", "DRIFT", "OUT_OF_SYNC",
                                    "MISSING", "GAP", "UNVERIFIED", "UNMEASURED",
                                }:
                                    bad_items.append(item_id)
                                elif aligned is not True and item_status not in {"PASS", "ALIGNED"}:
                                    bad_items.append(item_id)
                            if not bad_items:
                                all_aligned = True
                            else:
                                detail = f"XPL-003: feature-parity-ledger.json has unaligned/unverified entries: {bad_items[:5]}."
                        else:
                            detail = "XPL-003: feature-parity-ledger.json contains zero required entries (empty denominator)."
                    else:
                        detail = "XPL-003: feature-parity-ledger.json missing entries/features/capabilities list."
                else:
                    detail = "XPL-003: feature-parity-ledger.json root must be a JSON object."

    status = evaluate(
        "visual-parity",
        explicit_false,
        ledger_present,
        ledger_parsed,
        ledger_non_empty,
        digest_ok,
        all_aligned,
    )
    meta["status"] = status
    return status, detail, meta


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
        if evaluate("evidence-required", False, require_tier2, False) == 1:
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

    if evaluate("evidence-required", True, require_tier2, isinstance(data, dict)) == 1:
        findings.append(make_finding("VIS-001", "Tier 2 evidence root must be a JSON object.", path=file_str))
        return "FAIL", findings, {"evidence_found": True}

    raw_plat = str(data.get("platform") or data.get("os") or "").strip()
    norm_plat = platform_key(raw_plat.lower()) if raw_plat else ""

    mismatch = evaluate("visual-platform", platform is not None, bool(norm_plat), norm_plat == platform, require_tier2)
    if mismatch:
        message = (f"Tier 2 evidence platform '{raw_plat}' does not match requested --platform '{platform}'."
                   if mismatch == 1 else f"Tier 2 evidence is missing platform identity required for --platform '{platform}'.")
        finding = make_finding("PROV-002", message, path=file_str, snippet=raw_plat)
        return "FAIL", [finding], {"evidence_found": True, "platform_mismatch": True}

    reason = observation_infra_reason(data, norm_plat)
    # VIS-003: Zero Gallery-Only Sign-Off
    bundle_id = str(data.get("bundleId") or data.get("applicationId") or "").strip()
    window_title = str(data.get("windowTitle") or "").strip()
    if evaluate("visual-identity", bool(bundle_id), bool(GALLERY_TITLE_RE.search(window_title))):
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
    matrix = states if isinstance(states, dict) else {}
    missing = [s for s in MANDATORY_STATES if not matrix.get(s)]
    toggles = data.get("touchedToggles", [])
    issues = evaluate("visual-matrix", isinstance(states, dict), bool(missing), bool(toggles), bool(matrix.get("toggle_on")))
    if issues & 1:
        findings.append(
            make_finding("VIS-001", "Evidence receipt missing 'states' matrix dictionary.", path=file_str)
        )
    else:
        if issues & 2:
            findings.append(
                make_finding(
                    "VIS-001",
                    f"Incomplete State-Matrix receipt; missing mandatory states: {missing}.",
                    path=file_str,
                    snippet=f"missing={missing}",
                )
            )
        if issues & 4:
            findings.append(
                make_finding(
                    "VIS-001",
                    f"Touched user toggles {toggles} lack 'toggle_on' visual proof in state-matrix.",
                    path=file_str,
                )
            )

    # Reject incomplete or gallery-only matrices on their own evidence.
    # Don't let a secondary missing file mask those independent failures.
    measured = _measured_report(evidence_file.parent, data, bool(reason), bool(findings))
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
    summary = contrast if isinstance(contrast, dict) else {}
    if evaluate("visual-summary", bool(measured and measured["contrast"]["checkedColorPairs"]),
                isinstance(contrast, dict), summary.get("checkedColorPairs") == 0,
                summary.get("contrastStatus") == "UNMEASURED"):
        raw_text = contrast.get("minTextRatio")
        raw_ui = contrast.get("minUIRatio")
        if raw_text is not None:
            text_ratio = float(raw_text)
            if _failed("text", text_ratio):
                findings.append(
                    make_finding(
                        "VIS-002",
                        f"WCAG 2.2 AA text contrast {text_ratio:.2f}:1 is below 4.5:1 threshold.",
                        path=file_str,
                    )
                )
        if raw_ui is not None:
            ui_ratio = float(raw_ui)
            if _failed("ui", ui_ratio):
                findings.append(
                    make_finding(
                        "VIS-002",
                        f"WCAG 2.2 AA UI control contrast {ui_ratio:.2f}:1 is below 3.0:1 threshold.",
                        path=file_str,
                    )
                )
    entropy = data.get("minFrameEntropy")
    if evaluate("visual-summary", bool(measured), entropy is not None, False, False) and _failed("entropy", entropy):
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
        if _failed("title", delta):
            findings.append(
                make_finding(
                    "SDK-002",
                    f"Traffic-light vertical alignment delta {delta:.2f}pt exceeds 1.0pt limit.",
                    path=file_str,
                )
            )
        if _failed("count", overflow):
            findings.append(
                make_finding(
                    "SDK-002",
                    f"Detected {overflow} toolbar '>>' overflow button(s) at default/min width.",
                    path=file_str,
                )
            )

    # GEO-001: Alignment, clipping, overlap
    geometry = data.get("geometry")
    if evaluate("visual-summary", bool(measured and measured["summary"]["elementsInspected"]),
                isinstance(geometry, dict), False, False):
        if _failed("midy", geometry.get("maxSiblingMidYDeltaPt")):
            findings.append(make_finding("GEO-001", "Horizontal bar siblings exceed 1.0pt midY alignment.", path=file_str))
        if _failed("count", geometry.get("clippedElementCount")):
            findings.append(make_finding("layout.clip", "Clipped UI elements detected in runtime AX/DOM tree.", path=file_str))
        if _failed("count", geometry.get("overlappingSiblingCount")):
            findings.append(make_finding("layout.sibling-overlap", "Overlapping non-layered sibling controls detected.", path=file_str))

    # GTK restoration uses a two-pixel allowance. Other window probes use one point.
    linux = norm_plat == "linux"
    limit = 2.0 if linux else 1.0
    if _failed("linux-relaunch" if linux else "relaunch", data.get("relaunchFrameDeltaPt")):
        findings.append(make_finding(
            "linux.window.settle" if linux else "GEO-002",
            f"Window relaunch drift {data['relaunchFrameDeltaPt']} exceeds {limit:g}.", path=file_str,
        ))

    # GEO-003: Aspect ratio optical square <= 0.03
    if _failed("square", data.get("aspectSquareRatio")):
        findings.append(
            make_finding("GEO-003", f"Optical square distortion {data['aspectSquareRatio']} exceeds +/-0.03.", path=file_str)
        )

    # OPT-001: Icon ink-area & keyline bounds
    icon_metrics = data.get("iconMetrics")
    if isinstance(icon_metrics, dict):
        keyline = icon_metrics.get("appIconSubjectRatio")
        if _failed("keyline", keyline):
            findings.append(
                make_finding("OPT-001", f"AppIcon optical subject ratio {keyline} outside 0.62..0.76 keyline.", path=file_str)
            )
        dock = icon_metrics.get("dockInkRatio")
        if _failed("ink", dock):
            findings.append(make_finding("OPT-001", f"Dock ink ratio {dock} outside 0.72..0.86 range.", path=file_str))
        tray = icon_metrics.get("traySubjectHeightRatio")
        if _failed("ink", tray):
            findings.append(
                make_finding("OPT-001", f"Tray icon subject height ratio {tray} outside 0.72..0.86 range.", path=file_str)
            )

    if _failed("count", data.get("placeholderCount")):
        findings.append(Finding("OPT-003", "tier2", "error", "Visible placeholder identity strings detected.", path=file_str))

    controls = ("composerHitTestPassed", "togglePersistencePassed", "cmdQHidePassed", "nonTextArrowCursorPassed",
                "adaptiveFixturesPassed", "safeAreaRespected", "hingeAvoidancePassed")
    parity_status, parity_reason, parity_meta = _verify_parity_ledger(root, evidence_file, data)
    parity_flag = False if parity_status == "PASS" else ("unmeasured" if parity_status == "UNMEASURED" else True)
    messages = {
        "STA-003": "Composer center/bottom-right hit-test failed to focus editor.",
        "STA-004": "Settings/appearance toggle snapped back within 3s.",
        "STA-005": "Menu-bar Cmd+Q hide or non-text arrow cursor contract failed.",
        "XPL-001": "Shared adaptive layout fixture matrix failed.",
        "layout.safe-area": "Controls overlap system chrome or a hinge.",
        "XPL-003": parity_reason,
    }
    for code in evaluate("visual-controls", *(data.get(k) is False for k in controls), parity_flag):
        findings.append(make_finding(code, messages[code], path=file_str))

    allow_map = _parse_allow_entries(data)
    budget = _load_tier2_baseline(baseline_path) if baseline_path and baseline_path.is_file() else Counter()
    suppressed: List[Dict[str, Any]] = []
    after_allow: List[Finding] = []
    baseline_suppressed = 0
    for f in findings:
        spec = ALL_RULES.get(f.rule_id)
        candidates = [f.rule_id, spec and spec.legacy_alias, spec and spec.canonical_id]
        key = (f.rule_id, f.message.strip(), f.snippet)
        decision = evaluate("visual-allow", *(bool(c and c in allow_map) for c in candidates), budget[key] > 0)
        if decision == 4:
            budget[key] -= 1
            baseline_suppressed += 1
        elif decision:
            reason = allow_map[candidates[decision - 1]]
            suppressed.append({"rule_id": f.rule_id, "reason": reason, "path": f.path, "message": f.message})
        else:
            after_allow.append(f)

    only_unmeasured_parity = (
        parity_status == "UNMEASURED"
        and bool(after_allow)
        and all(f.rule_id == "XPL-003" for f in after_allow)
    )
    status = "UNMEASURED" if only_unmeasured_parity else evaluate("tier-status", bool(after_allow), False, False)
    return status, after_allow, {
        "evidence_found": True,
        "evidence_file": file_str,
        "suppressed": suppressed,
        "baseline_suppressed": baseline_suppressed,
        "parityLedgerStatus": parity_status,
        "parityLedger": parity_meta,
        **({"contrast": measured["contrast"], "summary": measured["summary"]} if measured else {}),
    }
