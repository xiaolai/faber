"""Wave 2 unit tests: semantic_tree, live_visual_detectors, grader wiring, and native_web_audit."""

from __future__ import annotations

import json
import sys
from pathlib import Path
from unittest import mock

import pytest
from PIL import Image, ImageDraw

REPO_ROOT = Path(__file__).resolve().parents[2]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from conformance import audit, grader, live_visual_detectors, native_web_audit, semantic_tree
from conformance.analyzers.rust_ast import analyze_rust


def _make_solid_png(path: Path, color: tuple[int, int, int] = (0, 0, 0), size: tuple[int, int] = (200, 200)) -> Path:
    img = Image.new("RGB", size, color)
    img.save(path)
    return path


def _make_textured_png(path: Path, size: tuple[int, int] = (200, 200)) -> Path:
    img = Image.new("RGB", size, (245, 247, 250))
    draw = ImageDraw.Draw(img)
    for y in range(20, size[1] - 20, 24):
        draw.rectangle([20, y, size[0] - 20, y + 16], fill=(35 + (y % 90), 80, 140), outline=(15, 25, 40))
    img.save(path)
    return path


def test_semantic_tree_normalizes_macos_ax_and_web_aria_deterministically(tmp_path: Path) -> None:
    ax_payload = {
        "platform": "macos",
        "elements": [
            {
                "role": "AXWindow",
                "title": "Faber Demo",
                "identifier": "ax-42",
                "rect": {"x": 0, "y": 0, "width": 1280, "height": 800},
                "children": [
                    {"role": "AXScrollBar", "rect": {"x": 1265, "y": 0, "width": 15, "height": 800}},
                    {
                        "role": "AXButton",
                        "accessibilityLabel": "Save",
                        "identifier": "faber.save",
                        "selected": True,
                        "enabled": False,
                        "rect": {"x": 100, "y": 60, "width": 96, "height": 32},
                    },
                ],
            }
        ],
    }
    ax_tree = semantic_tree.normalize_semantic_tree(
        ax_payload, platform="macos", route="home", state="populated-light-en", include_bounds=True
    )
    yaml_text = semantic_tree.dump_semantic_yaml(ax_tree)
    assert "AXScrollBar" not in yaml_text
    assert "ax-42" not in yaml_text
    assert "role: button" in yaml_text
    assert "state: [selected, disabled]" in yaml_text
    assert "boundsBucket: x3_y2_w3_h1" in yaml_text

    # Round-trip through stdlib yaml_compat loader
    snap_path = tmp_path / "ax.tree.yaml"
    snap_path.write_text(yaml_text, encoding="utf-8")
    loaded = semantic_tree.load_semantic_yaml(snap_path)
    assert loaded == ax_tree

    aria_text = """
    - banner:
      - heading "Faber Demo" [level=1]
      - button "Save" [disabled] [selected]
      - /url: https://example.invalid
    - navigation "Primary":
      - list:
        - listitem:
          - link "Workspace"
    """
    web_tree = semantic_tree.normalize_semantic_tree(
        aria_text, platform="web", route="home", state="populated-light-en", include_bounds=False
    )
    web_yaml = semantic_tree.dump_semantic_yaml(web_tree)
    assert "/url:" not in web_yaml
    assert "boundsBucket" not in web_yaml
    assert "state: [selected, disabled]" in web_yaml


def test_semantic_tree_diff_and_update_snapshots(tmp_path: Path) -> None:
    base_tree = semantic_tree.normalize_semantic_tree(
        """
        - main:
          - heading "Home"
          - button "Save"
        """,
        platform="web",
        route="home",
        state="populated-light-en",
    )
    expected_path = semantic_tree.snapshot_path(tmp_path, "web", "home", "populated-light-en")

    # Missing baseline without --update-snapshots
    missing = semantic_tree.compare_or_update_snapshot(
        tmp_path, "web", "home", "populated-light-en", base_tree, update_snapshots=False
    )
    assert missing["status"] == "MISSING_BASELINE"
    assert missing["updated"] is False
    assert not expected_path.exists()

    # Write baseline with --update-snapshots
    updated = semantic_tree.compare_or_update_snapshot(
        tmp_path, "web", "home", "populated-light-en", base_tree, update_snapshots=True
    )
    assert updated["status"] == "UPDATED"
    assert updated["updated"] is True
    assert expected_path.is_file()

    # Exact match passes
    matched = semantic_tree.compare_or_update_snapshot(
        tmp_path, "web", "home", "populated-light-en", base_tree, update_snapshots=False
    )
    assert matched["status"] == "PASS"

    # Mutated tree produces SEM-TREE-DIFF with changed + added entries
    drifted_tree = semantic_tree.normalize_semantic_tree(
        """
        - main:
          - heading "Home"
          - button "Apply"
          - button "Cancel"
        """,
        platform="web",
        route="home",
        state="populated-light-en",
    )
    drifted = semantic_tree.compare_or_update_snapshot(
        tmp_path, "web", "home", "populated-light-en", drifted_tree, update_snapshots=False
    )
    assert drifted["status"] == "FAIL"
    kinds = {entry["kind"] for entry in drifted["diff"]["entries"]}
    assert kinds == {"changed", "added"}
    findings = semantic_tree.diff_to_findings(drifted["diff"], cell_id="home-populated-light-en", snapshot_file=expected_path)
    assert len(findings) == 1
    assert findings[0]["ruleId"] == "SEM-TREE-DIFF"
    assert findings[0]["confidence"] == "measured"
    assert "snippet" in findings[0]


