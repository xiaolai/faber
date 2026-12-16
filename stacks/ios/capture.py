#!/usr/bin/env python3
"""iOS / iPadOS capture driver (simctl + XCUITest).

Returns an honest SKIPPED (UNSUPPORTED_ENV) JSON receipt whenever the host is
non-Darwin, Xcode/simctl is missing, or no available iOS Simulator runtime is
installed. Never fabricates a PASS.
"""

from __future__ import annotations

import argparse
import datetime
import json
import os
import platform
import shlex
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_FIXTURES = REPO_ROOT / "conformance" / "fixtures" / "adaptive-layout-fixtures.json"


def _utc_now() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _load_fixtures(fixtures_path: Path, cell_filter: Optional[List[str]] = None) -> List[Dict[str, Any]]:
    if not fixtures_path.is_file():
        return []
    data = json.loads(fixtures_path.read_text(encoding="utf-8"))
    fixtures = [f for f in data.get("fixtures", []) if "ios" in f.get("platforms", [])]
    if cell_filter:
        wanted = set(cell_filter)
        fixtures = [f for f in fixtures if f.get("id") in wanted]
    return fixtures


def _list_available_ios_runtimes() -> List[Dict[str, Any]]:
    try:
        proc = subprocess.run(
            ["xcrun", "simctl", "list", "runtimes", "--json"],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
        if proc.returncode != 0:
            return []
        payload = json.loads(proc.stdout or "{}")
        return [
            rt
            for rt in payload.get("runtimes", [])
            if rt.get("isAvailable") and str(rt.get("identifier", "")).startswith("com.apple.CoreSimulator.SimRuntime.iOS")
        ]
    except Exception:
        return []


def _run_simctl(args: Sequence[str], *, remote_host: Optional[str] = None, timeout: int = 30) -> subprocess.CompletedProcess[str]:
    """Run headless `xcrun simctl ...` locally or over SSH BatchMode=yes.

    NEVER launches Simulator.app GUI (`open -a Simulator` is strictly forbidden).
    """
    simctl_cmd = ["xcrun", "simctl", *args]
    if remote_host:
        remote_shell = " ".join(shlex.quote(tok) for tok in simctl_cmd)
        cmd = ["ssh", "-o", "BatchMode=yes", remote_host, remote_shell]
    else:
        cmd = simctl_cmd
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, check=False)


def _list_available_ios_runtimes_remote(remote_host: str) -> List[Dict[str, Any]]:
    try:
        proc = _run_simctl(["list", "runtimes", "--json"], remote_host=remote_host, timeout=15)
        if proc.returncode != 0:
            return []
        payload = json.loads(proc.stdout or "{}")
        return [
            rt
            for rt in payload.get("runtimes", [])
            if rt.get("isAvailable") and str(rt.get("identifier", "")).startswith("com.apple.CoreSimulator.SimRuntime.iOS")
        ]
    except Exception:
        return []


def _pick_ios_device(remote_host: Optional[str] = None, udid: Optional[str] = None) -> Optional[str]:
    if udid:
        return udid
    try:
        proc = _run_simctl(["list", "devices", "available", "--json"], remote_host=remote_host, timeout=15)
        if proc.returncode != 0:
            return None
        payload = json.loads(proc.stdout or "{}")
        devices_by_rt = payload.get("devices", {})
        # Prefer an already-booted iOS simulator, otherwise first available iPhone/iPad
        fallback: Optional[str] = None
        for rt_id, devs in devices_by_rt.items():
            if "iOS" not in str(rt_id):
                continue
            for dev in devs:
                if not dev.get("isAvailable", True):
                    continue
                dev_udid = str(dev.get("udid") or "")
                if not dev_udid:
                    continue
                if dev.get("state") == "Booted":
                    return dev_udid
                if fallback is None:
                    fallback = dev_udid
        return fallback
    except Exception:
        return None


