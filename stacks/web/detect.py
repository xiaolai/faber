#!/usr/bin/env python3
"""Web semantic HTML5 / CSS Grid / Playwright stack capability probe."""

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
    tools = {
        "node": _probe_cmd(["node", "--version"]),
        "npm": _probe_cmd(["npm", "--version"]),
        "playwright": _probe_cmd(["playwright", "--version"]),
    }
    required = ("node", "npm")
    missing = [k for k in required if not tools[k]["found"]]
    if missing:
        status = "UNSUPPORTED_ENV"
    elif not tools["playwright"]["found"]:
        status = "PARTIAL"
    else:
        status = "READY"
    return {
        "platform": "web",
        "available": not missing,
        "status": status,
        "host_os": platform.system(),
        "host_arch": platform.machine(),
        "tools": tools,
        "missing": [k for k, v in tools.items() if not v["found"]],
    }


if __name__ == "__main__":
    print(json.dumps(detect(), indent=2))
    sys.exit(0)
