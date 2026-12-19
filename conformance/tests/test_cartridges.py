"""Faber Wave 2-C platform cartridge & adaptive-layout-fixtures test suite.

Validates:
- All 5 platform cartridges (ios, android, linux, windows, harmonyos):
  - NOTES.md completeness & platform invariants
  - probes/ compile probe presence & key APIs
  - capture.py CLI execution, canonical JSON receipt schema, dry-run plans,
    and honest SKIPPED (UNSUPPORTED_ENV) behavior when runtimes are absent
- conformance/fixtures/adaptive-layout-fixtures.json (XPL-001) schema & 7 postures
"""

from __future__ import annotations

import importlib.util
import json
import os
import platform
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict, Optional

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
STACKS_DIR = REPO_ROOT / "stacks"
FIXTURES_PATH = REPO_ROOT / "conformance" / "fixtures" / "adaptive-layout-fixtures.json"

PLATFORMS = ("ios", "android", "linux", "windows", "harmonyos")

# Environment variables that could point capture scripts at real SDKs,
# connected hardware devices, or remote runners. Stripped in all unit tests.
DEVICE_ENV_VARS = (
    "ANDROID_HOME",
    "ANDROID_SDK_ROOT",
    "ANDROID_SERIAL",
    "ADB_SERVER_SOCKET",
    "FABER_REMOTE_HOST",
    "FABER_WINDOWS_HOST",
    "DEVECO_SDK_HOME",
    "OHOS_SDK_HOME",
    "LIMA_HOME",
    "DEVELOPER_DIR",
)

# Minimal valid 1x1 transparent PNG payload for sentinel capture tools.
MINIMAL_PNG_BYTES = (
    b"\x89PNG\r\n\x1a\n"
    b"\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89"
    b"\x00\x00\x00\nIDATx\x9cc\x00\x01\x00\x00\x05\x00\x01\r\n-\xb4"
    b"\x00\x00\x00\x00IEND\xaeB`\x82"
)


def _isolated_env(path_dir: Path, extra: Optional[Dict[str, str]] = None) -> Dict[str, str]:
    """Build a hardware-isolated subprocess environment with a controlled PATH."""
    env = os.environ.copy()
    for key in DEVICE_ENV_VARS:
        env.pop(key, None)
    env["PATH"] = str(path_dir)
    if extra:
        env.update(extra)
    return env


def _write_sentinel_tool(bin_dir: Path, name: str, script_body: str) -> Path:
    """Create an executable Python sentinel shim inside bin_dir."""
    bin_dir.mkdir(parents=True, exist_ok=True)
    tool_path = bin_dir / name
    tool_path.write_text(f"#!{sys.executable}\n{script_body}", encoding="utf-8")
    tool_path.chmod(0o755)
    return tool_path


@pytest.fixture(scope="module")
def packaged_stacks(tmp_path_factory):
    """Exercise the portable distribution with no Cargo or device tools on PATH."""
    from conformance.core_adapter import command

    portable = tmp_path_factory.mktemp("portable-cartridges")
    shutil.copy2(command(REPO_ROOT)[0], portable / "faber-conformance")
    ignore = shutil.ignore_patterns("__pycache__", "tests", "testdata")
    for folder in ("conformance", "stacks"):
        shutil.copytree(REPO_ROOT / folder, portable / folder, ignore=ignore)
    return portable / "stacks"


@pytest.fixture(autouse=True)
def _isolate_host_tool_env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch, packaged_stacks: Path) -> Path:
    """Guarantee no test in this module can resolve host adb/simctl/hdc/limactl/ssh."""
    monkeypatch.setattr(sys.modules[__name__], "STACKS_DIR", packaged_stacks)
    empty_bin = tmp_path / "isolated-empty-bin"
    empty_bin.mkdir(parents=True, exist_ok=True)
    monkeypatch.setenv("PATH", str(empty_bin))
    for key in DEVICE_ENV_VARS:
        monkeypatch.delenv(key, raising=False)
    return empty_bin

EXPECTED_PROBES: Dict[str, tuple[str, list[str]]] = {
    "ios": ("SwiftUIProbe.swift", ["NavigationSplitView", "horizontalSizeClass", "safeAreaInset"]),
    "android": ("ComposeM3EProbe.kt", ["FoldingFeature", "navigationBarsPadding", "imePadding"]),
    "linux": ("gtk4_adw_probe.rs", ["libadwaita", "NavigationSplitView", "Noto Sans CJK SC"]),
    "windows": ("WinUI3Probe.xaml", ["NavigationView", "TitleBar", "AutomationProperties.Name"]),
    "harmonyos": ("ArkUIProbe.ets", ["SideBarContainer", "$r('sys.", "expandSafeArea"]),
}

