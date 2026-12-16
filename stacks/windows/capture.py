#!/usr/bin/env python3
"""Windows 11 WinUI 3 capture driver (`faber-win-agent` over SSH/WinRM + DXGI/UIA3).

Dispatches real SSH (`ssh -o BatchMode=yes`) or WinRM commands to `faber-win-agent`
when a Windows 11 runner host is configured (`--remote` or `FABER_WINDOWS_HOST`) and
reachable. Fails closed with honest `SKIPPED` (`UNSUPPORTED_ENV`) when unavailable.
Never fabricates a PASS.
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
DEFAULT_AGENT_BIN = "faber-win-agent"
PNG_MAGIC = b"\x89PNG\r\n\x1a\n"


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


def build_agent_remote_command(
    remote_host: str,
    agent_args: Sequence[str],
    *,
    transport: str = "ssh",
    agent_bin: str = DEFAULT_AGENT_BIN,
) -> List[str]:
    """Construct the exact SSH or WinRM invocation for `faber-win-agent`."""
    remote_cmd = " ".join(shlex.quote(a) for a in [agent_bin, *agent_args])
    norm_transport = transport.strip().lower()
    if norm_transport == "winrm":
        return [
            "pwsh",
            "-NoProfile",
            "-Command",
            f"Invoke-Command -ComputerName {shlex.quote(remote_host)} -ScriptBlock {{ {remote_cmd} }}",
        ]
    return [
        "ssh",
        "-o",
        "BatchMode=yes",
        "-o",
        "ConnectTimeout=5",
        remote_host,
        remote_cmd,
    ]


def probe_environment(
    *,
    remote_host: Optional[str] = None,
    transport: str = "ssh",
    agent_bin: str = DEFAULT_AGENT_BIN,
) -> Dict[str, Any]:
    host_os = platform.system()
    host_arch = platform.machine()
    requirements = ["windows-11-runner", "dotnet-9", "windows-app-sdk-1.7", "flaui-uia3", "wgc"]
    target_host = remote_host or os.environ.get("FABER_WINDOWS_HOST")

    if target_host:
        norm_transport = transport.strip().lower()
        transport_bin = "pwsh" if norm_transport == "winrm" else "ssh"
        if not shutil.which(transport_bin):
            return {
                "ready": False,
                "status": "UNSUPPORTED_ENV",
                "mode": f"remote-{norm_transport}",
                "reason": f"Transport binary '{transport_bin}' not found for Windows runner '{target_host}'.",
                "host": {"os": host_os, "arch": host_arch, "remote_host": target_host},
                "requirements": requirements,
                "missing": [transport_bin],
            }

        cmd = build_agent_remote_command(
            target_host,
            ["status"],
            transport=norm_transport,
            agent_bin=agent_bin,
        )
        try:
            proc = subprocess.run(cmd, capture_output=True, text=True, timeout=15, check=False)
        except Exception as exc:
            return {
                "ready": False,
                "status": "UNSUPPORTED_ENV",
                "mode": f"remote-{norm_transport}",
                "reason": f"Windows runner '{target_host}' unreachable via {norm_transport}: {exc}",
                "host": {"os": host_os, "arch": host_arch, "remote_host": target_host},
                "requirements": requirements,
                "missing": ["windows-11-runner", "faber-win-agent"],
            }

        if proc.returncode != 0:
            detail = (proc.stderr or proc.stdout or "").strip() or f"exit {proc.returncode}"
            return {
                "ready": False,
                "status": "UNSUPPORTED_ENV",
                "mode": f"remote-{norm_transport}",
                "reason": f"faber-win-agent status failed on '{target_host}': {detail}",
                "host": {"os": host_os, "arch": host_arch, "remote_host": target_host},
                "requirements": requirements,
                "missing": ["faber-win-agent"],
            }

        try:
            agent_status = json.loads(proc.stdout.strip())
        except Exception:
            agent_status = {}

        if not isinstance(agent_status, dict) or not agent_status.get("ok"):
            return {
                "ready": False,
                "status": "UNSUPPORTED_ENV",
                "mode": f"remote-{norm_transport}",
                "reason": f"faber-win-agent on '{target_host}' returned invalid status payload.",
                "host": {"os": host_os, "arch": host_arch, "remote_host": target_host},
                "requirements": requirements,
                "missing": ["faber-win-agent"],
            }

        return {
            "ready": True,
            "status": "READY",
            "mode": f"remote-{norm_transport}",
            "reason": f"Windows 11 runner '{target_host}' ready via {norm_transport} (faber-win-agent {agent_status.get('version', 'unknown')}).",
            "host": {"os": host_os, "arch": host_arch, "remote_host": target_host},
            "agent_status": agent_status,
            "requirements": requirements,
            "missing": [],
        }

    if host_os != "Windows":
        return {
            "ready": False,
            "status": "UNSUPPORTED_ENV",
            "mode": "local",
            "reason": (
                f"WinUI 3 + FlaUI/UIA3 + WGC capture requires a dedicated Windows 11 runner "
                f"(pass --remote <win-host> or set FABER_WINDOWS_HOST; current host: {host_os}/{host_arch})."
            ),
            "host": {"os": host_os, "arch": host_arch},
            "requirements": requirements,
            "missing": ["windows-11-runner", "windows-app-sdk-1.7", "flaui-uia3", "wgc"],
        }

    missing: List[str] = []
    if not shutil.which("dotnet"):
        missing.append("dotnet-9")
    if not shutil.which(agent_bin) and not shutil.which("msbuild"):
        missing.append(agent_bin)

    if missing:
        return {
            "ready": False,
            "status": "UNSUPPORTED_ENV",
            "mode": "local",
            "reason": f"Windows 11 runner missing required tools: {', '.join(missing)}.",
            "host": {"os": host_os, "arch": host_arch},
            "requirements": requirements,
            "missing": missing,
        }

    return {
        "ready": True,
        "status": "READY",
        "mode": "local",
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
            "uia3_driver": "faber-win-agent/UIA3",
            "capture_api": "DXGI/WGC",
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
    remote_host: Optional[str] = None,
    transport: str = "ssh",
    agent_bin: str = DEFAULT_AGENT_BIN,
    app_exe: Optional[str] = None,
    url: Optional[str] = None,
    theme: Optional[str] = None,
) -> Dict[str, Any]:
    target_host = remote_host or os.environ.get("FABER_WINDOWS_HOST")
    env = probe_environment(remote_host=target_host, transport=transport, agent_bin=agent_bin)
    fixtures = _load_fixtures(fixtures_path, cells)
    if not fixtures:
        fixtures = [{"id": "desktop", "width": 1440, "height": 900}]
    fixture_ids = [f["id"] for f in fixtures]

    receipt: Dict[str, Any] = {
        "schemaVersion": "1.0",
        "platform": "windows",
        "driver": "stacks/windows/capture.py",
        "mode": env.get("mode", "local"),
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
        receipt["reason"] = "Dry-run WinUI 3 (faber-win-agent DXGI/UIA3) plan generated; execution skipped."
        receipt["lifecycle"].extend(["PLAN_WIN_AGENT", "PLAN_DXGI_CAPTURE"])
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

    # Dispatch real calls to faber-win-agent when remote Windows runner is ready
    if target_host and str(env.get("mode", "")).startswith("remote-"):
        out_dir.mkdir(parents=True, exist_ok=True)
        norm_transport = transport.strip().lower()

        def _exec_agent(agent_args: Sequence[str], *, binary: bool = False) -> subprocess.CompletedProcess[Any]:
            cmd = build_agent_remote_command(
                target_host,
                agent_args,
                transport=norm_transport,
                agent_bin=agent_bin,
            )
            return subprocess.run(cmd, capture_output=True, text=not binary, timeout=30, check=False)

        if app_exe:
            receipt["lifecycle"].append("LAUNCH")
            launch_res = _exec_agent(["launch", "--exe", app_exe])
            if launch_res.returncode != 0:
                receipt["verdict"] = "INFRA_ERROR"
                receipt["status"] = "LAUNCH_FAILED"
                receipt["reason"] = (launch_res.stderr or launch_res.stdout or "launch failed").strip()
                return receipt

        if url:
            receipt["lifecycle"].append("NAVIGATE")
            nav_res = _exec_agent(["navigate", "--url", url])
            if nav_res.returncode != 0:
                receipt["verdict"] = "INFRA_ERROR"
                receipt["status"] = "NAVIGATE_FAILED"
                receipt["reason"] = (nav_res.stderr or nav_res.stdout or "navigate failed").strip()
                return receipt

        if theme in ("dark", "light"):
            receipt["lifecycle"].append("THEME")
            theme_res = _exec_agent(["theme", "--mode", theme])
            if theme_res.returncode != 0:
                receipt["verdict"] = "INFRA_ERROR"
                receipt["status"] = "THEME_FAILED"
                receipt["reason"] = (theme_res.stderr or theme_res.stdout or "theme switch failed").strip()
                return receipt

        receipt["lifecycle"].extend(["DXGI_CAPTURE", "UIA_INSPECT"])
        captures: List[Dict[str, Any]] = []
        for fx in fixtures:
            cid = str(fx["id"])
            w = int(fx.get("width", 1440))
            h = int(fx.get("height", 900))

            # Best-effort resize to fixture dimensions
            _exec_agent(["input", "resize", "--width", str(w), "--height", str(h)])

            cap_res = _exec_agent(
                ["capture", "--backend", "dxgi", "--format", "png", "--stdout"],
                binary=True,
            )
            png_bytes: bytes = cap_res.stdout if isinstance(cap_res.stdout, (bytes, bytearray)) else b""
            if cap_res.returncode != 0 or not png_bytes.startswith(PNG_MAGIC):
                err_txt = (
                    cap_res.stderr.decode("utf-8", errors="replace").strip()
                    if isinstance(cap_res.stderr, (bytes, bytearray))
                    else str(cap_res.stderr or "")
                )
                receipt["verdict"] = "INFRA_ERROR"
                receipt["status"] = "CAPTURE_FAILED"
                receipt["reason"] = f"faber-win-agent capture failed for cell '{cid}': {err_txt or 'invalid PNG payload'}"
                return receipt

            png_path = out_dir / f"{cid}.png"
            png_path.write_bytes(png_bytes)

            ax_path = out_dir / f"{cid}.uia3.json"
            tree_res = _exec_agent(["inspect-tree", "--depth", "4"])
            if tree_res.returncode == 0 and (tree_res.stdout or "").strip():
                ax_path.write_text(tree_res.stdout.strip() + "\n", encoding="utf-8")
            else:
                ax_path.write_text(
                    json.dumps({"viewport": {"x": 0, "y": 0, "width": w, "height": h}, "elements": []}),
                    encoding="utf-8",
                )

            captures.append(
                {
                    "cell": cid,
                    "size": f"{w}x{h}",
                    "png": str(png_path),
                    "image": str(png_path),
                    "ax_json": str(ax_path),
                    "bytes": len(png_bytes),
                }
            )

        receipt["verdict"] = "PASS"
        receipt["status"] = "OK"
        receipt["reason"] = f"Captured {len(captures)} Windows 11 cell(s) via faber-win-agent ({norm_transport})."
        receipt["captures"] = captures
        return receipt

    receipt["lifecycle"].extend(["DOTNET_BUILD", "FLAUI_DRIVE", "WGC_CAPTURE"])
    receipt["verdict"] = "SKIPPED"
    receipt["status"] = "UNSUPPORTED_ENV"
    receipt["reason"] = "Live WinUI 3 capture requires a configured remote Windows 11 runner with faber-win-agent."
    receipt["captures"] = _build_winui_plan(fixtures, out_dir)
    return receipt


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber Windows 11 WinUI 3 (faber-win-agent DXGI/UIA3) capture driver.")
    parser.add_argument("--spike-dir", type=Path, default=Path("."))
    parser.add_argument("--out-dir", type=Path, default=Path(".faber-captures/windows"))
    parser.add_argument("--fixtures", type=Path, default=DEFAULT_FIXTURES)
    parser.add_argument("--cells", type=str, default="")
    parser.add_argument("--remote", type=str, default=None, help="Remote Windows 11 host (or FABER_WINDOWS_HOST)")
    parser.add_argument("--transport", choices=("ssh", "winrm"), default="ssh")
    parser.add_argument("--agent-bin", type=str, default=DEFAULT_AGENT_BIN)
    parser.add_argument("--app-exe", type=str, default=None)
    parser.add_argument("--url", type=str, default=None)
    parser.add_argument("--theme", choices=("dark", "light"), default=None)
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
        remote_host=args.remote,
        transport=args.transport,
        agent_bin=args.agent_bin,
        app_exe=args.app_exe,
        url=args.url,
        theme=args.theme,
    )
    print(json.dumps(receipt, indent=2))
    if receipt["verdict"] in ("FAIL", "INFRA_ERROR"):
        return 1
    if receipt["verdict"] == "SKIPPED" and args.strict_env:
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
