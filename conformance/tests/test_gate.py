"""Faber Layer 3 Conformance Gate test suite.

Proves:
- 50/50 planted evasion cases rejected with expected rule IDs
- Clean multi-platform spike passes Tier 0 + Tier 1 + Tier 2 (--strict --require-tier2)
- All 21 empirical scar rule families (SDK/TOK/GEO/OPT/STA/XPL/VIS) registered
- CLI --strict --json receipt & exit codes
- All 7 stacks/<platform>/detect.py probes run cleanly and return valid JSON
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict, List

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
EVASION_DIR = REPO_ROOT / "conformance" / "testdata" / "evasion"
CLEAN_SPIKE = REPO_ROOT / "conformance" / "testdata" / "clean" / "compliant-spike"
GATE_SCRIPT = REPO_ROOT / "conformance" / "gate.py"

if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from conformance.gate import run_gate  # noqa: E402
from conformance.rules import ALL_RULES  # noqa: E402


def _load_evasion_manifest() -> List[Dict[str, Any]]:
    manifest = json.loads((EVASION_DIR / "manifest.json").read_text(encoding="utf-8"))
    return manifest["cases"]


EVASION_CASES = _load_evasion_manifest()


def test_evasion_corpus_has_exactly_50_cases() -> None:
    assert len(EVASION_CASES) == 50
    ids = [c["id"] for c in EVASION_CASES]
    assert len(set(ids)) == 50


def test_all_empirical_scar_rules_registered() -> None:
    expected = {
        "SDK-001", "SDK-002", "SDK-003", "SDK-004",
        "TOK-001", "TOK-002", "TOK-003", "TOK-004",
        "GEO-001", "GEO-002", "GEO-003",
        "OPT-001", "OPT-002", "OPT-003",
        "STA-001", "STA-002", "STA-003", "STA-004", "STA-005",
        "XPL-001", "XPL-002", "XPL-003",
        "VIS-001", "VIS-002", "VIS-003",
    }
    missing = expected - set(ALL_RULES.keys())
    assert not missing, f"Missing scar rules: {sorted(missing)}"


@pytest.mark.parametrize(
    "case",
    EVASION_CASES,
    ids=[f"{c['id']}-{c['expected_rule']}-{c['language']}" for c in EVASION_CASES],
)
def test_evasion_case_rejected(case: Dict[str, Any]) -> None:
    case_path = EVASION_DIR / case["path"]
    assert case_path.is_dir(), f"Missing evasion fixture dir: {case_path}"

    receipt = run_gate(
        case_path,
        strict=True,
        require_tier2=bool(case.get("require_tier2", False)),
    )
    assert receipt["verdict"] == "FAIL", (
        f"Evasion {case['id']} ({case['title']}) bypassed gate! Receipt: {receipt}"
    )
    found_rules = {f["rule_id"] for f in receipt["findings"]}
    assert case["expected_rule"] in found_rules, (
        f"Evasion {case['id']} expected rule {case['expected_rule']}, got {sorted(found_rules)}"
    )


def test_clean_multiplatform_spike_passes_all_three_tiers() -> None:
    receipt = run_gate(CLEAN_SPIKE, strict=True, require_tier2=True)
    assert receipt["verdict"] == "PASS", f"Clean spike failed: {receipt['findings']}"
    assert receipt["tiers"] == {"tier0": "PASS", "tier1": "PASS", "tier2": "PASS"}
    assert receipt["files_scanned"] >= 7
    assert receipt["provenance"]["lockfile_found"] is True
    assert all(v["match"] for v in receipt["provenance"]["verified_files"].values())


def test_cli_strict_json_pass_and_fail() -> None:
    # PASS on clean spike
    proc_ok = subprocess.run(
        [sys.executable, str(GATE_SCRIPT), str(CLEAN_SPIKE), "--strict", "--require-tier2", "--json"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc_ok.returncode == 0, proc_ok.stderr
    data_ok = json.loads(proc_ok.stdout)
    assert data_ok["verdict"] == "PASS"

    # FAIL on EV-02 (CGFloat(1 + 12))
    proc_fail = subprocess.run(
        [sys.executable, str(GATE_SCRIPT), str(EVASION_DIR / "EV-02"), "--strict", "--json"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc_fail.returncode == 1
    data_fail = json.loads(proc_fail.stdout)
    assert data_fail["verdict"] == "FAIL"
    assert any(f["rule_id"] == "TOK-001" for f in data_fail["findings"])


def test_tier0_provenance_cannot_be_allowlisted(tmp_path: Path) -> None:
    # Attempt to allowlist PROV-001 must fail closed
    ds = tmp_path / "Generated" / "DS.swift"
    ds.parent.mkdir(parents=True)
    ds.write_text("public enum DS {}\n", encoding="utf-8")
    (tmp_path / "faber.lock.json").write_text(
        json.dumps({"generated": {"Generated/DS.swift": "0" * 64}}),
        encoding="utf-8",
    )
    (tmp_path / "faber.allowlist.json").write_text(
        json.dumps({"allow": [{"rule": "PROV-001", "path": "DS.swift", "justification": "attempt bypass"}]}),
        encoding="utf-8",
    )
    receipt = run_gate(tmp_path, strict=True)
    assert receipt["verdict"] == "FAIL"
    assert any(f["rule_id"] == "PROV-001" for f in receipt["findings"])


def test_tier2_require_fails_closed_when_missing(tmp_path: Path) -> None:
    (tmp_path / "App").mkdir()
    (tmp_path / "App" / "clean.css").write_text(".x { padding: var(--ds-space-md); }\n", encoding="utf-8")
    receipt = run_gate(tmp_path, strict=True, require_tier2=True)
    assert receipt["verdict"] == "FAIL"
    assert receipt["tiers"]["tier2"] == "FAIL"
    assert any(f["rule_id"] == "VIS-001" for f in receipt["findings"])


@pytest.mark.parametrize(
    "platform_name",
    ["macos", "ios", "web", "android", "linux", "windows", "harmonyos"],
)
def test_stack_detect_scripts(platform_name: str) -> None:
    detect_py = REPO_ROOT / "stacks" / platform_name / "detect.py"
    assert detect_py.is_file(), f"Missing {detect_py}"
    proc = subprocess.run(
        [sys.executable, str(detect_py)],
        capture_output=True,
        text=True,
        timeout=15,
        check=False,
    )
    assert proc.returncode == 0, f"{detect_py} failed: {proc.stderr}"
    payload = json.loads(proc.stdout)
    assert payload["platform"] == platform_name
    assert payload["status"] in {"READY", "PARTIAL", "UNSUPPORTED_ENV"}
    assert isinstance(payload["available"], bool)
    assert isinstance(payload["tools"], dict)
    assert isinstance(payload["missing"], list)
    if platform_name == "windows" and payload["host_os"] != "Windows":
        assert payload["status"] == "UNSUPPORTED_ENV"
        assert payload["available"] is False
