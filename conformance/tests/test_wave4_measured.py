"""Wave 4 runtime regressions using the public inspect, bundle, CLI and state-matrix paths."""

import json
from pathlib import Path
import subprocess
import sys

import pytest
from PIL import Image, ImageDraw

from conformance.grader import grade_bundle, grade_inspect_payload
from conformance.runner import _manifest_from_driver_receipt
from conformance.tier2 import MANDATORY_STATES, evaluate_tier2


def rect(x=0, y=0, w=48, h=48):
    return {"x": x, "y": y, "width": w, "height": h}


def button(key="save", **fields):
    return {"ref": key, "role": "button", "name": "Save", "bounds": rect(), "interactive": True, **fields}


def codes(report):
    return [(item["code"], item["element_id"]) for item in report["findings"]]


def run_grader(source: Path, expected_exit: int):
    process = subprocess.run(
        [sys.executable, "-m", "conformance.grader", "--inspect-json", str(source), "--json"],
        capture_output=True, text=True, cwd=Path(__file__).resolve().parents[2],
    )
    assert process.returncode == expected_exit, process.stdout + process.stderr
    return json.loads(process.stdout)


@pytest.mark.parametrize("platform,floor", [
    ("macos", 28), ("ios", 44), ("android", 48), ("harmony", 48),
    ("harmonyos", 48), ("web", 24), ("windows", 28), ("linux", 24),
])
def test_target_floors_use_action_bounds_and_logical_units(platform, floor):
    payload = {"platform": platform, "toPx": [3, 0, 0, 3, 0, 0], "nodes": [
        button("small", hit=rect(h=floor - 1), allocatedHeight=floor - 1),
        button("good", bounds=rect(w=12, h=12), hit=rect(w=floor, h=floor), allocatedHeight=floor),
        button("disabled", enabled=False, name="", hit=rect(w=5, h=5), bounds=rect(h=5)),
        button("hidden", visible=False, name="", hit=rect(w=5, h=5), bounds=rect(h=5)),
    ]}
    report = grade_inspect_payload(payload)
    assert report["exitCodeHint"] == 1
    canonical = "harmony" if platform == "harmonyos" else platform
    assert codes(report) == [(f"{canonical}.target.hit-area", "small")]
    payload["nodes"].pop(0)
    assert grade_inspect_payload(payload)["findings"] == []


def test_touch_and_glyph_exceptions():
    payload = {"platform": "windows", "inputMode": "touch", "nodes": [
        button("pointer", hit=rect(w=32)), button("native-glyph-only", bounds=rect(w=12, h=12)),
    ]}
    assert codes(grade_inspect_payload(payload)) == [("windows.target.hit-area", "pointer")]
    payload["inputMode"] = "pointer"
    assert grade_inspect_payload(payload)["verdict"] == "PASS"


def test_declared_rows_only_alignment_overlap_and_measurement_guards():
    a = button("a", bounds=rect(0, 0))
    b = button("b", bounds=rect(12, 2))
    payload = {"platform": "linux", "nodes": [a, b, {
        "ref": "window-title", "role": "label", "widgetType": "AdwWindowTitle",
        "bounds": rect(80, 13), "rowGroup": "header",
    }]}
    assert grade_inspect_payload(payload)["findings"] == []
    a["row_group"] = b["rowGroup"] = "header"
    report = grade_inspect_payload(payload)
    assert codes(report) == [("layout.row-alignment", "header"), ("layout.sibling-overlap", "a")]
    assert report["findings"][0]["legacy_alias"] == "GEO-001"
    assert report["findings"][0]["metrics"]["midy_spread_pt"] == 2
    b.update(bounds=rect(48, 1))
    assert grade_inspect_payload(payload)["findings"] == []


