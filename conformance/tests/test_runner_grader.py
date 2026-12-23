"""Comprehensive tests for Faber Wave 2-B: runner, grader, harvest, and macOS/Web capture drivers."""

from __future__ import annotations

import hashlib
import json
import shutil
from pathlib import Path
from typing import Any, Dict, List, Sequence

import pytest
from PIL import Image, ImageDraw

from conformance.grader import (
    GeometryNode,
    Rect,
    Verdict,
    apca_lc,
    combine_verdicts,
    compute_dhash,
    compute_image_entropy,
    grade_bundle,
    grade_layer1_geometry,
    grade_layer2_contrast_and_entropy,
    grade_layer3_dhash,
    hamming_distance,
    wcag_contrast_ratio,
)
from conformance.harvest import (
    harvest_specs,
    parse_gir,
    parse_maven_metadata,
    parse_mdn_bcd,
    parse_swiftinterface,
)
from conformance.runner import LIFECYCLE_ORDER, AuditRunner, LifecyclePhase
from conformance.tier2 import evaluate_tier2
from stacks.macos.capture import SPARSE_8_CELLS, CommandResult, capture_macos
from stacks.web.capture import capture_web


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------


def _make_rich_png(path: Path, *, seed: int = 0, width: int = 160, height: int = 120) -> Path:
    """Create a structured non-blank PNG with high Shannon entropy and distinct dHash."""
    path.parent.mkdir(parents=True, exist_ok=True)
    img = Image.new("RGB", (width, height), (240, 244, 248))
    draw = ImageDraw.Draw(img)
    for i in range(0, width, 16):
        c = (30 + ((i + seed * 37) % 180), 60 + ((i * 2 + seed * 19) % 160), 110 + ((i * 3) % 120))
        draw.rectangle([i, 0, i + 12, height], fill=c)
    for j in range(0, height, 20):
        draw.line([(0, j), (width, j + ((seed * 11) % 30))], fill=(15, 25, 40), width=3)
    draw.ellipse([20 + (seed % 20), 20, 90 + (seed % 20), 90], fill=(220, 80, 50), outline=(10, 10, 10))
    img.save(path, format="PNG")
    return path


def _make_solid_png(path: Path, color: tuple[int, int, int] = (255, 255, 255)) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    Image.new("RGB", (120, 80), color).save(path, format="PNG")
    return path


def _make_inverted_png(path: Path, width: int = 160, height: int = 120) -> Path:
    """Create a drastically different high-contrast horizontal gradient PNG for dHash FAIL testing."""
    path.parent.mkdir(parents=True, exist_ok=True)
    img = Image.new("RGB", (width, height))
    pixels = img.load()
    for y in range(height):
        for x in range(width):
            v = 255 - int((x / max(1, width - 1)) * 255)
            pixels[x, y] = (v, (v + y) % 256, 255 - v)
    img.save(path, format="PNG")
    return path


def _valid_nodes() -> List[GeometryNode]:
    return [
        GeometryNode(
            element_id="toolbar_icon",
            role="button",
            rect=Rect(16, 12, 24, 24),
            row_group="toolbar_row",
            fg_color="#111111",
            bg_color="#FFFFFF",
            is_ui_component=True,
        ),
        GeometryNode(
            element_id="toolbar_title",
            role="heading",
            rect=Rect(48, 12.4, 180, 24),
            text="Faber 图标工坊",
            row_group="toolbar_row",
            font_size_pt=14.0,
            line_height_pt=22.0,
            fg_color="#111111",
            bg_color="#FFFFFF",
        ),
    ]


# ---------------------------------------------------------------------------
# 1. Grader Layer 1: Geometry, Clipping, CJK Truncation
# ---------------------------------------------------------------------------


def test_grader_layer1_midy_alignment_pass_and_fail() -> None:
    vp = Rect(0, 0, 1280, 800)
    # Within 1pt tolerance (0.4pt spread)
    assert grade_layer1_geometry(_valid_nodes(), vp) == []

    # Exceeds 1pt tolerance (3.0pt spread)
    misaligned = [
        GeometryNode(element_id="a", role="button", rect=Rect(10, 10, 20, 20), row_group="hdr"),
        GeometryNode(element_id="b", role="label", rect=Rect(40, 13, 80, 20), row_group="hdr"),
    ]
    findings = grade_layer1_geometry(misaligned, vp)
    assert any(f.code == "GEO-001" and f.layer == 1 for f in findings)