EXPECTED_NOTES_KEYWORDS: Dict[str, list[str]] = {
    "ios": ["simctl", "XCUITest", "SKIPPED"],
    "android": ["adb", "FoldingFeature", "cover", "inner", "SKIPPED"],
    "linux": ["Lima", "cage", "labwc", "grim", "Noto Sans CJK SC", "gtk4-rs", "SKIPPED"],
    "windows": ["WinUI 3", "FlaUI", "UIA3", "WGC", "SKIPPED"],
    "harmonyos": ["ArkUI", "hdc", "SKIPPED"],
}

REQUIRED_RECEIPT_KEYS = {
    "schemaVersion",
    "platform",
    "driver",
    "verdict",
    "status",
    "reason",
    "host",
    "requirements",
    "missing",
    "fixtures_loaded",
    "captures",
    "lifecycle",
    "timestamp",
}


def _load_capture_module(plat: str):
    path = STACKS_DIR / plat / "capture.py"
    spec = importlib.util.spec_from_file_location(f"faber_capture_{plat}", path)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def test_adaptive_layout_fixtures_schema_and_all_7_postures() -> None:
    assert FIXTURES_PATH.is_file(), f"Missing {FIXTURES_PATH}"
    data = json.loads(FIXTURES_PATH.read_text(encoding="utf-8"))

    assert data["schemaVersion"] == "1.0"
    assert data["ruleId"] == "XPL-001"
    assert "globalInvariants" in data

    by_id = {f["id"]: f for f in data["fixtures"]}
    expected_dims = {
        "cover": (360, 780),
        "phone-portrait": (393, 852),
        "phone-landscape": (852, 393),
        "duo-foldable": (594, 350),
        "unfolded-tablet": (840, 1100),
        "tabletop-hinge": (840, 1100),
        "desktop": (1440, 900),
    }
    assert set(expected_dims.keys()).issubset(set(by_id.keys()))

    for fid, (w, h) in expected_dims.items():
        fx = by_id[fid]
        assert fx["width"] == w, f"{fid} width mismatch"
        assert fx["height"] == h, f"{fid} height mismatch"
        assert fx["platforms"], f"{fid} must list target platforms"
        assert fx["archetypes"], f"{fid} must list supported archetypes"
        assert "windowSizeClass" in fx

    # Specific posture invariants
    assert by_id["duo-foldable"]["hasNavigationRail"] is True
    assert by_id["cover"]["displayRole"] == "cover"
    assert by_id["unfolded-tablet"]["displayRole"] == "inner"

    tabletop = by_id["tabletop-hinge"]
    assert tabletop["hinge"] is not None
    assert tabletop["hinge"]["orientation"] == "horizontal"
    assert tabletop["hinge"]["state"] == "HALF_OPENED"
    assert tabletop["hinge"]["occlusionRect"]["height"] > 0


@pytest.mark.parametrize("plat", PLATFORMS)
def test_cartridge_notes_and_probes_complete(plat: str) -> None:
    plat_dir = STACKS_DIR / plat
    notes = plat_dir / "NOTES.md"
    capture = plat_dir / "capture.py"
    probes_dir = plat_dir / "probes"

    assert notes.is_file(), f"Missing {notes}"
    assert capture.is_file(), f"Missing {capture}"
    assert probes_dir.is_dir(), f"Missing {probes_dir}"

    notes_text = notes.read_text(encoding="utf-8")
    for kw in EXPECTED_NOTES_KEYWORDS[plat]:
        assert kw in notes_text, f"{plat}/NOTES.md missing keyword '{kw}'"

    probe_file, probe_tokens = EXPECTED_PROBES[plat]
    probe_path = probes_dir / probe_file
    assert probe_path.is_file(), f"Missing compile probe {probe_path}"
    probe_text = probe_path.read_text(encoding="utf-8")
    for tok in probe_tokens:
        assert tok in probe_text, f"{probe_path} missing expected API token '{tok}'"


