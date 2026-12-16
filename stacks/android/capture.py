#!/usr/bin/env python3
"""Android M3E + Foldable capture driver (adb + FoldingFeature posture console).

Supports distinct cover/inner display IDs and hinge posture transitions
(CLOSED cover, HALF_OPENED tabletop, FLAT unfolded). Returns an honest
SKIPPED (UNSUPPORTED_ENV) JSON receipt when adb, SDK, or AVD/device is absent.
"""

from __future__ import annotations

import argparse
import datetime
import json
import os
import platform
import re
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_FIXTURES = REPO_ROOT / "conformance" / "fixtures" / "adaptive-layout-fixtures.json"


def _utc_now() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _load_fixtures(fixtures_path: Path, cell_filter: Optional[List[str]] = None) -> List[Dict[str, Any]]:
    if not fixtures_path.is_file():
        return []
    data = json.loads(fixtures_path.read_text(encoding="utf-8"))
    fixtures = [f for f in data.get("fixtures", []) if "android" in f.get("platforms", [])]
    if cell_filter:
        wanted = set(cell_filter)
        fixtures = [f for f in fixtures if f.get("id") in wanted]
    return fixtures


def _list_adb_devices() -> List[str]:
    if not shutil.which("adb"):
        return []
    try:
        proc = subprocess.run(["adb", "devices"], capture_output=True, text=True, timeout=5, check=False)
        if proc.returncode != 0:
            return []
        devices: List[str] = []
        for line in proc.stdout.splitlines()[1:]:
            parts = line.strip().split()
            if len(parts) >= 2 and parts[1] == "device":
                devices.append(parts[0])
        return devices
    except Exception:
        return []


