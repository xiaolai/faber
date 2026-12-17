"""Offline Stage B regression proof. Source excerpts and generated geometry have separate labels."""

from __future__ import annotations

import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

import pytest
from PIL import Image

from conformance.audit import run_unified_audit
from conformance.guidelines import (
    PLATFORMS, load_crosswalk, load_platform_citations, load_platform_patterns,
    load_platform_rules, validate_rule_registry,
)

ROOT = Path(__file__).resolve().parents[2]
CORPUS = ROOT / "conformance/testdata/wave4/corpus.json"
CASES = json.loads(CORPUS.read_bytes())["cases"]
SCRIPT = ROOT / "conformance/audit.py"


def cli(*args, expected=0):
    result = subprocess.run([sys.executable, str(SCRIPT), *map(str, args), "--json"],
                            text=True, capture_output=True, check=False)
    assert result.returncode == expected, result.stdout + result.stderr
    receipt = json.loads(result.stdout)
    assert receipt["exitCode"] == expected
    return receipt


def source(case, version):
    excerpt = case["excerpt"].strip()
    old, new = case["replace"]
    assert excerpt.count(old) == 1 and old != new
    if version != case["original"]:
        excerpt = excerpt.replace(old, new)
    return case["prefix"] + excerpt + case["suffix"] + "\n"


def observation(platform, size, *, snapshot="settings"):
    box = {"x": 8, "y": 8, "width": size, "height": size}
    return {
        "platform": platform, "settle": "stable", "consistency": "instrumented", "snapshot": snapshot,
        "viewport": {"x": 0, "y": 0, "width": 300, "height": 180},
        "nodes": [{"ref": "@e1", "name": "Save", "role": "button", "interactive": True,
                   "bounds": box, "hit": box, "fgColor": "#141414", "bgColor": "#FFFFFF"}],
    }


def test_release_binds_exact_corpus_and_complete_7_by_9_crosswalk():
    lock = json.loads((ROOT / "guidelines/pins.lock.json").read_bytes())
    assert hashlib.sha256(CORPUS.read_bytes()).hexdigest() == lock["corpusSHA256"]
    assert sorted(case["platform"] for case in CASES) == sorted(PLATFORMS)
    registry = validate_rule_registry()
    assert registry["ok"], registry["errors"]
    crosswalk = load_crosswalk()
    assert sorted(crosswalk["platforms"]) == sorted(PLATFORMS)
    assert len(crosswalk["patterns"]) == len({row["id"] for row in crosswalk["patterns"]}) == 9
    for platform in PLATFORMS:
        pack = ROOT / "guidelines" / platform
        assert (pack / "digest.md").stat().st_size > 0
        assert lock["platforms"][platform]["rulesSHA256"] == hashlib.sha256((pack / "rules.yaml").read_bytes()).hexdigest()
        rules = load_platform_rules(platform)
        patterns = load_platform_patterns(platform)
        citations = load_platform_citations(platform)
        assert {r["tier"] for r in rules} == {"static", "runtime", "rubric"}
        for rule in rules:
            assert all(rule.get(k) for k in ("severity", "confidence", "applies_when", "skip_when", "native_fix"))
            assert (rule["tier"] == "rubric") == (rule["confidence"] == "advisory")
            assert citations[rule["official_citation"]]["url"].startswith("https://")
        ids = {r["id"] for r in rules}
        assert len(patterns) == 9 and {p["id"] for p in patterns} == {p["id"] for p in crosswalk["patterns"]}
        for pattern in patterns:
            assert pattern["recommended_elements"] and pattern["anti_patterns"]
            assert pattern["rule_ids"] and set(pattern["rule_ids"]) <= ids
        for row in crosswalk["patterns"]:
            assert set(row["platforms"]) == set(PLATFORMS)
            cell = row["platforms"][platform]
            assert cell["native_constructs"] and cell["anti_patterns"] and cell["notes"]
            assert cell["key_rules"] and set(cell["key_rules"]) <= ids