@pytest.mark.parametrize("plat", PLATFORMS)
def test_capture_cli_emits_valid_json_receipt(
    plat: str, tmp_path: Path, _isolate_host_tool_env: Path
) -> None:
    script = STACKS_DIR / plat / "capture.py"
    out_dir = tmp_path / "out"
    proc = subprocess.run(
        [
            sys.executable,
            str(script),
            "--spike-dir",
            str(tmp_path),
            "--out-dir",
            str(out_dir),
            "--fixtures",
            str(FIXTURES_PATH),
            "--json",
        ],
        capture_output=True,
        text=True,
        check=False,
        env=_isolated_env(_isolate_host_tool_env),
    )
    assert proc.returncode == 0, f"{plat} capture.py failed: {proc.stderr}"
    receipt: Dict[str, Any] = json.loads(proc.stdout)
    missing_keys = REQUIRED_RECEIPT_KEYS - set(receipt.keys())
    assert not missing_keys, f"{plat} receipt missing keys: {missing_keys}"
    assert receipt["platform"] == plat
    assert receipt["driver"] == f"stacks/{plat}/capture.py"
    # With isolated empty PATH and stripped SDK/remote env, every driver MUST
    # deterministically report SKIPPED (UNSUPPORTED_ENV) without touching hardware.
    assert receipt["verdict"] == "SKIPPED"
    assert receipt["status"] == "UNSUPPORTED_ENV"
    assert len(receipt["missing"]) >= 1
    assert receipt["captures"] == []
    assert not out_dir.exists() or not list(out_dir.glob("*.png"))
    assert len(receipt["fixtures_loaded"]) >= 1


@pytest.mark.parametrize("plat", PLATFORMS)
def test_capture_cli_dry_run_plans_fixtures(
    plat: str, tmp_path: Path, _isolate_host_tool_env: Path
) -> None:
    script = STACKS_DIR / plat / "capture.py"
    proc = subprocess.run(
        [
            sys.executable,
            str(script),
            "--spike-dir",
            str(tmp_path),
            "--out-dir",
            str(tmp_path / "out"),
            "--fixtures",
            str(FIXTURES_PATH),
            "--dry-run",
            "--json",
        ],
        capture_output=True,
        text=True,
        check=False,
        env=_isolated_env(_isolate_host_tool_env),
    )
    assert proc.returncode == 0, proc.stderr
    receipt = json.loads(proc.stdout)
    assert receipt["verdict"] == "SKIPPED"
    assert receipt["status"] in {"DRY_RUN", "UNSUPPORTED_ENV"}
    if receipt["status"] == "DRY_RUN":
        assert len(receipt["captures"]) == len(receipt["fixtures_loaded"])


def test_windows_honest_skipped_on_non_windows_host(
    tmp_path: Path, _isolate_host_tool_env: Path
) -> None:
    if platform.system() == "Windows":
        pytest.skip("Only verifies non-Windows honest SKIPPED behavior")
    script = STACKS_DIR / "windows" / "capture.py"
    proc = subprocess.run(
        [sys.executable, str(script), "--spike-dir", str(tmp_path), "--strict-env", "--json"],
        capture_output=True,
        text=True,
        check=False,
        env=_isolated_env(_isolate_host_tool_env),
    )
    assert proc.returncode == 2
    receipt = json.loads(proc.stdout)
    assert receipt["verdict"] == "SKIPPED"
    assert receipt["status"] == "UNSUPPORTED_ENV"
    assert "windows-11-runner" in receipt["missing"]


