#!/usr/bin/env python3
"""macOS 26/27 native SwiftUI stack capability probe."""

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
    if host_os != "Darwin":
        return {
            "platform": "macos",
            "available": False,
            "status": "UNSUPPORTED_ENV",
            "reason": f"macOS toolchain requires Darwin host (current: {host_os})",
            "host_os": host_os,
            "host_arch": host_arch,
            "tools": {},
            "missing": ["swift", "xcrun", "actool"],
        }

    tools = {
        "swift": _probe_cmd(["swift", "--version"]),
        "xcrun": _probe_cmd(["xcrun", "--version"]),
        "xcodebuild": _probe_cmd(["xcodebuild", "-version"]),
        "actool": _probe_cmd(["xcrun", "--find", "actool"]),
        "ictool": _probe_cmd(["xcrun", "--find", "ictool"]),
        "screencapture": _probe_cmd(["which", "screencapture"]),
    }
    required = ("swift", "xcrun", "actool")
    missing = [k for k in required if not tools[k]["found"]]
    status = "READY" if not missing else "PARTIAL"
    return {
        "platform": "macos",
        "available": not missing,
        "status": status,
        "host_os": host_os,
        "host_arch": host_arch,
        "macos_version": platform.mac_ver()[0],
        "tools": tools,
        "missing": missing,
    }


if __name__ == "__main__":
    result = detect()
    print(json.dumps(result, indent=2))
    sys.exit(0)