def test_vis_blank_tile_populated_vs_textured_vs_empty(tmp_path: Path) -> None:
    black_png = _make_solid_png(tmp_path / "black.png")
    textured_png = _make_textured_png(tmp_path / "textured.png")

    fail_findings, fail_meta = live_visual_detectors.detect_blank_tile(black_png, fixture_state="populated")
    assert fail_meta["status"] == "FAIL"
    assert any(f.code == "VIS-BLANK-TILE" and f.confidence == "measured" for f in fail_findings)

    pass_findings, pass_meta = live_visual_detectors.detect_blank_tile(textured_png, fixture_state="populated")
    assert pass_meta["status"] == "PASS"
    assert pass_findings == []

    # Minimal crisp high-contrast text strip on plain light background (low entropy, high variance) must NOT false-positive
    minimal_png = tmp_path / "minimal.png"
    img = Image.new("RGB", (400, 300), (255, 255, 255))
    draw = ImageDraw.Draw(img)
    draw.rectangle([100, 100, 260, 110], fill=(20, 20, 25))
    img.save(minimal_png)
    min_findings, min_meta = live_visual_detectors.detect_blank_tile(minimal_png, fixture_state="populated")
    assert min_meta["status"] == "PASS"
    assert min_findings == []

    skip_findings, skip_meta = live_visual_detectors.detect_blank_tile(black_png, fixture_state="empty")
    assert skip_meta["status"] == "SKIPPED"
    assert skip_findings == []


def test_vis_icon_geometry_detects_ratio_and_box_mismatch() -> None:
    bad_payload = {
        "elements": [
            {
                "id": "sidebar",
                "role": "navigation",
                "rect": {"x": 0, "y": 0, "width": 240, "height": 600},
                "children": [
                    {"id": "ico-1", "role": "image", "rect": {"x": 12, "y": 10, "width": 24, "height": 24}},
                    {"id": "ico-2", "role": "image", "rect": {"x": 12, "y": 50, "width": 48, "height": 20}},
                ],
            }
        ]
    }
    bad_findings, bad_meta = live_visual_detectors.detect_icon_geometry(bad_payload)
    assert bad_meta["status"] == "FAIL"
    assert any(f.code == "VIS-ICON-GEOMETRY" and f.confidence == "measured" for f in bad_findings)

    good_payload = {
        "elements": [
            {
                "id": "sidebar",
                "role": "navigation",
                "rect": {"x": 0, "y": 0, "width": 240, "height": 600},
                "children": [
                    {"id": "ico-1", "role": "image", "rect": {"x": 12, "y": 10, "width": 24, "height": 24}},
                    {"id": "ico-2", "role": "image", "rect": {"x": 12, "y": 46, "width": 24, "height": 24}},
                ],
            }
        ]
    }
    good_findings, good_meta = live_visual_detectors.detect_icon_geometry(good_payload)
    assert good_meta["status"] == "PASS"
    assert good_findings == []

    # Intrinsic natural aspect-ratio distortion on a single image
    distorted_payload = {
        "elements": [
            {
                "id": "hero-thumb",
                "role": "img",
                "rect": {"x": 0, "y": 0, "width": 200, "height": 50},
                "naturalWidth": 100,
                "naturalHeight": 100,
            }
        ]
    }
    dist_findings, _ = live_visual_detectors.detect_icon_geometry(distorted_payload)
    assert len(dist_findings) == 1
    assert dist_findings[0].code == "VIS-ICON-GEOMETRY"


def test_i18n_untranslated_zh_flags_english_and_allows_cjk_and_brands() -> None:
    zh_payload = {
        "locale": "zh-Hans",
        "elements": [
            {"id": "btn-save", "role": "button", "name": "Save"},
            {"id": "nav-settings", "role": "link", "name": "Settings"},
            {"id": "btn-del", "role": "button", "name": "Delete item"},
            {"id": "ok-cjk", "role": "button", "name": "保存"},
            {"id": "ok-brand", "role": "heading", "name": "Faber macOS"},
            {"id": "ok-url", "role": "text", "name": "https://example.invalid/docs"},
            {"id": "ok-ext", "role": "text", "name": "icon.png"},
            {"id": "ok-num", "role": "text", "name": "100%"},
        ],
    }
    findings, meta = live_visual_detectors.detect_untranslated_zh(zh_payload)
    assert meta["status"] == "FAIL"
    flagged = {f.metrics["text"] for f in findings}
    assert flagged == {"Save", "Settings", "Delete item"}
    assert all(f.code == "I18N-UNTRANSLATED-ZH" and f.confidence == "measured" for f in findings)

    en_findings, en_meta = live_visual_detectors.detect_untranslated_zh(zh_payload, locale="en")
    assert en_meta["status"] == "SKIPPED"
    assert en_findings == []


