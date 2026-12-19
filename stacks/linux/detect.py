#!/usr/bin/env python3
"""Linux Rust GTK4 / Libadwaita (+ Lima headless Wayland) stack capability probe."""

from __future__ import annotations

import json
from pathlib import Path
import sys
from typing import Any, Dict

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from stack_adapter import assess, probe_cmd as _probe_cmd


def detect() -> Dict[str, Any]:
    tools = {
        "rustc": _probe_cmd(["rustc", "--version"]),
        "cargo": _probe_cmd(["cargo", "--version"]),
        "limactl": _probe_cmd(["limactl", "--version"]),
        "pkg-config": _probe_cmd(["pkg-config", "--version"]),
        "grim": _probe_cmd(["grim", "-h"]),
    }
    result = assess("linux", tools)
    return result


if __name__ == "__main__":
    print(json.dumps(detect(), indent=2))
