"""Tests for Faber Wave B2:
- G-06: tree-sitter AST backend (with fallback + parser_backend metadata) across Swift, Rust, C#
- #1817: High-severity Apple HIG rules ported from audit_apple.py into swift_ast.py
- Brownfield adoption: --changed-only (git diff) and --baseline <baseline.json> ratchet mode
- G-02: faber-win-agent contract, stacks/windows/capture.py SSH/WinRM dispatch, and runner windows target
"""

from __future__ import annotations

import io
import json
import subprocess
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, List, Sequence

import pytest
from PIL import Image, ImageDraw

REPO_ROOT = Path(__file__).resolve().parents[2]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from conformance.analyzers import (  # noqa: E402
    analyze_csharp_with_meta,
    analyze_rust_with_meta,
    analyze_swift_with_meta,
    ts_backend,
)
from conformance.gate import run_gate  # noqa: E402
from conformance.runner import LIFECYCLE_ORDER, AuditRunner  # noqa: E402
from stacks.windows import capture as windows_capture  # noqa: E402

GATE_SCRIPT = REPO_ROOT / "conformance" / "gate.py"


def _rich_png_bytes(seed: int = 1, width: int = 160, height: int = 120) -> bytes:
    img = Image.new("RGB", (width, height), (242, 246, 250))
    draw = ImageDraw.Draw(img)
    for i in range(0, width, 16):
        color = (35 + ((i + seed * 31) % 180), 65 + ((i * 2 + seed * 17) % 160), 115 + ((i * 3) % 120))
        draw.rectangle([i, 0, i + 12, height], fill=color)
    draw.ellipse([24, 24, 96, 96], fill=(215, 75, 45), outline=(12, 12, 12))
    buf = io.BytesIO()
    img.save(buf, format="PNG")
    return buf.getvalue()


@dataclass
class _FakeTSNode:
    type: str
    start_byte: int
    end_byte: int
    start_point: tuple[int, int]
    end_point: tuple[int, int]
    children: List["_FakeTSNode"] = field(default_factory=list)


class _FakeTSTree:
    def __init__(self, root_node: _FakeTSNode) -> None:
        self.root_node = root_node


def _point_for_offset(src_bytes: bytes, offset: int) -> tuple[int, int]:
    prefix = src_bytes[:offset]
    row = prefix.count(b"\n")
    last_nl = prefix.rfind(b"\n")
    col = offset if last_nl == -1 else offset - last_nl - 1
    return (row, col)


def _make_fake_node(node_type: str, src_bytes: bytes, needle: bytes) -> _FakeTSNode:
    idx = src_bytes.index(needle)
    end = idx + len(needle)
    return _FakeTSNode(
        type=node_type,
        start_byte=idx,
        end_byte=end,
        start_point=_point_for_offset(src_bytes, idx),
        end_point=_point_for_offset(src_bytes, end),
    )


# ---------------------------------------------------------------------------
# 1. Tree-sitter AST Backend & Metadata (Fallback + Active AST Traversal)
# ---------------------------------------------------------------------------


