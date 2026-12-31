"""Offline unit tests for scripts/bench_first_party.py and benchmark manifests."""

from __future__ import annotations

import importlib.util
import json
from pathlib import Path
import stat
import subprocess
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


def test_delta_ignores_message_rewording_on_preexisting_rule() -> None:
    sab = {
        "id": "macos-sheet-missing-frame",
        "platform": "macos",
        "app": "apple-food-truck",
        "targetFile": "App/Account/AccountView.swift",
        "description": "Unsized sheet regression",
        "expectedRules": ["SWIFT-SHEET-FRAME"],
    }
    base = [
        {"ruleId": "SWIFT-SHEET-FRAME", "path": "App/Account/AccountView.swift", "line": 90, "snippet": ".sheet(SignUpView)", "message": "Sheet missing height", "severity": "error"},
    ]
    mutated = [
        {"ruleId": "SWIFT-SHEET-FRAME", "path": "App/Account/AccountView.swift", "line": 90, "snippet": ".sheet(SignUpView)", "message": "Sheet missing width and height", "severity": "error"},
    ]
    res = bench.evaluate_sabotage_result(sab, base, mutated)
    assert res["killed"] is False
    assert res["killedAnyNewFinding"] is False
    assert res["newFindingCount"] == 0
    assert res["blindSpot"] is True


def test_delta_reports_newly_added_duplicate_line_not_preexisting_line() -> None:
    sab = {
        "id": "macos-stacked-presentation",
        "platform": "macos",
        "app": "apple-food-truck",
        "targetFile": "App/Account/AccountView.swift",
        "description": "Duplicate unsized sheet added at L95",
        "expectedRules": ["SWIFT-SHEET-FRAME"],
    }
    base = [
        {"ruleId": "SWIFT-SHEET-FRAME", "path": "App/Account/AccountView.swift", "line": 90, "snippet": ".sheet(", "message": "Missing explicit frame", "severity": "error"},
    ]
    mutated = [
        {"ruleId": "SWIFT-SHEET-FRAME", "path": "App/Account/AccountView.swift", "line": 90, "snippet": ".sheet(", "message": "Missing explicit frame", "severity": "error"},
        {"ruleId": "SWIFT-SHEET-FRAME", "path": "App/Account/AccountView.swift", "line": 95, "snippet": ".sheet(", "message": "Missing explicit frame", "severity": "error"},
    ]
    res = bench.evaluate_sabotage_result(sab, base, mutated)
    assert res["killed"] is True
    assert res["newFindingCount"] == 1
    assert res["newFindings"][0]["line"] == 95


def test_markdown_escapes_html_tags_and_shows_gap_kind() -> None:
    report = {
        "generatedAt": "2026-12-31T00:00:00Z",
        "faberCommit": "0" * 12,
        "mode": "sabotage",
        "platformFilter": "windows",
        "precision": [],
        "sabotages": [
            {
                "id": "windows-listview-inside-scrollviewer",
                "platform": "windows",
                "app": "microsoft-winui-gallery",
                "targetFile": "WinUIGallery/Pages/HomePage.xaml",
                "category": "layout",
                "gapKind": "ruleGap",
                "description": "Nests <ListView /> inside <ScrollViewer>.",
                "expectedRules": ["windows.layout.nested-scroll"],
                "baselineCount": 0,
                "sabotagedCount": 0,
                "newFindingCount": 0,
                "newFindings": [],
                "killed": False,
                "killedAnyNewFinding": False,
                "blindSpot": True,
            }
        ],
        "sabotageSummary": {
            "total": 1,
            "killed": 0,
            "killedAnyNew": 0,
            "killRate": 0.0,
            "byPlatform": [{"platform": "windows", "killed": 0, "killedAnyNew": 0, "total": 1, "killRate": 0.0}],
            "blindSpots": [
                {
                    "id": "windows-listview-inside-scrollviewer",
                    "platform": "windows",
                    "category": "layout",
                    "gapKind": "ruleGap",
                    "description": "Nests <ListView /> inside <ScrollViewer>.",
                    "expectedRules": ["windows.layout.nested-scroll"],
                    "targetFile": "WinUIGallery/Pages/HomePage.xaml",
                }
            ],
        },
    }
    md = bench.render_markdown(report)
    assert "`ruleGap`" in md
    assert "&lt;ListView /&gt;" in md
    assert "&lt;ScrollViewer&gt;" in md
    assert "<ListView />" not in md


