#!/usr/bin/env python3
"""Android Jetpack Compose M3E + Foldable stack capability probe."""

from __future__ import annotations

import json
import os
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
    sdk_configured = bool(os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT"))
    tools = {
        "adb": _probe_cmd(["adb", "version"]),
        "emulator": _probe_cmd(["emulator", "-version"]),
        "gradle": _probe_cmd(["gradle", "--version"]),
        "java": _probe_cmd(["java", "-version"]),
    }
    missing = [k for k in ("adb", "java") if not tools[k]["found"]]
    if not sdk_configured and missing:
        status = "UNSUPPORTED_ENV"
    elif missing or not tools["emulator"]["found"]:
        status = "PARTIAL"
    else:
        status = "READY"
    return {
        "platform": "android",
        "available": status == "READY",
        "status": status,
        "host_os": platform.system(),
        "host_arch": platform.machine(),
        "sdk_env_set": sdk_configured,
        "tools": tools,
        "missing": [k for k, v in tools.items() if not v["found"]],
    }


if __name__ == "__main__":
    print(json.dumps(detect(), indent=2))
    sys.exit(0)
