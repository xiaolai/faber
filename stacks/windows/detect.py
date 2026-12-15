#!/usr/bin/env python3
"""Windows 11 WinUI 3 (Windows App SDK) stack capability probe."""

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
    host_arch = platform.machine()
    tools = {
        "dotnet": _probe_cmd(["dotnet", "--version"]),
        "msbuild": _probe_cmd(["msbuild", "-version"]),
    }
    if host_os != "Windows":
        return {
            "platform": "windows",
            "available": False,
            "status": "UNSUPPORTED_ENV",
            "reason": f"WinUI 3 build/capture requires dedicated Windows 11 host (current: {host_os})",
            "host_os": host_os,
            "host_arch": host_arch,
            "tools": tools,
            "missing": ["windows-11-host", "msbuild"],
        }
    missing = [k for k, v in tools.items() if not v["found"]]
    status = "READY" if not missing else "PARTIAL"
    return {
        "platform": "windows",
        "available": not missing,
        "status": status,
        "host_os": host_os,
        "host_arch": host_arch,
        "tools": tools,
        "missing": missing,
    }


if __name__ == "__main__":
    print(json.dumps(detect(), indent=2))
    sys.exit(0)
