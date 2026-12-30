"""Wave 3 tests: surface coverage, SHA-bound evidence freshness, and decoupled critique."""

from __future__ import annotations

import json
import subprocess
from pathlib import Path

import pytest

from conformance.audit import main as audit_main, run_unified_audit
from conformance.critique import (
    MAX_PANELS_PER_SHEET,
    build_analyze_packet,
    chunk_som_panels,
    run_critique,
    validate_cross_family,
)
from conformance.evidence_freshness import check_evidence_freshness
from conformance.surface_coverage import scan_surface_coverage


def _git(cwd: Path, *args: str) -> str:
    proc = subprocess.run(
        ["git", "-C", str(cwd), *args],
        capture_output=True,
        text=True,
        check=True,
    )
    return proc.stdout.strip()


def _init_git_repo(repo: Path) -> str:
    _git(repo, "init")
    _git(repo, "config", "user.email", "test@example.invalid")
    _git(repo, "config", "user.name", "Test")
    _git(repo, "add", ".")
    _git(repo, "commit", "-m", "initial")
    return _git(repo, "rev-parse", "HEAD")


def test_surface_coverage_swift_ignores_comments_strings_and_excludes(tmp_path: Path) -> None:
    (tmp_path / "faber.yaml").write_text(
        "\n".join([
            "version: 1",
            "exclude: [\"Vendor\"]",
            "routes:",
            "  home:",
            "    title: Home",
            "    macos:",
            "      fixtures:",
            "        empty: {}",
            "        populated: {}",
            "matrix:",
            "  home-empty:",
            "    target: macos",
            "    route: home",
            "    fixture: empty",
        ]) + "\n",
        encoding="utf-8",
    )
    src = tmp_path / "Sources" / "Demo"
    src.mkdir(parents=True)
    (src / "MainView.swift").write_text(
        """
        import SwiftUI
        struct MainView: View {
            @State private var showExport = false
            @State private var showFilter = false
            @State private var sel: String?
            var body: some View {
                // .sheet(isPresented: $fakeComment) { FakeCommentSheet() }
                /* .popover(isPresented: $fakeBlock) { FakeBlockPopover() } */
                let doc = ".sheet(isPresented: $fakeString) { FakeStringSheet() }"
                let _ = doc
                NavigationSplitView {
                    List(selection: $sel) { Text("Row") }
                } detail: {
                    Text("Detail")
                }
                .sheet(isPresented: $showExport) { ExportSheet() }
                .popover(isPresented: $showFilter) { FilterPopover() }
            }
        }
        struct DemoApp: App {
            var body: some Scene {
                Settings {
                    Tab("General", systemImage: "gear") { Text("General") }
                    Tab("Sync", systemImage: "arrow.triangle.2.circlepath") { Text("Sync") }
                }
            }
        }
        """,
        encoding="utf-8",
    )
    vendor = tmp_path / "Vendor"
    vendor.mkdir()
    (vendor / "Ignored.swift").write_text(
        "struct IgnoredView: View { var body: some View { Text(\"x\").sheet(isPresented: .constant(false)) { HiddenSheet() } } }\n",
        encoding="utf-8",
    )

    # Workspace alias only applies to canonical ContentView, NOT arbitrary split views like HealthDoctorSheetView.
    (src / "HealthDoctorSheetView.swift").write_text(
        "import SwiftUI\nstruct HealthDoctorSheetView: View { var body: some View { NavigationSplitView { Text(\"A\") } detail: { Text(\"B\") } } }\n",
        encoding="utf-8",
    )
    cov = scan_surface_coverage(tmp_path, platform="macos")
    assert cov["sheetCount"] == 1
    assert cov["popoverCount"] == 1
    assert cov["settingsCount"] == 2
    assert cov["declaredSurfaces"] == 7
    assert cov["coveredSurfaces"] == 0
    assert cov["status"] == "UNCOVERED"
    assert "split:healthdoctorsheetview" in cov["missingSurfaces"]
    assert "sheet:exportsheet" in cov["missingSurfaces"]
    assert "popover:filterpopover" in cov["missingSurfaces"]
    assert "settings:general" in cov["missingSurfaces"]
    assert "settings:sync" in cov["missingSurfaces"]
    assert all("hidden" not in s for s in cov["missingSurfaces"])

    # Matching camelCase SwiftUI sheet (ExportSheet) to route `export` with empty+populated fixtures,
    # and generic `settings` route must NOT cover distinct tabs `general`/`sync` (finding #5)!
    (tmp_path / "faber.yaml").write_text(
        "\n".join([
            "version: 1",
            "routes:",
            "  export:",
            "    title: Export",
            "    macos:",
            "      fixtures:",
            "        empty: {}",
            "        populated: {}",
            "  settings:",
            "    title: Settings",
            "    macos:",
            "      fixtures:",
            "        populated: {}",
            "  mainview:",
            "    title: MainView",
            "    macos:",
            "      fixtures:",
            "        empty: {}",
            "        populated: {}",
        ]) + "\n",
        encoding="utf-8",
    )
    matched = scan_surface_coverage(tmp_path, platform="macos")
    assert "sheet:exportsheet" not in matched["missingSurfaces"]
    assert "sheet:exportsheet" not in matched["missingEmptyStates"]
    assert "settings:general" in matched["missingSurfaces"]
    assert "settings:sync" in matched["missingSurfaces"]

    # Android/Linux/Windows/Harmony platform audit must NOT scan Swift or web files (finding #6).
    android_cov = scan_surface_coverage(tmp_path, platform="android")
    assert android_cov["declaredSurfaces"] == 0
    assert android_cov["status"] == "FULL"


