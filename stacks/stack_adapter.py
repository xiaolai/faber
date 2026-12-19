"""Gather host facts and request a stack verdict from the shared Rust CLI."""
from __future__ import annotations

import json
from pathlib import Path
import platform
import shutil
import sys
import subprocess
from typing import Any, Dict, List


sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "conformance"))
from core_adapter import command


def probe_cmd(cmd: List[str]) -> Dict[str, Any]:
    exe = shutil.which(cmd[0])
    if not exe:
        return {"found": False, "path": None, "version": None}
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=5, check=False)
        out = (proc.stdout or proc.stderr or "").strip().splitlines()
        return {"found": proc.returncode == 0, "path": exe, "version": out[0] if out else None}
    except (OSError, subprocess.SubprocessError, UnicodeError) as exc:
        return {"found": False, "path": exe, "version": str(exc)}


def assess(name: str, tools: Dict[str, Any], sdk: bool = False) -> Dict[str, Any]:
    host = platform.system()
    args = list(command(Path(__file__).resolve().parents[1]))
    args.extend(["stack", "--json", name, host, str(int(sdk))])
    args.extend(k for k, v in tools.items() if v["found"])
    result = json.loads(subprocess.check_output(args, text=True, timeout=30))
    return dict(platform=name, host_os=host, host_arch=platform.machine(), tools=tools, **result)