def test_grader_and_audit_emit_live_visual_detectors_as_measured(tmp_path: Path) -> None:
    black_png = _make_solid_png(tmp_path / "blank_stage.png")
    payload = {
        "platform": "web",
        "locale": "zh-Hans",
        "fixtureState": "populated",
        "viewport": {"x": 0, "y": 0, "width": 200, "height": 200},
        "elements": [
            {"id": "btn-settings", "role": "button", "name": "Settings", "rect": {"x": 10, "y": 10, "width": 80, "height": 32}},
            {"id": "ico-a", "role": "image", "parentRef": "bar", "rect": {"x": 10, "y": 60, "width": 20, "height": 20}},
            {"id": "ico-b", "role": "image", "parentRef": "bar", "rect": {"x": 40, "y": 60, "width": 50, "height": 20}},
        ],
    }
    report = grader.grade_inspect_payload(payload, image_path=black_png)
    assert report["verdict"] == "FAIL"
    codes = {f["code"] for f in report["findings"]}
    assert {"VIS-BLANK-TILE", "VIS-ICON-GEOMETRY", "I18N-UNTRANSLATED-ZH"} <= codes

    receipt = audit.run_unified_audit(
        inspect_payload=payload,
        image_path=black_png,
        platform="web",
        static=False,
        live=True,
    )
    assert receipt["verdict"] == "FAIL"
    measured_ids = {f["ruleId"] for f in receipt["findings"] if f["confidence"] == "measured"}
    assert {"VIS-BLANK-TILE", "VIS-ICON-GEOMETRY", "I18N-UNTRANSLATED-ZH"} <= measured_ids


def test_native_web_audit_honesty_when_playwright_missing(tmp_path: Path) -> None:
    web_dir = tmp_path / "web"
    web_dir.mkdir()
    (web_dir / "index.html").write_text("<!doctype html><html><body><main>hi</main></body></html>", encoding="utf-8")

    with mock.patch.object(
        native_web_audit,
        "probe_node_playwright_capabilities",
        return_value={
            "nodeAvailable": True,
            "playwrightModule": None,
            "chromiumExecutable": None,
            "axeMode": None,
            "status": "UNMEASURED",
            "reason": "PLAYWRIGHT_MISSING",
            "remediation": "Install Playwright (`npm install -g playwright`) and Chromium (`npx playwright install chromium`).",
        },
    ):
        receipt = native_web_audit.run_web_native_audit(tmp_path)
    assert receipt["status"] == "UNMEASURED"
    assert receipt["status"] != "PASS"
    assert receipt["reason"] == "PLAYWRIGHT_MISSING"
    assert receipt["exitCode"] == native_web_audit.EXIT_INFRA
    assert "playwright" in receipt["remediation"].lower()


def test_rust_ast_word_boundary_token_prefix(tmp_path: Path) -> None:
    # `extra_token_prefixes=("metrics::",)` must NOT exempt `laundered_metrics::PAD`
    src_laundered = """
fn build() {
    let widget = gtk4::Button::new();
    widget.set_margin_top(laundered_metrics::PAD);
}
"""
    findings_bad = analyze_rust(tmp_path / "view.rs", src_laundered, extra_token_prefixes=("metrics::",))
    assert any(f.rule_id == "TOK-001" for f in findings_bad)

    src_exact = """
fn build() {
    let widget = gtk4::Button::new();
    widget.set_margin_top(metrics::PAD);
}
"""
    findings_ok = analyze_rust(tmp_path / "exact.rs", src_exact, extra_token_prefixes=("metrics::",))
    assert not any(f.rule_id == "TOK-001" for f in findings_ok)


def test_semantic_tree_toggle_state_native_id_and_parent_ref_hierarchy() -> None:
    payload = {
        "platform": "macos",
        "nodes": [
            {"ref": "@e1", "nativeId": "win.main", "role": "AXWindow", "title": "Main"},
            {
                "ref": "@e2",
                "nativeId": "btn.pin",
                "parentRef": "@e1",
                "role": "AXCheckBox",
                "label": "Pin",
                "toggleState": "on",
            },
            {
                "ref": "@e3",
                "parentRef": "@e1",
                "role": "AXCheckBox",
                "label": "Mute",
                "toggleState": "off",
            },
            {
                "ref": "@e4",
                "parentRef": "@e5",
                "role": "AXButton",
                "label": "CycleA",
            },
            {
                "ref": "@e5",
                "parentRef": "@e4",
                "role": "AXButton",
                "label": "CycleB",
            },
        ],
    }
    tree = semantic_tree.normalize_semantic_tree(payload, platform="macos")
    # win.main is root with 2 children; cycle nodes stay safe as roots instead of recursing infinitely
    win_nodes = [n for n in tree["children"] if n.get("id") == "win.main"]
    assert len(win_nodes) == 1
    children = win_nodes[0]["children"]
    assert len(children) == 2
    assert children[0]["id"] == "btn.pin"
    assert children[0]["state"] == ["checked"]
    assert "id" not in children[1]  # volatile @e3 stripped
    assert "state" not in children[1]  # toggleState off omitted


def test_grader_excludes_hidden_container_descendants_from_live_detectors() -> None:
    payload = {
        "platform": "web",
        "locale": "zh-Hans",
        "viewport": {"x": 0, "y": 0, "width": 800, "height": 600},
        "elements": [
            {
                "id": "hidden-drawer",
                "role": "group",
                "visible": False,
                "rect": {"x": 0, "y": 0, "width": 200, "height": 600},
                "children": [
                    {"id": "hidden-btn", "role": "button", "name": "Settings", "rect": {"x": 10, "y": 10, "width": 80, "height": 32}},
                    {"id": "hidden-ico-1", "role": "image", "rect": {"x": 10, "y": 50, "width": 20, "height": 20}},
                    {"id": "hidden-ico-2", "role": "image", "rect": {"x": 10, "y": 80, "width": 60, "height": 15}},
                ],
            },
            {"id": "visible-ok", "role": "button", "name": "保存", "rect": {"x": 220, "y": 10, "width": 80, "height": 32}},
        ],
    }
    report = grader.grade_inspect_payload(payload)
    codes = {f["code"] for f in report["findings"]}
    assert "I18N-UNTRANSLATED-ZH" not in codes
    assert "VIS-ICON-GEOMETRY" not in codes


