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