def test_missing_pillow_is_infra_not_asset_failure(tmp_path: Path) -> None:
    infra_report = {
        "status": "INFRA",
        "exitCode": 3,
        "failureCount": 1,
        "checks": [
            {"id": "ASSETS-PILLOW", "platform": "all", "status": "FAIL", "path": str(tmp_path), "detail": "Pillow is not installed."}
        ],
    }
    summary = bench._summarize_asset_report(infra_report, tmp_path)
    assert summary["status"] == "INFRA"
    assert summary["assetsFound"] is False
    assert summary["failCount"] == 0
    assert summary["failChecks"] == []
    assert "Pillow" in summary["error"]


def test_empty_sabotage_summary_has_null_kill_rate() -> None:
    summary = bench._summarize_sabotages([])
    assert summary["total"] == 0
    assert summary["killRate"] is None


def test_fresh_git_clone_checks_out_when_head_matches_pin_and_rejects_dirty(tmp_path: Path) -> None:
    origin = tmp_path / "origin"
    origin.mkdir()
    subprocess.run(["git", "init", str(origin)], check=True, capture_output=True)
    subprocess.run(["git", "-C", str(origin), "config", "user.email", "bench@example.invalid"], check=True)
    subprocess.run(["git", "-C", str(origin), "config", "user.name", "Bench"], check=True)
    (origin / "Main.swift").write_text("struct Main {}\n", encoding="utf-8")
    subprocess.run(["git", "-C", str(origin), "add", "Main.swift"], check=True)
    subprocess.run(["git", "-C", str(origin), "commit", "-m", "init"], check=True, capture_output=True)
    commit = subprocess.run(["git", "-C", str(origin), "rev-parse", "HEAD"], check=True, capture_output=True, text=True).stdout.strip()

    app = {
        "id": "local-git",
        "sourceType": "git",
        "url": origin.as_uri(),
        "commit": commit,
    }
    cache = tmp_path / "cache"
    repo_dir = bench.fetch_app(app, cache, offline=False)
    assert (repo_dir / "Main.swift").is_file()

    # Dirty tracked modification must fail loudly even if HEAD still matches commit.
    (repo_dir / "Main.swift").write_text("struct Tampered {}\n", encoding="utf-8")
    with pytest.raises(RuntimeError, match="dirty"):
        bench.fetch_app(app, cache, offline=True)


def test_git_checkout_refuses_dirty_repo_at_other_rev_and_rejects_ignored_files(tmp_path: Path) -> None:
    origin = tmp_path / "origin"
    origin.mkdir()
    subprocess.run(["git", "init", str(origin)], check=True, capture_output=True)
    subprocess.run(["git", "-C", str(origin), "config", "user.email", "bench@example.invalid"], check=True)
    subprocess.run(["git", "-C", str(origin), "config", "user.name", "Bench"], check=True)
    (origin / ".gitignore").write_text("generated/\n", encoding="utf-8")
    (origin / "Main.swift").write_text("struct V1 {}\n", encoding="utf-8")
    subprocess.run(["git", "-C", str(origin), "add", ".gitignore", "Main.swift"], check=True)
    subprocess.run(["git", "-C", str(origin), "commit", "-m", "v1"], check=True, capture_output=True)
    c1 = subprocess.run(["git", "-C", str(origin), "rev-parse", "HEAD"], check=True, capture_output=True, text=True).stdout.strip()
    (origin / "Main.swift").write_text("struct V2 {}\n", encoding="utf-8")
    subprocess.run(["git", "-C", str(origin), "add", "Main.swift"], check=True)
    subprocess.run(["git", "-C", str(origin), "commit", "-m", "v2"], check=True, capture_output=True)
    c2 = subprocess.run(["git", "-C", str(origin), "rev-parse", "HEAD"], check=True, capture_output=True, text=True).stdout.strip()

    cache = tmp_path / "cache"
    app_v1 = {"id": "local-git", "sourceType": "git", "url": origin.as_uri(), "commit": c1}
    app_v2 = {"id": "local-git", "sourceType": "git", "url": origin.as_uri(), "commit": c2}
    repo_dir = bench.fetch_app(app_v1, cache, offline=False)

    # Ignored file dropped under generated/ must fail cache validation.
    gen_dir = repo_dir / "generated"
    gen_dir.mkdir()
    (gen_dir / "Injected.swift").write_text("struct Injected {}\n", encoding="utf-8")
    with pytest.raises(RuntimeError, match="dirty"):
        bench.fetch_app(app_v1, cache, offline=True)
    (gen_dir / "Injected.swift").unlink()
    gen_dir.rmdir()

    # Uncommitted edit at c1 must NEVER be overwritten when fetching c2 online.
    (repo_dir / "Main.swift").write_text("struct LocalEdit {}\n", encoding="utf-8")
    with pytest.raises(RuntimeError, match="dirty"):
        bench.fetch_app(app_v2, cache, offline=False)
    assert (repo_dir / "Main.swift").read_text(encoding="utf-8") == "struct LocalEdit {}\n"


