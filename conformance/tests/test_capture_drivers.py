"""Unit tests for Faber G-01 Tier 1 capture drivers (linux, ios, android) and 5-platform runner dispatch.

Mocks subprocess invocations for:
- Linux headless Wayland (`cage`/`labwc` + `grim`, both native Linux and Lima ARM64 `limactl shell`/`copy`)
- iOS Simulator (`xcrun simctl` boot/bootstatus/openurl/screenshot, local headless & remote SSH `--host`, never GUI)
- Android Foldable (`adb` dumpsys SurfaceFlinger, hinge-angle, device_state, wm size, `exec-out screencap -p`)
- `conformance/runner.py` 10-phase dispatch across all 5 platforms (`macos`, `web`, `linux`, `ios`, `android`)
"""

from __future__ import annotations

import io
import json
import subprocess
import sys
from pathlib import Path
from typing import Any, List, Sequence

import pytest
from PIL import Image, ImageDraw

REPO_ROOT = Path(__file__).resolve().parents[2]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from conformance.runner import LIFECYCLE_ORDER, SUPPORTED_TARGETS, AuditRunner
from stacks.android import capture as android_capture
from stacks.harmonyos import capture as harmonyos_capture
from stacks.ios import capture as ios_capture
from stacks.linux import capture as linux_capture
from stacks.macos.capture import CommandResult


def _rich_png_bytes(seed: int = 1, width: int = 160, height: int = 120) -> bytes:
    """Generate a high-entropy PNG byte payload so Layer 2 entropy checks PASS."""
    img = Image.new("RGB", (width, height), (242, 246, 250))
    draw = ImageDraw.Draw(img)
    for i in range(0, width, 16):
        color = (35 + ((i + seed * 31) % 180), 65 + ((i * 2 + seed * 17) % 160), 115 + ((i * 3) % 120))
        draw.rectangle([i, 0, i + 12, height], fill=color)
    for j in range(0, height, 20):
        draw.line([(0, j), (width, j + ((seed * 9) % 28))], fill=(20, 30, 45), width=3)
    draw.ellipse([24, 24, 96, 96], fill=(215, 75, 45), outline=(12, 12, 12))
    buf = io.BytesIO()
    img.save(buf, format="PNG")
    return buf.getvalue()


def _write_rich_png(path: Path, seed: int = 1) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(_rich_png_bytes(seed=seed))
    return path


# ---------------------------------------------------------------------------
# 1. Linux Capture Driver (Lima ARM64 + Native Wayland cage/labwc + grim)
# ---------------------------------------------------------------------------


