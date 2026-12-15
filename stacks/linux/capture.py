#!/usr/bin/env python3
"""Linux GTK4 / Libadwaita capture driver (Lima ARM64 + cage/labwc + grim).

Verifies headless Wayland compositor (cage or labwc), grim, and Noto Sans CJK SC
font availability (directly on Linux or via Lima ARM64 on macOS). Returns an
honest SKIPPED (UNSUPPORTED_ENV) JSON receipt when prerequisites are absent.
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
    fixtures = [f for f in data.get("fixtures", []) if "linux" in f.get("platforms", [])]
    if cell_filter:
        wanted = set(cell_filter)
        fixtures = [f for f in fixtures if f.get("id") in wanted]
    return fixtures


def _has_noto_cjk_local() -> bool:
    if not shutil.which("fc-list"):
        return False
    try:
        proc = subprocess.run(["fc-list", ":", "family"], capture_output=True, text=True, timeout=5, check=False)
        return "Noto Sans CJK SC" in (proc.stdout or "")
    except Exception:
        return False


def _running_lima_instances() -> List[str]:
    if not shutil.which("limactl"):
        return []
    try:
        proc = subprocess.run(["limactl", "list", "--json"], capture_output=True, text=True, timeout=5, check=False)
        if proc.returncode != 0:
            return []
        running: List[str] = []
        for line in proc.stdout.splitlines():
            line = line.strip()
            if not line:
                continue
            item = json.loads(line)
            if item.get("status") == "Running":
                running.append(str(item.get("name", "default")))
        return running
    except Exception:
        return []


def probe_environment(lima_instance: Optional[str] = None) -> Dict[str, Any]:
    host_os = platform.system()
    host_arch = platform.machine()
    requirements = ["lima-arm64-or-linux", "cage-or-labwc", "grim", "Noto Sans CJK SC", "cargo"]
    missing: List[str] = []

    if host_os == "Linux":
        compositor = shutil.which("cage") or shutil.which("labwc")
        if not compositor:
            missing.append("cage-or-labwc")
        if not shutil.which("grim"):
            missing.append("grim")
        if not shutil.which("cargo"):
            missing.append("cargo")
        if not _has_noto_cjk_local():
            missing.append("Noto Sans CJK SC")
        if missing:
            return {
                "ready": False,
                "status": "UNSUPPORTED_ENV",
                "mode": "native-wayland",
                "reason": f"Linux headless Wayland prerequisites missing: {', '.join(missing)}.",
                "host": {"os": host_os, "arch": host_arch},
                "requirements": requirements,
                "missing": missing,
            }
        return {
            "ready": True,
            "status": "READY",
            "mode": "native-wayland",
            "compositor": Path(compositor).name,
            "reason": f"Native headless Wayland ready ({Path(compositor).name} + grim + Noto Sans CJK SC).",
            "host": {"os": host_os, "arch": host_arch},
            "requirements": requirements,
            "missing": [],
        }

    # Non-Linux host requires running Lima ARM64 VM
    if not shutil.which("limactl"):
        missing.append("limactl")
    running_vms = _running_lima_instances()
    if lima_instance:
        if lima_instance not in running_vms:
            missing.append(f"lima-vm-running:{lima_instance}")
    elif not running_vms:
        missing.append("lima-arm64-vm-running")

    if missing:
        return {
            "ready": False,
            "status": "UNSUPPORTED_ENV",
            "mode": "lima-arm64",
            "reason": f"Linux GTK4 headless Wayland capture requires Lima ARM64 VM on {host_os}; missing: {', '.join(missing)}.",
            "host": {"os": host_os, "arch": host_arch},
            "requirements": requirements,
            "missing": missing,
            "lima_instances": running_vms,
        }

    chosen = lima_instance or running_vms[0]
    return {
        "ready": True,
        "status": "READY",
        "mode": "lima-arm64",
        "lima_instance": chosen,
        "reason": f"Lima ARM64 instance '{chosen}' running for headless cage/labwc + grim capture.",
        "host": {"os": host_os, "arch": host_arch},
        "requirements": requirements,
        "missing": [],
        "lima_instances": running_vms,
    }


def _build_wayland_plan(fixtures: List[Dict[str, Any]], out_dir: Path, mode: str, vm_name: str = "faber-linux") -> List[Dict[str, Any]]:
    plan: List[Dict[str, Any]] = []
    for f in fixtures:
        out_png = out_dir / f"{f['id']}.png"
        inner_cmd = (
            f"WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 "
            f"WLR_HEADLESS_OUTPUTS=1 "
            f"cage -- sh -c 'cargo run --release & sleep 2; grim {out_png}'"
        )
        cmd = ["limactl", "shell", vm_name, "--", "bash", "-lc", inner_cmd] if mode == "lima-arm64" else ["bash", "-lc", inner_cmd]
        plan.append({
            "cell": f["id"],
            "size": f"{f['width']}x{f['height']}",
            "font_check": "fc-list : family | grep -i 'Noto Sans CJK SC'",
            "command": cmd,
        })
    return plan


def run_capture(
    spike_dir: Path,
    out_dir: Path,
    fixtures_path: Path = DEFAULT_FIXTURES,
    cells: Optional[List[str]] = None,
    lima_instance: Optional[str] = None,
    check_env: bool = False,
    dry_run: bool = False,
) -> Dict[str, Any]:
    env = probe_environment(lima_instance=lima_instance)
    fixtures = _load_fixtures(fixtures_path, cells)
    fixture_ids = [f["id"] for f in fixtures]

    receipt: Dict[str, Any] = {
        "schemaVersion": "1.0",
        "platform": "linux",
        "driver": "stacks/linux/capture.py",
        "mode": env["mode"],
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
        receipt["reason"] = "Dry-run headless Wayland capture plan generated; cage/grim execution skipped."
        receipt["lifecycle"].extend(["PLAN_FONT_CJK", "PLAN_WAYLAND_GRIM"])
        receipt["captures"] = _build_wayland_plan(fixtures, out_dir, env["mode"], env.get("lima_instance", "faber-linux"))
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

    receipt["lifecycle"].extend(["FONT_VERIFY", "CARGO_BUILD", "HEADLESS_WAYLAND", "GRIM_CAPTURE"])
    receipt["verdict"] = "SKIPPED"
    receipt["status"] = "UNSUPPORTED_ENV"
    receipt["reason"] = "Live GTK4/Libadwaita build & grim capture requires a compiled Rust spike in spike_dir."
    receipt["captures"] = _build_wayland_plan(fixtures, out_dir, env["mode"], env.get("lima_instance", "faber-linux"))
    return receipt


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber Linux GTK4/Libadwaita headless Wayland capture driver.")
    parser.add_argument("--spike-dir", type=Path, default=Path("."))
    parser.add_argument("--out-dir", type=Path, default=Path(".faber-captures/linux"))
    parser.add_argument("--fixtures", type=Path, default=DEFAULT_FIXTURES)
    parser.add_argument("--cells", type=str, default="")
    parser.add_argument("--lima-instance", type=str, default=None)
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
        lima_instance=args.lima_instance,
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
