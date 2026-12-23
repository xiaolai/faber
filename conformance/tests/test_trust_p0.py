"""Track A P0 trust-defect regression witnesses (Python / Verification)."""

from __future__ import annotations

import hashlib
import importlib.util
import json
import sys
from pathlib import Path
from typing import Any, Dict

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from conformance.gate import run_gate  # noqa: E402
from conformance.tier2 import evaluate_tier2  # noqa: E402


def _base_state_matrix(**overrides: Any) -> Dict[str, Any]:
    data: Dict[str, Any] = {
        "bundleId": "review.faber.app",
        "windowTitle": "Faber Studio",
        "touchedToggles": ["showKeylineOverlay"],
        "states": {
            "multi_view": "captures/multi_view.png",
            "populated_scrolled": "captures/populated.png",
            "interactive": "captures/interactive.png",
            "light_mode": "captures/light.png",
            "dark_mode": "captures/dark.png",
            "toggle_on": "captures/toggle_on.png",
        },
        "contrast": {"minTextRatio": 7.2, "minUIRatio": 4.8},
        "minFrameEntropy": 3.8,
        "titlebar": {"trafficLightMidYDeltaPt": 0.25, "overflowButtonCount": 0},
        "geometry": {"maxSiblingMidYDeltaPt": 0.5, "clippedElementCount": 0, "overlappingSiblingCount": 0},
        "relaunchFrameDeltaPt": 0.0,
        "aspectSquareRatio": 1.0,
        "iconMetrics": {"appIconSubjectRatio": 0.68, "traySubjectHeightRatio": 0.78},
        "composerHitTestPassed": True,
        "togglePersistencePassed": True,
        "cmdQHidePassed": True,
        "nonTextArrowCursorPassed": True,
        "adaptiveFixturesPassed": True,
    }
    data.update(overrides)
    return data


def _write_matrix(tmp_path: Path, data: Dict[str, Any]) -> Path:
    ev = tmp_path / "evidence"
    caps = ev / "captures"
    caps.mkdir(parents=True, exist_ok=True)
    # Copy clean-spike captures so grader reaches visual-controls / XPL-003 (not IMAGE_MISSING).
    src_caps = REPO_ROOT / "conformance" / "testdata" / "clean" / "compliant-spike" / "evidence" / "captures"
    for png in src_caps.glob("*.png"):
        target = caps / png.name
        if not target.exists():
            target.write_bytes(png.read_bytes())
    (ev / "state-matrix.json").write_text(json.dumps(data), encoding="utf-8")
    return ev


@pytest.mark.parametrize(
    "case_name,override",
    [
        ("missing", {}),
        ("null", {"parityLedgerAligned": None}),
        ("self_attested_true", {"parityLedgerAligned": True}),
    ],
)
def test_p0_4_xpl003_never_passes_without_parsed_ledger(
    tmp_path: Path, case_name: str, override: Dict[str, Any]
) -> None:
    _write_matrix(tmp_path, _base_state_matrix(**override))
    status, findings, meta = evaluate_tier2(tmp_path, require_tier2=True)
    assert status == "UNMEASURED", f"{case_name}: expected UNMEASURED, got {status} (meta={meta})"
    assert any(f.rule_id == "XPL-003" for f in findings), f"{case_name}: expected XPL-003 finding"
    assert meta.get("parityLedgerStatus") == "UNMEASURED"

    receipt = run_gate(tmp_path, strict=True, require_tier2=True)
    assert receipt["verdict"] != "PASS"
    assert any(f["rule_id"] == "XPL-003" for f in receipt["findings"])


def test_p0_4_xpl003_validates_real_ledger_and_digest(tmp_path: Path) -> None:
    ev = _write_matrix(tmp_path, _base_state_matrix(parityLedgerAligned=True))
    ledger_path = ev / "feature-parity-ledger.json"

    # Empty ledger denominator fails closed.
    ledger_path.write_text(json.dumps({"entries": []}), encoding="utf-8")
    status, findings, _ = evaluate_tier2(tmp_path, require_tier2=True)
    assert status == "FAIL" and any(f.rule_id == "XPL-003" for f in findings)

    # Unaligned entry fails closed.
    ledger_path.write_text(json.dumps({"entries": [{"id": "draft", "aligned": False}]}), encoding="utf-8")
    status, findings, _ = evaluate_tier2(tmp_path, require_tier2=True)
    assert status == "FAIL" and any(f.rule_id == "XPL-003" for f in findings)

    # Digest mismatch fails closed.
    good_raw = json.dumps({"entries": [{"id": "draft", "aligned": True, "status": "PASS"}]}).encode("utf-8")
    ledger_path.write_bytes(good_raw)
    _write_matrix(tmp_path, _base_state_matrix(parityLedgerSha256="0" * 64))
    status, findings, _ = evaluate_tier2(tmp_path, require_tier2=True)
    assert status == "FAIL" and any(f.rule_id == "XPL-003" for f in findings)

    # Valid non-empty aligned ledger with matching SHA-256 passes.
    good_sha = hashlib.sha256(good_raw).hexdigest()
    _write_matrix(tmp_path, _base_state_matrix(parityLedgerSha256=good_sha))
    status, findings, meta = evaluate_tier2(tmp_path, require_tier2=True)
    assert status == "PASS", f"Expected PASS, got {status}: {findings}"
    assert meta.get("parityLedgerStatus") == "PASS"


def test_p0_5_python_blade_template_emits_fulltext(tmp_path: Path) -> None:
    tpl = REPO_ROOT / "conformance" / "blades" / "templates" / "python" / "blade.py"
    ns: Dict[str, Any] = {"__file__": str(tpl), "__name__": "faber_tpl_py_blade"}
    exec(compile(tpl.read_text(encoding="utf-8"), str(tpl), "exec"), ns)

    sample = tmp_path / "sample.txt"
    sample.write_text("line1\n", encoding="utf-8")
    digest = hashlib.sha256(sample.read_bytes()).hexdigest()
    res = ns["handle_edit"]({"sourcePath": str(sample), "baseDigest": digest, "dryRun": True, "note": "Check"})
    fwd = res["forwardPatch"]
    rev = res["reversePatch"]
    assert "fullText" in fwd
    assert "fullText" in rev
    assert hashlib.sha256(fwd["fullText"].encode("utf-8")).hexdigest() == res["candidateDigest"]
    assert hashlib.sha256(rev["fullText"].encode("utf-8")).hexdigest() == digest


def test_p0_8_parity_counts_are_unified_across_run_check_and_oracle() -> None:
    verif_dir = str(REPO_ROOT / "verification")
    parity_dir = str(REPO_ROOT / "verification" / "parity")
    for p in (verif_dir, parity_dir):
        if p not in sys.path:
            sys.path.insert(0, p)
    import check as parity_check  # type: ignore
    import oracle as parity_oracle  # type: ignore
    import run as verif_run  # type: ignore

    assert hasattr(parity_check, "EXPECTED_FULL_CASES")
    assert hasattr(parity_check, "EXPECTED_LOCAL_CASES")
    assert verif_run.DOMAINS["parity"]["cases"] == parity_check.EXPECTED_FULL_CASES
    assert len(parity_check.full_model_rows()) == parity_check.EXPECTED_FULL_CASES == 2667
    assert len(parity_oracle.cases()) == parity_check.EXPECTED_LOCAL_CASES == 1125