def probe_environment(remote_host: Optional[str] = None) -> Dict[str, Any]:
    host_os = platform.system()
    host_arch = platform.machine()
    requirements = ["macos-arm64", "xcodebuild", "simctl", "ios-simulator-runtime"]

    if remote_host:
        missing: List[str] = []
        if not shutil.which("ssh"):
            missing.append("ssh")
        runtimes = _list_available_ios_runtimes_remote(remote_host) if not missing else []
        if not runtimes:
            missing.append("ios-simulator-runtime")
        if missing:
            return {
                "ready": False,
                "status": "UNSUPPORTED_ENV",
                "mode": "remote-ssh",
                "remote_host": remote_host,
                "reason": f"Remote iOS simulator prerequisites missing on {remote_host}: {', '.join(missing)}.",
                "host": {"os": host_os, "arch": host_arch},
                "requirements": requirements,
                "missing": missing,
                "runtimes": [],
            }
        return {
            "ready": True,
            "status": "READY",
            "mode": "remote-ssh",
            "remote_host": remote_host,
            "reason": f"Found {len(runtimes)} available iOS Simulator runtime(s) on remote host {remote_host}.",
            "host": {"os": host_os, "arch": host_arch},
            "requirements": requirements,
            "missing": [],
            "runtimes": [rt.get("name") or rt.get("identifier") for rt in runtimes],
        }

    if host_os != "Darwin":
        return {
            "ready": False,
            "status": "UNSUPPORTED_ENV",
            "mode": "local-headless",
            "reason": f"iOS simctl/XCUITest requires Darwin host (current: {host_os}).",
            "host": {"os": host_os, "arch": host_arch},
            "requirements": requirements,
            "missing": ["darwin-host", "xcodebuild", "simctl", "ios-simulator-runtime"],
            "runtimes": [],
        }

    missing = []
    if not shutil.which("xcodebuild"):
        missing.append("xcodebuild")
    if not shutil.which("xcrun"):
        missing.append("simctl")

    runtimes = _list_available_ios_runtimes() if not missing else []
    if not runtimes:
        missing.append("ios-simulator-runtime")

    if missing:
        return {
            "ready": False,
            "status": "UNSUPPORTED_ENV",
            "mode": "local-headless",
            "reason": f"iOS simulator capture prerequisites missing: {', '.join(missing)}.",
            "host": {"os": host_os, "arch": host_arch},
            "requirements": requirements,
            "missing": missing,
            "runtimes": [],
        }

    return {
        "ready": True,
        "status": "READY",
        "mode": "local-headless",
        "reason": f"Found {len(runtimes)} available iOS Simulator runtime(s).",
        "host": {"os": host_os, "arch": host_arch},
        "requirements": requirements,
        "missing": [],
        "runtimes": [rt.get("name") or rt.get("identifier") for rt in runtimes],
    }