def test_out_of_order_ancestor_refs_collapse_only_matching_clips():
    payload = {"platform": "web", "viewport": rect(w=100, h=100), "nodes": [
        button("leaf", parentRef="inner", bounds=rect(88, 4), hit=rect(88, 4, 18, 18), name=""),
        {"ref": "inner", "parentRef": "outer", "bounds": rect(84, 2, 65, 65)},
        {"ref": "outer", "bounds": rect(80, 0, 72, 72)},
        {"ref": "peer", "bounds": rect(80, 0, 72, 72)},
    ]}
    assert codes(grade_inspect_payload(payload)) == [
        ("layout.clip", "outer"), ("layout.clip", "peer"),
        ("web.target.hit-area", "leaf"), ("a11y.name.missing", "leaf"),
    ]
    payload["nodes"][2]["visible"] = False
    assert codes(grade_inspect_payload(payload)) == [("layout.clip", "peer")]


def test_clip_exceptions_intentional_scrolling_and_vertical_clipping():
    scroll = {
        "ref": "scroll", "bounds": rect(w=100, h=100), "overflowX": "auto",
        "scrollWidth": 180, "clientWidth": 100,
        "children": [{"ref": "item", "bounds": rect(120, 12)}],
    }
    payload = {"platform": "web", "viewport": rect(w=100, h=100), "nodes": [scroll]}
    assert codes(grade_inspect_payload(payload)) == []
    scroll.update(overflowY="hidden", scrollHeight=150, clientHeight=100)
    assert codes(grade_inspect_payload(payload)) == [("layout.clip", "scroll")]


def test_document_scrolling_exempts_only_its_axis_and_keeps_local_clips():
    viewport = rect(w=360, h=700)
    main = {"ref": "main", "role": "main", "bounds": rect(w=360, h=1400)}
    payload = {"platform": "web", "viewport": viewport, "nodes": [main]}
    assert codes(grade_inspect_payload(payload)) == [("layout.clip", "main")]
    root = {"ref": "doc", "role": "document", "bounds": viewport, "overflowY": "auto",
            "scrollHeight": 1400, "clientHeight": 700, "scrollWidth": 360, "clientWidth": 360}
    main["parentRef"] = "doc"
    payload["nodes"].insert(0, root)
    assert codes(grade_inspect_payload(payload)) == []
    main["bounds"]["y"] = -300
    assert codes(grade_inspect_payload(payload)) == []
    main["bounds"]["width"] = 370
    assert codes(grade_inspect_payload(payload)) == [("layout.clip", "main")]
    main["bounds"]["width"] = 360
    payload["nodes"].extend([
        {"ref": "panel", "parentRef": "main", "bounds": rect(0, 900), "overflowY": "hidden"},
        button("cut", bounds=rect(0, 920), parentRef="panel"),
        button("fixed", bounds=rect(0, 680)),
    ])
    assert codes(grade_inspect_payload(payload)) == [("layout.clip", "cut"), ("layout.clip", "fixed")]


def test_cjk_requires_measured_truncation_and_respects_named_navigation_heading():
    payload = {"platform": "ios", "nodes": [
        {"ref": "named", "role": "navigationTitle", "name": "全部设置", "text": "全部…", "truncated": True},
        {"ref": "unnamed", "role": "heading", "name": "", "text": "全部…", "truncated": True},
        {"ref": "body", "role": "label", "text": "正在加载…", "fontSizePt": 20, "lineHeightPt": 27},
        {"ref": "small", "role": "paragraph", "name": "中文", "fontSizePt": 20, "lineHeightPt": 26},
        {"ref": "decorative", "role": "img", "alt": ""},
    ]}
    assert codes(grade_inspect_payload(payload)) == [
        ("layout.cjk-truncation", "unnamed"), ("layout.cjk-leading", "small"),
    ]


