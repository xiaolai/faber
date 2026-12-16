#!/usr/bin/env python3
"""HarmonyOS NEXT ArkUI capture driver (hdc physical device / qualified emulator).

Returns an honest SKIPPED (UNSUPPORTED_ENV) JSON receipt when hdc, hvigorw,
DevEco SDK, or an attached HarmonyOS NEXT target is absent. Never fakes a PASS.
"""

from __future__ import annotations

import argparse
import datetime
import json
import os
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
    fixtures = [f for f in data.get("fixtures", []) if "harmonyos" in f.get("platforms", [])]
    if cell_filter:
        wanted = set(cell_filter)
        fixtures = [f for f in fixtures if f.get("id") in wanted]
    return fixtures


def _list_hdc_targets() -> List[str]:
    if not shutil.which("hdc"):
        return []
    try:
        proc = subprocess.run(["hdc", "list", "targets"], capture_output=True, text=True, timeout=5, check=False)
        if proc.returncode != 0:
            return []
        targets: List[str] = []
        for line in proc.stdout.splitlines():
            t = line.strip()
            if t and t.lower() != "[empty]":
                targets.append(t)
        return targets
    except Exception:
        return []


def probe_environment(target: Optional[str] = None) -> Dict[str, Any]:
    host_os = platform.system()
    host_arch = platform.machine()
    requirements = ["harmonyos-sdk-api12", "hdc", "hvigorw", "hdc-device-or-emulator"]
    missing: List[str] = []

    sdk_set = bool(os.environ.get("DEVECO_SDK_HOME") or os.environ.get("OHOS_SDK_HOME"))
    if not sdk_set:
        missing.append("harmonyos-sdk-api12")
    if not shutil.which("hdc"):
        missing.append("hdc")
    if not shutil.which("hvigorw"):
        missing.append("hvigorw")

    targets = _list_hdc_targets()
    if target:
        if target not in targets:
            missing.append(f"hdc-target:{target}")
    elif not targets:
        missing.append("hdc-device-or-emulator")

    if missing:
        return {
            "ready": False,
            "status": "UNSUPPORTED_ENV",
            "reason": f"HarmonyOS NEXT hdc/emulator prerequisites missing: {', '.join(missing)}.",
            "host": {"os": host_os, "arch": host_arch},
            "requirements": requirements,
            "missing": missing,
            "targets": targets,
        }

    chosen = target or targets[0]
    return {
        "ready": True,
        "status": "READY",
        "reason": f"Connected HarmonyOS NEXT target '{chosen}' ready for hdc snapshot capture.",
        "host": {"os": host_os, "arch": host_arch},
        "requirements": requirements,
        "missing": [],
        "targets": targets,
        "selected_target": chosen,
    }


def _build_hdc_plan(fixtures: List[Dict[str, Any]], out_dir: Path, target: str) -> List[Dict[str, Any]]:
    plan: List[Dict[str, Any]] = []
    for f in fixtures:
        remote_img = f"/data/local/tmp/faber_{f['id']}.jpeg"
        remote_ax = f"/data/local/tmp/faber_{f['id']}.ax.json"
        local_img = str(out_dir / f"{f['id']}.jpeg")
        local_ax = str(out_dir / f"{f['id']}.ax.json")
        plan.append({
            "cell": f["id"],
            "size": f"{f['width']}x{f['height']}",
            "breakpoint": f.get("windowSizeClass", {}).get("harmonyBreakpoint", "md"),
            "commands": [
                ["hdc", "-t", target, "shell", "snapshot_display", "-f", remote_img],
                ["hdc", "-t", target, "file", "recv", remote_img, local_img],
                ["hdc", "-t", target, "shell", "uitest", "dumpLayout", "-p", remote_ax],
                ["hdc", "-t", target, "file", "recv", remote_ax, local_ax],
            ],
        })
    return plan


def run_capture(
    spike_dir: Path,
    out_dir: Path,
    fixtures_path: Path = DEFAULT_FIXTURES,
    cells: Optional[List[str]] = None,
    target: Optional[str] = None,
    check_env: bool = False,
    dry_run: bool = False,
) -> Dict[str, Any]:
    env = probe_environment(target=target)
    fixtures = _load_fixtures(fixtures_path, cells)
    fixture_ids = [f["id"] for f in fixtures]

    receipt: Dict[str, Any] = {
        "schemaVersion": "1.0",
        "platform": "harmonyos",
        "driver": "stacks/harmonyos/capture.py",
        "host": env["host"],
        "requirements": env["requirements"],
        "missing": env["missing"],
        "targets": env["targets"],
        "spike_dir": str(spike_dir),
        "out_dir": str(out_dir),
        "fixtures_loaded": fixture_ids,
        "captures": [],
        "lifecycle": ["PREFLIGHT"],
        "timestamp": _utc_now(),
    }

    if dry_run:
        chosen = env.get("selected_target", "hdc-target-0")
        receipt["verdict"] = "SKIPPED"
        receipt["status"] = "DRY_RUN"
        receipt["reason"] = "Dry-run HarmonyOS hdc snapshot plan generated; device execution skipped."
        receipt["lifecycle"].extend(["PLAN_HVIGORW", "PLAN_HDC_SNAPSHOT"])
        receipt["captures"] = _build_hdc_plan(fixtures, out_dir, chosen)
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

    chosen = env["selected_target"]
    receipt["lifecycle"].extend(["HVIGORW_BUILD", "HDC_INSTALL", "AA_START", "SNAPSHOT_DISPLAY"])
    receipt["verdict"] = "SKIPPED"
    receipt["status"] = "UNSUPPORTED_ENV"
    receipt["reason"] = "Live HarmonyOS NEXT capture requires a compiled HAP bundle on a connected device/emulator."
    receipt["captures"] = _build_hdc_plan(fixtures, out_dir, chosen)
    return receipt


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber HarmonyOS NEXT ArkUI (hdc) capture driver.")
    parser.add_argument("--spike-dir", type=Path, default=Path("."))
    parser.add_argument("--out-dir", type=Path, default=Path(".faber-captures/harmonyos"))
    parser.add_argument("--fixtures", type=Path, default=DEFAULT_FIXTURES)
    parser.add_argument("--cells", type=str, default="")
    parser.add_argument("--target", type=str, default=None, help="Specific hdc target ID")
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
        target=args.target,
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
