#!/usr/bin/env python3
"""HarmonyOS NEXT ArkUI (ArkTS / hdc / hvigorw) stack capability probe."""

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
    sdk_set = bool(os.environ.get("DEVECO_SDK_HOME") or os.environ.get("OHOS_SDK_HOME"))
    tools = {
        "hdc": _probe_cmd(["hdc", "-v"]),
        "hvigorw": _probe_cmd(["hvigorw", "--version"]),
        "ohpm": _probe_cmd(["ohpm", "-v"]),
    }
    missing = [k for k, v in tools.items() if not v["found"]]
    if not sdk_set and len(missing) == len(tools):
        status = "UNSUPPORTED_ENV"
        reason = "HarmonyOS NEXT toolchain (hdc/hvigorw/DevEco SDK) is not installed on this host."
    elif missing:
        status = "PARTIAL"
        reason = f"Missing HarmonyOS tools: {missing}"
    else:
        status = "READY"
        reason = ""
    return {
        "platform": "harmonyos",
        "available": status == "READY",
        "status": status,
        "reason": reason,
        "host_os": platform.system(),
        "host_arch": platform.machine(),
        "sdk_env_set": sdk_set,
        "tools": tools,
        "missing": missing,
    }


if __name__ == "__main__":
    print(json.dumps(detect(), indent=2))
    sys.exit(0)