@pytest.mark.parametrize("case", CASES, ids=lambda c: c["platform"])
def test_seven_pinned_repo_pairs_exact_findings_and_zero_repaired_false_positives(tmp_path, case):
    assert re.fullmatch("[0-9a-f]{40}", case["commit"])
    assert re.fullmatch("[0-9a-f]{64}", case["fileSHA256"])
    assert hashlib.sha256(case["excerpt"].encode()).hexdigest() == case["excerptSHA256"]
    assert len(case["excerpt"].splitlines()) == case["lines"][1] - case["lines"][0] + 1
    platform = case["platform"]
    path = tmp_path / Path(case["path"]).name
    for version, exit_code in (("bad", 1), ("repaired", 0)):
        path.write_text(source(case, version), encoding="utf-8")
        receipt = cli("--strict", "--static", "--platform", platform, "--target", path, expected=exit_code)
        assert receipt == run_unified_audit(target_path=path, platform=platform, strict=True)
        assert receipt["summary"]["filesScanned"] == 1
        assert not receipt["suppressed"]
        assert [item["ruleId"] for item in receipt["findings"]] == ([case["expected"]] if exit_code else [])
        assert all(item["confidence"] == "measured" and item["officialCitation"] and item["nativeFix"]
                   for item in receipt["findings"])


@pytest.mark.parametrize("platform", PLATFORMS)
def test_seven_measured_pairs_and_nonblocking_region_review(platform):
    for size, code in ((16, 1), (52, 0)):
        payload = observation(platform, size)
        receipt = run_unified_audit(platform=platform, live=True, static=False, inspect_payload=payload)
        assert receipt["exitCode"] == code
        assert receipt["summary"]["elementsInspected"] == receipt["contrast"]["checkedColorPairs"] == 1
        assert [f["ruleId"] for f in receipt["findings"]] == ([f"{platform}.target.hit-area"] if code else [])
        review = run_unified_audit(platform=platform, rubric=True, static=False, strict=True, inspect_payload=payload)
        assert review["exitCode"] == 0 and review["summary"]["measuredCount"] == 0
        assert len(review["rubric"]["checklist"]) == 9
        assert review["rubric"]["screens"][0]["bounds"] == payload["nodes"][0]["bounds"]
        assert review["findings"] and all(f["confidence"] == "advisory" and '"button"' in f["message"]
                                          and f["officialCitation"] for f in review["findings"])


def test_rubric_only_is_bounded_to_twelve_actual_screens_and_does_not_imply_live(tmp_path):
    image = tmp_path / "frame.png"
    Image.new("RGB", (128, 64), "white").save(image)
    cells = [{"id": "missing", "image": "missing.png"}, {"id": "escaped", "image": "../frame.png"},
             {"id": "unstable", "image": "frame.png", "settle": "timeout"}]
    cells += [{"id": f"cell-{index}", "image": "frame.png"} for index in range(15)]
    (tmp_path / "capture-manifest.json").write_text(json.dumps({"platform": "linux", "cells": cells}))
    receipt = cli("--platform", "linux", "--bundle", tmp_path, "--strict", "--rubric")
    assert receipt["modes"] == {"live": False, "static": False, "rubric": True}
    shelf = receipt["rubric"]
    assert shelf["truncated"] and len(shelf["screens"]) == 12
    assert [s["id"] for s in shelf["screens"]] == [f"cell-{n}" for n in range(12)]
    assert all(s["sha256"] == hashlib.sha256(image.read_bytes()).hexdigest() for s in shelf["screens"])
    assert all('"frame" [0,0,128,64] px' in f["snippet"] for f in receipt["findings"])
    assert receipt["summary"]["advisoryCount"] == len(shelf["criteria"]) * 12
    assert cli("--rubric", "--platform", "linux", "--inspect-json", tmp_path / "absent")["rubric"]["screens"] == []
    assert cli("--rubric", "--live", "--platform", "linux", "--bundle", tmp_path, expected=3)["reason"]


def test_explicit_live_failure_survives_rubric_and_strict_baseline_ratchets_by_cell(tmp_path):
    path = tmp_path / "inspect.json"
    path.write_text(json.dumps(observation("android", 16)))
    args = ("--platform", "android", "--strict", "--inspect-json", path)
    review = cli(*args, "--rubric")
    assert review["summary"]["advisoryCount"] > 0
    failing = cli(*args, "--live", "--rubric", expected=1)
    assert failing["summary"]["measuredCount"] == 1
    baseline = tmp_path / "baseline.json"
    baseline.write_text(json.dumps(failing))
    repeated = cli(*args, "--live", "--baseline", baseline)
    assert repeated["baseline"]["suppressedCount"] == 1
    assert repeated["baseline"]["resolvedCount"] == 0
    path.write_text(json.dumps(observation("android", 16, snapshot="other")))
    assert cli(*args, "--live", "--baseline", baseline, expected=1)["baseline"]["newFindingsCount"] == 1
    path.write_text(json.dumps(observation("android", 52)))
    assert cli(*args, "--live", "--baseline", baseline)["baseline"]["resolvedCount"] == 1