def test_i18n_dom_tags_and_icon_geometry_unmeasured() -> None:
    dom_payload = {
        "locale": "zh-Hans",
        "elements": [
            {"id": "p1", "role": "p", "name": "Delete item"},
            {"id": "h1", "role": "h1", "name": "Settings"},
            {"id": "a1", "role": "a", "name": "Workspace"},
            {"id": "s1", "role": "span", "name": "Ready"},
            {"id": "li1", "role": "li", "name": "架构简报"},
        ],
    }
    i18n_findings, _ = live_visual_detectors.detect_untranslated_zh(dom_payload)
    flagged = {f.metrics["text"] for f in i18n_findings}
    assert flagged == {"Delete item", "Settings", "Workspace", "Ready"}

    single_icon = {
        "elements": [
            {"id": "solo-ico", "role": "image", "rect": {"x": 0, "y": 0, "width": 24, "height": 24}},
        ]
    }
    icon_findings, icon_meta = live_visual_detectors.detect_icon_geometry(single_icon)
    assert icon_findings == []
    assert icon_meta["status"] == "UNMEASURED"


def test_native_web_audit_target_resolution_aria_failure_http_404_and_blank_unmeasured(tmp_path: Path) -> None:
    # 1. Target lookup by platform == "web" under custom target ID "portal"
    web_dir = tmp_path / "dist-web"
    web_dir.mkdir()
    (web_dir / "index.html").write_text("<html><body><main>ok</main></body></html>", encoding="utf-8")
    (tmp_path / "faber.yaml").write_text(
        """
version: 1
targets:
  portal:
    platform: web
    serve:
      argv: ["__faber_static__", "dist-web"]
routes:
  dashboard:
    web:
      open: "/?faber_route=dashboard"
      ready: "[data-testid='ready']"
""",
        encoding="utf-8",
    )
    cfg = native_web_audit._load_web_config(tmp_path)
    assert cfg["webDir"] == web_dir.resolve()
    assert cfg["routes"] == ["dashboard"]
    assert cfg["readySelectors"]["dashboard"] == "[data-testid='ready']"

    def _fake_node_write(raw_cells: list[dict[str, object]]):
        def _fake_run(cmd, env=None, capture_output=True, text=True, timeout=120, check=False):
            cfg_obj = json.loads(Path(cmd[2]).read_text(encoding="utf-8"))
            Path(cfg_obj["resultPath"]).write_text(json.dumps({"cells": raw_cells}), encoding="utf-8")
            return mock.Mock(returncode=0, stdout="", stderr="")
        return _fake_run

    ready_caps = {
        "nodeAvailable": True,
        "playwrightModule": "playwright",
        "chromiumExecutable": "/fake/chromium",
        "axeMode": "axe-core",
        "axePath": "/fake/axe.min.js",
        "status": "READY",
        "reason": None,
        "remediation": None,
    }

    # 2. ariaSnapshot() failure -> INFRA_ERROR (ARIA_CAPTURE_FAILED) and MUST NOT write/overwrite baseline
    snap_file = semantic_tree.snapshot_path(tmp_path, "web", "dashboard", "populated-light-en")
    snap_file.parent.mkdir(parents=True, exist_ok=True)
    snap_file.write_text("schemaVersion: \"1.0\"\nplatform: web\nchildren:\n  - role: main\n", encoding="utf-8")
    original_yaml = snap_file.read_text(encoding="utf-8")
    aria_fail_cells = [{
        "cellId": "dashboard-populated-light-en",
        "route": "dashboard",
        "fixture": "populated",
        "theme": "light",
        "locale": "en",
        "url": "http://127.0.0.1:1/dashboard",
        "navHttpStatus": 200,
        "ariaSnapshot": None,
        "ariaError": "locator.ariaSnapshot timed out",
        "screenshotPath": str(_make_textured_png(tmp_path / "ok.png")),
        "dom": {"elements": [], "contentRegions": [], "viewport": {"x": 0, "y": 0, "width": 800, "height": 600}, "devicePixelRatio": 1},
        "axeStatus": "MEASURED",
        "axeViolations": [],
        "pageErrors": [],
    }]
    with mock.patch.object(native_web_audit, "probe_node_playwright_capabilities", return_value=ready_caps), \
         mock.patch.object(native_web_audit.subprocess, "run", side_effect=_fake_node_write(aria_fail_cells)):
        res = native_web_audit.run_web_native_audit(tmp_path, fixtures=["populated"], themes=["light"], locales=["en"], update_snapshots=True)
    assert res["status"] == "INFRA_ERROR"
    assert res["reason"] == "ARIA_CAPTURE_FAILED"
    assert snap_file.read_text(encoding="utf-8") == original_yaml

    # 3. HTTP 404 navigation rejection -> FAIL (WEB-NAV-HTTP-ERROR) without snapshotting
    http_404_cells = [{
        "cellId": "dashboard-populated-light-en",
        "route": "dashboard",
        "fixture": "populated",
        "theme": "light",
        "locale": "en",
        "url": "http://127.0.0.1:1/missing",
        "navHttpStatus": 404,
        "navError": "HTTP 404",
        "ariaSnapshot": None,
        "ariaError": None,
        "screenshotPath": None,
        "dom": None,
        "axeStatus": "UNMEASURED",
        "axeViolations": [],
        "pageErrors": [],
    }]
    with mock.patch.object(native_web_audit, "probe_node_playwright_capabilities", return_value=ready_caps), \
         mock.patch.object(native_web_audit.subprocess, "run", side_effect=_fake_node_write(http_404_cells)):
        res404 = native_web_audit.run_web_native_audit(tmp_path, fixtures=["populated"], themes=["light"], locales=["en"])
    assert res404["status"] == "FAIL"
    assert any(f["ruleId"] == "WEB-NAV-HTTP-ERROR" for f in res404["findings"])
    assert res404["snapshots"] == []

    # 4. detect_blank_tile UNMEASURED (IMAGE_DECODER_MISSING) prevents overall PASS
    valid_cells = [{
        "cellId": "dashboard-populated-light-en",
        "route": "dashboard",
        "fixture": "populated",
        "theme": "light",
        "locale": "en",
        "url": "http://127.0.0.1:1/dashboard",
        "navHttpStatus": 200,
        "ariaSnapshot": "- main:\n  - heading \"Ready\"",
        "ariaError": None,
        "screenshotPath": str(tmp_path / "ok.png"),
        "dom": {"elements": [], "contentRegions": [], "viewport": {"x": 0, "y": 0, "width": 800, "height": 600}, "devicePixelRatio": 1},
        "axeStatus": "MEASURED",
        "axeViolations": [],
        "pageErrors": [],
    }]
    with mock.patch.object(native_web_audit, "probe_node_playwright_capabilities", return_value=ready_caps), \
         mock.patch.object(native_web_audit.subprocess, "run", side_effect=_fake_node_write(valid_cells)), \
         mock.patch.object(live_visual_detectors, "Image", None):
        res_unm = native_web_audit.run_web_native_audit(tmp_path, fixtures=["populated"], themes=["light"], locales=["en"], update_snapshots=True)
    assert res_unm["status"] == "UNMEASURED"
    assert res_unm["detectorsStatus"] == "UNMEASURED"
    assert res_unm["reason"] == "IMAGE_DECODER_MISSING"


