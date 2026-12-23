"""Wave 1 Track 1D HIG tests:
- Zero Rule ID collisions across conformance/rules.py, conformance/grader.py, and guidelines/web/rules.yaml (BUG-08)
- Empty/unmeasured contrast returns None/null and contrastStatus == "UNMEASURED" (BUG-03)
- Live Web inspect GeometryNode extraction & measured failures (web.target.hit-area, a11y.name.missing, layout.clip, contrast.wcag-aa.text)
- Static analyze_ts_html catches web.a11y.div-click and web.focus.outline-none
- tier2 skips unsettled frames cleanly (SKIPPED / EXIT_INFRA=3) and supports faber-allow: + --baseline ratchet
- Unified audit CLI (`conformance/audit.py`) fails known-bad Web fixture (exit 1) and passes repaired fixture (exit 0)
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict

import pytest
from PIL import Image, ImageDraw

REPO_ROOT = Path(__file__).resolve().parents[2]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from conformance.analyzers import analyze_css, analyze_ts_html  # noqa: E402
from conformance.audit import run_unified_audit  # noqa: E402
from conformance.gate import run_gate  # noqa: E402
from conformance.grader import (  # noqa: E402
    GeometryNode,
    Rect,
    Verdict,
    extract_geometry_from_inspect,
    grade_bundle,
    grade_inspect_payload,
    grade_layer1_geometry,
    grade_layer2_contrast_and_entropy,
)
from conformance.guidelines import (  # noqa: E402
    load_crosswalk,
    load_platform_citations,
    load_platform_patterns,
    load_platform_rules,
    validate_rule_registry,
)
from conformance.rules import ALL_RULES  # noqa: E402
from conformance.tier2 import evaluate_tier2  # noqa: E402

GRADER_SCRIPT = REPO_ROOT / "conformance" / "grader.py"
AUDIT_SCRIPT = REPO_ROOT / "conformance" / "audit.py"


def _make_solid_png(path: Path, rgb: tuple[int, int, int] = (240, 244, 248), size: tuple[int, int] = (320, 240)) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    img = Image.new("RGB", size, rgb)
    draw = ImageDraw.Draw(img)
    # Add low-variance geometric header strip so frame is non-blank (entropy > 0.5) while card bg stays uniform
    for i in range(0, size[0], 16):
        draw.rectangle([i, 0, i + 8, 24], fill=(20 + (i % 120), 60, 140))
    img.save(path, format="PNG")
    return path


def _make_noisy_png(path: Path, size: tuple[int, int] = (320, 240)) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    img = Image.new("RGB", size)
    px = img.load()
    for y in range(size[1]):
        for x in range(size[0]):
            px[x, y] = (255 if (x + y) % 2 == 0 else 10, (x * 13) % 255, (y * 17) % 255)
    img.save(path, format="PNG")
    return path


# ---------------------------------------------------------------------------
# 1. Zero Rule ID Collisions & Guidelines Pack Integrity (BUG-08)
# ---------------------------------------------------------------------------


def test_zero_rule_id_collisions_and_crosswalk_integrity() -> None:
    report = validate_rule_registry()
    assert report["ok"] is True, f"Rule registry collision/validation errors: {report['errors']}"
    assert report["collisions"] == []

    # GEO-002 and GEO-003 must retain strictly distinct meanings in rules.py (relaunch & optical square)
    assert "relaunch" in ALL_RULES["GEO-002"].title.lower()
    assert "optical" in ALL_RULES["GEO-003"].title.lower()

    # Grader source must never emit GEO-002 or GEO-003 for clipping/CJK
    grader_src = (REPO_ROOT / "conformance" / "grader.py").read_text(encoding="utf-8")
    assert '"GEO-002"' not in grader_src
    assert '"GEO-003"' not in grader_src

    # Web rules & citations pack exists and resolves every citation
    web_rules = load_platform_rules("web")
    web_citations = load_platform_citations("web")
    web_patterns = load_platform_patterns("web")
    assert len(web_rules) >= 12
    assert len(web_patterns) == 9
    rule_ids = {r["id"] for r in web_rules}
    for required in (
        "web.target.hit-area",
        "a11y.name.missing",
        "layout.clip",
        "layout.cjk-truncation",
        "layout.cjk-leading",
        "contrast.wcag-aa.text",
        "web.a11y.div-click",
        "web.focus.outline-none",
    ):
        assert required in rule_ids, f"Missing required rule {required} in guidelines/web/rules.yaml"

    for rule in web_rules:
        cit = rule.get("official_citation")
        assert cit in web_citations, f"Missing citation {cit!r} for rule {rule['id']}"

    # Crosswalk defines 9 canonical patterns across all seven platforms
    crosswalk = load_crosswalk()
    assert len(crosswalk["patterns"]) == 9
    for pat in crosswalk["patterns"]:
        assert set(pat["platforms"]) == {"macos", "ios", "windows", "android", "harmony", "linux", "web"}


# ---------------------------------------------------------------------------
# 2. BUG-03 Fix: Empty / Unmeasured Contrast -> None / "UNMEASURED"
# ---------------------------------------------------------------------------


def test_contrast_unmeasured_returns_null_and_unmeasured_status(tmp_path: Path) -> None:
    uncolored_nodes = [
        GeometryNode(element_id="plain_box", role="section", rect=Rect(0, 0, 200, 100)),
    ]
    findings, metrics = grade_layer2_contrast_and_entropy(uncolored_nodes, None)
    assert findings == []
    assert metrics["checkedColorPairs"] == 0
    assert metrics["minTextRatio"] is None
    assert metrics["minUIRatio"] is None
    assert metrics["minApcaAbsLc"] is None
    assert metrics["contrastStatus"] == "UNMEASURED"

    # Bundle-level aggregation must also return null / UNMEASURED instead of 21.0
    bundle_dir = tmp_path / "bundle-unmeasured"
    (bundle_dir / "cells").mkdir(parents=True)
    img_path = _make_solid_png(bundle_dir / "cells" / "c1.png")
    geom_path = bundle_dir / "cells" / "c1.dom.json"
    geom_path.write_text(
        json.dumps(
            {
                "viewport": {"x": 0, "y": 0, "width": 320, "height": 240},
                "elements": [{"id": "box", "role": "section", "rect": {"x": 10, "y": 40, "width": 100, "height": 40}}],
            }
        ),
        encoding="utf-8",
    )
    (bundle_dir / "capture-manifest.json").write_text(
        json.dumps(
            {
                "platform": "web",
                "cells": [{"id": "c1", "image": "cells/c1.png", "geometry": "cells/c1.dom.json"}],
            }
        ),
        encoding="utf-8",
    )
    bundle_report = grade_bundle(bundle_dir)
    assert bundle_report["verdict"] == Verdict.PASS.value
    assert bundle_report["contrast"]["minTextRatio"] is None
    assert bundle_report["contrast"]["minUIRatio"] is None
    assert bundle_report["contrast"]["contrastStatus"] == "UNMEASURED"
    assert img_path.is_file()


def test_flattened_pixel_contrast_skips_high_variance_photo_and_samples_uniform_bg(tmp_path: Path) -> None:
    # Uniform background PNG: transparent bgColor falls back to flattened pixel sampling (#F0F4F8)
    uniform_png = _make_solid_png(tmp_path / "uniform.png", rgb=(240, 244, 248))
    low_contrast_node = GeometryNode(
        element_id="ghost_label",
        role="p",
        rect=Rect(20, 60, 120, 24),
        text="Muted",
        fg_color="#D0D4D8",
        bg_color="rgba(0, 0, 0, 0)",
    )
    findings, metrics = grade_layer2_contrast_and_entropy([low_contrast_node], uniform_png)
    assert metrics["checkedColorPairs"] == 1
    assert any(f.code == "contrast.wcag-aa.text" for f in findings)

    # High-variance noisy photo background: skipped as contrast.unverifiable (no false red badge)
    noisy_png = _make_noisy_png(tmp_path / "noisy.png")
    photo_node = GeometryNode(
        element_id="hero_caption",
        role="p",
        rect=Rect(20, 60, 120, 24),
        text="Hero Caption",
        fg_color="#FFFFFF",
        bg_color="transparent",
    )
    noisy_findings, noisy_metrics = grade_layer2_contrast_and_entropy([photo_node], noisy_png)
    assert not any(f.code == "contrast.wcag-aa.text" for f in noisy_findings)
    assert noisy_metrics["contrastStatus"] == "UNMEASURED"
    assert noisy_metrics["unverifiableCount"] == 1


# ---------------------------------------------------------------------------
# 3. Live inspect GeometryNode Extraction & Measured Web Failures
# ---------------------------------------------------------------------------


def test_live_inspect_geometry_triggers_measured_web_failures(tmp_path: Path) -> None:
    inspect_payload: Dict[str, Any] = {
        "session": "s-web-1",
        "epoch": 2,
        "snapshot": "p4",
        "revision": 1,
        "platform": "web",
        "consistency": "instrumented",
        "settle": "stable",
        "toPx": [1.0, 0.0, 0.0, 1.0, 0.0, 0.0],
        "viewport": {"x": 0, "y": 0, "width": 1280, "height": 800},
        "nodes": [
            {
                "ref": "@e1",
                "role": "button",
                "name": "",
                "text": "",
                "interactive": True,
                "enabled": True,
                "bounds": {"x": 20, "y": 20, "width": 18, "height": 18},
                "hit": {"x": 20, "y": 20, "width": 18, "height": 18},
                "fgColor": "#111111",
                "bgColor": "#FFFFFF",
                "visible": True,
            },
            {
                "ref": "@e2",
                "role": "section",
                "name": "Overflow container",
                "bounds": {"x": 40, "y": 60, "width": 300, "height": 80},
                "scrollWidth": 420,
                "clientWidth": 300,
                "visible": True,
            },
            {
                "ref": "@e3",
                "role": "p",
                "name": "Low contrast copy",
                "text": "Hard to read",
                "bounds": {"x": 40, "y": 160, "width": 220, "height": 24},
                "fgColor": "#777777",
                "bgColor": "#999999",
                "visible": True,
            },
            {
                "ref": "@e4",
                "role": "p",
                "name": "CJK cramped",
                "text": "中文排版需要足够行高…",
                "truncated": True,
                "bounds": {"x": 40, "y": 200, "width": 220, "height": 20},
                "fontSizePt": 14,
                "lineHeightPt": 15,
                "fgColor": "#111111",
                "bgColor": "#FFFFFF",
                "visible": True,
            },
        ],
    }

    nodes, viewport, meta = extract_geometry_from_inspect(inspect_payload)
    assert len(nodes) == 4
    assert viewport == Rect(0, 0, 1280, 800)
    assert meta["platform"] == "web"

    report = grade_inspect_payload(inspect_payload)
    assert report["verdict"] == Verdict.FAIL.value
    codes = {f["code"] for f in report["findings"]}
    assert "web.target.hit-area" in codes
    assert "a11y.name.missing" in codes
    assert "layout.clip" in codes
    assert "contrast.wcag-aa.text" in codes
    assert "layout.cjk-truncation" in codes
    assert "layout.cjk-leading" in codes
    assert "GEO-002" not in codes
    assert "GEO-003" not in codes
    assert all(f.get("confidence") == "measured" for f in report["findings"])

    # CLI --geometry-json works directly on inspect payload
    inspect_file = tmp_path / "inspect.json"
    inspect_file.write_text(json.dumps(inspect_payload), encoding="utf-8")
    proc = subprocess.run(
        [sys.executable, str(GRADER_SCRIPT), "--geometry-json", str(inspect_file), "--json"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 1
    cli_json = json.loads(proc.stdout)
    assert {f["code"] for f in cli_json["findings"]} == codes


def test_outer_clip_collapses_duplicate_child_clip_findings() -> None:
    nodes = [
        GeometryNode(
            element_id="outer_card",
            role="section",
            rect=Rect(1200, 20, 200, 100),
            container=Rect(0, 0, 1280, 800),
        ),
        GeometryNode(
            element_id="inner_child",
            role="p",
            text="Nested text",
            rect=Rect(1210, 30, 180, 40),
            container=Rect(1200, 20, 200, 100),
        ),
    ]
    findings = grade_layer1_geometry(nodes, viewport=Rect(0, 0, 1280, 800), platform="web")
    clip_findings = [f for f in findings if f.code == "layout.clip"]
    assert len(clip_findings) == 1
    assert clip_findings[0].element_id == "outer_card"


def test_analyze_ts_html_catches_div_click_and_outline_none(tmp_path: Path) -> None:
    tsx_path = tmp_path / "BadWidget.tsx"
    tsx_src = """
    export function BadWidget() {
      return (
        <div className="card" onClick={() => console.log("clicked")}>
          <button className="outline-none" aria-label="Save">Save</button>
        </div>
      );
    }
    """
    tsx_findings = analyze_ts_html(tsx_path, tsx_src)
    tsx_rules = {f.rule_id for f in tsx_findings}
    assert "web.a11y.div-click" in tsx_rules
    assert "web.focus.outline-none" in tsx_rules

    html_path = tmp_path / "bad.html"
    html_src = """<!doctype html>
    <html lang="en">
      <head><style>button:focus { outline: none; }</style></head>
      <body><span onclick="go()">Tap</span></body>
    </html>
    """
    html_findings = analyze_ts_html(html_path, html_src)
    html_rules = {f.rule_id for f in html_findings}
    assert "web.a11y.div-click" in html_rules
    assert "web.focus.outline-none" in html_rules

    # Inline faber-allow suppresses static rule cleanly
    allowed_tsx = tmp_path / "AllowedWidget.tsx"
    allowed_src = """
    export function AllowedWidget() {
      return (
        // faber-allow: web.a11y.div-click legacy wrapper delegating focus
        <div onClick={() => {}}>
          <button className="outline-none focus-visible:outline">Ok</button>
        </div>
      );
    }
    """
    allowed_findings = analyze_ts_html(allowed_tsx, allowed_src)
    assert allowed_findings == []


# ---------------------------------------------------------------------------
# 4. tier2 Unsettled Skip (EXIT_INFRA=3) + faber-allow: + --baseline Ratchet
# ---------------------------------------------------------------------------


def test_tier2_skips_unsettled_frames_and_supports_allow_and_baseline(tmp_path: Path) -> None:
    # Unsettled frame -> SKIPPED / EXIT_INFRA (3) even when require_tier2=True
    unsettled_dir = tmp_path / "unsettled"
    (unsettled_dir / "evidence").mkdir(parents=True)
    (unsettled_dir / "evidence" / "state-matrix.json").write_text(
        json.dumps(
            {
                "bundleId": "com.example.web",
                "windowTitle": "My Web App",
                "consistency": "unstable",
                "settle": "timeout",
                "settled": False,
                "states": {"multi_view": True},
            }
        ),
        encoding="utf-8",
    )
    status, findings, meta = evaluate_tier2(unsettled_dir, require_tier2=True)
    assert status == "SKIPPED"
    assert findings == []
    assert meta["reason"] == "UNSETTLED_FRAME"
    assert meta["exit_code"] == 3

    # Grader CLI on unsettled inspect payload returns exit 3 (EXIT_INFRA)
    unsettled_inspect = tmp_path / "unsettled-inspect.json"
    unsettled_inspect.write_text(
        json.dumps({"platform": "web", "consistency": "unstable", "settle": "timeout", "nodes": []}),
        encoding="utf-8",
    )
    proc = subprocess.run(
        [sys.executable, str(GRADER_SCRIPT), "--geometry-json", str(unsettled_inspect), "--json"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 3
    assert json.loads(proc.stdout)["verdict"] == "SKIPPED"

    # faber-allow: and --baseline ratchet in tier2
    allow_dir = tmp_path / "tier2-allow"
    (allow_dir / "evidence").mkdir(parents=True)
    state_payload = {
        "bundleId": "com.example.web",
        "windowTitle": "My Web App",
        "states": {
            "multi_view": True,
            "populated_scrolled": True,
            "interactive": True,
            "light_mode": True,
            "dark_mode": True,
        },
        "contrast": {"minTextRatio": 2.4, "minUIRatio": 4.0},
        "minFrameEntropy": 3.2,
    }
    (allow_dir / "evidence" / "state-matrix.json").write_text(json.dumps(state_payload), encoding="utf-8")
    (allow_dir / "evidence" / "feature-parity-ledger.json").write_text(
        json.dumps({"entries": [{"id": "hero", "aligned": True, "status": "PASS"}]}),
        encoding="utf-8",
    )

    # Baseline captures initial VIS-002 finding, then suppresses it
    s_fail, f_fail, _ = evaluate_tier2(allow_dir, require_tier2=True)
    assert s_fail == "FAIL"
    assert any(f.rule_id == "VIS-002" for f in f_fail)

    baseline_path = tmp_path / "tier2-baseline.json"
    baseline_path.write_text(json.dumps({"findings": [f.to_dict() for f in f_fail]}), encoding="utf-8")
    s_ratchet, f_ratchet, meta_ratchet = evaluate_tier2(allow_dir, require_tier2=True, baseline_path=baseline_path)
    assert s_ratchet == "PASS"
    assert f_ratchet == []
    assert meta_ratchet["baseline_suppressed"] == len(f_fail)

    # faber-allow inside state-matrix suppresses with muted record
    state_payload["faberAllow"] = [{"rule": "VIS-002", "reason": "legacy hero badge"}]
    (allow_dir / "evidence" / "state-matrix.json").write_text(json.dumps(state_payload), encoding="utf-8")
    s_allow, f_allow, meta_allow = evaluate_tier2(allow_dir, require_tier2=True)
    assert s_allow == "PASS"
    assert f_allow == []
    assert meta_allow["suppressed"][0]["rule_id"] == "VIS-002"
    assert meta_allow["suppressed"][0]["reason"] == "legacy hero badge"


# ---------------------------------------------------------------------------
# 5. End-to-End Unified Web Audit (`conformance/audit.py`)
# ---------------------------------------------------------------------------


def test_unified_web_audit_bad_fails_and_repaired_passes(tmp_path: Path) -> None:
    bad_dir = tmp_path / "web-bad"
    bad_dir.mkdir()
    (bad_dir / "index.html").write_text(
        """<!doctype html>
