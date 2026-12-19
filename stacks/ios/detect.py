#!/usr/bin/env python3
"""iOS / iPadOS + Foldable SwiftUI stack capability probe."""

from __future__ import annotations

import json
import platform
from pathlib import Path
import sys
from typing import Any, Dict

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from stack_adapter import assess, probe_cmd as _probe_cmd


def detect() -> Dict[str, Any]:
    if platform.system() != "Darwin":
        result = assess("ios", {})
        result["reason"] = f"iOS/simctl toolchain requires Darwin host (current: {platform.system()})"
        return result
    tools = {
        "xcodebuild": _probe_cmd(["xcodebuild", "-version"]),
        "simctl": _probe_cmd(["xcrun", "simctl", "help"]),
        "ios_sdk": _probe_cmd(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"]),
    }
    result = assess("ios", tools)
    return result


if __name__ == "__main__":
    print(json.dumps(detect(), indent=2))