def test_canonical_inline_allow_apple_scope_and_harmony_legacy_spelling(tmp_path):
    file = tmp_path / "Account.swift"
    file.write_text("List { Text(title) }.listStyle(.insetGrouped)\n")
    assert run_unified_audit(target_path=file, platform="ios")["findings"] == []
    assert run_unified_audit(target_path=file, platform="macos")["findings"][0]["ruleId"] == "macos.glass.native"
    file.write_text("// faber-allow: macos.layout.tokens Deliberate drawing inset\nText(title).padding(9)\n")
    receipt = run_unified_audit(target_path=file, platform="macos")
    assert not receipt["findings"] and receipt["suppressed"][0]["reason"] == "Deliberate drawing inset"
    harmony = tmp_path / "Profile.ets"
    harmony.write_text("Text(title).height(15)")
    alias = run_unified_audit(target_path=tmp_path, platform="harmonyos")
    assert alias == run_unified_audit(target_path=tmp_path, platform="harmony")
    assert alias["summary"]["filesScanned"] == 1
    assert alias["findings"][0]["ruleId"] == "harmony.layout.tokens"


def test_bundle_uses_requested_platform_and_rejects_foreign_or_worsened_evidence(tmp_path):
    manifest = tmp_path / "capture-manifest.json"
    opts = dict(platform="ios", static=False, bundle_dir=tmp_path)
    def write(size, declared=None):
        payload = observation("ios", size)
        if declared is None:
            payload.pop("platform")
        else:
            payload["platform"] = declared
        manifest.write_text(json.dumps({"cells": [{"id": "account", "geometry": payload}]}))

    write(36)
    original = run_unified_audit(**opts, live=True)
    assert [item["ruleId"] for item in original["findings"]] == ["ios.target.hit-area"]
    baseline = tmp_path / "budget.json"
    baseline.write_text(json.dumps(original))
    assert run_unified_audit(**opts, live=True, baseline_path=baseline)["exitCode"] == 0
    write(10)
    assert run_unified_audit(**opts, live=True, baseline_path=baseline)["exitCode"] == 1
    review = run_unified_audit(**opts, rubric=True)
    assert review["rubric"]["screens"][0]["bounds"]["height"] == 10
    write(36, "macos")
    assert run_unified_audit(**opts, live=True)["exitCode"] == 3
    skipped = run_unified_audit(**opts, rubric=True)
    assert skipped["exitCode"] == 0 and not skipped["rubric"]["screens"] and not skipped["findings"]


def test_multi_control_review_cites_viewport_instead_of_an_arbitrary_child():
    data = observation("linux", 52)
    data["nodes"].append({"ref": "@e2", "role": "label", "name": "Draft",
                          "bounds": {"x": 100, "y": 8, "width": 40, "height": 24}})
    receipt = run_unified_audit(platform="linux", static=False, rubric=True, inspect_payload=data)
    assert receipt["rubric"]["screens"][0]["bounds"] == data["viewport"]
    assert all('"viewport"' in row["message"] and not row["elementId"] for row in receipt["findings"])


def test_pinned_runtime_confidence_and_severity_cannot_be_promoted(tmp_path):
    from conformance.guidelines import get_rule_metadata_map
    key = "ios.target.hit-area"
    original = get_rule_metadata_map("ios")[key]
    data = observation("ios", 16)
    data["nodes"][0]["fgColor"] = "#FEFEFE"
    policy = {"metadata": {key: dict(original, confidence="inferred")}, "excluded": []}
    opts = dict(platform="ios", static=False, live=True, inspect_payload=data, project_rules=policy)
    hidden = run_unified_audit(**opts)
    assert hidden["exitCode"] == 0 and hidden["findings"] == []
    assert hidden["contrast"]["contrastStatus"] == "UNMEASURED"
    revealed = run_unified_audit(**opts, include_inferred=True)
    assert revealed["exitCode"] == 0 and revealed["summary"]["inferredCount"] == 1
    policy["metadata"][key] = dict(original, severity="warning")
    assert run_unified_audit(**opts, strict=False)["exitCode"] == 0
    assert run_unified_audit(**opts, strict=True)["exitCode"] == 1
    invalid = tmp_path / "baseline.json"
    invalid.write_text("{")
    broken = run_unified_audit(**opts, baseline_path=invalid)
    assert broken["exitCode"] == 3 and broken["reason"] == "INVALID_BASELINE"
    assert run_unified_audit(rubric=True, target_path=tmp_path, baseline_path=invalid)["exitCode"] == 0