def _list_display_ids(serial: str) -> Dict[str, str]:
    """Query distinct cover/inner logical display IDs via dumpsys SurfaceFlinger."""
    try:
        proc = subprocess.run(
            ["adb", "-s", serial, "shell", "dumpsys", "SurfaceFlinger", "--display-id"],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
        ids = re.findall(r"Display\s+(\d+)", proc.stdout or "")
        if len(ids) >= 2:
            return {"inner": ids[0], "cover": ids[1]}
        if len(ids) == 1:
            return {"inner": ids[0], "cover": ids[0]}
    except Exception:
        pass
    return {"inner": "0", "cover": "1"}


def build_posture_commands(fixture: Dict[str, Any], serial: str, displays: Dict[str, str], out_file: Path) -> List[List[str]]:
    cfg = fixture.get("androidDisplayConfig") or {}
    selector = cfg.get("displaySelector", "inner")
    display_id = displays.get(selector, "0")
    hinge_angle = cfg.get("hingeAngleDeg")
    folding_state = cfg.get("foldingState")

    cmds: List[List[str]] = []
    if hinge_angle is not None:
        cmds.append(["adb", "-s", serial, "emu", "sensor", "set", "hinge-angle", str(hinge_angle)])
    if folding_state == "CLOSED":
        cmds.append(["adb", "-s", serial, "shell", "cmd", "device_state", "state", "0"])
    elif folding_state == "HALF_OPENED":
        cmds.append(["adb", "-s", serial, "shell", "cmd", "device_state", "state", "1"])
    elif folding_state == "FLAT":
        cmds.append(["adb", "-s", serial, "shell", "cmd", "device_state", "state", "2"])

    cmds.append(["adb", "-s", serial, "shell", "wm", "size", f"{fixture['width']}x{fixture['height']}"])
    cmds.append(["adb", "-s", serial, "exec-out", "screencap", "-p", "-d", display_id, ">", str(out_file)])
    return cmds


def probe_environment(serial: Optional[str] = None) -> Dict[str, Any]:
    host_os = platform.system()
    host_arch = platform.machine()
    requirements = ["adb", "android-sdk-36", "arm64-avd-or-device"]
    missing: List[str] = []

    has_adb = bool(shutil.which("adb"))
    sdk_set = bool(os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT"))
    devices = _list_adb_devices()

    if not has_adb:
        missing.append("adb")
    if not sdk_set:
        missing.append("android-sdk-env")
    if serial:
        if serial not in devices:
            missing.append(f"adb-device:{serial}")
    elif not devices:
        missing.append("arm64-avd-or-device")

    if missing:
        return {
            "ready": False,
            "status": "UNSUPPORTED_ENV",
            "reason": f"Android capture prerequisites missing: {', '.join(missing)}.",
            "host": {"os": host_os, "arch": host_arch},
            "requirements": requirements,
            "missing": missing,
            "devices": devices,
        }

    chosen = serial or devices[0]
    return {
        "ready": True,
        "status": "READY",
        "reason": f"Connected Android target {chosen} ready for FoldingFeature capture.",
        "host": {"os": host_os, "arch": host_arch},
        "requirements": requirements,
        "missing": [],
        "devices": devices,
        "selected_serial": chosen,
    }


def run_capture(
    spike_dir: Path,
    out_dir: Path,
    fixtures_path: Path = DEFAULT_FIXTURES,
    cells: Optional[List[str]] = None,
    serial: Optional[str] = None,
    apk: Optional[Path] = None,
    component: Optional[str] = None,
    url: Optional[str] = None,
    check_env: bool = False,
    dry_run: bool = False,
) -> Dict[str, Any]:
    env = probe_environment(serial=serial)
    fixtures = _load_fixtures(fixtures_path, cells)
    fixture_ids = [f["id"] for f in fixtures]

    receipt: Dict[str, Any] = {
        "schemaVersion": "1.0",
        "platform": "android",
        "driver": "stacks/android/capture.py",
        "host": env["host"],
        "requirements": env["requirements"],
        "missing": env["missing"],
        "devices": env["devices"],
        "spike_dir": str(spike_dir),
        "out_dir": str(out_dir),
        "fixtures_loaded": fixture_ids,
        "captures": [],
        "lifecycle": ["PREFLIGHT"],
        "timestamp": _utc_now(),
    }

    if dry_run:
        target_serial = env.get("selected_serial", "emulator-5554")
        displays = {"inner": "0", "cover": "1"}
        receipt["verdict"] = "SKIPPED"
        receipt["status"] = "DRY_RUN"
        receipt["reason"] = "Dry-run FoldingFeature posture plan generated; adb execution skipped."
        receipt["lifecycle"].extend(["PLAN_DISPLAY_IDS", "PLAN_POSTURES"])
        receipt["captures"] = [
            {
                "cell": f["id"],
                "size": f"{f['width']}x{f['height']}",
                "displayRole": f.get("displayRole", "primary"),
                "commands": build_posture_commands(f, target_serial, displays, out_dir / f"{f['id']}.png"),
            }
            for f in fixtures
        ]
        return receipt

    if not env["ready"]:
        receipt["verdict"] = "SKIPPED"
        receipt["status"] = "UNSUPPORTED_ENV"
        receipt["reason"] = env["reason"]
        return receipt

    if check_env:
        receipt["verdict"] = "PASS"
        receipt["status"] = "READY"
        receipt["reason"] = env["reason"]
        return receipt

    chosen = env["selected_serial"]
    out_dir.mkdir(parents=True, exist_ok=True)
    displays = _list_display_ids(chosen)
    receipt["selected_serial"] = chosen
    receipt["displays"] = displays
    receipt["lifecycle"].append("DISCOVER_DISPLAY_IDS")

    # Optional APK install
    if apk is not None:
        receipt["lifecycle"].append("INSTALL")
        inst_proc = subprocess.run(
            ["adb", "-s", chosen, "install", "-r", str(apk)],
            capture_output=True,
            text=True,
            timeout=120,
            check=False,
        )
        if inst_proc.returncode != 0:
            receipt["verdict"] = "INFRA_ERROR"
            receipt["status"] = "APK_INSTALL_FAILED"
            receipt["reason"] = (inst_proc.stderr or inst_proc.stdout or "adb install failed").strip()[:300]
            return receipt

    # Optional activity / deep-link launch
    if component or url:
        receipt["lifecycle"].append("DRIVE")
        am_cmd = ["adb", "-s", chosen, "shell", "am", "start"]
        if url:
            am_cmd.extend(["-a", "android.intent.action.VIEW", "-d", url])
        if component:
            am_cmd.extend(["-n", component])
        am_proc = subprocess.run(am_cmd, capture_output=True, text=True, timeout=20, check=False)
        if am_proc.returncode != 0:
            receipt["verdict"] = "INFRA_ERROR"
            receipt["status"] = "AM_START_FAILED"
            receipt["reason"] = (am_proc.stderr or am_proc.stdout or "am start failed").strip()[:300]
            return receipt

    receipt["lifecycle"].extend(["POSTURE_DRIVE", "CAPTURE"])
    captured: List[Dict[str, Any]] = []

    try:
        for f in fixtures:
            cid = f["id"]
            out_png = out_dir / f"{cid}.png"
            planned_cmds = build_posture_commands(f, chosen, displays, out_png)
            cfg = f.get("androidDisplayConfig") or {}
            selector = cfg.get("displaySelector", "inner")
            display_id = displays.get(selector, "0")

            # Execute posture & display setup commands (all commands except final screencap)
            for cmd in planned_cmds[:-1]:
                proc = subprocess.run(cmd, capture_output=True, text=True, timeout=15, check=False)
                # `adb emu sensor` is emulator-only; tolerate non-zero on physical devices
                if proc.returncode != 0 and "emu" not in cmd:
                    receipt["verdict"] = "INFRA_ERROR"
                    receipt["status"] = "POSTURE_FAILED"
                    receipt["reason"] = (
                        f"Posture command failed for {cid}: "
                        f"{(proc.stderr or proc.stdout or f'exit {proc.returncode}').strip()[:300]}"
                    )
                    receipt["captures"] = captured
                    return receipt

            # Capture raw PNG bytes via `adb -s <serial> exec-out screencap -p -d <display_id>`
            cap_cmd = ["adb", "-s", chosen, "exec-out", "screencap", "-p", "-d", display_id]
            cap_proc = subprocess.run(cap_cmd, capture_output=True, timeout=20, check=False)
            if cap_proc.returncode != 0 or not cap_proc.stdout:
                err_txt = (cap_proc.stderr or b"").decode("utf-8", errors="replace").strip()
                receipt["verdict"] = "INFRA_ERROR"
                receipt["status"] = "SCREENCAP_FAILED"
                receipt["reason"] = (
                    f"adb screencap failed for {cid} on display {display_id}: "
                    f"{err_txt or f'exit {cap_proc.returncode}, 0 bytes'}"
                )
                receipt["captures"] = captured
                return receipt

            out_png.write_bytes(cap_proc.stdout)
            if not out_png.is_file() or out_png.stat().st_size == 0:
                receipt["verdict"] = "FAIL"
                receipt["status"] = "MISSING_PNG"
                receipt["reason"] = f"Empty PNG written at {out_png} for {cid}."
                receipt["captures"] = captured
                return receipt

            captured.append({
                "cell": cid,
                "size": f"{f['width']}x{f['height']}",
                "displayRole": f.get("displayRole", "primary"),
                "displayId": display_id,
                "png": str(out_png),
                "image": str(out_png),
                "bytes": out_png.stat().st_size,
                "commands": planned_cmds,
            })
    finally:
        # Best-effort restore display override
        subprocess.run(
            ["adb", "-s", chosen, "shell", "wm", "size", "reset"],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )

    receipt["verdict"] = "PASS"
    receipt["status"] = "OK"
    receipt["reason"] = f"Captured {len(captured)} Android screenshot(s) via adb screencap on {chosen}."
    receipt["captures"] = captured
    return receipt


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber Android M3E + Foldable adb capture driver.")
    parser.add_argument("--spike-dir", type=Path, default=Path("."))
    parser.add_argument("--out-dir", type=Path, default=Path(".faber-captures/android"))
    parser.add_argument("--fixtures", type=Path, default=DEFAULT_FIXTURES)
    parser.add_argument("--cells", type=str, default="", help="Comma-separated fixture IDs")
    parser.add_argument("--serial", type=str, default=None, help="Specific adb device/AVD serial")
    parser.add_argument("--apk", type=Path, default=None, help="Optional APK to install before capture")
    parser.add_argument("--component", type=str, default=None, help="Optional Android component to launch")
    parser.add_argument("--url", type=str, default=None, help="Optional deep link URI to launch")
    parser.add_argument("--check-env", action="store_true")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--json", action="store_true", default=True)
    parser.add_argument("--strict-env", action="store_true")
    args = parser.parse_args(argv)

    cells = [c.strip() for c in args.cells.split(",") if c.strip()] or None
    receipt = run_capture(
        spike_dir=args.spike_dir,
        out_dir=args.out_dir,
        fixtures_path=args.fixtures,
        cells=cells,
        serial=args.serial,
        apk=args.apk,
        component=args.component,
        url=args.url,
        check_env=args.check_env,
        dry_run=args.dry_run,
    )
    print(json.dumps(receipt, indent=2))
    if receipt["verdict"] in ("FAIL", "INFRA_ERROR"):
        return 1
    if receipt["verdict"] == "SKIPPED" and args.strict_env:
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
