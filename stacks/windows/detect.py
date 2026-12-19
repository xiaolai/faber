#!/usr/bin/env python3
"""Windows 11 WinUI 3 (Windows App SDK) stack capability probe."""

from __future__ import annotations

import json
import platform
from pathlib import Path
import sys
from typing import Any, Dict

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from stack_adapter import assess, probe_cmd as _probe_cmd


def detect() -> Dict[str, Any]:
    tools = {
        "dotnet": _probe_cmd(["dotnet", "--version"]),
        "msbuild": _probe_cmd(["msbuild", "-version"]),
    }
    result = assess("windows", tools)
    if result["status"] == "UNSUPPORTED_ENV":
        result["reason"] = f"WinUI 3 build/capture requires dedicated Windows 11 host (current: {platform.system()})"
    return result


if __name__ == "__main__":
    print(json.dumps(detect(), indent=2))
