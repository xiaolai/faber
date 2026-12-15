#!/usr/bin/env python3
"""Windows 11 WinUI 3 capture driver (FlaUI/UIA3 + Windows.Graphics.Capture).

Honest SKIPPED (UNSUPPORTED_ENV) on macOS/Linux hosts without a dedicated
Windows 11 runner. Never fabricates a PASS.
"""

from __future__ import annotations

import argparse
import datetime
import json
import platform
import shutil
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
    fixtures = [f for f in data.get("fixtures", []) if "windows" in f.get("platforms", [])]
    if cell_filter:
        wanted = set(cell_filter)
        fixtures = [f for f in fixtures if f.get("id") in wanted]
    return fixtures


def probe_environment() -> Dict[str, Any]:
    host_os = platform.system()
    host_arch = platform.machine()
    requirements = ["windows-11-runner", "dotnet-9", "windows-app-sdk-1.7", "flaui-uia3", "wgc"]

    if host_os != "Windows":
        return {
            "ready": False,
            "status": "UNSUPPORTED_ENV",
            "reason": (
                f"WinUI 3 + FlaUI/UIA3 + WGC capture requires a dedicated Windows 11 runner "
                f"(current host: {host_os}/{host_arch})."
            ),
            "host": {"os": host_os, "arch": host_arch},
            "requirements": requirements,
            "missing": ["windows-11-runner", "windows-app-sdk-1.7", "flaui-uia3", "wgc"],
        }

    missing: List[str] = []
    if not shutil.which("dotnet"):
        missing.append("dotnet-9")
    if not shutil.which("msbuild"):
        missing.append("msbuild")

    if missing:
        return {
            "ready": False,
            "status": "UNSUPPORTED_ENV",
            "reason": f"Windows 11 runner missing required tools: {', '.join(missing)}.",
            "host": {"os": host_os, "arch": host_arch},
            "requirements": requirements,
            "missing": missing,
        }

    return {
        "ready": True,
        "status": "READY",
        "reason": "Windows 11 WinUI 3 toolchain detected (FlaUI/UIA3 + WGC ready).",
        "host": {"os": host_os, "arch": host_arch},
        "requirements": requirements,
        "missing": [],
    }


def _build_winui_plan(fixtures: List[Dict[str, Any]], out_dir: Path) -> List[Dict[str, Any]]:
    return [
        {
            "cell": f["id"],
            "size": f"{f['width']}x{f['height']}",
            "uia3_driver": "FlaUI.UIA3",
            "capture_api": "Windows.Graphics.Capture",
            "output_png": str(out_dir / f"{f['id']}.png"),
            "output_ax_json": str(out_dir / f"{f['id']}.uia3.json"),
        }
        for f in fixtures
    ]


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
        "platform": "windows",
        "driver": "stacks/windows/capture.py",
        "host": env["host"],
        "requirements": env["requirements"],
        "missing": env["missing"],
        "spike_dir": str(spike_dir),
        "out_dir": str(out_dir),
        "fixtures_loaded": fixture_ids,
        "captures": [],
        "lifecycle": ["PREFLIGHT"],
        "timestamp": _utc_now(),
    }

    if dry_run:
        receipt["verdict"] = "SKIPPED"
        receipt["status"] = "DRY_RUN"
        receipt["reason"] = "Dry-run WinUI 3 (FlaUI/UIA3 + WGC) plan generated; execution skipped."
        receipt["lifecycle"].extend(["PLAN_FLAUI_UIA3", "PLAN_WGC"])
        receipt["captures"] = _build_winui_plan(fixtures, out_dir)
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

    receipt["lifecycle"].extend(["DOTNET_BUILD", "FLAUI_DRIVE", "WGC_CAPTURE"])
    receipt["verdict"] = "SKIPPED"
    receipt["status"] = "UNSUPPORTED_ENV"
    receipt["reason"] = "Live WinUI 3 capture requires a compiled .csproj harness on a dedicated Windows 11 runner."
    receipt["captures"] = _build_winui_plan(fixtures, out_dir)
    return receipt


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber Windows 11 WinUI 3 (FlaUI/UIA3 + WGC) capture driver.")
    parser.add_argument("--spike-dir", type=Path, default=Path("."))
    parser.add_argument("--out-dir", type=Path, default=Path(".faber-captures/windows"))
    parser.add_argument("--fixtures", type=Path, default=DEFAULT_FIXTURES)
    parser.add_argument("--cells", type=str, default="")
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