def test_guest_declared_safe_area_and_hinge_are_measured_in_logical_units():
    payload = {"platform": "android", "viewport": rect(w=720, h=640), "safeAreaInsets": {"top": 30},
               "hinge": rect(354, 0, 12, 640), "nodes": [
                   button("top", hit=rect()), button("across", hit=rect(349, 64)),
                   button("aligned", hit=rect(366, 30)), button("edge", hit=rect(), ignoresSafeArea=True),
               ]}
    expected = [("layout.safe-area", "top"), ("layout.safe-area", "across")]
    assert codes(grade_inspect_payload(payload)) == expected
    payload.update(hinge={"occlusionRect": payload["hinge"]}, safeArea=rect(0, 30, 720, 610))
    del payload["safeAreaInsets"]
    assert codes(grade_inspect_payload(payload)) == expected
    payload["nodes"].append({
        "role": "FoldingFeature", "name": "hinge", "interactive": False,
        "enabled": False, "bounds": payload.pop("hinge")["occlusionRect"],
    })
    assert codes(grade_inspect_payload(payload)) == expected


def test_gtk_active_high_contrast_adwaita_height_popover_and_settle():
    payload = {
        "platform": "linux", "appearance": "high-contrast", "font_cjk_verified": True,
        "requestedWindowSize": rect(w=300, h=200), "settledWindowSize": rect(w=300, h=203),
        "viewport": rect(w=300, h=203), "nodes": [
            button("styled", allocatedHeight=30, cssMinHeight=26, adwaitaDefaultHeightPx=34),
            button("default", allocatedHeight=30, adwaitaDefaultHeightPx=34),
            {"ref": "menu", "role": "GtkPopover", "bounds": rect(280, 20)},
            {"ref": "text", "role": "label", "bounds": rect(), "fgColor": "#000", "bgColor": "#fff",
             "activeStyle": {"fgColor": "#ddd", "bgColor": "#fff"}},
        ],
    }
    assert set(codes(grade_inspect_payload(payload))) == {
        ("linux.target.hit-area", "styled"), ("linux.popover.containment", "menu"),
        ("linux.window.settle", "window"), ("contrast.wcag-aa.text", "text"), ("contrast.apca.text", "text"),
    }
    payload["settledWindowSize"]["height"] = 202
    payload["nodes"][0]["allocatedHeight"] = 34
    payload["nodes"][2]["bounds"] = rect(252, 20)
    payload["nodes"][3]["activeStyle"]["fgColor"] = "#000"
    assert grade_inspect_payload(payload)["verdict"] == "PASS"


def test_guest_font_failure_is_infrastructure_across_runner_manifest_and_cli(tmp_path):
    manifest = _manifest_from_driver_receipt(
        "linux", {"font_cjk_verified": False, "captures": [{"cell": "desktop"}]}, tmp_path,
    )
    assert manifest["font_cjk_verified"] is False
    path = tmp_path / "capture-manifest.json"
    path.write_text(json.dumps(manifest))
    inspect_file = tmp_path / "inspect.json"
    inspect_file.write_text(json.dumps({"platform": "linux", "availableFonts": ["Cantarell"], "nodes": [button(name="")]}))
    for report in [grade_bundle(tmp_path), run_grader(inspect_file, 3)]:
        assert report["reason"] == "linux.font.cjk-missing"
        assert report["exitCodeHint"] == 3
        assert report["findings"] == []
        assert report["contrast"]["minTextRatio"] is None


def test_guest_font_probe_survives_filtering_and_zero_area_application_root():
    child = button(role="push button", bounds=rect(h=20), fontCJKVerified=False)
    payload = {"platform": "linux", "nodes": [
        {"role": "application", "visible": False, "bounds": rect(w=0, h=0), "children": [child]},
    ]}
    assert grade_inspect_payload(payload)["reason"] == "linux.font.cjk-missing"
    child["fontCJKVerified"] = "false"
    assert grade_inspect_payload(payload)["reason"] == "INVALID_FONT_PROBE"
    child["fontCJKVerified"] = True
    assert codes(grade_inspect_payload(payload)) == [("linux.target.hit-area", "save")]


