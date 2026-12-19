#!/usr/bin/env python3
"""Android Jetpack Compose M3E + Foldable stack capability probe."""

from __future__ import annotations

import json
import os
from pathlib import Path
import sys
from typing import Any, Dict

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from stack_adapter import assess, probe_cmd as _probe_cmd


def detect() -> Dict[str, Any]:
    sdk = bool(os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT"))
    tools = {
        "adb": _probe_cmd(["adb", "version"]),
        "emulator": _probe_cmd(["emulator", "-version"]),
        "gradle": _probe_cmd(["gradle", "--version"]),
        "java": _probe_cmd(["java", "-version"]),
    }
    result = assess("android", tools, sdk)
    result["sdk_env_set"] = sdk
    return result


if __name__ == "__main__":
    print(json.dumps(detect(), indent=2))