<html lang="en">
<head>
  <style>
    :root { --bg: #ffffff; --fg: #111111; color-scheme: light dark; }
    button:focus { outline: none; }
  </style>
</head>
<body>
  <main>
    <div onClick="openPanel()">Open</div>
  </main>
</body>
</html>
""",
        encoding="utf-8",
    )
    bad_inspect = tmp_path / "bad-inspect.json"
    bad_inspect.write_text(
        json.dumps(
            {
                "platform": "web",
                "consistency": "instrumented",
                "settle": "stable",
                "viewport": {"x": 0, "y": 0, "width": 1280, "height": 800},
                "nodes": [
                    {
                        "ref": "@e1",
                        "role": "button",
                        "name": "",
                        "interactive": True,
                        "bounds": {"x": 16, "y": 16, "width": 18, "height": 18},
                        "hit": {"x": 16, "y": 16, "width": 18, "height": 18},
                        "fgColor": "#111111",
                        "bgColor": "#FFFFFF",
                        "visible": True,
                    },
                    {
                        "ref": "@e2",
                        "role": "p",
                        "name": "Low contrast",
                        "text": "Faint text",
                        "bounds": {"x": 16, "y": 60, "width": 200, "height": 24},
                        "fgColor": "#777777",
                        "bgColor": "#999999",
                        "visible": True,
                    },
                    {
                        "ref": "@e3",
                        "role": "section",
                        "name": "Overflow",
                        "bounds": {"x": 16, "y": 100, "width": 300, "height": 40},
                        "scrollWidth": 360,
                        "clientWidth": 300,
                        "visible": True,
                    },
                ],
            }
        ),
        encoding="utf-8",
    )

    proc_bad = subprocess.run(
        [
            sys.executable,
            str(AUDIT_SCRIPT),
            "--static",
            "--live",
            "--platform",
            "web",
            "--target",
            str(bad_dir),
            "--geometry-json",
            str(bad_inspect),
            "--strict",
            "--json",
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc_bad.returncode == 1
    bad_receipt = json.loads(proc_bad.stdout)
    assert bad_receipt["verdict"] == "FAIL"
    assert bad_receipt["exitCode"] == 1
    bad_ids = {f["ruleId"] for f in bad_receipt["findings"]}
    assert {
        "web.a11y.div-click",
        "web.focus.outline-none",
        "web.target.hit-area",
        "a11y.name.missing",
        "contrast.wcag-aa.text",
        "layout.clip",
    } <= bad_ids

    # Repaired Web fixture + clean inspect -> PASS (exit 0)
    good_dir = tmp_path / "web-good"
    good_dir.mkdir()
    (good_dir / "index.html").write_text(
        """<!doctype html>
<html lang="en">
<head>
  <style>
    :root { --bg: #ffffff; --fg: #111111; --accent: #1d4ed8; color-scheme: light dark; }
    button:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
  </style>
</head>
<body>
  <main>
    <button type="button">Open</button>
  </main>
</body>
</html>
""",
        encoding="utf-8",
    )
    good_inspect = tmp_path / "good-inspect.json"
    good_inspect.write_text(
        json.dumps(
            {
                "platform": "web",
                "consistency": "instrumented",
                "settle": "stable",
                "viewport": {"x": 0, "y": 0, "width": 1280, "height": 800},
                "nodes": [
                    {
                        "ref": "@e1",
                        "role": "button",
                        "name": "Open",
                        "interactive": True,
                        "bounds": {"x": 16, "y": 16, "width": 44, "height": 36},
                        "hit": {"x": 16, "y": 16, "width": 44, "height": 36},
                        "fgColor": "#111111",
                        "bgColor": "#FFFFFF",
                        "isUIComponent": True,
                        "visible": True,
                    },
                    {
                        "ref": "@e2",
                        "role": "p",
                        "name": "Readable",
                        "text": "Clear text",
                        "bounds": {"x": 16, "y": 64, "width": 200, "height": 24},
                        "fgColor": "#111111",
                        "bgColor": "#FFFFFF",
                        "visible": True,
                    },
                ],
            }
        ),
        encoding="utf-8",
    )

    proc_good = subprocess.run(
        [
            sys.executable,
            str(AUDIT_SCRIPT),
            "--static",
            "--live",
            "--platform",
            "web",
            "--target",
            str(good_dir),
            "--geometry-json",
            str(good_inspect),
            "--strict",
            "--json",
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc_good.returncode == 0, proc_good.stdout + proc_good.stderr
    good_receipt = json.loads(proc_good.stdout)
    assert good_receipt["verdict"] == "PASS"
    assert good_receipt["exitCode"] == 0
    assert good_receipt["findings"] == []

    # Confidence rule: inferred/advisory findings never cause exit 1 even under --strict
    advisory_receipt = run_unified_audit(
        target_path=good_dir,
        platform="web",
        static=True,
        live=False,
        rubric=True,
        strict=True,
        advisory_findings=[{"ruleId": "advisory.visual-hierarchy", "message": "Consider stronger focal contrast"}],
    )
    assert advisory_receipt["verdict"] == "PASS"
    assert advisory_receipt["exitCode"] == 0
    assert advisory_receipt["summary"]["advisoryCount"] == 1
    assert advisory_receipt["findings"][0]["confidence"] == "advisory"

    # Inline faber-allow surfaces muted suppressed item with reason
    allow_dir = tmp_path / "web-allow"
    allow_dir.mkdir()
    (allow_dir / "Card.tsx").write_text(
        """export function Card() {
  // faber-allow: web.a11y.div-click delegated keyboard wrapper
  return <div onClick={() => {}}>Card</div>;
}
""",
        encoding="utf-8",
    )
    allow_receipt = run_unified_audit(target_path=allow_dir, platform="web", static=True, live=False, strict=True)
    assert allow_receipt["verdict"] == "PASS"
    assert allow_receipt["exitCode"] == 0
    assert allow_receipt["summary"]["suppressedCount"] == 1
    assert allow_receipt["suppressed"][0]["ruleId"] == "web.a11y.div-click"
    assert "delegated keyboard wrapper" in allow_receipt["suppressed"][0]["reason"]

    # Baseline ratchet suppresses legacy debt across static + live
    baseline_file = tmp_path / "audit-baseline.json"
    baseline_file.write_text(json.dumps(bad_receipt), encoding="utf-8")
    ratchet_receipt = run_unified_audit(
        target_path=bad_dir,
        inspect_payload=json.loads(bad_inspect.read_text(encoding="utf-8")),
        platform="web",
        static=True,
        live=True,
        strict=True,
        baseline_path=baseline_file,
    )
    assert ratchet_receipt["verdict"] == "PASS"
    assert ratchet_receipt["exitCode"] == 0
    assert ratchet_receipt["baseline"]["suppressedCount"] == len(bad_receipt["findings"])


def test_unified_baseline_occurrences_are_scoped_and_lossless() -> None:
    from conformance.audit import _baseline_row
    from conformance.core_adapter import evaluate

    base = {"ruleId": "web.name", "source": "live", "elementId": "a|b,c\n示例", "cellId": "dark",
            "snippet": "label", "metrics": {"size": 4.0}}
    equivalent = {"code": "web.name", "element_id": "a|b,c\n示例", "cell_id": "dark",
                  "message": "label", "metrics": {"size": 4}}
    rows = [
        _baseline_row({**equivalent, "metrics": {"size": 4.1}}),
        _baseline_row({**equivalent, "cell_id": "light"}),
        _baseline_row(equivalent, protected=True),
        _baseline_row({**equivalent, "confidence": "inferred"}),
        _baseline_row(equivalent),
        _baseline_row(equivalent),
    ]
    result = evaluate("baseline-pair", 1, _baseline_row(base), *rows)
    assert result == {"waived": [False, False, False, False, True, False], "resolved": 0}