def test_translucent_styles_sample_mapped_clean_pixels_and_flatten_foreground(tmp_path):
    image = Image.new("RGB", (200, 80), "black")
    draw = ImageDraw.Draw(image)
    draw.rectangle((100, 0, 199, 79), fill="white")
    draw.rectangle((111, 17, 116, 39), fill="black")  # foreground stroke
    image.save(tmp_path / "clean.png")
    payload = {"platform": "web", "frame": {
        "toPx": [2, 0, 0, 2, 100, 0], "clean": {"image": "clean.png", "px": [200, 80]},
        "som": {"image": "not-used.png"},
    }, "nodes": [
        {"ref": "faint", "role": "label", "bounds": rect(0, 0, 50, 40),
         "fgColor": "#00000040", "bgColor": "rgba(0,0,0,0.2)"},
        {"ref": "opaque", "role": "label", "bounds": rect(0, 0, 50, 40),
         "fgColor": "rgb(0, 0, 0)", "bgColor": "transparent"},
        {"ref": "offscreen", "role": "label", "bounds": rect(200, 100), "fgColor": "#fff"},
    ]}
    path = tmp_path / "inspect.json"
    path.write_text(json.dumps(payload))
    report = run_grader(path, 1)
    assert report["contrast"]["flattenedPixelPairs"] == 2
    assert report["contrast"]["unverifiable"] == [
        {"code": "contrast.unverifiable", "elementId": "offscreen", "reason": "NO_VISIBLE_PIXELS"},
    ]
    assert report["contrast"]["minTextRatio"] == pytest.approx(1.84, abs=0.01)
    assert {item["element_id"] for item in report["findings"]} == {"faint"}
    assert grade_inspect_payload(payload)["contrast"]["contrastStatus"] == "UNMEASURED"
    payload["frame"]["clean"]["px"] = [100, 40]
    path.write_text(json.dumps(payload))
    assert run_grader(path, 3)["reason"] == "IMAGE_SIZE_MISMATCH"


def test_mixed_bundle_never_marks_missing_or_unsettled_capture_as_pass(tmp_path):
    cells = [{"id": "ok", "nodes": [button()]}, {"id": "unstable", "geometry": "geometry.json", "settle": "stable"}]
    manifest = {"platform": "web", "cells": cells}
    source = tmp_path / "geometry.json"
    source.write_text(json.dumps({"settle": "timeout", "nodes": [button(name="")]}))
    report = grade_bundle(tmp_path, manifest_data=manifest)
    assert report["exitCodeHint"] == 3
    assert report["reason"] == "UNSETTLED_FRAME"
    assert [cell["verdict"] for cell in report["cells"]] == ["PASS", "SKIPPED"]
    assert report["findings"] == []
    for name in ("absent.json", "../outside.json"):
        cells[1]["geometry"] = name
        assert grade_bundle(tmp_path, manifest_data=manifest)["exitCodeHint"] == 3
    source.write_text(json.dumps({"frame": {"clean": {"image": "missing.png"}}}))
    cells[1]["geometry"] = "geometry.json"
    assert grade_bundle(tmp_path, manifest_data=manifest)["reason"] == "IMAGE_MISSING"