def test_grader_layer1_clipping_and_overflow_fail() -> None:
    vp = Rect(0, 0, 800, 600)
    nodes = [
        GeometryNode(element_id="overflow_vp", role="panel", rect=Rect(750, 10, 100, 40)),
        GeometryNode(
            element_id="overflow_scroll",
            role="text",
            rect=Rect(10, 10, 100, 24),
            scroll_width=145.0,
            client_width=100.0,
        ),
        GeometryNode(
            element_id="clip_parent",
            role="button",
            rect=Rect(10, 10, 120, 30),
            container=Rect(10, 10, 80, 30),
        ),
    ]
    findings = grade_layer1_geometry(nodes, vp)
    clips = [f for f in findings if f.code == "layout.clip"]
    assert len(clips) == 3
    assert all(f.legacy_alias == "CLIP-001" for f in clips)


def test_grader_layer1_cjk_truncation_and_line_height() -> None:
    vp = Rect(0, 0, 800, 600)
    bad_cjk = [
        GeometryNode(
            element_id="cjk_ellipsis",
            role="label",
            rect=Rect(10, 10, 100, 24),
            text="图标规范检查…",
            truncated=True,
        ),
        GeometryNode(
            element_id="cjk_cramped",
            role="paragraph",
            rect=Rect(10, 40, 200, 24),
            text="中文排版需要足够行高",
            font_size_pt=14.0,
            line_height_pt=15.0,  # 1.07x < 1.35x
        ),
    ]
    findings = grade_layer1_geometry(bad_cjk, vp)
    cjk = [f for f in findings if f.code in ("layout.cjk-truncation", "layout.cjk-leading")]
    assert len(cjk) == 2
    assert {f.code for f in cjk} == {"layout.cjk-truncation", "layout.cjk-leading"}
    assert {f.legacy_alias for f in cjk} == {"CJK-001", "CJK-002"}


# ---------------------------------------------------------------------------
# 2. Grader Layer 2: WCAG 2.2 AA, APCA Lc & Non-Blank Entropy
# ---------------------------------------------------------------------------


def test_grader_layer2_wcag_and_apca_pass_and_fail(tmp_path: Path) -> None:
    # Dark text on white (BoW)
    assert wcag_contrast_ratio("#111111", "#FFFFFF") > 18.0
    assert apca_lc("#111111", "#FFFFFF") > 95.0

    # Light text on dark (WoB) -> negative Lc
    assert wcag_contrast_ratio("#F5F5F7", "#1C1C1E") > 14.0
    assert apca_lc("#F5F5F7", "#1C1C1E") < -90.0

    # Low contrast pair fails both WCAG and APCA
    rich_img = _make_rich_png(tmp_path / "rich.png")
    bad_nodes = [
        GeometryNode(
            element_id="low_contrast",
            role="label",
            rect=Rect(10, 10, 100, 20),
            fg_color="#999999",
            bg_color="#FFFFFF",
        )
    ]
    findings, metrics = grade_layer2_contrast_and_entropy(bad_nodes, rich_img)
    assert len(findings) >= 2
    assert {f.code for f in findings} == {"contrast.wcag-aa.text", "contrast.apca.text"}
    assert metrics["minTextRatio"] < 4.5
    assert metrics["contrastStatus"] == "FAIL"
    assert metrics["entropy"] > 1.0


def test_grader_layer2_blank_image_fails_entropy(tmp_path: Path) -> None:
    blank = _make_solid_png(tmp_path / "blank.png")
    assert compute_image_entropy(blank) == 0.0
    findings, metrics = grade_layer2_contrast_and_entropy(_valid_nodes(), blank)
    assert any("blank/solid" in f.message for f in findings)
    assert metrics["entropy"] == 0.0


# ---------------------------------------------------------------------------
# 3. Grader Layer 3: Same-OS Perceptual dHash & Verdict Enum
# ---------------------------------------------------------------------------


