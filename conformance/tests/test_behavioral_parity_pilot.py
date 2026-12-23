"""Independent Python differential oracle check for Track D (#2889):
- 5 macOS+Android pilot journeys (10/10 PASS) bound to guidelines/crosswalk.yaml
- 10 fault-injection fixtures (5/5 FAIL, 5/5 INCONCLUSIVE, 0 false greens, 0 misclassified infra)
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FIXTURES_DIR = ROOT / "conformance" / "fixtures" / "behavioral_parity"

sys.path.insert(0, str(ROOT))
from conformance.guidelines import load_behavioral_contracts  # noqa: E402
from verification.rebaseline_t2.evidence_verdict_lattice import oracle as ev_oracle  # noqa: E402
from verification.rebaseline_t2.capability_coverage_algebra import oracle as cov_oracle  # noqa: E402

SOURCE_CODE = {
    "requested_echo": 0,
    "action_ack": 1,
    "posture_lookup": 2,
    "capture_only": 3,
    "accessibility_dom": 4,
    "app_state_probe": 5,
    "durable_readback": 6,
    "measured_visual": 7,
}
ASSERTION_CODE = {
    "behavioral_outcome": 0,
    "persistence_state": 1,
    "visual_layout": 2,
}
OBS_CODE = {
    "pass": 0,
    "fail": 1,
    "inconclusive": 2,
    "missing": 3,
    "expired": 4,
    "infra_fault": 5,
    "cancelled": 6,
}
VERDICT_NAME = {0: "pass", 1: "fail", 2: "inconclusive"}


def eval_with_python_oracle(obs: dict, assertion_kind: str, expected_value: str, now_ts: int) -> str:
    p_acc = ev_oracle.ref_evidence_accept(
        int(obs["identityMatch"]),
        int(obs["seq"] > obs["actionFence"]),
        int(obs["payloadValid"]),
        int(obs["buildMatch"]),
        SOURCE_CODE[obs["sourceClass"]],
        ASSERTION_CODE[assertion_kind],
    )
    i_acc = ev_oracle.ref_evidence_accept(
        int(obs["identityMatch"]),
        int(obs["seq"] > obs["actionFence"]),
        int(obs["payloadValid"]),
        int(obs["buildMatch"]),
        SOURCE_CODE[obs["independentSourceClass"]],
        ASSERTION_CODE[assertion_kind],
    )
    fresh = ev_oracle.ref_evidence_freshness(
        int(obs["receiptValid"]),
        now_ts,
        obs["expiresAt"],
        int(obs["clockValid"]),
    )
    if p_acc != 5 or i_acc != 5 or fresh != 3:
        return "inconclusive"

    p_stat = OBS_CODE[obs["primaryStatus"]]
    if p_stat == 0 and obs["observedValue"] != expected_value:
        p_stat = 1
    i_stat = OBS_CODE[obs["independentStatus"]]
    if i_stat == 0 and obs["independentValue"] != expected_value:
        i_stat = 1

    rec = ev_oracle.ref_observer_reconcile(p_stat, i_stat)
    if obs.get("retry"):
        r = obs["retry"]
        r_verdict = ev_oracle.ref_retry_verdict(
            r["attemptCount"],
            r["mandatoryAssertions"],
            int(r["hasPass"]),
            int(r["hasFail"]),
            int(r["hasInconclusive"]),
            int(r["hasCancelled"]),
            int(r["hasInfra"]),
            int(r["quarantineSigned"]),
        )
        rec = ev_oracle.ref_verdict_join(rec, r_verdict)
    if obs.get("requestedPosture") is not None and rec != 2:
        layout_ok = obs.get("observedLayout") == "two-pane"
        rec = ev_oracle.ref_verdict_conj(rec, 0 if layout_ok else 1)
    return VERDICT_NAME.get(rec, "inconclusive")


def test_five_pilot_journeys_bound_to_crosswalk_and_pass_on_macos_and_android() -> None:
    contracts = {c["id"] for c in load_behavioral_contracts()}
    data = json.loads((FIXTURES_DIR / "pilot_journeys.json").read_text())
    assert data["schemaVersion"] == 1
    assert len(data["journeys"]) == 5

    now_ts = data["evaluationNowTs"]
    total = 0
    passed = 0
    for journey in data["journeys"]:
        assert journey["contractId"] in contracts
        for sec in journey["secondaryContractIds"]:
            assert sec in contracts
        assert set(journey["platforms"]) == {"macos", "android"}
        assert len(journey["steps"]) >= 3
        for plat in journey["platforms"]:
            total += 1
            verdict = eval_with_python_oracle(
                journey["baselineObservations"][plat],
                journey["assertionKind"],
                journey["expectedValue"],
                now_ts,
            )
            assert verdict == "pass", f"{journey['id']} ({plat}) returned {verdict}"
            passed += 1

    assert total == 10 and passed == 10
    assert cov_oracle.ref_xpl003_ledger_check(1, 1, total, passed, 1, 0, 0) == 1


def test_ten_fault_injection_fixtures_classify_five_fail_five_inconclusive() -> None:
    contracts = {c["id"] for c in load_behavioral_contracts()}
    journeys = {
        j["id"]
        for j in json.loads((FIXTURES_DIR / "pilot_journeys.json").read_text())["journeys"]
    }
    data = json.loads((FIXTURES_DIR / "fault_injection_fixtures.json").read_text())
    assert data["schemaVersion"] == 1
    assert len(data["fixtures"]) == 10

    now_ts = data["evaluationNowTs"]
    app_fail = 0
    infra_inc = 0
    false_green = 0
    misclassified_infra = 0
    seen_pairs = set()

    for fx in data["fixtures"]:
        assert fx["journeyId"] in journeys
        assert fx["contractId"] in contracts
        assert fx["platform"] in {"macos", "android"}
        pair = (fx["journeyId"], fx["faultClass"])
        assert pair not in seen_pairs, f"Duplicate fault pair {pair}"
        seen_pairs.add(pair)

        actual = eval_with_python_oracle(
            fx["observation"],
            fx["assertionKind"],
            fx["expectedValue"],
            now_ts,
        )
        assert actual == fx["expectedVerdict"], f"{fx['id']}: expected {fx['expectedVerdict']}, got {actual}"
        if actual == "pass":
            false_green += 1
        if fx["faultClass"] == "app_bug" and actual == "fail":
            app_fail += 1
        if fx["faultClass"] == "infra_fault":
            if actual == "inconclusive":
                infra_inc += 1
            else:
                misclassified_infra += 1

    assert app_fail == 5
    assert infra_inc == 5
    assert false_green == 0
    assert misclassified_infra == 0
    assert len(seen_pairs) == 10
    assert cov_oracle.ref_partition_valid(10, 0, app_fail, infra_inc, 0, 0) == 1
    assert cov_oracle.ref_strict_parity_pass(10, 0, app_fail, infra_inc, 0, 0) == 0