def test_surface_coverage_dotted_bindings_1hop_settings_and_platform_filtering(tmp_path: Path) -> None:
    (tmp_path / "faber.yaml").write_text(
        "\n".join([
            "version: 1",
            "targets:",
            "  macos: { platform: macos }",
            "  web: { platform: web }",
            "routes:",
            "  settings-general:",
            "    title: General Settings",
            "    web:",
            "      fixtures: { empty: {}, populated: {} }",
            "matrix:",
            "  web-gen:",
            "    target: web",
            "    route: settings-general",
            "    fixture: empty",
        ]) + "\n",
        encoding="utf-8",
    )
    src = tmp_path / "Sources" / "Demo"
    src.mkdir(parents=True)
    (src / "App.swift").write_text(
        """
        import SwiftUI
        struct DemoApp: App {
            @StateObject private var model = AppModel()
            var body: some Scene {
                WindowGroup {
                    Text("Root")
                        .sheet(isPresented: $model.showPatchSheet) { SharedSheet() }
                        .sheet(isPresented: $model.showScarSheet) { SharedSheet() }
                }
                Settings {
                    FaberSettingsView()
                }
            }
        }
        """,
        encoding="utf-8",
    )
    (src / "FaberSettingsView.swift").write_text(
        """
        import SwiftUI
        struct FaberSettingsView: View {
            var body: some View {
                TabView {
                    Text("A").tabItem { Label("General", systemImage: "gear") }
                    Text("B").tabItem { Label("Updates", systemImage: "arrow.down") }
                }
            }
        }
        """,
        encoding="utf-8",
    )

    cov = scan_surface_coverage(tmp_path, platform="macos")
    # Dotted bindings stay distinct (finding #4).
    assert cov["sheetCount"] == 2
    assert "sheet:model.showpatchsheet" in cov["missingSurfaces"]
    assert "sheet:model.showscarsheet" in cov["missingSurfaces"]
    # 1-hop Settings root discovers both tabs (finding #5), and web route doesn't cover macos (finding #6).
    assert cov["settingsCount"] == 2
    assert "settings:general" in cov["missingSurfaces"]
    assert "settings:updates" in cov["missingSurfaces"]
    assert cov["coveredSurfaces"] == 0


