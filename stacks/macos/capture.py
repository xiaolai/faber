#!/usr/bin/env python3
"""macOS 26/27 Real-App Harness Capture Driver (`stacks/macos/capture.py`).

Compiles the spike Harness `.app` on the target host and captures 8 sparse cells
via `screencapture` + Accessibility (AX) tree JSON dump under `launchctl asuser`.

Hard Safety Invariant:
- NEVER runs GUI / app-launch / screencapture on Caesar's active local workstation.
- Requires `--remote <host>` (or `FABER_REMOTE_HOST`) for SSH orchestration, or
  `--on-remote-host` when invoked directly on an idle remote Mac mini.
- No hardcoded private IPs or host aliases.
"""

from __future__ import annotations

import argparse
import json
import os
import shlex
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Sequence

SPARSE_8_CELLS: List[Dict[str, Any]] = [
    {"id": "cell_01_light_default", "appearance": "light", "state": "multi_view", "fixture": "default"},
    {"id": "cell_02_dark_default", "appearance": "dark", "state": "multi_view", "fixture": "default"},
    {"id": "cell_03_light_populated", "appearance": "light", "state": "populated_scrolled", "fixture": "populated"},
    {"id": "cell_04_dark_populated", "appearance": "dark", "state": "populated_scrolled", "fixture": "populated"},
    {"id": "cell_05_light_interactive", "appearance": "light", "state": "interactive", "fixture": "interactive"},
    {"id": "cell_06_dark_interactive", "appearance": "dark", "state": "interactive", "fixture": "interactive"},
    {"id": "cell_07_light_cjk_dense", "appearance": "light", "state": "cjk_dense", "fixture": "cjk_dense"},
    {"id": "cell_08_dark_toggle_on", "appearance": "dark", "state": "toggle_on", "fixture": "toggle_on"},
]

AX_DUMP_JXA = r"""
ObjC.import('stdlib');
function run(argv) {
  var appName = argv[0];
  var se = Application('System Events');
  var proc = se.processes.byName(appName);
  var out = {viewport: {x: 0, y: 0, width: 1280, height: 800}, elements: []};
  if (proc.exists() && proc.windows.length > 0) {
    var win = proc.windows[0];
    var pos = win.position();
    var sz = win.size();
    out.viewport = {x: pos[0], y: pos[1], width: sz[0], height: sz[1]};
    var uiElems = win.entireContents();
    for (var i = 0; i < uiElems.length && i < 200; i++) {
      try {
        var el = uiElems[i];
        var ep = el.position();
        var es = el.size();
        out.elements.push({
          id: String(el.name() || el.role() || ('ax_' + i)),
          role: String(el.role() || 'AXUnknown'),
          text: String(el.title() || el.value() || ''),
          rect: {x: ep[0], y: ep[1], width: es[0], height: es[1]},
          visible: true
        });
      } catch (e) {}
    }
  }
  return JSON.stringify(out);
}
""".strip()


@dataclass
class CommandResult:
    returncode: int
    stdout: str = ""
    stderr: str = ""


ExecutorFn = Callable[[Sequence[str]], CommandResult]


def default_executor(cmd: Sequence[str], timeout: int = 120) -> CommandResult:
    proc = subprocess.run(
        list(cmd),
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )
    return CommandResult(returncode=proc.returncode, stdout=proc.stdout, stderr=proc.stderr)


def build_ssh_command(remote_host: str, remote_shell_cmd: str) -> List[str]:
    """Construct a non-interactive SSH command (`BatchMode=yes`)."""
    return [
        "ssh",
        "-o",
        "BatchMode=yes",
        "-o",
        "ConnectTimeout=10",
        remote_host,
        remote_shell_cmd,
    ]


def build_launchctl_asuser_cmd(console_uid: str, inner_cmd: str) -> str:
    """Wrap a GUI command in `launchctl asuser <uid>` for headless Aqua session access."""
    return f"launchctl asuser {shlex.quote(console_uid)} /bin/sh -c {shlex.quote(inner_cmd)}"


