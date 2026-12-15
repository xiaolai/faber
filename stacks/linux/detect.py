#!/usr/bin/env python3
"""Linux Rust GTK4 / Libadwaita (+ Lima headless Wayland) stack capability probe."""

from __future__ import annotations

import json
import platform
import shutil
import subprocess
import sys
from typing import Any, Dict, List


def _probe_cmd(cmd: List[str]) -> Dict[str, Any]:
    exe = shutil.which(cmd[0])
    if not exe:
        return {"found": False, "path": None, "version": None}
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=5, check=False)
        out = (proc.stdout or proc.stderr or "").strip().splitlines()
        return {"found": proc.returncode == 0, "path": exe, "version": out[0] if out else None}
    except Exception as exc:
        return {"found": False, "path": exe, "version": str(exc)}


def detect() -> Dict[str, Any]:
    host_os = platform.system()
    tools = {
        "rustc": _probe_cmd(["rustc", "--version"]),
        "cargo": _probe_cmd(["cargo", "--version"]),
        "limactl": _probe_cmd(["limactl", "--version"]),
        "pkg-config": _probe_cmd(["pkg-config", "--version"]),
        "grim": _probe_cmd(["grim", "-h"]),
    }
    if host_os == "Linux":
        ready = tools["rustc"]["found"] and tools["cargo"]["found"]
        status = "READY" if ready else "PARTIAL"
    elif tools["limactl"]["found"] and tools["cargo"]["found"]:
        status = "READY"
    elif tools["cargo"]["found"] or tools["limactl"]["found"]:
        status = "PARTIAL"
    else:
        status = "UNSUPPORTED_ENV"
    return {
        "platform": "linux",
        "available": status == "READY",
        "status": status,
        "host_os": host_os,
        "host_arch": platform.machine(),
        "tools": tools,
        "missing": [k for k, v in tools.items() if not v["found"]],
    }


if __name__ == "__main__":
    print(json.dumps(detect(), indent=2))
    sys.exit(0)