def test_surface_coverage_enum_dispatched_item_sheet(tmp_path: Path) -> None:
    src = tmp_path / "Sources" / "Demo"
    src.mkdir(parents=True)
    (src / "ReviewView.swift").write_text(
        """
        import SwiftUI
        struct ReviewView: View {
            @StateObject private var model = ReviewModel()
            var body: some View {
                Text("Root")
                    .sheet(item: $model.activeSheet) { sheet in
                        Group {
                            switch sheet {
                            case .patchPreview:
                                PatchPreviewSheet()
                            case .scarPromotion:
                                ScarPromotionSheet()
                            }
                        }
                    }
            }
        }
        """,
        encoding="utf-8",
    )

    # 1. Both enum cases discovered separately without collapsing onto model.activesheet.
    uncovered = scan_surface_coverage(tmp_path, platform="macos")
    assert uncovered["sheetCount"] == 2
    assert uncovered["missingSurfaces"] == ["sheet:patchpreview", "sheet:scarpromotion"]
    assert uncovered["status"] == "UNCOVERED"

    # 2. Partial faber.yaml covering only patch-preview-sheet reports scar-promotion missing.
    (tmp_path / "faber.yaml").write_text(
        "\n".join([
            "version: 1",
            "routes:",
            "  patch-preview-sheet:",
            "    title: Patch Preview",
            "    macos:",
            "      fixtures:",
            "        empty: {}",
            "        populated: {}",
        ]) + "\n",
        encoding="utf-8",
    )
    partial = scan_surface_coverage(tmp_path, platform="macos")
    assert partial["sheetCount"] == 2
    assert partial["status"] == "PARTIAL"
    assert partial["missingSurfaces"] == ["sheet:scarpromotion"]

    # 3. Complete faber.yaml covering both enum routes with empty + populated yields FULL.
    (tmp_path / "faber.yaml").write_text(
        "\n".join([
            "version: 1",
            "routes:",
            "  patch-preview-sheet:",
            "    title: Patch Preview",
            "    macos:",
            "      fixtures:",
            "        empty: {}",
            "        populated: {}",
            "  scar-promotion-sheet:",
            "    title: Scar Promotion",
            "    macos:",
            "      fixtures:",
            "        empty: {}",
            "        populated: {}",
        ]) + "\n",
        encoding="utf-8",
    )
    full = scan_surface_coverage(tmp_path, platform="macos")
    assert full["sheetCount"] == 2
    assert full["status"] == "FULL"
    assert full["missingSurfaces"] == []
    assert full["missingEmptyStates"] == []