def test_tampered_archive_cache_fails_offline_and_heals_online(tmp_path: Path) -> None:
    zip_path = tmp_path / "cache" / "archives" / "local-zip.zip"
    zip_path.parent.mkdir(parents=True)
    with zipfile.ZipFile(zip_path, "w") as zf:
        zf.writestr("App/Main.swift", "struct Clean {}\n")
    digest = bench.sha256_file(zip_path)
    app = {
        "id": "local-zip",
        "sourceType": "archive",
        "url": "https://example.invalid/unused.zip",
        "sha256": digest,
    }
    extracted = bench.fetch_app(app, tmp_path / "cache", offline=True)
    assert (extracted / "App" / "Main.swift").read_text(encoding="utf-8") == "struct Clean {}\n"

    # Tampering with extracted file fails offline.
    (extracted / "App" / "Main.swift").write_text("struct Dirty {}\n", encoding="utf-8")
    with pytest.raises(RuntimeError, match="integrity check"):
        bench.fetch_app(app, tmp_path / "cache", offline=True)

    # Re-running online (from SHA-verified cached zip) restores clean content.
    healed = bench.fetch_app(app, tmp_path / "cache", offline=False)
    assert (healed / "App" / "Main.swift").read_text(encoding="utf-8") == "struct Clean {}\n"


def test_precision_bucket_marks_unadjudicated_status() -> None:
    grouped = bench._group_precision_findings(
        [{"ruleId": "linux.tokens.named-colors", "severity": "error", "path": "a.css", "line": 1, "snippet": "rgb()", "message": "raw"}]
    )
    assert grouped["adjudicationStatus"] == "unadjudicated-candidate-fp"
    assert grouped["higCorrectnessFindings"] == 1


def test_precision_bucket_splits_linux_named_colors_info_vs_error() -> None:
    grouped = bench._group_precision_findings(
        [
            {"ruleId": "linux.tokens.named-colors", "severity": "error", "path": "style.css", "line": 61, "snippet": "rgba(0, 0, 0, 200)", "message": "invalid alpha"},
            {"ruleId": "linux.tokens.named-colors", "severity": "info", "path": "edit.css", "line": 2, "snippet": "rgba(25, 25, 25, 0.8)", "message": "overlay"},
            {"ruleId": "linux.tokens.named-colors", "severity": "info", "path": "style.css", "line": 86, "snippet": "#858585", "message": "bg"},
        ]
    )
    assert grouped["totalFindings"] == 3
    assert grouped["blockingFindings"] == 1
    assert grouped["infoFindings"] == 2
    assert grouped["higCorrectnessFindings"] == 1
    assert grouped["tokenRuleFindings"] == 2
    by_key = {(r["ruleId"], r["bucket"]): r for r in grouped["byRule"]}
    assert by_key[("linux.tokens.named-colors", "higCorrectness")]["count"] == 1
    assert by_key[("linux.tokens.named-colors", "higCorrectness")]["severity"] == "error"
    assert by_key[("linux.tokens.named-colors", "tokenRule")]["count"] == 2
    assert by_key[("linux.tokens.named-colors", "tokenRule")]["severity"] == "info"

