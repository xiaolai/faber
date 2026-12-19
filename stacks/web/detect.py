#!/usr/bin/env python3
"""Web semantic HTML5 / CSS Grid / Playwright stack capability probe."""

from __future__ import annotations

import json
from pathlib import Path
import sys
from typing import Any, Dict

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from stack_adapter import assess, probe_cmd as _probe_cmd


def detect() -> Dict[str, Any]:
    tools = {
        "node": _probe_cmd(["node", "--version"]),
        "npm": _probe_cmd(["npm", "--version"]),
        "playwright": _probe_cmd(["playwright", "--version"]),
    }
    result = assess("web", tools)
    return result


if __name__ == "__main__":
    print(json.dumps(detect(), indent=2))