def test_linux_capture_lima_arm64_real_pngs_pass(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    spike_dir = tmp_path / "linux_spike"
    spike_dir.mkdir()
    (spike_dir / "Cargo.toml").write_text('[package]\nname = "spike"\nversion = "0.1.0"\n', encoding="utf-8")
    out_dir = tmp_path / "out"

    recorded: List[List[str]] = []

    monkeypatch.setattr(linux_capture.platform, "system", lambda: "Darwin")
    monkeypatch.setattr(linux_capture.shutil, "which", lambda name: "/opt/homebrew/bin/limactl" if name == "limactl" else None)

    def fake_run(cmd: Sequence[str], **kwargs: Any) -> subprocess.CompletedProcess[str]:
        cmd_list = [str(c) for c in cmd]
        recorded.append(cmd_list)
        if cmd_list[:3] == ["limactl", "list", "--json"]:
            return subprocess.CompletedProcess(cmd_list, 0, stdout='{"name":"mochie-linux","status":"Running"}\n', stderr="")
        if cmd_list[:2] == ["limactl", "shell"] and "fc-list" in cmd_list:
            return subprocess.CompletedProcess(cmd_list, 0, stdout="Noto Sans CJK SC\nDejaVu Sans\n", stderr="")
        if cmd_list[:2] == ["limactl", "shell"]:
            return subprocess.CompletedProcess(cmd_list, 0, stdout="ok", stderr="")
        if cmd_list[:2] == ["limactl", "copy"]:
            dest = Path(cmd_list[3])
            _write_rich_png(dest, seed=len(recorded))
            return subprocess.CompletedProcess(cmd_list, 0, stdout="", stderr="")
        return subprocess.CompletedProcess(cmd_list, 0, stdout="", stderr="")

    monkeypatch.setattr(linux_capture.subprocess, "run", fake_run)

    receipt = linux_capture.run_capture(
        spike_dir=spike_dir,
        out_dir=out_dir,
        cells=["desktop"],
        lima_instance="mochie-linux",
    )

    assert receipt["verdict"] == "PASS"
    assert receipt["status"] == "OK"
    assert receipt["mode"] == "lima-arm64"
    assert receipt["font_cjk_verified"] is True
    assert len(receipt["captures"]) == 1
    cap = receipt["captures"][0]
    assert cap["cell"] == "desktop"
    png_path = Path(cap["png"])
    assert png_path.is_file() and png_path.stat().st_size > 0
    assert any("WLR_BACKENDS=headless" in " ".join(c) and "grim" in " ".join(c) for c in recorded)
    assert any(c[:2] == ["limactl", "copy"] for c in recorded)


def test_linux_capture_native_wayland_real_pngs_pass(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    spike_dir = tmp_path / "linux_native"
    spike_dir.mkdir()
    out_dir = tmp_path / "out"

    monkeypatch.setattr(linux_capture.platform, "system", lambda: "Linux")
    monkeypatch.setattr(
        linux_capture.shutil,
        "which",
        lambda name: f"/usr/bin/{name}" if name in ("labwc", "grim", "cargo", "fc-list") else None,
    )

    def fake_run(cmd: Sequence[str], **kwargs: Any) -> subprocess.CompletedProcess[str]:
        cmd_list = [str(c) for c in cmd]
        if cmd_list[0] == "fc-list":
            return subprocess.CompletedProcess(cmd_list, 0, stdout="Noto Sans CJK SC\n", stderr="")
        if cmd_list[:2] == ["bash", "-lc"]:
            assert "labwc" in cmd_list[2]
            assert "grim" in cmd_list[2]
            _write_rich_png(out_dir / "desktop.png", seed=2)
            return subprocess.CompletedProcess(cmd_list, 0, stdout="", stderr="")
        return subprocess.CompletedProcess(cmd_list, 0, stdout="", stderr="")

    monkeypatch.setattr(linux_capture.subprocess, "run", fake_run)

    receipt = linux_capture.run_capture(
        spike_dir=spike_dir,
        out_dir=out_dir,
        cells=["desktop"],
        app_cmd="./target/release/mochie",
    )
    assert receipt["verdict"] == "PASS"
    assert receipt["status"] == "OK"
    assert receipt["mode"] == "native-wayland"
    assert Path(receipt["captures"][0]["png"]).is_file()


# ---------------------------------------------------------------------------
# 2. iOS Capture Driver (`xcrun simctl` remote SSH & local headless, no GUI)
# ---------------------------------------------------------------------------


def test_ios_capture_remote_ssh_simctl_pass(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    spike_dir = tmp_path / "ios_spike"
    spike_dir.mkdir()
    (spike_dir / "Package.swift").write_text("// swift-tools-version: 6.0\n", encoding="utf-8")
    out_dir = tmp_path / "out"

    recorded: List[List[str]] = []
    monkeypatch.setattr(ios_capture.shutil, "which", lambda name: f"/usr/bin/{name}")

    def fake_run(cmd: Sequence[str], **kwargs: Any) -> subprocess.CompletedProcess[str]:
        cmd_list = [str(c) for c in cmd]
        recorded.append(cmd_list)
        # Never launch Simulator.app GUI!
        assert "open -a Simulator" not in " ".join(cmd_list)

        if cmd_list[0] == "ssh":
            remote_cmd = cmd_list[4]
            if "list runtimes --json" in remote_cmd:
                payload = {"runtimes": [{"isAvailable": True, "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-26-0", "name": "iOS 26.0"}]}
                return subprocess.CompletedProcess(cmd_list, 0, stdout=json.dumps(payload), stderr="")
            if "list devices available --json" in remote_cmd:
                payload = {"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-26-0": [{"udid": "SIM-UDID-1234", "state": "Shutdown", "isAvailable": True}]}}
                return subprocess.CompletedProcess(cmd_list, 0, stdout=json.dumps(payload), stderr="")
            return subprocess.CompletedProcess(cmd_list, 0, stdout="", stderr="")
        if cmd_list[0] == "scp":
            dest = Path(cmd_list[4])
            _write_rich_png(dest, seed=3)
            return subprocess.CompletedProcess(cmd_list, 0, stdout="", stderr="")
        return subprocess.CompletedProcess(cmd_list, 0, stdout="", stderr="")

    monkeypatch.setattr(ios_capture.subprocess, "run", fake_run)

    receipt = ios_capture.run_capture(
        spike_dir=spike_dir,
        out_dir=out_dir,
        cells=["phone-portrait"],
        remote_host="idle-mini.local",
        bundle_id="com.mochie.ios",
        url="mochie://auth/login",
    )

    assert receipt["verdict"] == "PASS"
    assert receipt["status"] == "OK"
    assert receipt["mode"] == "remote-ssh"
    assert receipt["udid"] == "SIM-UDID-1234"
    assert len(receipt["captures"]) == 1
    assert Path(receipt["captures"][0]["png"]).is_file()
    joined = "\n".join(" ".join(c) for c in recorded)
    assert "simctl boot SIM-UDID-1234" in joined
    assert "simctl openurl SIM-UDID-1234 mochie://auth/login" in joined
    assert "simctl io SIM-UDID-1234 screenshot" in joined
    assert "scp -o BatchMode=yes idle-mini.local:/tmp/faber-ios-phone-portrait.png" in joined


def test_ios_capture_refuses_active_workstation_without_host_or_headless_flag(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    spike_dir = tmp_path / "ios_spike"
    spike_dir.mkdir()
    (spike_dir / "Package.swift").write_text("// swift-tools-version: 6.0\n", encoding="utf-8")

    monkeypatch.delenv("FABER_REMOTE_HOST", raising=False)
    monkeypatch.setattr(ios_capture.platform, "system", lambda: "Darwin")
    monkeypatch.setattr(ios_capture.shutil, "which", lambda name: f"/usr/bin/{name}")
    monkeypatch.setattr(
        ios_capture,
        "_list_available_ios_runtimes",
        lambda: [{"isAvailable": True, "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-26-0", "name": "iOS 26.0"}],
    )

    receipt = ios_capture.run_capture(
        spike_dir=spike_dir,
        out_dir=tmp_path / "out",
        cells=["phone-portrait"],
    )
    assert receipt["verdict"] == "SKIPPED"
    assert receipt["status"] == "UNSUPPORTED_ENV"
    assert "--host" in receipt["reason"]


# ---------------------------------------------------------------------------
# 3. Android Capture Driver (`adb screencap -p` + FoldingFeature postures)
# ---------------------------------------------------------------------------


def test_android_capture_adb_screencap_and_postures_pass(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    out_dir = tmp_path / "out"
    recorded: List[List[str]] = []

    monkeypatch.setenv("ANDROID_HOME", "/opt/android-sdk")
    monkeypatch.setattr(android_capture.shutil, "which", lambda name: "/opt/android-sdk/platform-tools/adb" if name == "adb" else None)

    def fake_run(cmd: Sequence[str], **kwargs: Any) -> subprocess.CompletedProcess[Any]:
        cmd_list = [str(c) for c in cmd]
        recorded.append(cmd_list)
        if cmd_list == ["adb", "devices"]:
            return subprocess.CompletedProcess(cmd_list, 0, stdout="List of devices attached\nemulator-5554\tdevice\n", stderr="")
        if "SurfaceFlinger" in cmd_list:
            return subprocess.CompletedProcess(cmd_list, 0, stdout="Display 0 (HWC)\nDisplay 1 (HWC)\n", stderr="")
        if "exec-out" in cmd_list and "screencap" in cmd_list:
            return subprocess.CompletedProcess(cmd_list, 0, stdout=_rich_png_bytes(seed=len(recorded)), stderr=b"")
        return subprocess.CompletedProcess(cmd_list, 0, stdout="", stderr="")

    monkeypatch.setattr(android_capture.subprocess, "run", fake_run)

    receipt = android_capture.run_capture(
        spike_dir=tmp_path,
        out_dir=out_dir,
        cells=["cover", "tabletop-hinge"],
    )

    assert receipt["verdict"] == "PASS"
    assert receipt["status"] == "OK"
    assert receipt["selected_serial"] == "emulator-5554"
    assert receipt["displays"] == {"inner": "0", "cover": "1"}
    assert len(receipt["captures"]) == 2
    for cap in receipt["captures"]:
        p = Path(cap["png"])
        assert p.is_file() and p.stat().st_size > 0

    joined = "\n".join(" ".join(c) for c in recorded)
    assert "emu sensor set hinge-angle 0" in joined
    assert "emu sensor set hinge-angle 110" in joined
    assert "exec-out screencap -p -d 1" in joined
    assert "exec-out screencap -p -d 0" in joined
    assert "shell wm size reset" in joined


# ---------------------------------------------------------------------------
# 4. Conformance Runner 5-Platform Dispatch (`macos`, `web`, `linux`, `ios`, `android`)
# ---------------------------------------------------------------------------


def test_runner_supports_all_5_tier1_targets() -> None:
    assert set(SUPPORTED_TARGETS) == {"macos", "web", "linux", "ios", "android", "windows", "harmonyos"}


@pytest.mark.parametrize("target", ("linux", "ios", "android", "harmonyos"))
def test_runner_dispatches_tier1_targets_end_to_end_pass(
    target: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    spike_dir = tmp_path / f"{target}_spike"
    spike_dir.mkdir()
    out_dir = tmp_path / "evidence"

    def fake_probe(**_kwargs: Any) -> dict[str, Any]:
        return {"ready": True, "status": "READY", "reason": f"{target} ready"}

    def fake_capture(spike_dir: Path, out_dir: Path, **_kwargs: Any) -> dict[str, Any]:
        png = _write_rich_png(out_dir / f"{target}_cell.png", seed=7)
        return {
            "schemaVersion": "1.0",
            "platform": target,
            "driver": f"stacks/{target}/capture.py",
            "verdict": "PASS",
            "status": "OK",
            "reason": "ok",
            "captures": [{"cell": f"{target}_cell", "size": "393x852", "png": str(png), "image": str(png)}],
        }

    if target == "linux":
        monkeypatch.setattr(linux_capture, "probe_environment", fake_probe)
        monkeypatch.setattr(linux_capture, "run_capture", fake_capture)
    elif target == "ios":
        monkeypatch.setattr(ios_capture, "probe_environment", fake_probe)
        monkeypatch.setattr(ios_capture, "run_capture", fake_capture)
    elif target == "android":
        monkeypatch.setattr(android_capture, "probe_environment", fake_probe)
        monkeypatch.setattr(android_capture, "run_capture", fake_capture)
    elif target == "harmonyos":
        monkeypatch.setattr(harmonyos_capture, "probe_environment", fake_probe)
        monkeypatch.setattr(harmonyos_capture, "run_capture", fake_capture)

    runner = AuditRunner(remote_host="idle-mini.local" if target == "ios" else None, settle_seconds=0.0)
    receipt = runner.run(spike_dir, target=target, out_dir=out_dir)

    assert receipt["verdict"] == "PASS"
    assert receipt["platform"] == target
    assert [p["phase"] for p in receipt["lifecycle"]] == [p.value for p in LIFECYCLE_ORDER]
    bundle_dir = Path(receipt["bundleDir"])
    assert (bundle_dir / "capture-manifest.json").is_file()
    assert (bundle_dir / "state-matrix.json").is_file()
    assert (bundle_dir / "receipt.json").is_file()
    assert (bundle_dir / "BUNDLE_SHA256").is_file()


@pytest.mark.parametrize("target", ("linux", "ios", "android", "harmonyos"))
def test_runner_fails_closed_skipped_when_sdk_or_host_unavailable(
    target: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    spike_dir = tmp_path / f"{target}_spike"
    spike_dir.mkdir()
    out_dir = tmp_path / "evidence"

    monkeypatch.delenv("FABER_REMOTE_HOST", raising=False)
    monkeypatch.setattr(linux_capture, "probe_environment", lambda **_kw: {"ready": False, "reason": "no lima"})
    monkeypatch.setattr(ios_capture, "probe_environment", lambda **_kw: {"ready": False, "reason": "no simctl"})
    monkeypatch.setattr(android_capture, "probe_environment", lambda **_kw: {"ready": False, "reason": "no adb"})
    monkeypatch.setattr(harmonyos_capture, "probe_environment", lambda **_kw: {"ready": False, "reason": "no hdc"})

    runner = AuditRunner(remote_host=None, settle_seconds=0.0)
    receipt = runner.run(spike_dir, target=target, out_dir=out_dir)

    assert receipt["verdict"] == "SKIPPED"
    assert [p["phase"] for p in receipt["lifecycle"]] == [p.value for p in LIFECYCLE_ORDER]
    assert receipt["lifecycle"][-1]["phase"] == "RESET"
    assert receipt["lifecycle"][-1]["status"] == "OK"