def test_android_cli_with_sentinel_fake_adb_never_touches_real_device(tmp_path: Path) -> None:
    sentinel_bin = tmp_path / "sentinel-bin"
    sentinel_log = tmp_path / "adb-sentinel.log"
    fake_sdk = tmp_path / "fake-android-sdk"
    fake_sdk.mkdir()
    out_dir = tmp_path / "out"

    _write_sentinel_tool(
        sentinel_bin,
        "adb",
        f"""
import json, sys
from pathlib import Path

log_path = Path({str(sentinel_log)!r})
args = sys.argv[1:]
with log_path.open("a", encoding="utf-8") as fh:
    fh.write(json.dumps(args) + "\\n")

if args == ["devices"]:
    sys.stdout.write("List of devices attached\\nemulator-sentinel-5554\\tdevice\\n")
    sys.exit(0)

if args[:2] == ["-s", "emulator-sentinel-5554"]:
    rest = args[2:]
    if rest == ["shell", "dumpsys", "SurfaceFlinger", "--display-id"]:
        sys.stdout.write("Display 0 (HWC display 0)\\nDisplay 1 (HWC display 1)\\n")
        sys.exit(0)
    if rest[:3] == ["exec-out", "screencap", "-p"]:
        sys.stdout.buffer.write({MINIMAL_PNG_BYTES!r})
        sys.exit(0)
    if rest[:2] in (["emu", "sensor"], ["shell", "cmd"], ["shell", "wm"]):
        sys.exit(0)

sys.stderr.write(f"unexpected sentinel adb args: {{args!r}}\\n")
sys.exit(99)
""",
    )

    script = STACKS_DIR / "android" / "capture.py"
    proc = subprocess.run(
        [
            sys.executable,
            str(script),
            "--spike-dir",
            str(tmp_path),
            "--out-dir",
            str(out_dir),
            "--fixtures",
            str(FIXTURES_PATH),
            "--cells",
            "cover,tabletop-hinge",
            "--json",
        ],
        capture_output=True,
        text=True,
        check=False,
        env=_isolated_env(sentinel_bin, {"ANDROID_HOME": str(fake_sdk)}),
    )
    assert proc.returncode == 0, proc.stderr
    receipt = json.loads(proc.stdout)
    assert receipt["verdict"] == "PASS"
    assert receipt["status"] == "OK"
    assert receipt["selected_serial"] == "emulator-sentinel-5554"
    assert len(receipt["captures"]) == 2
    for cap in receipt["captures"]:
        png = Path(cap["png"])
        assert png.is_file()
        assert png.read_bytes() == MINIMAL_PNG_BYTES

    recorded = [json.loads(line) for line in sentinel_log.read_text(encoding="utf-8").splitlines()]
    assert recorded[0] == ["devices"]
    assert any(
        cmd == ["-s", "emulator-sentinel-5554", "shell", "dumpsys", "SurfaceFlinger", "--display-id"]
        for cmd in recorded
    )
    assert any(
        cmd[:4] == ["-s", "emulator-sentinel-5554", "exec-out", "screencap"]
        for cmd in recorded
    )
    assert recorded[-1] == ["-s", "emulator-sentinel-5554", "shell", "wm", "size", "reset"]


def test_android_cli_with_sentinel_empty_adb_never_mutates_device(tmp_path: Path) -> None:
    sentinel_bin = tmp_path / "sentinel-bin"
    sentinel_log = tmp_path / "adb-empty.log"
    fake_sdk = tmp_path / "fake-android-sdk"
    fake_sdk.mkdir()

    _write_sentinel_tool(
        sentinel_bin,
        "adb",
        f"""
import json, sys
from pathlib import Path

log_path = Path({str(sentinel_log)!r})
args = sys.argv[1:]
with log_path.open("a", encoding="utf-8") as fh:
    fh.write(json.dumps(args) + "\\n")

if args == ["devices"]:
    sys.stdout.write("List of devices attached\\n\\n")
    sys.exit(0)

sys.stderr.write(f"tripwire: mutating adb command should never run: {{args!r}}\\n")
sys.exit(99)
""",
    )

    script = STACKS_DIR / "android" / "capture.py"
    proc = subprocess.run(
        [
            sys.executable,
            str(script),
            "--spike-dir",
            str(tmp_path),
            "--out-dir",
            str(tmp_path / "out"),
            "--fixtures",
            str(FIXTURES_PATH),
            "--json",
        ],
        capture_output=True,
        text=True,
        check=False,
        env=_isolated_env(sentinel_bin, {"ANDROID_HOME": str(fake_sdk)}),
    )
    assert proc.returncode == 0, proc.stderr
    receipt = json.loads(proc.stdout)
    assert receipt["verdict"] == "SKIPPED"
    assert receipt["status"] == "UNSUPPORTED_ENV"
    assert "arm64-avd-or-device" in receipt["missing"]

    recorded = [json.loads(line) for line in sentinel_log.read_text(encoding="utf-8").splitlines()]
    assert recorded == [["devices"]]