def run_capture(
    spike_dir: Path,
    out_dir: Path,
    fixtures_path: Path = DEFAULT_FIXTURES,
    cells: Optional[List[str]] = None,
    remote_host: Optional[str] = None,
    udid: Optional[str] = None,
    bundle_id: Optional[str] = None,
    url: Optional[str] = None,
    allow_local_headless: bool = False,
    check_env: bool = False,
    dry_run: bool = False,
) -> Dict[str, Any]:
    effective_host = remote_host or os.environ.get("FABER_REMOTE_HOST")
    env = probe_environment(remote_host=effective_host)
    fixtures = _load_fixtures(fixtures_path, cells)
    fixture_ids = [f["id"] for f in fixtures]

    receipt: Dict[str, Any] = {
        "schemaVersion": "1.0",
        "platform": "ios",
        "driver": "stacks/ios/capture.py",
        "mode": env.get("mode", "remote-ssh" if effective_host else "local-headless"),
        "remote_host": effective_host,
        "host": env["host"],
        "requirements": env["requirements"],
        "missing": env["missing"],
        "runtimes": env["runtimes"],
        "spike_dir": str(spike_dir),
        "out_dir": str(out_dir),
        "fixtures_loaded": fixture_ids,
        "captures": [],
        "lifecycle": ["PREFLIGHT"],
        "timestamp": _utc_now(),
    }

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

    target_ref = udid or "booted"
    plan_steps = [
        {
            "cell": f["id"],
            "size": f"{f['width']}x{f['height']}",
            "posture": f["posture"],
            "simctl_cmd": ["xcrun", "simctl", "io", target_ref, "screenshot", str(out_dir / f"{f['id']}.png")],
            "xcuitest_plan": "xcodebuild test -destination platform=iOS Simulator",
        }
        for f in fixtures
    ]

    if dry_run:
        receipt["verdict"] = "SKIPPED"
        receipt["status"] = "DRY_RUN"
        receipt["reason"] = "Dry-run capture plan generated; simulator execution skipped."
        receipt["lifecycle"].extend(["PLAN_SIMCTL", "PLAN_XCUITEST"])
        receipt["captures"] = plan_steps
        return receipt

    if not spike_dir.exists():
        receipt["verdict"] = "SKIPPED"
        receipt["status"] = "UNSUPPORTED_ENV"
        receipt["reason"] = f"Spike directory does not exist: {spike_dir}"
        return receipt

    xcodeproj = list(spike_dir.glob("*.xcodeproj"))
    pkg_swift = spike_dir / "Package.swift"
    if not xcodeproj and not pkg_swift.is_file() and not bundle_id and not url:
        receipt["verdict"] = "SKIPPED"
        receipt["status"] = "UNSUPPORTED_ENV"
        receipt["reason"] = "No Xcode project, Package.swift, --bundle-id, or --url found for simctl capture."
        return receipt

    if not effective_host and not allow_local_headless:
        receipt["verdict"] = "SKIPPED"
        receipt["status"] = "UNSUPPORTED_ENV"
        receipt["reason"] = (
            "Live iOS Simulator capture requires --host <remote_mac_mini> (or FABER_REMOTE_HOST) "
            "or explicit --allow-local-headless for CLI-only simctl (Simulator.app GUI is never launched)."
        )
        receipt["captures"] = plan_steps
        return receipt

    out_dir.mkdir(parents=True, exist_ok=True)
    receipt["lifecycle"].extend(["SIMCTL_BOOT", "DRIVE", "CAPTURE", "COLLECT"])

    # 1. Select simulator device UDID
    chosen_udid = _pick_ios_device(remote_host=effective_host, udid=udid)
    if not chosen_udid:
        receipt["verdict"] = "INFRA_ERROR"
        receipt["status"] = "NO_SIMULATOR_DEVICE"
        receipt["reason"] = "No available iOS Simulator device UDID found via xcrun simctl list devices."
        return receipt
    receipt["udid"] = chosen_udid

    # 2. Headlessly boot simulator (ignore already-booted code 149)
    boot_proc = _run_simctl(["boot", chosen_udid], remote_host=effective_host, timeout=60)
    if boot_proc.returncode not in (0, 149) and "current state: Booted" not in (boot_proc.stderr or ""):
        receipt["verdict"] = "INFRA_ERROR"
        receipt["status"] = "SIMCTL_BOOT_FAILED"
        receipt["reason"] = (boot_proc.stderr or boot_proc.stdout or f"simctl boot exit {boot_proc.returncode}").strip()[:300]
        return receipt

    status_proc = _run_simctl(["bootstatus", chosen_udid, "-b"], remote_host=effective_host, timeout=90)
    if status_proc.returncode != 0:
        receipt["verdict"] = "INFRA_ERROR"
        receipt["status"] = "SIMCTL_BOOTSTATUS_FAILED"
        receipt["reason"] = (status_proc.stderr or status_proc.stdout or "simctl bootstatus failed").strip()[:300]
        return receipt

    # 3. Optional launch by bundle_id
    if bundle_id:
        launch_proc = _run_simctl(["launch", chosen_udid, bundle_id], remote_host=effective_host, timeout=30)
        if launch_proc.returncode != 0:
            receipt["verdict"] = "INFRA_ERROR"
            receipt["status"] = "SIMCTL_LAUNCH_FAILED"
            receipt["reason"] = (launch_proc.stderr or launch_proc.stdout or "simctl launch failed").strip()[:300]
            return receipt

    # 4. Open URL (if provided) and capture screenshot per fixture
    captured: List[Dict[str, Any]] = []
    for f in fixtures:
        cid = f["id"]
        out_png = out_dir / f"{cid}.png"
        cell_cmds: List[List[str]] = []

        target_url = f.get("url") or url
        if target_url:
            open_args = ["openurl", chosen_udid, str(target_url)]
            cell_cmds.append(["xcrun", "simctl", *open_args])
            open_proc = _run_simctl(open_args, remote_host=effective_host, timeout=20)
            if open_proc.returncode != 0:
                receipt["verdict"] = "INFRA_ERROR"
                receipt["status"] = "SIMCTL_OPENURL_FAILED"
                receipt["reason"] = (open_proc.stderr or open_proc.stdout or f"openurl failed for {cid}").strip()[:300]
                receipt["captures"] = captured
                return receipt

        remote_png = f"/tmp/faber-ios-{cid}.png" if effective_host else str(out_png)
        shot_args = ["io", chosen_udid, "screenshot", remote_png]
        cell_cmds.append(["xcrun", "simctl", *shot_args])
        shot_proc = _run_simctl(shot_args, remote_host=effective_host, timeout=30)
        if shot_proc.returncode != 0:
            receipt["verdict"] = "INFRA_ERROR"
            receipt["status"] = "SIMCTL_SCREENSHOT_FAILED"
            receipt["reason"] = (shot_proc.stderr or shot_proc.stdout or f"screenshot failed for {cid}").strip()[:300]
            receipt["captures"] = captured
            return receipt

        if effective_host:
            scp_cmd = ["scp", "-o", "BatchMode=yes", f"{effective_host}:{remote_png}", str(out_png)]
            cell_cmds.append(scp_cmd)
            scp_proc = subprocess.run(scp_cmd, capture_output=True, text=True, timeout=30, check=False)
            if scp_proc.returncode != 0:
                receipt["verdict"] = "INFRA_ERROR"
                receipt["status"] = "SCP_COLLECT_FAILED"
                receipt["reason"] = (scp_proc.stderr or scp_proc.stdout or f"scp failed for {cid}").strip()[:300]
                receipt["captures"] = captured
                return receipt

        if not out_png.is_file() or out_png.stat().st_size == 0:
            receipt["verdict"] = "FAIL"
            receipt["status"] = "MISSING_PNG"
            receipt["reason"] = f"Expected non-empty PNG at {out_png} after simctl screenshot for {cid}."
            receipt["captures"] = captured
            return receipt

        captured.append({
            "cell": cid,
            "size": f"{f['width']}x{f['height']}",
            "posture": f["posture"],
            "png": str(out_png),
            "image": str(out_png),
            "bytes": out_png.stat().st_size,
            "simctl_cmd": ["xcrun", "simctl", *shot_args],
            "commands": cell_cmds,
        })

    receipt["verdict"] = "PASS"
    receipt["status"] = "OK"
    receipt["reason"] = f"Captured {len(captured)} iOS Simulator screenshot(s) via xcrun simctl on {chosen_udid}."
    receipt["captures"] = captured
    return receipt


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber iOS/iPadOS simctl + XCUITest capture driver.")
    parser.add_argument("--spike-dir", type=Path, default=Path("."))
    parser.add_argument("--out-dir", type=Path, default=Path(".faber-captures/ios"))
    parser.add_argument("--fixtures", type=Path, default=DEFAULT_FIXTURES)
    parser.add_argument("--cells", type=str, default="", help="Comma-separated fixture IDs")
    parser.add_argument("--host", type=str, default=None, help="Idle remote Mac mini SSH host (or FABER_REMOTE_HOST)")
    parser.add_argument("--udid", type=str, default=None, help="Target iOS Simulator device UDID")
    parser.add_argument("--bundle-id", type=str, default=None, help="Optional iOS app bundle ID to launch")
    parser.add_argument("--url", type=str, default=None, help="Optional deep link URL to open via simctl openurl")
    parser.add_argument("--allow-local-headless", action="store_true", help="Allow CLI-only headless simctl locally")
    parser.add_argument("--check-env", action="store_true", help="Probe environment only")
    parser.add_argument("--dry-run", action="store_true", help="Emit capture plan without running simctl")
    parser.add_argument("--json", action="store_true", default=True, help="Emit JSON receipt (default)")
    parser.add_argument("--strict-env", action="store_true", help="Exit 2 when SKIPPED")
    args = parser.parse_args(argv)

    cells = [c.strip() for c in args.cells.split(",") if c.strip()] or None
    receipt = run_capture(
        spike_dir=args.spike_dir,
        out_dir=args.out_dir,
        fixtures_path=args.fixtures,
        cells=cells,
        remote_host=args.host,
        udid=args.udid,
        bundle_id=args.bundle_id,
        url=args.url,
        allow_local_headless=args.allow_local_headless,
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