def test_grader_layer3_dhash_same_os_pass_fail_and_cross_os_refusal(tmp_path: Path) -> None:
    cand = _make_rich_png(tmp_path / "cand.png", seed=1)
    same_base = _make_rich_png(tmp_path / "base_same.png", seed=1)
    diff_base = _make_inverted_png(tmp_path / "base_diff.png")

    # Identical same-OS -> PASS
    v, findings, meta = grade_layer3_dhash(cand, same_base, candidate_os="macos", baseline_os="macos")
    assert v == Verdict.PASS
    assert findings == []
    assert meta["hamming_distance"] == 0

    # Drastically different same-OS -> FAIL
    v_fail, f_fail, m_fail = grade_layer3_dhash(cand, diff_base, candidate_os="macos", baseline_os="macos")
    assert v_fail == Verdict.FAIL
    assert m_fail["hamming_distance"] > 12
    assert f_fail[0].code == "VIS-DHASH-FAIL"

    # Cross-OS mismatch -> REVIEW_REQUIRED
    v_cross, f_cross, _ = grade_layer3_dhash(cand, same_base, candidate_os="macos", baseline_os="web")
    assert v_cross == Verdict.REVIEW_REQUIRED
    assert f_cross[0].code == "VIS-DHASH-OS-MISMATCH"

    # Missing baseline -> SKIPPED
    v_skip, f_skip, _ = grade_layer3_dhash(cand, tmp_path / "nonexistent.png", candidate_os="macos")
    assert v_skip == Verdict.SKIPPED
    assert f_skip == []


def test_canonical_verdict_enum_and_priority() -> None:
    assert {v.value for v in Verdict} == {"PASS", "FAIL", "SKIPPED", "INFRA_ERROR", "REVIEW_REQUIRED"}
    assert combine_verdicts([Verdict.PASS, Verdict.SKIPPED]) == Verdict.PASS
    assert combine_verdicts([Verdict.PASS, Verdict.REVIEW_REQUIRED]) == Verdict.REVIEW_REQUIRED
    assert combine_verdicts([Verdict.REVIEW_REQUIRED, Verdict.FAIL]) == Verdict.FAIL
    assert combine_verdicts([Verdict.FAIL, Verdict.INFRA_ERROR]) == Verdict.INFRA_ERROR


# ---------------------------------------------------------------------------
# 4. Runner 10-Phase Lifecycle & Mocked Remote macOS Execution
# ---------------------------------------------------------------------------