def test_mochie_live_layout_detectors() -> None:
    # 1. VIS-FLOATING-SIDEBAR
    floating_payload = {
        "elements": [
            {
                "id": "groups-sidebar",
                "role": "sidebar",
                "rect": {"x": 0, "y": 0, "width": 260, "height": 800},
                "children": [
                    {"id": "grp-1", "role": "listitem", "rect": {"x": 12, "y": 320, "width": 236, "height": 36}},
                    {"id": "grp-2", "role": "listitem", "rect": {"x": 12, "y": 364, "width": 236, "height": 36}},
                ],
            }
        ]
    }
    f_bad, m_bad = live_visual_detectors.detect_floating_sidebar(floating_payload)
    assert m_bad["status"] == "FAIL"
    assert f_bad[0].code == "VIS-FLOATING-SIDEBAR"

    anchored_payload = {
        "elements": [
            {
                "id": "groups-sidebar",
                "role": "sidebar",
                "rect": {"x": 0, "y": 0, "width": 260, "height": 800},
                "children": [
                    {"id": "grp-1", "role": "listitem", "rect": {"x": 12, "y": 24, "width": 236, "height": 36}},
                    {"id": "grp-2", "role": "listitem", "rect": {"x": 12, "y": 68, "width": 236, "height": 36}},
                ],
            }
        ]
    }
    f_ok, m_ok = live_visual_detectors.detect_floating_sidebar(anchored_payload)
    assert m_ok["status"] == "PASS"
    assert f_ok == []

    # 2. VIS-DUPLICATE-EMPTY-STATE
    dup_empty_payload = {
        "elements": [
            {
                "id": "split-window",
                "role": "AXWindow",
                "rect": {"x": 0, "y": 0, "width": 1000, "height": 700},
                "children": [
                    {
                        "id": "left-pane",
                        "role": "group",
                        "children": [{"id": "left-empty", "role": "text", "name": "No items yet"}],
                    },
                    {
                        "id": "right-pane",
                        "role": "group",
                        "children": [{"id": "right-empty", "role": "text", "name": "Nothing selected"}],
                    },
                ],
            }
        ]
    }
    d_bad, dm_bad = live_visual_detectors.detect_duplicate_empty_state(dup_empty_payload)
    assert dm_bad["status"] == "FAIL"
    assert d_bad[0].code == "VIS-DUPLICATE-EMPTY-STATE"

    single_empty_payload = {
        "elements": [
            {
                "id": "split-window",
                "role": "AXWindow",
                "children": [
                    {"id": "left-pane", "role": "group", "children": [{"id": "row-1", "role": "row", "name": "Alpha"}]},
                    {"id": "right-pane", "role": "group", "children": [{"id": "right-empty", "role": "text", "name": "Nothing selected"}]},
                ],
            }
        ]
    }
    d_ok, dm_ok = live_visual_detectors.detect_duplicate_empty_state(single_empty_payload)
    assert dm_ok["status"] == "PASS"
    assert d_ok == []

    # 3. VIS-JUMPING-ACTION
    empty_doc = {
        "viewport": {"x": 0, "y": 0, "width": 1000, "height": 700},
        "elements": [{"id": "done-btn", "role": "button", "name": "Done", "rect": {"x": 40, "y": 20, "width": 80, "height": 32}}],
    }
    pop_doc_jumped = {
        "viewport": {"x": 0, "y": 0, "width": 1000, "height": 700},
        "elements": [{"id": "done-btn", "role": "button", "name": "Done", "rect": {"x": 860, "y": 20, "width": 80, "height": 32}}],
    }
    pop_doc_stable = {
        "viewport": {"x": 0, "y": 0, "width": 1000, "height": 700},
        "elements": [{"id": "done-btn", "role": "button", "name": "Done", "rect": {"x": 860, "y": 20, "width": 80, "height": 32}}],
    }
    empty_doc_right = {
        "viewport": {"x": 0, "y": 0, "width": 1000, "height": 700},
        "elements": [{"id": "done-btn", "role": "button", "name": "Done", "rect": {"x": 850, "y": 20, "width": 80, "height": 32}}],
    }
    j_bad, jm_bad = live_visual_detectors.detect_jumping_action(empty_doc, pop_doc_jumped)
    assert jm_bad["status"] == "FAIL"
    assert j_bad[0].code == "VIS-JUMPING-ACTION"

    j_ok, jm_ok = live_visual_detectors.detect_jumping_action(empty_doc_right, pop_doc_stable)
    assert jm_ok["status"] == "PASS"
    assert j_ok == []