def test_state_matrix_rechecks_cells_and_ratcheting_never_hides_new_debt(tmp_path):
    data = {"platform": "linux", "bundleId": "org.example.app", "windowTitle": "Documents",
            "states": dict.fromkeys(MANDATORY_STATES, True), "cells": [
                {"id": "light", "nodes": [button(allocatedHeight=20)]},
            ]}
    path = tmp_path / "state-matrix.json"
    path.write_text(json.dumps(data))
    (tmp_path / "feature-parity-ledger.json").write_text(json.dumps({"entries": [{"id": "save", "aligned": True, "status": "PASS"}]}))
    status, findings, meta = evaluate_tier2(tmp_path, require_tier2=True)
    assert status == "FAIL"
    assert [(f.rule_id, f.snippet) for f in findings] == [("linux.target.hit-area", "light:save")]
    assert meta["summary"]["elementsInspected"] == 1
    baseline = tmp_path / "baseline.json"
    baseline.write_text(json.dumps({"findings": [f.to_dict() for f in findings]}))
    data["cells"].insert(0, {"id": "dark", "nodes": [button(allocatedHeight=20)]})
    path.write_text(json.dumps(data))
    _, findings, meta = evaluate_tier2(tmp_path, baseline_path=baseline)
    assert meta["baseline_suppressed"] == 1
    assert [f.snippet for f in findings] == ["dark:save"]
    data["cells"][0]["font_cjk_verified"] = False
    path.write_text(json.dumps(data))
    status, findings, meta = evaluate_tier2(tmp_path)
    assert (status, findings, meta["exit_code"]) == ("SKIPPED", [], 3)


@pytest.mark.parametrize("metadata,reason", [
    ({"status": "OFFLINE"}, "OFFLINE"),
    ({"frame": {"settled": False}}, "UNSETTLED_FRAME"),
    ({"toPx": [0, 0, 0, 0, 0, 0]}, "INVALID_TRANSFORM"),
    ({"toPx": [1, 0, "NaN", 1, 0, 0]}, "INVALID_TRANSFORM"),
    ({"nodes": [{"role": "button", "bounds": rect(w=float("inf"))}]}, "INVALID_GEOMETRY"),
    ({"nodes": [{}]}, "INVALID_GEOMETRY"),
    ({"nodes": [button(bounds=rect(w=-1))]}, "INVALID_GEOMETRY"),
    ({"nodes": [button(hit=rect(h=-1))]}, "INVALID_GEOMETRY"),
])
def test_invalid_evidence_never_yields_a_measured_finding(metadata, reason):
    report = grade_inspect_payload({"platform": "web", "nodes": [button(name="")], **metadata})
    assert report["exitCodeHint"] == 3
    assert report["reason"] == reason
    assert report["findings"] == []
    assert report["contrast"]["contrastStatus"] == "UNMEASURED"


def test_runtime_registers_unique_platform_fixes_and_citations():
    from conformance.audit import run_unified_audit
    from conformance.guidelines import PLATFORMS, load_platform_citations, load_platform_rules

    for platform in PLATFORMS:
        node = button(name="", bounds=rect(h=10), hit=rect(h=10), fgColor="#ddd", bgColor="#fff")
        report = run_unified_audit(platform=platform, static=False, live=True, inspect_payload={"nodes": [node]})
        ids = {r.get("engine_id", r["id"]): r["id"] for r in load_platform_rules(platform)}
        assert report["exitCode"] == 1
        assert {row["ruleId"] for row in report["findings"]} == {
            f"{platform}.target.hit-area", ids["a11y.name.missing"],
            ids["contrast.wcag-aa.text"], ids["contrast.apca.text"],
        }
        citations = load_platform_citations(platform)
        assert all(row["officialCitation"] in citations and row["nativeFix"] for row in report["findings"])


def test_image_only_matrix_exposes_blank_frame_without_inventing_a_color_pair(tmp_path):
    Image.new("RGB", (40, 40), "white").save(tmp_path / "light.png")
    report = grade_bundle(tmp_path, manifest_data={"platform": "macos", "states": {"light_mode": "light.png"}})
    assert report["verdict"] == "FAIL"
    assert report["findings"][0]["code"] == "VIS-002"
    assert report["findings"][0]["cell_id"] == "light_mode"
    assert report["contrast"]["minTextRatio"] is None
    assert report["contrast"]["checkedColorPairs"] == 0


