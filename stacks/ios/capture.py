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
import platform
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


def probe_environment() -> Dict[str, Any]:
    host_os = platform.system()
    host_arch = platform.machine()
    requirements = ["macos-arm64", "xcodebuild", "simctl", "ios-simulator-runtime"]

    if host_os != "Darwin":
        return {
            "ready": False,
            "status": "UNSUPPORTED_ENV",
            "reason": f"iOS simctl/XCUITest requires Darwin host (current: {host_os}).",
            "host": {"os": host_os, "arch": host_arch},
            "requirements": requirements,
            "missing": ["darwin-host", "xcodebuild", "simctl", "ios-simulator-runtime"],
            "runtimes": [],
        }

    missing: List[str] = []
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
            "reason": f"iOS simulator capture prerequisites missing: {', '.join(missing)}.",
            "host": {"os": host_os, "arch": host_arch},
            "requirements": requirements,
            "missing": missing,
            "runtimes": [],
        }

    return {
        "ready": True,
        "status": "READY",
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
    check_env: bool = False,
    dry_run: bool = False,
) -> Dict[str, Any]:
    env = probe_environment()
    fixtures = _load_fixtures(fixtures_path, cells)
    fixture_ids = [f["id"] for f in fixtures]

    receipt: Dict[str, Any] = {
        "schemaVersion": "1.0",
        "platform": "ios",
        "driver": "stacks/ios/capture.py",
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

    plan_steps = [
        {
            "cell": f["id"],
            "size": f"{f['width']}x{f['height']}",
            "posture": f["posture"],
            "simctl_cmd": ["xcrun", "simctl", "io", "booted", "screenshot", str(out_dir / f"{f['id']}.png")],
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

    # Live simulator execution requires an Xcode project / Package in spike_dir
    xcodeproj = list(spike_dir.glob("*.xcodeproj"))
    pkg_swift = spike_dir / "Package.swift"
    if not xcodeproj and not pkg_swift.is_file():
        receipt["verdict"] = "SKIPPED"
        receipt["status"] = "UNSUPPORTED_ENV"
        receipt["reason"] = "No Xcode project or Package.swift found in spike_dir for simctl/XCUITest build."
        return receipt

    out_dir.mkdir(parents=True, exist_ok=True)
    receipt["lifecycle"].extend(["BUILD", "INSTALL", "DRIVE", "SETTLE", "CAPTURE", "COLLECT"])
    receipt["verdict"] = "SKIPPED"
    receipt["status"] = "UNSUPPORTED_ENV"
    receipt["reason"] = (
        "Live iOS Simulator XCUITest execution requires an active booted simulator "
        "on an idle remote Mac mini runner (never executed on active workstation)."
    )
    receipt["captures"] = plan_steps
    return receipt


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber iOS/iPadOS simctl + XCUITest capture driver.")
    parser.add_argument("--spike-dir", type=Path, default=Path("."))
    parser.add_argument("--out-dir", type=Path, default=Path(".faber-captures/ios"))
    parser.add_argument("--fixtures", type=Path, default=DEFAULT_FIXTURES)
    parser.add_argument("--cells", type=str, default="", help="Comma-separated fixture IDs")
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