def _resolve_console_uid(remote_host: Optional[str], executor: ExecutorFn) -> str:
    cmd_str = "stat -f %u /dev/console"
    cmd = build_ssh_command(remote_host, cmd_str) if remote_host else ["/bin/sh", "-c", cmd_str]
    res = executor(cmd)
    if res.returncode != 0 or not res.stdout.strip().isdigit():
        raise RuntimeError(f"Failed to resolve remote console UID: {res.stderr.strip() or res.stdout.strip()}")
    return res.stdout.strip()


def build_harness_app_command(spike_dir: str, app_bundle_path: str, product_name: str = "FaberHarness") -> str:
    """Shell snippet that compiles the SwiftPM spike harness and assembles a `.app` bundle."""
    q_spike = shlex.quote(spike_dir)
    q_app = shlex.quote(app_bundle_path)
    q_prod = shlex.quote(product_name)
    return (
        f"set -e; "
        f"cd {q_spike} && swift build -c release && "
        f"BIN_DIR=$(swift build -c release --show-bin-path) && "
        f"mkdir -p {q_app}/Contents/MacOS && "
        f"cp \"$BIN_DIR\"/{q_prod} {q_app}/Contents/MacOS/{q_prod} && "
        f"printf '%s\\n' "
        f"'<?xml version=\"1.0\" encoding=\"UTF-8\"?>' "
        f"'<plist version=\"1.0\"><dict>' "
        f"'<key>CFBundleExecutable</key><string>{product_name}</string>' "
        f"'<key>CFBundleIdentifier</key><string>review.faber.harness.{product_name.lower()}</string>' "
        f"'<key>CFBundlePackageType</key><string>APPL</string>' "
        f"'</dict></plist>' > {q_app}/Contents/Info.plist"
    )