def test_runner_macos_10_phase_lifecycle_and_immutable_bundle(tmp_path: Path) -> None:
    spike_dir = tmp_path / "spike-macos"
    spike_dir.mkdir()
    out_dir = tmp_path / "evidence-out"

    recorded_cmds: List[List[str]] = []

    def mock_executor(cmd: Sequence[str]) -> CommandResult:
        cmd_list = list(cmd)
        recorded_cmds.append(cmd_list)
        if cmd_list[0] == "ssh":
            remote_cmd = cmd_list[-1]
            if "stat -f %u /dev/console" in remote_cmd:
                return CommandResult(returncode=0, stdout="501\n/usr/bin/swift\n/usr/sbin/screencapture\n")
            return CommandResult(returncode=0, stdout="ok\n")
        if cmd_list[0] == "scp":
            dest = Path(cmd_list[-1])
            if dest.suffix == ".png":
                _make_rich_png(dest, seed=int(dest.name[5:7]))
            elif dest.name.endswith(".ax.json"):
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_text(
                    json.dumps(
                        {
                            "viewport": {"x": 0, "y": 0, "width": 1280, "height": 800},
                            "elements": [
                                {
                                    "id": "title_lbl",
                                    "role": "AXStaticText",
                                    "text": "Faber 图标工坊",
                                    "rect": {"x": 20, "y": 16, "width": 200, "height": 24},
                                    "rowGroup": "top",
                                    "fontSizePt": 14,
                                    "lineHeightPt": 22,
                                    "fgColor": "#111111",
                                    "bgColor": "#FFFFFF",
                                },
                                {
                                    "id": "badge_btn",
                                    "role": "AXButton",
                                    "text": "Inspect",
                                    "rect": {"x": 240, "y": 16.5, "width": 80, "height": 24},
                                    "rowGroup": "top",
                                    "fgColor": "#111111",
                                    "bgColor": "#FFFFFF",
                                    "isUIComponent": True,
                                },
                            ],
                        }
                    ),
                    encoding="utf-8",
                )
            return CommandResult(returncode=0)
        return CommandResult(returncode=0)

    runner = AuditRunner(remote_host="remote-mac-runner.test", executor=mock_executor, settle_seconds=0.0)
    receipt = runner.run(spike_dir, target="macos", out_dir=out_dir, run_id="run-test-001")

    assert receipt["verdict"] == Verdict.PASS.value
    # Exact 10-phase deterministic order
    phase_names = [p["phase"] for p in receipt["lifecycle"]]
    assert phase_names == [p.value for p in LIFECYCLE_ORDER]
    assert all(p["status"] == "OK" for p in receipt["lifecycle"])

    # SSH BatchMode=yes & launchctl asuser 501 verified
    ssh_cmds = [c for c in recorded_cmds if c[0] == "ssh"]
    assert len(ssh_cmds) >= 10
    captures = [c[-1] for c in ssh_cmds if "screencapture -x" in c[-1]]
    assert len(captures) == 8
    assert all("ReadWindow" in cmd and "windowNumber" in cmd and "--fixture" in cmd for cmd in captures)
    assert all("pkill" not in c[-1] for c in ssh_cmds)
    assert all("-o" in c and "BatchMode=yes" in c for c in ssh_cmds)
    assert any("launchctl asuser 501" in c[-1] for c in ssh_cmds)

    # Immutable EvidenceBundle artifacts
    bundle_dir = Path(receipt["bundleDir"])
    assert (bundle_dir / "receipt.json").is_file()
    assert (bundle_dir / "state-matrix.json").is_file()
    assert (bundle_dir / "BUNDLE_SHA256").is_file()
    assert (bundle_dir / "logs" / "runner.log").is_file()
    assert len(receipt["artifacts"]) >= 16  # 8 PNG + 8 AX JSON + manifest + state-matrix + log

    # Verify compatibility with conformance/tier2.py with a verified parity ledger receipt!
    (bundle_dir / "feature-parity-ledger.json").write_text(
        json.dumps({"entries": [{"id": "runner-lifecycle", "aligned": True, "status": "PASS"}]}),
        encoding="utf-8",
    )
    t2_status, t2_findings, _ = evaluate_tier2(bundle_dir, require_tier2=True)
    assert t2_status == "PASS", f"tier2 findings: {t2_findings}"