def test_required_image_states_recheck_real_frames_and_missing_files(tmp_path):
    data = {"bundleId": "org.example.app", "windowTitle": "Documents",
            "states": dict.fromkeys(MANDATORY_STATES, "frame.png")}
    (tmp_path / "state-matrix.json").write_text(json.dumps(data))
    (tmp_path / "feature-parity-ledger.json").write_text(json.dumps({"entries": [{"id": "frame", "aligned": True, "status": "PASS"}]}))
    path = tmp_path / "frame.png"
    Image.new("RGB", (40, 40), "white").save(path)
    status, findings, meta = evaluate_tier2(tmp_path, require_tier2=True)
    assert status == "FAIL"
    assert [f.rule_id for f in findings] == ["VIS-002"] * len(MANDATORY_STATES)
    assert meta["summary"]["totalCells"] == len(MANDATORY_STATES)
    path.unlink()
    status, findings, meta = evaluate_tier2(tmp_path, require_tier2=True)
    assert (status, findings, meta["exit_code"], meta["reason"]) == ("SKIPPED", [], 3, "IMAGE_MISSING")


def test_bundle_platform_fallback_and_mismatches_in_cells_and_geometry(tmp_path):
    cell = {"nodes": [button(hit=rect(h=30))]}
    manifest = {"cells": [cell]}
    assert grade_inspect_payload({**cell, "os": "web"}, platform_override="ios")["reason"] == "PLATFORM_MISMATCH"
    (tmp_path / "state-matrix.json").write_text(json.dumps({
        "platform": "ios", "bundleId": "org.example.app", "windowTitle": "Documents",
        "states": dict.fromkeys(MANDATORY_STATES, True),
    }))
    (tmp_path / "capture-manifest.json").write_text(json.dumps(manifest))
    (tmp_path / "feature-parity-ledger.json").write_text(json.dumps({"entries": [{"id": "save", "aligned": True, "status": "PASS"}]}))
    assert [f.rule_id for f in evaluate_tier2(tmp_path)[1]] == ["ios.target.hit-area"]
    assert codes(grade_bundle(tmp_path, manifest_data=manifest, platform_override="ios")) == [
        ("ios.target.hit-area", "save"),
    ]
    for layer in (manifest, cell, cell.setdefault("geometry", {})):
        layer["platform"] = "web"
        report = grade_bundle(tmp_path, manifest_data=manifest, platform_override="ios")
        assert (report["reason"], report["exitCodeHint"]) == ("PLATFORM_MISMATCH", 3)
        del layer["platform"]
    manifest["platform"] = "harmonyos"
    assert codes(grade_bundle(tmp_path, manifest_data=manifest, platform_override="harmony")) == [
        ("harmony.target.hit-area", "save"),
    ]


def test_combined_gate_charges_runtime_budget_once_and_rejects_worse_measurement(tmp_path):
    from conformance.gate import run_gate

    node = button(allocatedHeight=18)
    data = {"platform": "linux", "bundleId": "org.example.app", "windowTitle": "Library",
            "states": dict.fromkeys(MANDATORY_STATES, True), "cells": [{"id": "full", "nodes": [node]}]}
    matrix = tmp_path / "state-matrix.json"
    matrix.write_text(json.dumps(data))
    (tmp_path / "feature-parity-ledger.json").write_text(json.dumps({"entries": [{"id": "full", "aligned": True, "status": "PASS"}]}))
    initial = run_gate(tmp_path, strict=True, require_tier2=True)
    assert [f["rule_id"] for f in initial["findings"]] == ["linux.target.hit-area"]
    baseline = tmp_path / "baseline.json"
    baseline.write_text(json.dumps(initial))
    repeated = run_gate(tmp_path, baseline_path=baseline, require_tier2=True)
    assert repeated["verdict"] == repeated["tiers"]["tier2"] == "PASS"
    assert repeated["baseline"]["suppressed_count"] == 1
    node["allocatedHeight"] = 12
    matrix.write_text(json.dumps(data))
    worse = run_gate(tmp_path, baseline_path=baseline, require_tier2=True)
    assert worse["verdict"] == worse["tiers"]["tier2"] == "FAIL"
    assert worse["baseline"]["suppressed_count"] == 0