def test_analyzers_record_fallback_metadata_when_tree_sitter_absent(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    ts_backend.clear_parser_cache()
    monkeypatch.setattr(ts_backend, "_load_parser", lambda _lang: None)

    swift_findings, swift_meta = analyze_swift_with_meta(
        tmp_path / "View.swift",
        "import SwiftUI\nstruct V: View { var body: some View { Text(\"Hi\").padding(12) } }\n",
    )
    assert swift_meta["parser_backend"] == "fallback"
    assert any(f.rule_id == "TOK-001" for f in swift_findings)

    rust_findings, rust_meta = analyze_rust_with_meta(
        tmp_path / "main.rs",
        "fn build(b: &gtk4::Box) { b.set_spacing(16); }\n",
    )
    assert rust_meta["parser_backend"] == "fallback"
    assert any(f.rule_id == "TOK-001" for f in rust_findings)

    cs_findings, cs_meta = analyze_csharp_with_meta(
        tmp_path / "MainPage.cs",
        "public class P { void M() { var c = Color.FromArgb(255, 1, 2, 3); } }\n",
    )
    assert cs_meta["parser_backend"] == "fallback"
    assert any(f.rule_id == "TOK-002" for f in cs_findings)

    # Gate receipt also records parser_backend metadata
    swift_file = tmp_path / "Bad.swift"
    swift_file.write_text("import SwiftUI\nstruct V: View { var body: some View { Text(\"Hi\").padding(12) } }\n", encoding="utf-8")
    receipt = run_gate(swift_file, strict=True)
    assert receipt["parser_backend"] == "fallback"
    assert receipt["parser_backends"]["swift"] == "fallback"


def test_analyzers_use_tree_sitter_ast_when_parser_available(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    class _MockParser:
        def __init__(self, lang: str) -> None:
            self.lang = lang

        def parse(self, src_bytes: bytes) -> _FakeTSTree:
            children: List[_FakeTSNode] = []
            if self.lang == "swift":
                children.append(_make_fake_node("comment", src_bytes, b"// .padding(99)"))
                children.append(_make_fake_node("property_declaration", src_bytes, b"let gap = 14"))
                children.append(_make_fake_node("call_expression", src_bytes, b".padding(gap)"))
                children.append(_make_fake_node("line_string_literal", src_bytes, b'"Lorem ipsum"'))
            elif self.lang == "rust":
                children.append(_make_fake_node("line_comment", src_bytes, b"// b.set_spacing(99)"))
                children.append(_make_fake_node("const_item", src_bytes, b"const GAP: i32 = 18;"))
                children.append(_make_fake_node("call_expression", src_bytes, b"b.set_spacing(GAP)"))
            elif self.lang == "c_sharp":
                children.append(_make_fake_node("comment", src_bytes, b"// Color.FromArgb(255,0,0,0)"))
                children.append(_make_fake_node("invocation_expression", src_bytes, b"Color.FromArgb(255, 10, 20, 30)"))
                children.append(_make_fake_node("string_literal", src_bytes, b'"#AABBCC"'))
            root = _FakeTSNode(
                type="source_file",
                start_byte=0,
                end_byte=len(src_bytes),
                start_point=(0, 0),
                end_point=_point_for_offset(src_bytes, len(src_bytes)),
                children=children,
            )
            return _FakeTSTree(root)

    ts_backend.clear_parser_cache()
    monkeypatch.setattr(ts_backend, "_load_parser", lambda lang: _MockParser(ts_backend._normalize_language(lang)))

    swift_src = (
        "import SwiftUI\n"
        "// .padding(99)\n"
        "let gap = 14\n"
        'struct V: View { var body: some View { Text("Lorem ipsum").padding(gap) } }\n'
    )
    sf, sm = analyze_swift_with_meta(tmp_path / "TSView.swift", swift_src)
    assert sm["parser_backend"] == "tree-sitter"
    assert {f.rule_id for f in sf} >= {"TOK-001", "OPT-003"}
    assert all("99" not in f.snippet for f in sf)

    rust_src = "// b.set_spacing(99)\nconst GAP: i32 = 18;\nfn f(b: &gtk4::Box) { b.set_spacing(GAP); }\n"
    rf, rm = analyze_rust_with_meta(tmp_path / "ts.rs", rust_src)
    assert rm["parser_backend"] == "tree-sitter"
    assert any(f.rule_id == "TOK-001" for f in rf)
    assert all("99" not in f.snippet for f in rf)

    cs_src = '// Color.FromArgb(255,0,0,0)\npublic class C { void M() { var c = Color.FromArgb(255, 10, 20, 30); var h = "#AABBCC"; } }\n'
    cf, cm = analyze_csharp_with_meta(tmp_path / "TS.cs", cs_src)
    assert cm["parser_backend"] == "tree-sitter"
    assert len([f for f in cf if f.rule_id == "TOK-002"]) >= 2

    # Gate receipt reports parser_backend == "tree-sitter"
    f_swift = tmp_path / "GateTS.swift"
    f_swift.write_text(swift_src, encoding="utf-8")
    receipt = run_gate(f_swift, strict=True)
    assert receipt["parser_backend"] == "tree-sitter"
    assert receipt["parser_backends"]["swift"] == "tree-sitter"


# ---------------------------------------------------------------------------
# 2. High-Severity Apple HIG Rules Ported from audit_apple.py
# ---------------------------------------------------------------------------


def test_swift_ast_apple_hig_rules_ported_from_audit_apple(tmp_path: Path) -> None:
    bad_swift = tmp_path / "BadMacView.swift"
    bad_swift.write_text(
        "import SwiftUI\n"
        "struct BadMacView: View {\n"
        "    let panelSize: CGFloat = 24\n"
        "    var body: some View {\n"
        "        VStack {\n"
        "            Text(\"Hello\").font(.system(size: 14))\n"
        "            UnevenRoundedRectangle(topLeadingRadius: 12)\n"
        "        }\n"
        "        .windowStyle(.hiddenTitleBar)\n"
        "        .sheet(isPresented: .constant(true)) {\n"
        "            List { Text(\"Row\") }\n"
        "        }\n"
        "        .popover(isPresented: .constant(true)) {\n"
        "            Text(\"Popover\")\n"
        "        }\n"
        "        .toolbar {\n"
        "            Button(\"Go\") {}.buttonStyle(.plain).background(Capsule())\n"
        "        }\n"
        "    }\n"
        "    func attach(window: AnyObject, custom: AnyObject) {\n"
        "        window.toolbar = custom\n"
        "    }\n"
        "}\n",
        encoding="utf-8",
    )
    receipt = run_gate(bad_swift, strict=True)
    assert receipt["verdict"] == "FAIL"
    messages = [f["message"] for f in receipt["findings"]]
    rules = {f["rule_id"] for f in receipt["findings"]}
    assert "TOK-001" in rules
    assert "SDK-001" in rules
    assert "SDK-003" in rules
    assert any("font size" in m.lower() for m in messages)
    assert any("panelSize" in m for m in messages)
    assert any("hiddenTitleBar" in m for m in messages)
    assert any("window.toolbar" in m for m in messages)
    assert any(".sheet" in m for m in messages)
    assert any(".popover" in m for m in messages)
    assert any("pill" in m.lower() for m in messages)


# ---------------------------------------------------------------------------
# 3. Brownfield --changed-only & --baseline Ratchet Mode
# ---------------------------------------------------------------------------


def _init_git_repo(repo: Path) -> None:
    subprocess.run(["git", "init", "-q"], cwd=repo, check=True)
    subprocess.run(["git", "config", "user.email", "test@faber.local"], cwd=repo, check=True)
    subprocess.run(["git", "config", "user.name", "Faber Test"], cwd=repo, check=True)


def test_gate_changed_only_ignores_untouched_legacy_files(tmp_path: Path) -> None:
    _init_git_repo(tmp_path)
    legacy = tmp_path / "Legacy.swift"
    legacy.write_text("import SwiftUI\nstruct L: View { var body: some View { Text(\"Old\").padding(16) } }\n", encoding="utf-8")
    subprocess.run(["git", "add", "Legacy.swift"], cwd=tmp_path, check=True)
    subprocess.run(["git", "commit", "-q", "-m", "legacy"], cwd=tmp_path, check=True)

    # Full scan fails due to legacy file
    full_receipt = run_gate(tmp_path, strict=True)
    assert full_receipt["verdict"] == "FAIL"

    # Add a clean new file; --changed-only scans only the new file and PASSES
    clean = tmp_path / "NewFeature.swift"
    clean.write_text("import SwiftUI\nstruct N: View { var body: some View { Text(\"New\").padding(DS.Space.md) } }\n", encoding="utf-8")
    changed_ok = run_gate(tmp_path, strict=True, changed_only=True)
    assert changed_ok["verdict"] == "PASS"
    assert changed_ok["changed_only"] is True
    assert changed_ok["files_scanned"] == 1

    # Introduce a violation in the new file -> --changed-only FAILS
    clean.write_text("import SwiftUI\nstruct N: View { var body: some View { Text(\"New\").padding(12) } }\n", encoding="utf-8")
    changed_fail = run_gate(tmp_path, strict=True, changed_only=True)
    assert changed_fail["verdict"] == "FAIL"
    assert any("NewFeature.swift" in f["path"] for f in changed_fail["findings"])


def test_gate_baseline_ratchet_suppresses_legacy_and_blocks_new_regressions(tmp_path: Path) -> None:
    legacy = tmp_path / "Legacy.swift"
    legacy.write_text(
        "import SwiftUI\n"
        "struct L: View {\n"
        "    var body: some View {\n"
        "        VStack(spacing: 12) {\n"
        "            Text(\"A\").padding(16)\n"
        "        }\n"
        "    }\n"
        "}\n",
        encoding="utf-8",
    )

    # 1. Capture baseline receipt from legacy state
    initial = run_gate(tmp_path, strict=True)
    assert initial["verdict"] == "FAIL"
    assert len(initial["findings"]) == 2
    baseline_file = tmp_path / "faber.baseline.json"
    baseline_file.write_text(json.dumps(initial, indent=2), encoding="utf-8")

    # 2. Re-run with --baseline -> PASSES (all legacy findings suppressed)
    ratchet_ok = run_gate(tmp_path, strict=True, baseline_path=baseline_file)
    assert ratchet_ok["verdict"] == "PASS"
    assert ratchet_ok["baseline"]["suppressed_count"] == 2
    assert ratchet_ok["baseline"]["new_findings_count"] == 0
    assert ratchet_ok["baseline"]["resolved_count"] == 0

    # 3. Add a NEW regression -> FAILS with only the 1 new finding
    new_file = tmp_path / "Feature.swift"
    new_file.write_text("import SwiftUI\nstruct F: View { var body: some View { Text(\"B\").padding(20) } }\n", encoding="utf-8")
    ratchet_fail = run_gate(tmp_path, strict=True, baseline_path=baseline_file)
    assert ratchet_fail["verdict"] == "FAIL"
    assert len(ratchet_fail["findings"]) == 1
    assert "Feature.swift" in ratchet_fail["findings"][0]["path"]
    assert ratchet_fail["baseline"]["suppressed_count"] == 2

    # 4. Fix Feature.swift and 1 legacy violation -> PASSES and reports resolved_count == 1
    new_file.unlink()
    legacy.write_text(
        "import SwiftUI\n"
        "struct L: View {\n"
        "    var body: some View {\n"
        "        VStack(spacing: DS.Space.md) {\n"
        "            Text(\"A\").padding(16)\n"
        "        }\n"
        "    }\n"
        "}\n",
        encoding="utf-8",
    )
    ratchet_improved = run_gate(tmp_path, strict=True, baseline_path=baseline_file)
    assert ratchet_improved["verdict"] == "PASS"
    assert ratchet_improved["baseline"]["suppressed_count"] == 1
    assert ratchet_improved["baseline"]["resolved_count"] == 1

    # 5. CLI smoke test with --baseline --json
    proc = subprocess.run(
        [sys.executable, str(GATE_SCRIPT), str(tmp_path), "--strict", "--baseline", str(baseline_file), "--json"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, proc.stderr
    cli_data = json.loads(proc.stdout)
    assert cli_data["verdict"] == "PASS"
    assert cli_data["baseline"]["resolved_count"] == 1


def test_baseline_never_suppresses_tier0_provenance_tampering(tmp_path: Path) -> None:
    ds = tmp_path / "Generated" / "DS.swift"
    ds.parent.mkdir(parents=True)
    ds.write_text("public enum DS {}\n", encoding="utf-8")
    (tmp_path / "faber.lock.json").write_text(
        json.dumps({"generated": {"Generated/DS.swift": "0" * 64}}),
        encoding="utf-8",
    )
    initial = run_gate(tmp_path, strict=True)
    baseline_file = tmp_path / "baseline.json"
    baseline_file.write_text(json.dumps(initial), encoding="utf-8")

    tampered = run_gate(tmp_path, strict=True, baseline_path=baseline_file)
    assert tampered["verdict"] == "FAIL"
    assert any(f["rule_id"] == "PROV-001" for f in tampered["findings"])


# ---------------------------------------------------------------------------
# 4. G-02: faber-win-agent, stacks/windows/capture.py & Runner windows target
# ---------------------------------------------------------------------------


def test_faber_win_agent_files_and_cli_contract() -> None:
    agent_dir = REPO_ROOT / "tools" / "faber-win-agent"
    expected_files = [
        "FaberWinAgent.csproj",
        "Program.cs",
        "CaptureService.cs",
        "UiaService.cs",
        "ThemeService.cs",
        "README.md",
    ]
    for name in expected_files:
        assert (agent_dir / name).is_file(), f"Missing {agent_dir / name}"

    csproj = (agent_dir / "FaberWinAgent.csproj").read_text(encoding="utf-8")
    assert "net9.0-windows" in csproj
    assert "<PublishSingleFile>true</PublishSingleFile>" in csproj
    assert "<AssemblyName>faber-win-agent</AssemblyName>" in csproj

    program = (agent_dir / "Program.cs").read_text(encoding="utf-8")
    for cmd in ("status", "start", "stop", "launch", "navigate", "capture", "click", "type", "input", "theme", "inspect-tree"):
        assert f'"{cmd}"' in program, f"Command {cmd} missing from Program.cs"


def test_windows_capture_mocked_ssh_faber_win_agent_pass(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    out_dir = tmp_path / "win_out"
    recorded: List[List[str]] = []

    monkeypatch.setattr(windows_capture.shutil, "which", lambda name: f"/usr/bin/{name}" if name == "ssh" else None)

    def fake_run(cmd: Sequence[str], **kwargs: Any) -> subprocess.CompletedProcess[Any]:
        cmd_list = [str(c) for c in cmd]
        recorded.append(cmd_list)
        remote_cmd = cmd_list[-1]
        if "status" in remote_cmd:
            return subprocess.CompletedProcess(
                cmd_list, 0,
                stdout=json.dumps({"ok": True, "version": "0.1.0", "theme": "dark"}),
                stderr="",
            )
        if "capture" in remote_cmd and "--stdout" in remote_cmd:
            return subprocess.CompletedProcess(cmd_list, 0, stdout=_rich_png_bytes(seed=4), stderr=b"")
        if "inspect-tree" in remote_cmd:
            tree = {"ok": True, "viewport": {"x": 0, "y": 0, "width": 1440, "height": 900}, "elements": []}
            return subprocess.CompletedProcess(cmd_list, 0, stdout=json.dumps(tree), stderr="")
        return subprocess.CompletedProcess(cmd_list, 0, stdout=json.dumps({"ok": True}), stderr="")

    monkeypatch.setattr(windows_capture.subprocess, "run", fake_run)

    receipt = windows_capture.run_capture(
        spike_dir=tmp_path,
        out_dir=out_dir,
        cells=["desktop"],
        remote_host="win11-runner.test",
        transport="ssh",
        app_exe="C:\\Apps\\Mochie.exe",
        url="mochie://settings",
        theme="dark",
    )

    assert receipt["verdict"] == "PASS"
    assert receipt["status"] == "OK"
    assert receipt["mode"] == "remote-ssh"
    assert len(receipt["captures"]) == 1
    cap = receipt["captures"][0]
    assert Path(cap["png"]).is_file() and Path(cap["png"]).stat().st_size > 0
    assert Path(cap["ax_json"]).is_file()
    joined = "\n".join(" ".join(c) for c in recorded)
    assert "ssh -o BatchMode=yes" in joined
    assert "faber-win-agent status" in joined
    assert "faber-win-agent launch" in joined
    assert "faber-win-agent navigate" in joined
    assert "faber-win-agent theme" in joined
    assert "faber-win-agent capture --backend dxgi --format png --stdout" in joined
    assert "faber-win-agent inspect-tree" in joined


def test_windows_capture_fails_closed_skipped_when_unavailable(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv("FABER_WINDOWS_HOST", raising=False)
    monkeypatch.setattr(windows_capture.platform, "system", lambda: "Darwin")
    receipt = windows_capture.run_capture(spike_dir=tmp_path, out_dir=tmp_path / "out", cells=["desktop"])
    assert receipt["verdict"] == "SKIPPED"
    assert receipt["status"] == "UNSUPPORTED_ENV"


def test_runner_dispatches_windows_target_end_to_end(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    spike_dir = tmp_path / "win_spike"
    spike_dir.mkdir()
    out_dir = tmp_path / "evidence"

    monkeypatch.setattr(
        windows_capture,
        "probe_environment",
        lambda **_kw: {"ready": True, "status": "READY", "mode": "remote-ssh", "reason": "win11 ready"},
    )

    def fake_win_capture(spike_dir: Path, out_dir: Path, **_kw: Any) -> dict[str, Any]:
        out_dir.mkdir(parents=True, exist_ok=True)
        png = out_dir / "desktop.png"
        png.write_bytes(_rich_png_bytes(seed=9))
        return {
            "schemaVersion": "1.0",
            "platform": "windows",
            "driver": "stacks/windows/capture.py",
            "verdict": "PASS",
            "status": "OK",
            "reason": "ok",
            "captures": [{"cell": "desktop", "size": "1440x900", "png": str(png), "image": str(png)}],
        }

    monkeypatch.setattr(windows_capture, "run_capture", fake_win_capture)

    runner = AuditRunner(remote_host="win11-runner.test", settle_seconds=0.0)
    receipt = runner.run(spike_dir, target="windows", out_dir=out_dir)

    assert receipt["verdict"] == "PASS"
    assert receipt["platform"] == "windows"
    assert receipt["remoteHost"] == "win11-runner.test"
    assert [p["phase"] for p in receipt["lifecycle"]] == [p.value for p in LIFECYCLE_ORDER]
    bundle_dir = Path(receipt["bundleDir"])
    assert (bundle_dir / "capture-manifest.json").is_file()
    assert (bundle_dir / "state-matrix.json").is_file()
    assert (bundle_dir / "receipt.json").is_file()


@pytest.mark.parametrize("response,code", [
    ("", 1), ("not-json", 0), ('{"ok":false,"viewport":{},"elements":[]}', 0),
    ('{"ok":true}', 0),
])
def test_windows_capture_never_fabricates_accessibility_evidence(tmp_path, monkeypatch, response, code):
    monkeypatch.setattr(windows_capture, "probe_environment", lambda **kwargs: {
        "ready": True, "mode": "remote-ssh", "host": "test",
        "requirements": [], "missing": [], "reason": "test",
    })

    def execute(command, **kwargs):
        if "capture" in command[-1]:
            return subprocess.CompletedProcess(command, 0, stdout=_rich_png_bytes(seed=4), stderr=b"")
        if "inspect-tree" in command[-1]:
            return subprocess.CompletedProcess(command, code, stdout=response, stderr="")
        return subprocess.CompletedProcess(command, 0, stdout="", stderr="")

    monkeypatch.setattr(windows_capture.subprocess, "run", execute)
    receipt = windows_capture.run_capture(spike_dir=tmp_path, out_dir=tmp_path / "out",
                                          cells=["desktop"], remote_host="mock.test")
    assert (receipt["status"], receipt["verdict"]) == ("INSPECT_TREE_FAILED", "INFRA_ERROR")
    assert receipt["captures"] == []
    assert not list((tmp_path / "out").glob("*.uia3.json"))


@pytest.mark.parametrize("cells", [["unknown"], ["desktop", "unknown"]])
def test_windows_unmatched_capture_requests_fail_before_remote_execution(tmp_path, monkeypatch, cells):
    monkeypatch.setattr(windows_capture, "probe_environment", lambda **kwargs: {
        "ready": True, "mode": "remote-ssh", "host": "test",
        "requirements": [], "missing": [], "reason": "test",
    })
    monkeypatch.setattr(windows_capture.subprocess, "run", lambda *_a, **_k: pytest.fail("unexpected remote call"))
    receipt = windows_capture.run_capture(spike_dir=tmp_path, out_dir=tmp_path / "out",
                                          cells=cells, remote_host="mock.test")
    assert (receipt["status"], receipt["verdict"]) == ("NO_MATCHING_FIXTURES", "FAIL")
    assert not receipt["captures"]
