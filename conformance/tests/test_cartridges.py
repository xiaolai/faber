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
import platform
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
STACKS_DIR = REPO_ROOT / "stacks"
FIXTURES_PATH = REPO_ROOT / "conformance" / "fixtures" / "adaptive-layout-fixtures.json"

PLATFORMS = ("ios", "android", "linux", "windows", "harmonyos")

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
def test_capture_cli_emits_valid_json_receipt(plat: str, tmp_path: Path) -> None:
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
            "--json",
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, f"{plat} capture.py failed: {proc.stderr}"
    receipt: Dict[str, Any] = json.loads(proc.stdout)
    missing_keys = REQUIRED_RECEIPT_KEYS - set(receipt.keys())
    assert not missing_keys, f"{plat} receipt missing keys: {missing_keys}"
    assert receipt["platform"] == plat
    assert receipt["driver"] == f"stacks/{plat}/capture.py"
    assert receipt["verdict"] in {"PASS", "FAIL", "SKIPPED", "INFRA_ERROR", "REVIEW_REQUIRED"}
    assert len(receipt["fixtures_loaded"]) >= 1


@pytest.mark.parametrize("plat", PLATFORMS)
def test_capture_cli_dry_run_plans_fixtures(plat: str, tmp_path: Path) -> None:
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
    )
    assert proc.returncode == 0, proc.stderr
    receipt = json.loads(proc.stdout)
    assert receipt["verdict"] == "SKIPPED"
    assert receipt["status"] in {"DRY_RUN", "UNSUPPORTED_ENV"}
    if receipt["status"] == "DRY_RUN":
        assert len(receipt["captures"]) == len(receipt["fixtures_loaded"])


def test_windows_honest_skipped_on_non_windows_host(tmp_path: Path) -> None:
    if platform.system() == "Windows":
        pytest.skip("Only verifies non-Windows honest SKIPPED behavior")
    script = STACKS_DIR / "windows" / "capture.py"
    proc = subprocess.run(
        [sys.executable, str(script), "--spike-dir", str(tmp_path), "--strict-env", "--json"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 2
    receipt = json.loads(proc.stdout)
    assert receipt["verdict"] == "SKIPPED"
    assert receipt["status"] == "UNSUPPORTED_ENV"
    assert "windows-11-runner" in receipt["missing"]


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
