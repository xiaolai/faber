"""Offline unit tests for scripts/bench_first_party.py and benchmark manifests."""

from __future__ import annotations

import importlib.util
import json
from pathlib import Path
import stat
import sys
import zipfile

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPT_PATH = REPO_ROOT / "scripts" / "bench_first_party.py"
MANIFEST_PATH = REPO_ROOT / "benchmarks" / "first-party" / "manifest.json"
SABOTAGES_PATH = REPO_ROOT / "benchmarks" / "first-party" / "sabotages.json"


def _load_bench():
    spec = importlib.util.spec_from_file_location("bench_first_party", SCRIPT_PATH)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules["bench_first_party"] = mod
    spec.loader.exec_module(mod)
    return mod


bench = _load_bench()


def test_manifest_and_sabotages_schema() -> None:
    manifest = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    sab_doc = json.loads(SABOTAGES_PATH.read_text(encoding="utf-8"))

    assert manifest.get("schemaVersion") == "1.0"
    apps = manifest.get("apps")
    assert isinstance(apps, list) and len(apps) >= 5

    app_ids = set()
    for app in apps:
        app_id = app["id"]
        assert app_id not in app_ids
        app_ids.add(app_id)
        assert app["sourceType"] in {"git", "archive"}
        assert isinstance(app["platforms"], list) and app["platforms"]
        for plat in app["platforms"]:
            assert plat in bench.SUPPORTED_PLATFORMS
        if app["sourceType"] == "git":
            commit = app["commit"]
            assert isinstance(commit, str) and len(commit) == 40
            int(commit, 16)
        else:
            sha = app["sha256"]
            assert isinstance(sha, str) and len(sha) == 64
            int(sha, 16)
        assert isinstance(app.get("subpaths", ["."]), list)
        assert isinstance(app.get("excludeGlobs", []), list)

    assert sab_doc.get("schemaVersion") == "1.0"
    sabotages = sab_doc.get("sabotages")
    assert isinstance(sabotages, list) and len(sabotages) >= 20

    seen_ids = set()
    per_platform = {}
    for sab in sabotages:
        sid = sab["id"]
        assert sid not in seen_ids
        seen_ids.add(sid)
        assert sab["app"] in app_ids
        assert sab["platform"] in {"macos", "ios", "linux", "windows", "android"}
        assert isinstance(sab["targetFile"], str) and sab["targetFile"]
        assert ".." not in Path(sab["targetFile"]).parts
        assert isinstance(sab["anchor"], str) and sab["anchor"]
        assert isinstance(sab["replacement"], str)
        assert isinstance(sab["expectedRules"], list) and sab["expectedRules"]
        per_platform[sab["platform"]] = per_platform.get(sab["platform"], 0) + 1

    for plat in ("macos", "linux", "windows", "android"):
        assert 5 <= per_platform.get(plat, 0) <= 7, f"{plat} count={per_platform.get(plat, 0)}"


def test_safe_extract_zip_rejects_traversal_and_absolute(tmp_path: Path) -> None:
    bad_zip = tmp_path / "traversal.zip"
    with zipfile.ZipFile(bad_zip, "w") as zf:
        zf.writestr("../escape.txt", "evil")
    with pytest.raises(ValueError, match="traversal"):
        bench.safe_extract_zip(bad_zip, tmp_path / "out1")

    abs_zip = tmp_path / "abs.zip"
    with zipfile.ZipFile(abs_zip, "w") as zf:
        zf.writestr("/etc/passwd", "evil")
    with pytest.raises(ValueError, match="absolute"):
        bench.safe_extract_zip(abs_zip, tmp_path / "out2")

    win_zip = tmp_path / "win.zip"
    with zipfile.ZipFile(win_zip, "w") as zf:
        zf.writestr("C:\\Windows\\System32\\evil.dll", "evil")
    with pytest.raises(ValueError, match="drive|rooted|absolute"):
        bench.safe_extract_zip(win_zip, tmp_path / "out3")

    backslash_zip = tmp_path / "backslash.zip"
    with zipfile.ZipFile(backslash_zip, "w") as zf:
        zf.writestr("sub\\..\\..\\escape.txt", "evil")
    with pytest.raises(ValueError, match="traversal"):
        bench.safe_extract_zip(backslash_zip, tmp_path / "out4")


def test_safe_extract_zip_rejects_symlinks_and_extracts_valid(tmp_path: Path) -> None:
    sym_zip = tmp_path / "symlink.zip"
    with zipfile.ZipFile(sym_zip, "w") as zf:
        info = zipfile.ZipInfo("link")
        info.create_system = 3  # Unix
        info.external_attr = (stat.S_IFLNK | 0o777) << 16
        zf.writestr(info, "/etc/hosts")
    with pytest.raises(ValueError, match="symlink"):
        bench.safe_extract_zip(sym_zip, tmp_path / "out_sym")

    ok_zip = tmp_path / "ok.zip"
    with zipfile.ZipFile(ok_zip, "w") as zf:
        zf.writestr("App/Sources/Main.swift", "struct Main {}\n")
        zf.writestr("__MACOSX/._junk", "ignored")
    out = tmp_path / "out_ok"
    bench.safe_extract_zip(ok_zip, out)
    assert (out / "App" / "Sources" / "Main.swift").read_text(encoding="utf-8") == "struct Main {}\n"
    assert not (out / "__MACOSX").exists()