def capture_macos(
    spike_dir: Path,
    out_dir: Path,
    *,
    remote_host: Optional[str] = None,
    on_remote_host: bool = False,
    product_name: str = "FaberHarness",
    bundle_id: str = "review.faber.harness.app",
    window_title: str = "Faber Studio",
    cells: Optional[List[Dict[str, Any]]] = None,
    executor: Optional[ExecutorFn] = None,
) -> Dict[str, Any]:
    """Build Harness `.app` and capture 8 sparse cells (PNG + AX tree JSON)."""
    effective_remote = remote_host or os.environ.get("FABER_REMOTE_HOST")
    if not effective_remote and not on_remote_host:
        return {
            "platform": "macos",
            "status": "SKIPPED",
            "verdict": "SKIPPED",
            "reason": "REMOTE_HOST_REQUIRED",
            "message": (
                "macOS GUI capture is forbidden on active workstation; "
                "pass --remote <host> (or set FABER_REMOTE_HOST)."
            ),
            "cells": [],
        }

    exec_fn = executor or default_executor
    out_dir.mkdir(parents=True, exist_ok=True)
    cells_dir = out_dir / "cells"
    cells_dir.mkdir(parents=True, exist_ok=True)

    target_cells = cells or list(SPARSE_8_CELLS)

    def _run(shell_cmd: str) -> CommandResult:
        if effective_remote:
            return exec_fn(build_ssh_command(effective_remote, shell_cmd))
        return exec_fn(["/bin/sh", "-c", shell_cmd])

    console_uid = _resolve_console_uid(effective_remote, exec_fn)

    remote_work = f"/tmp/faber-macos-capture-{os.getpid()}"
    app_bundle = f"{remote_work}/{product_name}.app"
    build_cmd = build_harness_app_command(str(spike_dir), app_bundle, product_name=product_name)
    build_res = _run(build_cmd)
    if build_res.returncode != 0:
        return {
            "platform": "macos",
            "status": "INFRA_ERROR",
            "verdict": "INFRA_ERROR",
            "reason": "HARNESS_BUILD_FAILED",
            "stderr": build_res.stderr,
            "cells": [],
        }

    captured_cells: List[Dict[str, Any]] = []
    states_captured: Dict[str, bool] = {
        "multi_view": False,
        "populated_scrolled": False,
        "interactive": False,
        "light_mode": False,
        "dark_mode": False,
        "toggle_on": False,
    }

    try:
        for cell in target_cells:
            cell_id = cell["id"]
            appearance = cell.get("appearance", "light")
            fixture = cell.get("fixture", "default")
            state_key = cell.get("state", "multi_view")

            png_remote = f"{remote_work}/{cell_id}.png"
            ax_remote = f"{remote_work}/{cell_id}.ax.json"

            drive_and_cap = (
                f"FABER_APPEARANCE={shlex.quote(appearance)} "
                f"FABER_FIXTURE={shlex.quote(fixture)} "
                f"open -W -n {shlex.quote(app_bundle)} --args --fixture {shlex.quote(fixture)} & "
                f"sleep 1.2 && "
                f"screencapture -x {shlex.quote(png_remote)} && "
                f"osascript -l JavaScript -e {shlex.quote(AX_DUMP_JXA)} {shlex.quote(product_name)} > {shlex.quote(ax_remote)}"
            )
            cap_res = _run(build_launchctl_asuser_cmd(console_uid, drive_and_cap))
            if cap_res.returncode != 0:
                return {
                    "platform": "macos",
                    "status": "INFRA_ERROR",
                    "verdict": "INFRA_ERROR",
                    "reason": f"CAPTURE_FAILED:{cell_id}",
                    "stderr": cap_res.stderr,
                    "cells": captured_cells,
                }

            local_png = cells_dir / f"{cell_id}.png"
            local_ax = cells_dir / f"{cell_id}.ax.json"
            if effective_remote:
                scp_png = exec_fn(["scp", "-o", "BatchMode=yes", f"{effective_remote}:{png_remote}", str(local_png)])
                scp_ax = exec_fn(["scp", "-o", "BatchMode=yes", f"{effective_remote}:{ax_remote}", str(local_ax)])
                if scp_png.returncode != 0 or scp_ax.returncode != 0:
                    return {
                        "platform": "macos",
                        "status": "INFRA_ERROR",
                        "verdict": "INFRA_ERROR",
                        "reason": f"COLLECT_SCP_FAILED:{cell_id}",
                        "cells": captured_cells,
                    }
            else:
                if Path(png_remote).is_file():
                    local_png.write_bytes(Path(png_remote).read_bytes())
                if Path(ax_remote).is_file():
                    local_ax.write_bytes(Path(ax_remote).read_bytes())

            if appearance == "light":
                states_captured["light_mode"] = True
            elif appearance == "dark":
                states_captured["dark_mode"] = True
            if state_key in states_captured:
                states_captured[state_key] = True

            captured_cells.append(
                {
                    "id": cell_id,
                    "appearance": appearance,
                    "state": state_key,
                    "fixture": fixture,
                    "image": f"cells/{cell_id}.png",
                    "axTree": f"cells/{cell_id}.ax.json",
                    "geometry": f"cells/{cell_id}.ax.json",
                }
            )
    finally:
        # Always reset remote harness process & temp workspace
        _run(f"pkill -x {shlex.quote(product_name)} 2>/dev/null || true; rm -rf {shlex.quote(remote_work)}")

    manifest = {
        "schemaVersion": "1.0",
        "platform": "macos",
        "os": "macos",
        "status": "OK",
        "bundleId": bundle_id,
        "windowTitle": window_title,
        "consoleUid": console_uid,
        "remoteHost": effective_remote or "remote-local",
        "states": states_captured,
        "cells": captured_cells,
    }
    (out_dir / "capture-manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    return manifest


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber macOS Real-App Capture Driver")
    parser.add_argument("spike_dir", type=Path, help="Path to macOS spike directory")
    parser.add_argument("--out", type=Path, required=True, help="Output bundle directory")
    parser.add_argument("--remote", type=str, default=None, help="Remote Mac mini SSH host")
    parser.add_argument("--on-remote-host", action="store_true", help="Set only when executing on remote Mac mini")
    parser.add_argument("--product", type=str, default="FaberHarness", help="SwiftPM harness executable name")
    parser.add_argument("--json", action="store_true", help="Output JSON manifest")
    args = parser.parse_args(argv)

    result = capture_macos(
        args.spike_dir,
        args.out,
        remote_host=args.remote,
        on_remote_host=args.on_remote_host,
        product_name=args.product,
    )
    if args.json:
        print(json.dumps(result, indent=2))
    else:
        print(f"macOS capture: {result.get('status')} ({len(result.get('cells', []))} cells)")
    return 0 if result.get("status") in ("OK", "SKIPPED") else 1


if __name__ == "__main__":
    sys.exit(main())