@pytest.mark.parametrize("plat", PLATFORMS)
def test_dry_run_cli_with_sentinel_tripwires_never_mutates_hardware(
    plat: str, tmp_path: Path
) -> None:
    sentinel_bin = tmp_path / "sentinel-tripwire-bin"
    tripwire_marker = tmp_path / "tripwire-triggered.log"

    # Read-only probe commands return empty lists; any mutating/capture/boot
    # command writes the tripwire marker and exits 99.
    tripwire_body = f"""
import json, os, sys
from pathlib import Path

tool = Path(sys.argv[0]).name
args = sys.argv[1:]
marker = Path({str(tripwire_marker)!r})

if tool == "adb" and args == ["devices"]:
    sys.stdout.write("List of devices attached\\n\\n")
    sys.exit(0)
if tool == "xcrun" and args[:3] == ["simctl", "list", "runtimes"]:
    sys.stdout.write('{{"runtimes": []}}')
    sys.exit(0)
if tool == "limactl" and args[:2] == ["list", "--json"]:
    sys.stdout.write("")
    sys.exit(0)
if tool == "hdc" and args == ["list", "targets"]:
    sys.stdout.write("[Empty]\\n")
    sys.exit(0)
if tool == "fc-list":
    sys.stdout.write("")
    sys.exit(0)

with marker.open("a", encoding="utf-8") as fh:
    fh.write(json.dumps({{"tool": tool, "args": args}}) + "\\n")
sys.exit(99)
"""
    for tool_name in (
        "adb",
        "xcrun",
        "xcodebuild",
        "limactl",
        "hdc",
        "hvigorw",
        "ssh",
        "dotnet",
        "faber-win-agent",
        "fc-list",
    ):
        _write_sentinel_tool(sentinel_bin, tool_name, tripwire_body)

    script = STACKS_DIR / plat / "capture.py"
    proc = subprocess.run(
        [
            sys.executable,
            str(script),
            "--spike-dir",
            str(tmp_path),
            "--out-dir",
            str(tmp_path / "out"),
            "--fixtures",
            str(FIXTURES_PATH),
            "--dry-run",
            "--json",
        ],
        capture_output=True,
        text=True,
        check=False,
        env=_isolated_env(sentinel_bin),
    )
    assert proc.returncode == 0, proc.stderr
    receipt = json.loads(proc.stdout)
    assert receipt["verdict"] == "SKIPPED"
    assert receipt["status"] in {"DRY_RUN", "UNSUPPORTED_ENV"}
    assert not tripwire_marker.exists(), (
        f"{plat} --dry-run invoked unexpected tool command: "
        f"{tripwire_marker.read_text(encoding='utf-8') if tripwire_marker.exists() else ''}"
    )


def test_android_dry_run_has_cover_inner_displays_and_folding_postures(tmp_path: Path) -> None:
    mod = _load_capture_module("android")
    receipt = mod.run_capture(
        spike_dir=tmp_path,
        out_dir=tmp_path / "out",
        fixtures_path=FIXTURES_PATH,
        cells=["cover", "tabletop-hinge", "unfolded-tablet"],
        dry_run=True,
    )
    assert receipt["status"] == "DRY_RUN"
    by_cell = {c["cell"]: c for c in receipt["captures"]}
    cover_cmds = [" ".join(cmd) for cmd in by_cell["cover"]["commands"]]
    tabletop_cmds = [" ".join(cmd) for cmd in by_cell["tabletop-hinge"]["commands"]]

    assert any("screencap -p -d 1" in c for c in cover_cmds)
    assert any("hinge-angle 0" in c for c in cover_cmds)
    assert any("screencap -p -d 0" in c for c in tabletop_cmds)
    assert any("hinge-angle 110" in c for c in tabletop_cmds)


def test_linux_dry_run_includes_noto_cjk_and_wayland_grim(tmp_path: Path) -> None:
    mod = _load_capture_module("linux")
    receipt = mod.run_capture(
        spike_dir=tmp_path,
        out_dir=tmp_path / "out",
        fixtures_path=FIXTURES_PATH,
        cells=["desktop"],
        dry_run=True,
    )
    assert receipt["status"] == "DRY_RUN"
    assert len(receipt["captures"]) == 1
    cap = receipt["captures"][0]
    assert "Noto Sans CJK SC" in cap["font_check"]
    cmd_str = " ".join(cap["command"])
    assert "WLR_BACKENDS=headless" in cmd_str
    assert "grim" in cmd_str


@pytest.mark.parametrize("plat", PLATFORMS)
def test_all_drivers_honest_skipped_when_runtime_absent(
    plat: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    mod = _load_capture_module(plat)
    monkeypatch.setattr(mod.shutil, "which", lambda _name: None)
    if hasattr(mod, "_list_available_ios_runtimes"):
        monkeypatch.setattr(mod, "_list_available_ios_runtimes", lambda: [])
    if hasattr(mod, "_list_adb_devices"):
        monkeypatch.setattr(mod, "_list_adb_devices", lambda: [])
    if hasattr(mod, "_running_lima_instances"):
        monkeypatch.setattr(mod, "_running_lima_instances", lambda: [])
    if hasattr(mod, "_list_hdc_targets"):
        monkeypatch.setattr(mod, "_list_hdc_targets", lambda: [])

    receipt = mod.run_capture(
        spike_dir=tmp_path,
        out_dir=tmp_path / "out",
        fixtures_path=FIXTURES_PATH,
        check_env=False,
        dry_run=False,
    )
    assert receipt["verdict"] == "SKIPPED"
    assert receipt["status"] == "UNSUPPORTED_ENV"
    assert len(receipt["missing"]) >= 1