def test_delta_kill_ignores_preexisting_findings() -> None:
    sab = {
        "id": "macos-bad-color",
        "platform": "macos",
        "app": "apple-food-truck",
        "targetFile": "App/View.swift",
        "description": "Hardcoded low-contrast color",
        "expectedRules": ["macos.color.semantic"],
    }
    preexisting = [
        {"ruleId": "macos.color.semantic", "line": 10, "snippet": "Color.red", "message": "Raw color", "severity": "error"},
    ]
    # Same finding shifted down by 2 lines must NOT count as killed!
    shifted_same = [
        {"ruleId": "macos.color.semantic", "line": 12, "snippet": "Color.red", "message": "Raw color", "severity": "error"},
    ]
    res_survived = bench.evaluate_sabotage_result(sab, preexisting, shifted_same)
    assert res_survived["killed"] is False
    assert res_survived["killedAnyNewFinding"] is False
    assert res_survived["newFindingCount"] == 0
    assert res_survived["blindSpot"] is True

    # Newly added unrelated rule counts as killedAnyNewFinding but NOT killed!
    with_other = [
        *shifted_same,
        {"ruleId": "SWIFT-ICON-BUTTON-HELP", "line": 20, "snippet": "Button {}", "message": "Missing help", "severity": "warning"},
    ]
    res_other = bench.evaluate_sabotage_result(sab, preexisting, with_other)
    assert res_other["killed"] is False
    assert res_other["killedAnyNewFinding"] is True
    assert res_other["newFindingCount"] == 1

    # Duplicate exact defect added a second time DOES count as killed (multiset diff).
    with_dup_expected = [
        *shifted_same,
        {"ruleId": "macos.color.semantic", "line": 30, "snippet": "Color.red", "message": "Raw color", "severity": "error"},
    ]
    res_killed = bench.evaluate_sabotage_result(sab, preexisting, with_dup_expected)
    assert res_killed["killed"] is True
    assert res_killed["killedAnyNewFinding"] is True
    assert res_killed["newFindingCount"] == 1
    assert res_killed["blindSpot"] is False


def test_precision_bucket_splitting() -> None:
    findings = [
        {"ruleId": "macos.layout.tokens", "severity": "error", "path": "A.swift", "line": 1, "snippet": "12", "message": "tok"},
        {"ruleId": "macos.color.semantic", "severity": "error", "path": "A.swift", "line": 2, "snippet": "#fff", "message": "col"},
        {"ruleId": "TOK-001", "severity": "error", "path": "A.swift", "line": 3, "snippet": "8", "message": "tok"},
        {"ruleId": "TOK-002", "severity": "error", "path": "A.swift", "line": 4, "snippet": "#000", "message": "col"},
        {"ruleId": "SWIFT-NESTED-BUTTON", "severity": "error", "path": "B.swift", "line": 5, "snippet": "Button", "message": "nest"},
        {"ruleId": "linux.tokens.named-colors", "severity": "error", "path": "style.css", "line": 6, "snippet": "red", "message": "named"},
        {"ruleId": "linux.dialog.adw-alert", "severity": "error", "path": "dlg.rs", "line": 7, "snippet": "MessageDialog", "message": "dlg"},
        {"ruleId": "SWIFT-ICON-BUTTON-HELP", "severity": "warning", "path": "C.swift", "line": 8, "snippet": "Button", "message": "help"},
    ]
    grouped = bench._group_precision_findings(findings)
    assert grouped["totalFindings"] == 8
    assert grouped["tokenRuleFindings"] == 4
    assert grouped["higCorrectnessFindings"] == 4
    buckets = {r["ruleId"]: r["bucket"] for r in grouped["byRule"]}
    assert buckets["macos.layout.tokens"] == "tokenRule"
    assert buckets["TOK-002"] == "tokenRule"
    assert buckets["linux.tokens.named-colors"] == "higCorrectness"
    assert buckets["SWIFT-NESTED-BUTTON"] == "higCorrectness"


def test_anchor_missing_and_ambiguous_fail_loudly() -> None:
    sab_missing = {"id": "m1", "anchor": "NOT_PRESENT", "replacement": "NEW"}
    with pytest.raises(ValueError, match="matched 0 times"):
        bench.apply_sabotage("struct Foo {}\n", sab_missing)

    sab_dup = {"id": "m2", "anchor": "Text(", "replacement": "Bad("}
    with pytest.raises(ValueError, match="matched 2 times"):
        bench.apply_sabotage('Text("a")\nText("b")\n', sab_dup)

    sab_ok = {"id": "m3", "anchor": 'Text("unique")', "replacement": 'Text("mutated")'}
    assert bench.apply_sabotage('Text("unique")\n', sab_ok) == 'Text("mutated")\n'


def test_offline_missing_cache_fails_loudly(tmp_path: Path) -> None:
    app = {
        "id": "demo-git",
        "sourceType": "git",
        "url": "https://example.invalid/repo.git",
        "commit": "0" * 40,
    }
    with pytest.raises(RuntimeError, match="Offline mode"):
        bench.fetch_app(app, tmp_path, offline=True)
