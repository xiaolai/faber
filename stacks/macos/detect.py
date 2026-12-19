#!/usr/bin/env python3
"""macOS 26/27 native SwiftUI stack capability probe."""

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
        result = assess("macos", {})
        result["reason"] = f"macOS toolchain requires Darwin host (current: {platform.system()})"
        return result
    tools = {
        "swift": _probe_cmd(["swift", "--version"]),
        "xcrun": _probe_cmd(["xcrun", "--version"]),
        "xcodebuild": _probe_cmd(["xcodebuild", "-version"]),
        "actool": _probe_cmd(["xcrun", "--find", "actool"]),
        "ictool": _probe_cmd(["xcrun", "--find", "ictool"]),
        "screencapture": _probe_cmd(["which", "screencapture"]),
    }
    result = assess("macos", tools)
    result["macos_version"] = platform.mac_ver()[0]
    return result


if __name__ == "__main__":
    print(json.dumps(detect(), indent=2))