def test_runner_macos_refuses_local_without_remote_and_always_runs_reset(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv("FABER_REMOTE_HOST", raising=False)
    runner = AuditRunner(remote_host=None, settle_seconds=0.0)
    receipt = runner.run(tmp_path, target="macos", out_dir=tmp_path / "out", run_id="run-no-remote")

    assert receipt["verdict"] == Verdict.SKIPPED.value
    assert receipt["reason"] == "REMOTE_HOST_REQUIRED"
    phase_names = [p["phase"] for p in receipt["lifecycle"]]
    assert phase_names == [p.value for p in LIFECYCLE_ORDER]
    assert receipt["lifecycle"][-1]["phase"] == LifecyclePhase.RESET.value
    assert receipt["lifecycle"][-1]["status"] == "OK"


def test_runner_reset_runs_even_on_build_failure(tmp_path: Path) -> None:
    reset_seen = False

    def failing_build_executor(cmd: Sequence[str]) -> CommandResult:
        nonlocal reset_seen
        remote_cmd = cmd[-1]
        if "stat -f %u /dev/console" in remote_cmd:
            return CommandResult(returncode=0, stdout="501\n")
        if "swift build" in remote_cmd:
            return CommandResult(returncode=1, stderr="compile error")
        if "rm -rf" in remote_cmd and "faber-lease-macos.lock" in remote_cmd:
            reset_seen = True
        return CommandResult(returncode=0)

    runner = AuditRunner(remote_host="remote-mac-runner.test", executor=failing_build_executor, settle_seconds=0.0)
    receipt = runner.run(tmp_path, target="macos", out_dir=tmp_path / "out", run_id="run-fail-build")

    assert receipt["verdict"] == Verdict.INFRA_ERROR.value
    assert receipt["reason"] == "BUILD_FAILED"
    assert reset_seen is True
    assert receipt["lifecycle"][-1]["phase"] == "RESET"
    assert receipt["lifecycle"][-1]["status"] == "OK"


# ---------------------------------------------------------------------------
# 5. Stack Capture Drivers: macOS & Web
# ---------------------------------------------------------------------------


def test_macos_capture_driver_8_sparse_cells_and_local_guard(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv("FABER_REMOTE_HOST", raising=False)
    # Guard: refuses without --remote or --on-remote-host
    skipped = capture_macos(tmp_path, tmp_path / "out-local")
    assert skipped["status"] == "SKIPPED"
    assert skipped["reason"] == "REMOTE_HOST_REQUIRED"

    # Mocked remote capture of all 8 sparse cells
    def mock_exec(cmd: Sequence[str]) -> CommandResult:
        if cmd[0] == "ssh" and "stat -f %u /dev/console" in cmd[-1]:
            return CommandResult(returncode=0, stdout="501\n")
        if cmd[0] == "scp":
            dest = Path(cmd[-1])
            if dest.suffix == ".png":
                _make_rich_png(dest, seed=int(dest.name[5:7]))
            else:
                dest.write_text(json.dumps({
                    "viewport": {"x": 0, "y": 0, "width": 1280, "height": 800},
                    "elements": [{"id": "button", "rect": {"x": 0, "y": 0, "width": 90, "height": 44}}],
                }))
        return CommandResult(returncode=0)

    manifest = capture_macos(tmp_path, tmp_path / "out-remote", remote_host="remote-mac.test", executor=mock_exec)
    assert manifest["status"] == "OK"
    assert len(manifest["cells"]) == len(SPARSE_8_CELLS) == 8
    assert (tmp_path / "out-remote" / "capture-manifest.json").is_file()


def test_web_capture_graceful_skipped_when_playwright_unavailable(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr("stacks.web.capture._load_playwright", lambda: None)
    manifest = capture_web(tmp_path, tmp_path / "web-out")
    assert manifest["status"] == "SKIPPED"
    assert manifest["verdict"] == "SKIPPED"
    assert manifest["reason"] == "UNSUPPORTED_ENV"


def test_web_capture_and_runner_with_mocked_playwright(tmp_path: Path) -> None:
    spike_dir = tmp_path / "web-spike"
    (spike_dir / "App").mkdir(parents=True)
    (spike_dir / "App" / "index.html").write_text(
        "<html lang='en'><body><main><h1>Faber Web</h1></main></body></html>",
        encoding="utf-8",
    )

    class FakePage:
        def goto(self, url: str, wait_until: str = "networkidle") -> None:
            pass

        def screenshot(self, path: str, full_page: bool = False) -> None:
            _make_rich_png(Path(path), seed=int(Path(path).name[5:7]))

        def evaluate(self, script: str) -> Any:
            if "getBoundingClientRect" in script:
                return {
                    "viewport": {"x": 0, "y": 0, "width": 1280, "height": 800},
                    "elements": [
                        {
                            "id": "h1_0",
                            "role": "h1",
                            "text": "Faber Web 规范",
                            "rect": {"x": 24, "y": 24, "width": 240, "height": 32},
                            "scrollWidth": 240,
                            "clientWidth": 240,
                            "fontSizePt": 18,
                            "lineHeightPt": 28,
                            "fgColor": "rgb(17, 17, 17)",
                            "bgColor": "rgb(255, 255, 255)",
                            "visible": True,
                        }
                    ],
                }
            if "data-faber-" in script:
                return True
            if "document.documentElement.getAttribute('lang')" in script:
                return {"lang": True, "main": True, "images": [], "buttons": [True]}
            return None

    class FakeContext:
        def new_page(self) -> FakePage:
            return FakePage()

        def close(self) -> None:
            pass

    class FakeBrowser:
        def new_context(self, **kwargs: Any) -> FakeContext:
            return FakeContext()

        def close(self) -> None:
            pass

    class FakeBrowserType:
        def launch(self, headless: bool = True) -> FakeBrowser:
            return FakeBrowser()

    class FakePW:
        chromium = FakeBrowserType()

        def __enter__(self) -> "FakePW":
            return self

        def __exit__(self, *args: Any) -> None:
            pass

    runner = AuditRunner(playwright_factory=FakePW, settle_seconds=0.0)
    receipt = runner.run(spike_dir, target="web", out_dir=tmp_path / "web-evidence", run_id="run-web-001")
    assert receipt["verdict"] == Verdict.PASS.value
    assert [p["phase"] for p in receipt["lifecycle"]] == [p.value for p in LIFECYCLE_ORDER]
    assert receipt["grader"]["summary"]["totalCells"] == 8
    assert receipt["grader"]["summary"]["failedCells"] == 0


# ---------------------------------------------------------------------------
# 6. Spec Harvester (`conformance/harvest.py`) + Non-Mutation Guarantee
# ---------------------------------------------------------------------------


def test_harvester_parses_all_4_sdk_formats_and_never_mutates_lockfiles(tmp_path: Path) -> None:
    # Prepare isolated copies of stacks/ pins + faber.lock.json
    stacks_copy = tmp_path / "stacks"
    repo_stacks = Path(__file__).resolve().parent.parent.parent / "stacks"
    shutil.copytree(repo_stacks, stacks_copy)

    faber_lock = tmp_path / "faber.lock.json"
    faber_lock.write_text(
        json.dumps({"schemaVersion": "1.0", "tokensSHA256": "abc123", "sdk": "26.0"}, indent=2),
        encoding="utf-8",
    )

    # Record exact SHA-256 of EVERY lockfile before harvest
    lock_files = [faber_lock] + sorted(stacks_copy.glob("*/pins.lock.json"))
    before_hashes = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in lock_files}

    # Create 4 structured SDK fixtures
    swift_iface = tmp_path / "SwiftUI.swiftinterface"
    swift_iface.write_text(
        "@available(macOS 27.0, iOS 27.0, *)\n"
        "public struct GlassEffectContainer {}\n"
        "@available(macOS, deprecated: 26.0)\n"
        "public struct LegacyChromeBox {}\n",
        encoding="utf-8",
    )

    gir_file = tmp_path / "Adw-1.gir"
    gir_file.write_text(
        '<?xml version="1.0"?>'
        '<repository version="1.2" xmlns="http://www.gtk.org/introspection/core/1.0">'
        '  <namespace name="Adw" version="1.7">'
        '    <class name="NavigationSplitView"/>'
        '    <class name="Leaflet" deprecated="1"/>'
        "  </namespace>"
        "</repository>",
        encoding="utf-8",
    )

    maven_file = tmp_path / "maven-metadata.xml"
    maven_file.write_text(
        "<metadata>"
        "  <groupId>androidx.compose.material3</groupId>"
        "  <artifactId>material3</artifactId>"
        "  <versioning>"
        "    <latest>1.4.0-alpha10</latest>"
        "    <release>1.4.0</release>"
        "    <versions><version>1.3.1</version><version>1.4.0</version></versions>"
        "  </versioning>"
        "</metadata>",
        encoding="utf-8",
    )

    mdn_file = tmp_path / "bcd.json"
    mdn_file.write_text(
        json.dumps(
            {
                "css": {
                    "at-rules": {
                        "container": {
                            "__compat": {
                                "status": {"standard_track": True, "deprecated": False},
                                "support": {
                                    "chrome": {"version_added": "105"},
                                    "safari": {"version_added": "16.0"},
                                },
                            }
                        }
                    },
                    "properties": {
                        "old-prop": {
                            "__compat": {
                                "status": {"standard_track": False, "deprecated": True},
                                "support": {"chrome": {"version_added": "50"}},
                            }
                        }
                    },
                }
            }
        ),
        encoding="utf-8",
    )

    # Unit-check individual parsers
    assert parse_swiftinterface(swift_iface)["maxPlatformVersions"]["macos"] == "27.0"
    assert parse_gir(gir_file)["namespaces"][0] == {"name": "Adw", "version": "1.7"}
    assert parse_maven_metadata(maven_file)["release"] == "1.4.0"
    assert "css.properties.old-prop" in parse_mdn_bcd(mdn_file)["deprecatedFeatures"]

    # Run full harvester
    report = harvest_specs(
        stacks_dir=stacks_copy,
        faber_lock_path=faber_lock,
        swiftinterface_paths=[swift_iface],
        gir_paths=[gir_file],
        maven_paths=[maven_file],
        mdn_bcd_paths=[mdn_file],
    )

    assert report["mode"] == "PROPOSED_DIFF_ONLY"
    assert report["mutatedLockfiles"] == []
    assert report["status"] == "DRIFT"
    assert report["coverage"] == ["android", "ios", "linux", "macos", "web"]
    # Availability ceilings, GIR namespaces and matching mapped Maven releases
    # do not imply a change in the installed SDK or runtime pins.
    kinds = {p["kind"] for p in report["proposals"]}
    assert kinds == {"deprecation-notice", "mdn-deprecation-notice"}

    # CRITICAL: Verify ZERO byte mutations across faber.lock.json and all pins.lock.json
    after_hashes = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in lock_files}
    assert after_hashes == before_hashes

@pytest.mark.parametrize("failure", ["SCP_PULL_FAILED", "INVALID_EVIDENCE", "REPEATED_FRAME"])
def test_runner_refuses_unverified_macos_states(tmp_path, failure):
    def executor(cmd):
        if cmd[0] == "scp":
            if failure == "SCP_PULL_FAILED":
                return CommandResult(1)
            dest = Path(cmd[-1])
            if dest.suffix == ".png":
                _make_rich_png(dest)
            else:
                dest.write_text(json.dumps({
                    "viewport": {"x": 0, "y": 0, "width": 1280, "height": 800},
                    "elements": [] if failure == "INVALID_EVIDENCE" else [
                        {"id": "label", "rect": {"x": 0, "y": 0, "width": 120, "height": 44}}
                    ],
                }))
        return CommandResult(0, stdout="501")

    receipt = AuditRunner(remote_host="remote.test", executor=executor, settle_seconds=0).run(
        tmp_path, target="macos", out_dir=tmp_path / "out"
    )
    assert receipt["verdict"] == "INFRA_ERROR"
    assert receipt["reason"].startswith(failure + ":")
    assert receipt["lifecycle"][6]["status"] == "INFRA_ERROR"
    assert receipt["lifecycle"][7]["status"] == "SKIPPED"
    assert receipt["lifecycle"][-1]["phase"] == "RESET"
    assert not (Path(receipt["bundleDir"]) / "state-matrix.json").exists()


def test_native_ax_description_is_limited_to_system_controls():
    from conformance.geometry import GeometryNode

    node = {"role": "AXButton", "subrole": "AXZoomButton", "roleDescription": "zoom button",
            "rect": {"x": 3, "y": 2, "width": 20, "height": 20}}
    assert GeometryNode.from_dict(node, a11y_checked=True).name == "zoom button"
    assert GeometryNode.from_dict({**node, "name": ""}, a11y_checked=True).name == ""
    assert GeometryNode.from_dict({**node, "subrole": ""}, a11y_checked=True).name == ""
    assert GeometryNode.from_dict({**node, "label": "Resize"}, a11y_checked=True).name == "Resize"

def test_fallback_browser_accessibility_reports_dom_indices() -> None:
    from stacks.web.capture import _fallback_audit
    audit = _fallback_audit({"lang": False, "main": False, "images": [True, False], "buttons": [False, True]})
    assert [v["id"] for v in audit["violations"]] == ["html-has-lang", "landmark-one-main", "image-alt", "button-name"]
    assert "Image #1" in audit["violations"][2]["description"]
    assert "Button #0" in audit["violations"][3]["description"]
    assert _fallback_audit({"lang": True, "main": True, "images": [], "buttons": []})["violations"] == []
