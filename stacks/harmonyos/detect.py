#!/usr/bin/env python3
"""HarmonyOS NEXT ArkUI (ArkTS / hdc / hvigorw) stack capability probe."""

from __future__ import annotations

import json
import os
from pathlib import Path
import sys
from typing import Any, Dict

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from stack_adapter import assess, probe_cmd as _probe_cmd


def detect() -> Dict[str, Any]:
    sdk = bool(os.environ.get("DEVECO_SDK_HOME") or os.environ.get("OHOS_SDK_HOME"))
    tools = {
        "hdc": _probe_cmd(["hdc", "-v"]),
        "hvigorw": _probe_cmd(["hvigorw", "--version"]),
        "ohpm": _probe_cmd(["ohpm", "-v"]),
    }
    result = assess("harmonyos", tools, sdk)
    result["sdk_env_set"] = sdk
    result["reason"] = {
        "UNSUPPORTED_ENV": "HarmonyOS NEXT toolchain (hdc/hvigorw/DevEco SDK) is not installed on this host.",
        "PARTIAL": f"Missing HarmonyOS tools: {result['missing']}",
        "READY": "",
    }[result["status"]]
    return result


if __name__ == "__main__":
    print(json.dumps(detect(), indent=2))
