"""Schema validation tests for the 10 behavioral outcome contracts in guidelines/crosswalk.yaml."""
from __future__ import annotations

from copy import deepcopy

from conformance.guidelines import (
    ADMISSIBLE_ORACLE_SOURCES,
    FORBIDDEN_ORACLE_SOURCES,
    PLATFORMS,
    load_behavioral_contracts,
    load_crosswalk,
    validate_behavioral_contracts,
    validate_rule_registry,
)


def test_crosswalk_has_ten_valid_behavioral_contracts_alongside_nine_ui_patterns() -> None:
    crosswalk = load_crosswalk()
    assert len(crosswalk["patterns"]) == 9
    contracts = load_behavioral_contracts()
    assert len(contracts) == 10
    assert validate_behavioral_contracts(crosswalk) == []
    assert validate_rule_registry()["ok"] is True

    ids = {c["id"] for c in contracts}
    assert ids == {
        "selection-preservation",
        "back-navigation-restores-context",
        "draft-preservation",
        "destructive-action-cancellation",
        "undo-and-redo",
        "loading-failure-and-retry",
        "permission-denial-recovery",
        "keyboard-and-accessibility-focus-recovery",
        "resize-rotation-and-fold-continuity",
        "reopening-persisted-state",
    }

    for contract in contracts:
        assert contract["oracle_verification"] in ADMISSIBLE_ORACLE_SOURCES
        assert contract["oracle_verification"] not in FORBIDDEN_ORACLE_SOURCES
        assert set(contract["platforms"]) == set(PLATFORMS)
        assert len(contract["shared_invariants"]) >= 2
        for plat in PLATFORMS:
            cell = contract["platforms"][plat]
            assert cell["native_constructs"]
            assert cell["verification_probe"]
            assert cell["anti_patterns"]
            assert cell["notes"]


def test_behavioral_contract_key_journeys_and_invariants_present() -> None:
    contracts = {c["id"]: c for c in load_behavioral_contracts()}
    focus_text = " ".join(contracts["keyboard-and-accessibility-focus-recovery"]["shared_invariants"]).lower()
    assert "clipboard" in focus_text or "copy and paste" in focus_text
    assert "accessible name" in focus_text
    assert "focus" in focus_text

    resize_text = " ".join(contracts["resize-rotation-and-fold-continuity"]["shared_invariants"]).lower()
    assert "infinite-scroll" in resize_text
    assert "requested posture" in resize_text

    reopen_text = " ".join(contracts["reopening-persisted-state"]["shared_invariants"]).lower()
    assert "settings" in reopen_text
    assert "imported files" in reopen_text


def test_behavioral_contract_validator_rejects_inadmissible_oracle_and_missing_platform() -> None:
    base = load_crosswalk()

    bad_oracle = deepcopy(base)
    bad_oracle["behavioral_contracts"][0]["oracle_verification"] = "posture_lookup"
    errs = validate_behavioral_contracts(bad_oracle)
    assert any("posture_lookup" in e for e in errs)

    bad_dup = deepcopy(base)
    bad_dup["behavioral_contracts"][1]["id"] = bad_dup["behavioral_contracts"][0]["id"]
    errs = validate_behavioral_contracts(bad_dup)
    assert any("Duplicate behavioral contract id" in e for e in errs)

    bad_plat = deepcopy(base)
    del bad_plat["behavioral_contracts"][0]["platforms"]["android"]
    errs = validate_behavioral_contracts(bad_plat)
    assert any("all 7 platforms" in e for e in errs)