def test_mochie_cross_struct_swiftui_ast_rules(tmp_path: Path) -> None:
    from conformance.analyzers.swift_ast import analyze_swift, extract_swift_view_structs

    child_src = """
import SwiftUI
struct PreferencesSheet: View {
    var body: some View {
        ScrollView {
            Text("Prefs")
        }
    }
}
struct GoodSheet: View {
    var body: some View {
        ScrollView {
            Text("Good")
        }
        .frame(minWidth: DS.sheetMinWidth, minHeight: DS.sheetMinHeight)
    }
}
"""
    module_views = extract_swift_view_structs(child_src)

    parent_src = """
import SwiftUI
struct HostView: View {
    @State var showBad = false
    @State var showGood = false
    @State var mode = 0
    @State var hasExtra = false
    @State var items: [String] = []

    var body: some View {
        VStack {
            ScrollView {
                groupedForm
            }
            Picker("Mode", selection: $mode) {
                Text("One").tag(0)
                if hasExtra {
                    Text("Two").tag(1)
                }
            }
            .pickerStyle(.segmented)

            if items.count >= 2 {
                Picker("Safe", selection: $mode) {
                    Text("A").tag(0)
                    if hasExtra {
                        Text("B").tag(1)
                    }
                }
                .pickerStyle(.segmented)
            }

            Button {
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel("Add")

            Button {
            } label: {
                Image(systemName: "minus")
            }
            .accessibilityLabel("Remove")
            .help("Remove item")
        }
        .sheet(isPresented: $showBad) {
            PreferencesSheet()
        }
        .sheet(isPresented: $showGood) {
            GoodSheet()
        }
    }

    var groupedForm: some View {
        Form {
            Text("Row")
        }
        .formStyle(.grouped)
    }
}
"""
    findings = analyze_swift(
        tmp_path / "HostView.swift",
        parent_src,
        platform="macos",
        mask_platform_branches=True,
        module_views=module_views,
    )
    by_rule = [f for f in findings]
    sheet_findings = [f for f in by_rule if f.rule_id == "SWIFT-SHEET-FRAME"]
    assert len(sheet_findings) == 1
    assert "PreferencesSheet" in sheet_findings[0].message

    assert sum(1 for f in by_rule if f.rule_id == "SWIFT-NESTED-SCROLL-FORM") == 1
    assert sum(1 for f in by_rule if f.rule_id == "SWIFT-SEGMENTED-CONDITIONAL") == 1
    help_findings = [f for f in by_rule if f.rule_id == "SWIFT-ICON-BUTTON-HELP"]
    assert len(help_findings) == 1
    assert help_findings[0].severity == "warning"

    # iOS skips macOS-only sheet frame & help rules
    ios_findings = analyze_swift(
        tmp_path / "HostView.swift",
        parent_src,
        platform="ios",
        mask_platform_branches=True,
        module_views=module_views,
    )
    assert not any(f.rule_id == "SWIFT-SHEET-FRAME" for f in ios_findings)
    assert not any(f.rule_id == "SWIFT-ICON-BUTTON-HELP" for f in ios_findings)


