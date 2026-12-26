#!/usr/bin/env python3
"""Gate A4: 3-template scaffold, real compile, and 5-hook conformance CI check.

Scaffolds python, rust, and swift plugins via `faber plugin new` (when a built
`faber` CLI is present) or `conformance/blades/sdk.py`, compiles rust/swift
plugins with real `cargo build` / `swift build`, and runs `faber plugin check`.
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def _find_faber_cli(root: Path) -> str | None:
    env_bin = os.environ.get("FABER_CLI_BIN", "").strip()
    if env_bin and Path(env_bin).is_file() and os.access(env_bin, os.X_OK):
        return env_bin
    for cand in (
        root / ".build/debug/faber",
        root / ".build/release/faber",
        root / ".build/arm64-apple-macosx/debug/faber",
        root / ".build/arm64-apple-macosx/release/faber",
        root / ".build/out/Products/Debug/faber",
        root / ".build/out/Products/Release/faber",
    ):
        if cand.is_file() and os.access(cand, os.X_OK):
            return str(cand)
    return shutil.which("faber")


def _find_core_archive(root: Path) -> str | None:
    env_arch = os.environ.get("FABER_CORE_ARCHIVE", "").strip()
    if env_arch and Path(env_arch).is_file():
        return str(Path(env_arch).resolve())
    candidates = [
        root / ".build/plugins/outputs" / root.name.lower() / "FaberNativeBridge/destination/RustCore/runtime-target/release/libfaber_host_bridge.a",
        root / "core/target/release/libfaber_host_bridge.a",
        root / "core/target/debug/libfaber_host_bridge.a",
    ]
    plugins_dir = root / ".build/plugins/outputs"
    if plugins_dir.is_dir():
        for match in sorted(plugins_dir.rglob("libfaber_host_bridge.a")):
            if "FaberSpecRegistry" not in match.parts:
                candidates.append(match)
    for cand in candidates:
        if cand.is_file():
            return str(cand.resolve())
    return None


def _run_json(cmd: list[str], *, env: dict[str, str], cwd: Path, timeout: int = 360) -> tuple[int, dict[str, object], str]:
    proc = subprocess.run(
        cmd,
        cwd=str(cwd),
        env=env,
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )
    payload: dict[str, object] = {}
    if proc.stdout.strip():
        try:
            decoded = json.loads(proc.stdout)
            if isinstance(decoded, dict):
                payload = decoded
        except json.JSONDecodeError:
            pass
    err = (proc.stderr or proc.stdout).strip()
    return proc.returncode, payload, err


def run_templates(root: Path, templates: tuple[str, ...]) -> list[str]:
    sdk = root / "conformance/blades/sdk.py"
    if not sdk.is_file():
        return [f"[A4] Missing {sdk.relative_to(root).as_posix()}"]

    faber_bin = _find_faber_cli(root)
    core_archive = _find_core_archive(root)
    env = os.environ.copy()
    if core_archive:
        env["FABER_CORE_ARCHIVE"] = core_archive
    if faber_bin:
        env["FABER_CLI_BIN"] = faber_bin

    failures: list[str] = []
    with tempfile.TemporaryDirectory(prefix="faber-a4-templates-") as raw_tmp:
        tmp = Path(raw_tmp)
        for tmpl in templates:
            dest = tmp / f"tmpl-{tmpl}"
            name = f"ci.{tmpl}demo"
            if faber_bin:
                new_cmd = [faber_bin, "plugin", "new", name, "--template", tmpl, "--dir", str(dest), "--json"]
                if tmpl == "swift":
                    new_cmd.extend(["--faber-package", str(root)])
                check_cmd = [faber_bin, "plugin", "check", str(dest), "--json"]
            else:
                new_cmd = [sys.executable, str(sdk), "new", name, "--template", tmpl, "--dir", str(dest), "--json"]
                if tmpl == "swift":
                    new_cmd.extend(["--faber-package", str(root)])
                check_cmd = [sys.executable, str(sdk), "check", str(dest), "--json"]

            rc_new, new_res, err_new = _run_json(new_cmd, env=env, cwd=root, timeout=60)
            if rc_new != 0 or new_res.get("ok") is not True:
                failures.append(f"[A4] template={tmpl} scaffold failed (exit={rc_new}): {err_new[:400]}")
                continue

            rc_chk, chk_res, err_chk = _run_json(check_cmd, env=env, cwd=root, timeout=360)
            checks = list(chk_res.get("checks") or [])  # type: ignore[arg-type]
            failed_checks = [c.get("name") for c in checks if isinstance(c, dict) and c.get("status") == "FAIL"]
            if rc_chk != 0 or chk_res.get("ok") is not True or failed_checks:
                failures.append(
                    f"[A4] template={tmpl} check failed (exit={rc_chk}, failed={failed_checks}): {err_chk[:500]}"
                )
                continue

            # Require explicit real build PASS for rust and swift templates.
            if tmpl == "rust":
                rust_pass = any(
                    isinstance(c, dict) and c.get("name") == "rust.build" and c.get("status") == "PASS"
                    for c in checks
                )
                if not rust_pass:
                    failures.append("[A4] template=rust missing rust.build PASS check")
            elif tmpl == "swift":
                swift_pass = any(
                    isinstance(c, dict) and c.get("name") == "swift.build" and c.get("status") == "PASS"
                    for c in checks
                )
                if not swift_pass:
                    failures.append("[A4] template=swift missing swift.build PASS check")

            print(
                f"[A4] template={tmpl} OK "
                f"(via={'faber' if faber_bin else 'sdk.py'}, checks={len(checks)})"
            )
    return failures


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--root",
        type=Path,
        default=Path(__file__).resolve().parents[1],
        help="Faber repository root",
    )
    parser.add_argument(
        "--templates",
        nargs="+",
        default=["python", "rust", "swift"],
        choices=["python", "rust", "swift"],
    )
    args = parser.parse_args()
    failures = run_templates(args.root.resolve(), tuple(args.templates))
    if failures:
        for msg in failures:
            print(msg, file=sys.stderr)
        return 1
    print("Plugin template conformance gate (A4) passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