def test_surface_coverage_web_and_require_full_audit_warning(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    (tmp_path / "faber.yaml").write_text(
        "\n".join([
            "version: 1",
            "routes:",
            "  export-dialog:",
            "    title: Export Dialog",
            "    web:",
            "      fixtures:",
            "        populated: {}",
            "matrix:",
            "  web-export:",
            "    target: web",
            "    route: export-dialog",
            "    fixture: populated",
        ]) + "\n",
        encoding="utf-8",
    )
    web = tmp_path / "web"
    web.mkdir()
    (web / "index.html").write_text(
        """
        <!doctype html>
        <!-- <dialog id="commented-dialog"></dialog> -->
        <dialog id="export-dialog"></dialog>
        <div role="alertdialog" id="confirm-delete"></div>
        <div popover="auto" id="quick-info"></div>
        <script>
          const fake = '<dialog id="script-string"></dialog>';
          const fake2 = 'role="dialog" popover="manual"';
        </script>
        """,
        encoding="utf-8",
    )
    (web / "panel.tsx").write_text(
        """
        export function Panel() {
          // <dialog id="tsx-comment" />
          const msg = "<dialog id='tsx-string'>";
          return <div className="modal-drawer" id="history-drawer">{msg}</div>;
        }
        """,
        encoding="utf-8",
    )

    cov = scan_surface_coverage(tmp_path, platform="web")
    assert cov["popoverCount"] == 1
    assert cov["coveredSurfaces"] == 1
    assert cov["status"] == "PARTIAL"
    assert "dialog:export-dialog" in cov["missingEmptyStates"]
    assert "dialog:confirm-delete" in cov["missingSurfaces"]
    assert "popover:quick-info" in cov["missingSurfaces"]
    assert "drawer:history-drawer" in cov["missingSurfaces"]
    assert all("fake" not in s and "commented" not in s and "script-string" not in s and "tsx-" not in s for s in cov["missingSurfaces"])

    receipt = run_unified_audit(target_path=tmp_path, platform="web", static=True, live=False, require_full=True)
    assert receipt["exitCode"] == 1
    assert receipt["surfaceCoverage"]["status"] == "PARTIAL"
    assert any(f["ruleId"] == "AUD-SURFACE-COVERAGE" and f["severity"] == "error" for f in receipt["findings"])

    rc = audit_main(["--static", "--platform", "web", "--target", str(tmp_path)])
    out = capsys.readouterr().out
    assert rc == 0
    assert "WARNING: AUD-SURFACE-COVERAGE" in out


def test_evidence_freshness_ui_diff_vs_doc_only_and_matching_sha(tmp_path: Path) -> None:
    repo = tmp_path / "app"
    (repo / "Sources").mkdir(parents=True)
    (repo / "docs").mkdir(parents=True)
    (repo / "contracts" / "proofs").mkdir(parents=True)
    (repo / "Sources" / "AppView.swift").write_text("struct AppView {}\n", encoding="utf-8")
    (repo / "docs" / "notes.md").write_text("v1\n", encoding="utf-8")
    base_sha = _init_git_repo(repo)

    proof = repo / "contracts" / "proofs" / "matrix.json"
    proof.write_text(json.dumps({"visualEvidenceSha": base_sha}), encoding="utf-8")

    # Matching SHA -> FRESH
    fresh_exact = check_evidence_freshness(repo)
    assert fresh_exact["status"] == "FRESH"
    assert fresh_exact["findings"] == []

    # Doc-only diff -> still FRESH
    (repo / "docs" / "notes.md").write_text("v2 docs only\n", encoding="utf-8")
    _git(repo, "add", "docs/notes.md")
    _git(repo, "commit", "-m", "docs update")
    fresh_docs = check_evidence_freshness(repo)
    assert fresh_docs["status"] == "FRESH"
    assert fresh_docs["findings"] == []

    # UI file diff -> STALE (warning normally, error under strict/require_full)
    (repo / "Sources" / "AppView.swift").write_text("struct AppView { var x = 1 }\n", encoding="utf-8")
    _git(repo, "add", "Sources/AppView.swift")
    _git(repo, "commit", "-m", "ui change")

    stale_warn = check_evidence_freshness(repo, strict=False)
    assert stale_warn["status"] == "STALE"
    assert len(stale_warn["findings"]) == 1
    assert stale_warn["findings"][0]["ruleId"] == "AUD-STALE-EVIDENCE"
    assert stale_warn["findings"][0]["severity"] == "warning"
    assert "Sources/AppView.swift" in stale_warn["staleReceipts"][0]["changedUIFiles"]

    stale_err = check_evidence_freshness(repo, strict=True)
    assert stale_err["findings"][0]["severity"] == "error"

    # Explicit receipt lacking visualEvidenceSha MUST NOT fall back to headSha (finding #1).
    no_visual = repo / "no-visual.json"
    current_sha = _git(repo, "rev-parse", "HEAD")
    no_visual.write_text(json.dumps({"headSha": current_sha}), encoding="utf-8")
    no_vis_res = check_evidence_freshness(repo, evidence_receipt_path=no_visual, strict=True)
    assert no_vis_res["status"] == "NO_VISUAL_EVIDENCE"
    assert any(f["ruleId"] == "AUD-STALE-EVIDENCE" and f["severity"] == "error" for f in no_vis_res["findings"])

    # Missing or malformed explicit receipt MUST emit AUD-STALE-EVIDENCE (finding #2).
    missing_res = check_evidence_freshness(repo, evidence_receipt_path=repo / "does-not-exist.json", strict=True)
    assert missing_res["status"] == "STALE"
    assert any(f["ruleId"] == "AUD-STALE-EVIDENCE" and f["severity"] == "error" for f in missing_res["findings"])
    bad_json = repo / "bad.json"
    bad_json.write_text("{not-json", encoding="utf-8")
    bad_res = check_evidence_freshness(repo, evidence_receipt_path=bad_json, strict=True)
    assert bad_res["status"] == "STALE"
    assert any(f["ruleId"] == "AUD-STALE-EVIDENCE" and f["severity"] == "error" for f in bad_res["findings"])

    # .js / .mjs / .cjs / .svg UI changes invalidate receipts (finding #3).
    proof.write_text(json.dumps({"visualEvidenceSha": current_sha}), encoding="utf-8")
    web_dir = repo / "web"
    web_dir.mkdir()
    (web_dir / "app.js").write_text("console.log('ui');\n", encoding="utf-8")
    _git(repo, "add", "web/app.js")
    _git(repo, "commit", "-m", "web js change")
    js_stale = check_evidence_freshness(repo)
    assert js_stale["status"] == "STALE"
    assert "web/app.js" in js_stale["staleReceipts"][0]["changedUIFiles"]


def test_critique_panel_cap_cross_family_unmeasured_and_two_step(tmp_path: Path) -> None:
    (tmp_path / "DESIGN.md").write_text(
        "## Do-Not-Generate Denylist\n1. Never omit sheet minHeight.\n2. Never wrap Form(.grouped) in ScrollView.\n",
        encoding="utf-8",
    )
    panels = [{"panelId": f"p{i}", "bounds": [0, 0, 100, 100]} for i in range(6)]

    # Cap enforced strictly at 4 panels/sheet
    sheets = chunk_som_panels(panels)
    assert [len(s) for s in sheets] == [4, 2]
    with pytest.raises(ValueError):
        chunk_som_panels(panels, max_panels=MAX_PANELS_PER_SHEET + 1)

    # Same-family evaluator rejected strictly
    with pytest.raises(ValueError):
        validate_cross_family("google", "gemini-4-neon-high")
    with pytest.raises(ValueError):
        build_analyze_packet(panels=panels, platform="macos", author_family="openai", evaluator_family="codex")

    # No external evaluator configured -> honest UNMEASURED, exit 0 unless --require-critique
    unmeasured = run_critique(
        platform="macos",
        panels=panels,
        author_family="google",
        repo_root=tmp_path,
        evaluator_cmd="",
    )
    assert unmeasured["status"] == "UNMEASURED"
    assert unmeasured["evaluatorFamily"] == "anthropic"
    assert unmeasured["exitCode"] == 0
    assert unmeasured["items"] == []
    assert unmeasured["analyzePacket"]["maxPanelsPerSheet"] == 4
    assert unmeasured["analyzePacket"]["sheetCount"] == 2
    assert any(c["ruleId"] == "DESIGN-01" for c in unmeasured["rubricChecklist"])

    required_unmeasured = run_critique(
        platform="macos",
        panels=panels,
        author_family="google",
        repo_root=tmp_path,
        evaluator_cmd="",
        require_critique=True,
    )
    assert required_unmeasured["exitCode"] == 1

    # Decoupled 2-step Analyze -> Judge flow
    seen_steps: list[str] = []

    # Ensure fake_evaluator covers ALL declared rubric criterion IDs (R2 #4).
    from conformance.critique import load_rubric_criteria
    all_ids = [c["ruleId"] for c in load_rubric_criteria("macos", repo_root=tmp_path)]

    def fake_evaluator(packet: dict) -> dict:
        seen_steps.append(packet["step"])
        if packet["step"] == "analyze":
            return {
                "modelFamily": "openai",
                "observations": [
                    {"panelId": "p0", "bounds": [0, 0, 100, 100], "fact": "Sheet height is 120pt"},
                    {"panelId": "p1", "bounds": [0, 0, 100, 100], "fact": "Grouped form inside scroll view"},
                ],
            }
        items = [
            {
                "ruleId": "DESIGN-01",
                "status": "FAIL",
                "panelId": "p0",
                "bounds": [0, 0, 100, 100],
                "citation": "DESIGN.md:1",
                "rationale": "Height collapsed",
            },
            {
                "ruleId": "DESIGN-02",
                "status": "NEEDS_FOUNDER_REVIEW",
                "panelId": "p1",
                "bounds": [0, 0, 100, 100],
                "citation": "DESIGN.md:2",
                "rationale": "Ambiguous scroll wrapper",
            },
        ]
        for extra_id in all_ids:
            if extra_id not in ("DESIGN-01", "DESIGN-02"):
                items.append({
                    "ruleId": extra_id,
                    "status": "PASS",
                    "panelId": "p0",
                    "bounds": [0, 0, 100, 100],
                    "citation": "rubric",
                    "rationale": "OK",
                })
        return {"modelFamily": "openai", "items": items}

    measured = run_critique(
        platform="macos",
        panels=panels,
        author_family="google",
        evaluator_family="openai",
        repo_root=tmp_path,
        evaluator_runner=fake_evaluator,
        require_critique=True,
    )
    assert seen_steps == ["analyze", "judge"]
    assert measured["status"] == "MEASURED"
    assert measured["founderSignoffRequired"] is True
    assert measured["founderSignoffPacket"]["failCount"] == 1
    assert measured["exitCode"] == 1
    # Panels lack images/elements -> somAnnotated must be False honestly (finding #13).
    assert measured["analyzePacket"]["somAnnotated"] is False

    # Same-family reported by evaluator response rejected (finding #11).
    same_family = run_critique(
        platform="macos",
        panels=panels,
        author_family="google",
        evaluator_family="openai",
        repo_root=tmp_path,
        evaluator_runner=lambda pkt: {"modelFamily": "gemini-4-neon-high", "observations": [{"panelId": "p0", "fact": "x"}]},
        require_critique=True,
    )
    assert same_family["status"] == "SAME_FAMILY_REJECTED"
    assert same_family["exitCode"] == 1

    # Missing observations / empty items / unknown panelId fail schema validation (findings #10, #13).
    bad_obs = run_critique(
        platform="macos",
        panels=panels,
        author_family="google",
        evaluator_family="openai",
        repo_root=tmp_path,
        evaluator_runner=lambda pkt: {"modelFamily": "openai"},
        require_critique=True,
    )
    assert bad_obs["status"] == "INVALID_EVALUATOR_OUTPUT"
    assert bad_obs["exitCode"] == 1

    empty_items = run_critique(
        platform="macos",
        panels=panels,
        author_family="google",
        evaluator_family="openai",
        repo_root=tmp_path,
        evaluator_runner=lambda pkt: (
            {"modelFamily": "openai", "observations": [{"panelId": "p0", "fact": "ok"}]}
            if pkt["step"] == "analyze"
            else {"modelFamily": "openai", "items": []}
        ),
        require_critique=True,
    )
    assert empty_items["status"] == "INVALID_EVALUATOR_OUTPUT"
    assert empty_items["exitCode"] == 1

    unknown_panel = run_critique(
        platform="macos",
        panels=panels,
        author_family="google",
        evaluator_family="openai",
        repo_root=tmp_path,
        evaluator_runner=lambda pkt: (
            {"modelFamily": "openai", "observations": [{"panelId": "p0", "fact": "ok"}]}
            if pkt["step"] == "analyze"
            else {"modelFamily": "openai", "items": [{"ruleId": "DESIGN-01", "status": "PASS", "panelId": "p999"}]}
        ),
        require_critique=True,
    )
    assert unknown_panel["status"] == "INVALID_EVALUATOR_OUTPUT"
    assert unknown_panel["exitCode"] == 1

    # Evaluator exception returns honest UNMEASURED instead of crashing (finding #12).
    def exploding_eval(_pkt: dict) -> dict:
        raise RuntimeError("boom")

    exploded = run_critique(
        platform="macos",
        panels=panels,
        author_family="google",
        evaluator_family="openai",
        repo_root=tmp_path,
        evaluator_runner=exploding_eval,
        require_critique=False,
    )
    assert exploded["status"] == "UNMEASURED"
    assert exploded["exitCode"] == 0

    # Empty panels under --require-critique fails honestly (finding #10).
    no_panels = run_critique(
        platform="macos",
        panels=[],
        author_family="google",
        repo_root=tmp_path,
        evaluator_runner=fake_evaluator,
        require_critique=True,
    )
    assert no_panels["status"] == "UNMEASURED"
    assert no_panels["exitCode"] == 1

    # audit.py --require-critique alone enforces critique AND --live --critique populates panels (findings #8, #9).
    inspect_payload = {
        "platform": "web",
        "snapshot": "snap-1",
        "settle": "stable",
        "consistency": "instrumented",
        "viewport": {"x": 0, "y": 0, "width": 800, "height": 600},
        "nodes": [{"ref": "@e1", "name": "OK", "role": "button", "interactive": True, "bounds": {"x": 10, "y": 10, "width": 60, "height": 44}}],
    }
    req_only = run_unified_audit(
        target_path=tmp_path,
        inspect_payload=inspect_payload,
        platform="web",
        static=False,
        live=True,
        rubric=False,
        critique=False,
        require_critique=True,
        author_family="google",
    )
    assert req_only["critique"]["analyzePacket"]["totalPanels"] == 1
    # Without explicit somImagePath/annotatedImagePath, somAnnotated must be False honestly (R2 #6).
    assert req_only["critique"]["analyzePacket"]["somAnnotated"] is False
    crit_findings = [f for f in req_only["findings"] if f["ruleId"] == "AUD-CRITIQUE-REQUIRED"]
    assert crit_findings and crit_findings[0]["tier"] == "runtime"
    assert req_only["exitCode"] == 1

    # Missing modelFamily rejected (R2 #5), missing rubric criterion ID rejected (R2 #4).
    missing_family = run_critique(
        platform="macos",
        panels=panels,
        author_family="google",
        evaluator_family="openai",
        repo_root=tmp_path,
        evaluator_runner=lambda pkt: {"observations": [{"panelId": "p0", "fact": "ok"}]},
        require_critique=True,
    )
    assert missing_family["status"] == "INVALID_EVALUATOR_OUTPUT"
    assert missing_family["exitCode"] == 1

    partial_judge = run_critique(
        platform="macos",
        panels=panels,
        author_family="google",
        evaluator_family="openai",
        repo_root=tmp_path,
        evaluator_runner=lambda pkt: (
            {"modelFamily": "openai", "observations": [{"panelId": "p0", "fact": "ok"}]}
            if pkt["step"] == "analyze"
            else {"modelFamily": "openai", "items": [{"ruleId": "DESIGN-01", "status": "PASS", "panelId": "p0"}]}
        ),
        require_critique=True,
    )
    assert partial_judge["status"] == "INVALID_EVALUATOR_OUTPUT"
    assert partial_judge["exitCode"] == 1

    # Direct-script invocation `python3 conformance/audit.py --live --bundle ... --critique --json` (R2 #1)
    # and live-only explicit --evidence-receipt without --target (R2 #2).
    bundle = tmp_path / "bundle"
    bundle.mkdir()
    (bundle / "capture-manifest.json").write_text(
        json.dumps({"platform": "web", "cells": []}),
        encoding="utf-8",
    )
    inspect_file = tmp_path / "inspect.json"
    inspect_file.write_text(json.dumps(inspect_payload), encoding="utf-8")
    no_vis = tmp_path / "no-vis.json"
    no_vis.write_text(json.dumps({"ok": True}), encoding="utf-8")
    # 1. Direct script with --bundle --critique must never throw ImportError (R2 #1).
    direct_bundle = subprocess.run(
        [
            "python3",
            str(Path(__file__).resolve().parents[1] / "audit.py"),
            "--live",
            "--platform",
            "web",
            "--bundle",
            str(bundle),
            "--critique",
            "--author-family",
            "google",
            "--json",
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    assert "ImportError" not in direct_bundle.stderr
    assert direct_bundle.returncode in (0, 1, 3)

    # 2. Live-only direct script with --inspect-json --critique --evidence-receipt (without --target) runs freshness check (R2 #2).
    direct_proc = subprocess.run(
        [
            "python3",
            str(Path(__file__).resolve().parents[1] / "audit.py"),
            "--live",
            "--platform",
            "web",
            "--inspect-json",
            str(inspect_file),
            "--critique",
            "--author-family",
            "google",
            "--evidence-receipt",
            str(no_vis),
            "--json",
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    assert "ImportError" not in direct_proc.stderr
    assert direct_proc.returncode == 0
    direct_json = json.loads(direct_proc.stdout)
    assert direct_json["evidenceFreshness"]["status"] == "NO_VISUAL_EVIDENCE"
    assert direct_json["critique"]["analyzePacket"]["totalPanels"] == 1