def test_round2_codex_and_octavian_regressions(tmp_path: Path) -> None:
    from conformance.analyzers.swift_ast import analyze_swift, extract_swift_view_structs

    # 1. toggleState "unknown" MUST survive normalization and diff against "off"
    off_tree = semantic_tree.normalize_semantic_tree(
        {"nodes": [{"role": "AXCheckBox", "nativeId": "cb1", "toggleState": "off"}]},
        platform="macos",
    )
    unk_tree = semantic_tree.normalize_semantic_tree(
        {"nodes": [{"role": "AXCheckBox", "nativeId": "cb1", "toggleState": "unknown"}]},
        platform="macos",
    )
    assert unk_tree["children"][0]["state"] == ["unknown"]
    assert not semantic_tree.diff_semantic_trees(off_tree, unk_tree)["matched"]

    # 2. webDesktop route config resolves `/inbox` and ready selector from matched web target ID
    web_dir = tmp_path / "app-web"
    web_dir.mkdir()
    (web_dir / "index.html").write_text("<html><body><main>ok</main></body></html>", encoding="utf-8")
    (tmp_path / "faber.yaml").write_text(
        """
version: 1
targets:
  webDesktop:
    platform: web
    serve:
      argv: ["__faber_static__", "app-web"]
routes:
  inbox:
    webDesktop:
      open: "/inbox"
      ready: "#inbox-ready"
""",
        encoding="utf-8",
    )
    cfg = native_web_audit._load_web_config(tmp_path)
    assert cfg["routePaths"]["inbox"] == "/inbox"
    assert cfg["readySelectors"]["inbox"] == "#inbox-ready"

    # 3. HTTP 404 sets detectorsStatus="UNMEASURED"; populated icon UNMEASURED prevents overall PASS
    ready_caps = {
        "nodeAvailable": True, "playwrightModule": "playwright",
        "chromiumExecutable": "/fake/chromium", "axeMode": "axe-core",
        "axePath": "/fake/axe.min.js", "status": "READY", "reason": None, "remediation": None,
    }

    def _fake_node_write(raw_cells: list[dict[str, object]]):
        def _fake_run(cmd, env=None, capture_output=True, text=True, timeout=120, check=False):
            cfg_obj = json.loads(Path(cmd[2]).read_text(encoding="utf-8"))
            Path(cfg_obj["resultPath"]).write_text(json.dumps({"cells": raw_cells}), encoding="utf-8")
            return mock.Mock(returncode=0, stdout="", stderr="")
        return _fake_run

    with mock.patch.object(native_web_audit, "probe_node_playwright_capabilities", return_value=ready_caps), \
         mock.patch.object(native_web_audit.subprocess, "run", side_effect=_fake_node_write([{
             "cellId": "inbox-populated-light-en", "route": "inbox", "fixture": "populated",
             "theme": "light", "locale": "en", "url": "http://127.0.0.1:1/inbox",
             "navHttpStatus": 404, "navError": "HTTP 404", "ariaSnapshot": None, "ariaError": None,
             "screenshotPath": None, "dom": None, "axeStatus": "UNMEASURED", "axeViolations": [], "pageErrors": [],
         }])):
        r404 = native_web_audit.run_web_native_audit(tmp_path, fixtures=["populated"], themes=["light"], locales=["en"])
    assert r404["detectorsStatus"] == "UNMEASURED"

    tex = _make_textured_png(tmp_path / "tex2.png")
    with mock.patch.object(native_web_audit, "probe_node_playwright_capabilities", return_value=ready_caps), \
         mock.patch.object(native_web_audit.subprocess, "run", side_effect=_fake_node_write([{
             "cellId": "inbox-populated-light-en", "route": "inbox", "fixture": "populated",
             "theme": "light", "locale": "en", "url": "http://127.0.0.1:1/inbox",
             "navHttpStatus": 200, "ariaSnapshot": "- main:\n  - heading \"Inbox\"", "ariaError": None,
             "screenshotPath": str(tex),
             "dom": {
                 "elements": [{"id": "solo", "role": "img", "rect": {"x": 0, "y": 0, "width": 24, "height": 24}}],
                 "contentRegions": [], "viewport": {"x": 0, "y": 0, "width": 800, "height": 600}, "devicePixelRatio": 1,
             },
             "axeStatus": "MEASURED", "axeViolations": [], "pageErrors": [],
         }])):
        r_ico = native_web_audit.run_web_native_audit(tmp_path, fixtures=["populated"], themes=["light"], locales=["en"], update_snapshots=True)
    assert r_ico["detectorsStatus"] == "UNMEASURED"
    assert r_ico["status"] == "UNMEASURED"

    # 4. Octavian live detector refinements
    # 4a. Centered ContentUnavailableView AXGroup is NOT flagged as VIS-FLOATING-SIDEBAR
    centered_empty_group = {
        "elements": [{
            "id": "welcome-pane", "role": "AXGroup", "rect": {"x": 0, "y": 0, "width": 600, "height": 700},
            "children": [{"id": "msg", "role": "text", "rect": {"x": 150, "y": 320, "width": 300, "height": 40}}],
        }]
    }
    assert live_visual_detectors.detect_floating_sidebar(centered_empty_group)[1]["status"] == "SKIPPED"

    # 4b. Heading + paragraph under single <main> collapses to 1 pane; btn.emptyTrash and 不能为空 excluded
    single_main_empty = {
        "elements": [{
            "id": "main", "role": "main",
            "children": [
                {"id": "h", "role": "h2", "name": "No results"},
                {"id": "p", "role": "p", "name": "Nothing here yet"},
                {"id": "btn.emptyTrash", "role": "button", "name": "清空废纸篓"},
                {"id": "err", "role": "text", "name": "名称不能为空"},
            ],
        }]
    }
    _, dm = live_visual_detectors.detect_duplicate_empty_state(single_main_empty)
    assert dm["status"] == "PASS"
    assert dm["emptyPaneCount"] == 1

    # 4c. VIS-JUMPING-ACTION pairs by stable element_id and ignores hidden grandchildren
    empty_pair = {
        "viewport": {"x": 0, "y": 0, "width": 1000, "height": 700},
        "elements": [
            {"id": "sheet-done", "role": "button", "name": "Done", "rect": {"x": 40, "y": 20, "width": 80, "height": 32}},
            {"id": "other-cancel", "role": "button", "name": "Done", "rect": {"x": 850, "y": 20, "width": 80, "height": 32}},
        ],
    }
    pop_pair = {
        "viewport": {"x": 0, "y": 0, "width": 1000, "height": 700},
        "elements": [
            {"id": "sheet-done", "role": "button", "name": "Done", "rect": {"x": 860, "y": 20, "width": 80, "height": 32}},
            {"id": "hidden-root", "role": "group", "visible": False, "children": [
                {"id": "hidden-mid", "role": "group", "children": [
                    {"id": "hidden-leaf", "role": "button", "name": "Settings", "rect": {"x": 10, "y": 10, "width": 60, "height": 30}}
                ]}
            ]},
        ],
    }
    jf, _ = live_visual_detectors.detect_jumping_action(empty_pair, pop_pair)
    assert len(jf) == 1 and jf[0].element_id == "sheet-done"
    zh_f, _ = live_visual_detectors.detect_untranslated_zh(pop_pair, locale="zh-Hans")
    assert {f.metrics["text"] for f in zh_f} == {"Done"}  # visible Done caught; hidden grandchild Settings excluded

    # 5. Octavian SwiftUI AST refinements
    child_src = """
import SwiftUI
struct SubElementOnlySheet: View {
    var body: some View {
        VStack {
            Image(systemName: "gear").frame(width: 24, height: 24)
            ScrollView { Text("Body") }
        }
    }
}
struct GroupedChildSection: View {
    var body: some View {
        Form { Text("Row") }.formStyle(.grouped)
    }
}
"""
    mviews = extract_swift_view_structs(child_src, platform="macos")
    host_src = """
import SwiftUI
struct HostA: View {
    @State var show = false
    @State var mode = 0
    @State var items: [String] = []
    var body: some View {
        VStack {
            ScrollView {
                GroupedChildSection()
            }
            .sheet(isPresented: $show) {
                GroupedChildSection()
            }
            Picker("Mode", selection: $mode) {
                Text("Only if urgent").tag(0)
                Text("Normal").tag(1)
            }
            .pickerStyle(.segmented)
            if items.count >= 2 {
                let _ = 1
            }
            Picker("Unguarded", selection: $mode) {
                Text("A").tag(0)
                if show { Text("B").tag(1) }
            }
            .pickerStyle(.segmented)
            Button(role: .destructive) {
                Image(systemName: "trash")
            } label: {
                Text("Delete")
            }
            Button {
            } label: {
                Image(systemName: "star")
            }
            .overlay {
                Color.clear
            }
            #if os(macOS)
            .help("Favorite")
            #endif
        }
        .sheet(isPresented: $show) {
            SubElementOnlySheet()
        }
        .frame(minHeight: 500)
    }
}
"""
    swift_f = analyze_swift(tmp_path / "HostA.swift", host_src, platform="macos", mask_platform_branches=True, module_views=mviews)
    # .frame(minHeight: 500) on HOST must NOT mask SubElementOnlySheet; sub-element Image .frame(width:24,height:24) must NOT mask it either
    sheet_hits = [f for f in swift_f if f.rule_id == "SWIFT-SHEET-FRAME"]
    assert any("SubElementOnlySheet" in f.message for f in sheet_hits)
    # ScrollView { GroupedChildSection() } MUST fire; modal .sheet { GroupedChildSection() } inside ScrollView MUST NOT double-fire
    nest_hits = [f for f in swift_f if f.rule_id == "SWIFT-NESTED-SCROLL-FORM"]
    assert len(nest_hits) == 1 and "GroupedChildSection" in nest_hits[0].message
    # "Only if urgent" string literal must NOT fire; unguarded Picker after closed `if items.count >= 2 {}` MUST fire
    seg_hits = [f for f in swift_f if f.rule_id == "SWIFT-SEGMENTED-CONDITIONAL"]
    assert len(seg_hits) == 1
    # Button(role: .destructive) with Text("Delete") label and Button with .overlay{}.help("Favorite") MUST NOT fire
    help_hits = [f for f in swift_f if f.rule_id == "SWIFT-ICON-BUTTON-HELP"]
    assert help_hits == []

    # 6. Volatile DOM / fallback IDs (`dom-0`, `__root__/0/0`) MUST NOT cross-pair Cancel vs Save as VIS-JUMPING-ACTION
    empty_volatile = {
        "viewport": {"x": 0, "y": 0, "width": 1000, "height": 700},
        "elements": [
            {"id": "dom-0", "role": "button", "name": "Cancel", "rect": {"x": 40, "y": 20, "width": 80, "height": 32}},
            {"id": "__root__/0/0", "role": "button", "name": "Cancel", "rect": {"x": 40, "y": 60, "width": 80, "height": 32}},
        ],
    }
    pop_volatile = {
        "viewport": {"x": 0, "y": 0, "width": 1000, "height": 700},
        "elements": [
            {"id": "dom-0", "role": "button", "name": "Save", "rect": {"x": 860, "y": 20, "width": 80, "height": 32}},
            {"id": "__root__/0/0", "role": "button", "name": "Save", "rect": {"x": 860, "y": 60, "width": 80, "height": 32}},
        ],
    }
    vf, vm = live_visual_detectors.detect_jumping_action(empty_volatile, pop_volatile)
    assert vf == []
    assert vm["status"] == "SKIPPED"
