#!/usr/bin/env python3
"""Faber Layer 3 Remote Audit Runner (`conformance/runner.py`).

Deterministic 10-phase job lifecycle:
  LEASE -> PREFLIGHT -> BUILD -> INSTALL -> DRIVE -> SETTLE -> CAPTURE -> ASSERT -> COLLECT -> RESET

Orchestrates remote Mac mini execution via `ssh -o BatchMode=yes` + `launchctl asuser`
(never running GUI apps on the active workstation; no hardcoded private IPs or host aliases)
and produces an immutable `EvidenceBundle` directory + `receipt.json` + `state-matrix.json`.
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import shlex
import sys
import time
import uuid
from dataclasses import asdict, dataclass, field
from enum import Enum
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Sequence, Tuple
from urllib.parse import quote

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
    from conformance.grader import Verdict, grade_bundle  # type: ignore[import-not-found]
    from stacks.android import capture as android_capture  # type: ignore[import-not-found]
    from stacks.harmonyos import capture as harmonyos_capture  # type: ignore[import-not-found]
    from stacks.ios import capture as ios_capture  # type: ignore[import-not-found]
    from stacks.linux import capture as linux_capture  # type: ignore[import-not-found]
    from stacks.macos.capture import (  # type: ignore[import-not-found]
        SPARSE_8_CELLS,
        CommandResult,
        build_cell_command,
        build_harness_app_command,
        build_launchctl_asuser_cmd,
        build_ssh_command,
        default_executor,
    )
    from stacks.web.capture import capture_web  # type: ignore[import-not-found]
    from stacks.windows import capture as windows_capture  # type: ignore[import-not-found]
else:
    from .grader import Verdict, grade_bundle
    from stacks.android import capture as android_capture
    from stacks.harmonyos import capture as harmonyos_capture
    from stacks.ios import capture as ios_capture
    from stacks.linux import capture as linux_capture
    from stacks.macos.capture import (
        SPARSE_8_CELLS,
        CommandResult,
        build_cell_command,
        build_harness_app_command,
        build_launchctl_asuser_cmd,
        build_ssh_command,
        default_executor,
    )
    from stacks.web.capture import capture_web
    from stacks.windows import capture as windows_capture

from stacks import capture_adapter as capture

SUPPORTED_TARGETS: Tuple[str, ...] = tuple(capture.evaluate("runner-targets"))

ExecutorFn = Callable[[Sequence[str]], CommandResult]


class LifecyclePhase(str, Enum):
    LEASE = "LEASE"
    PREFLIGHT = "PREFLIGHT"
    BUILD = "BUILD"
    INSTALL = "INSTALL"
    DRIVE = "DRIVE"
    SETTLE = "SETTLE"
    CAPTURE = "CAPTURE"
    ASSERT = "ASSERT"
    COLLECT = "COLLECT"
    RESET = "RESET"


LIFECYCLE_ORDER = tuple(LifecyclePhase(key) for key in capture.evaluate("runner-phases"))


@dataclass
class PhaseRecord:
    phase: str
    status: str  # "OK" | "SKIPPED" | "FAIL" | "INFRA_ERROR"
    duration_ms: int
    detail: str = ""
    commands: List[str] = field(default_factory=list)

    def to_dict(self) -> Dict[str, Any]:
        return asdict(self)


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def _compute_bundle_digest(bundle_dir: Path, artifacts: Dict[str, str]) -> str:
    h = hashlib.sha256()
    for rel in sorted(artifacts.keys()):
        h.update(f"{rel}:{artifacts[rel]}\n".encode("utf-8"))
    return h.hexdigest()


def _utc_now() -> str:
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _manifest_from_driver_receipt(
    target: str,
    driver_receipt: Dict[str, Any],
    bundle_dir: Path,
    *,
    product_name: str = "FaberHarness",
) -> Dict[str, Any]:
    """Convert a Tier 1 capture driver receipt (linux/ios/android) into a grader-compatible manifest."""
    cells: List[Dict[str, Any]] = []
    for cap in driver_receipt.get("captures", []):
        cid = str(cap.get("cell") or cap.get("id") or "cell")
        raw_img = cap.get("png") or cap.get("image")
        rel_img: Optional[str] = None
        if raw_img:
            p = Path(raw_img)
            try:
                rel_img = str(p.resolve().relative_to(bundle_dir.resolve()))
            except Exception:
                rel_img = f"cells/{p.name}"
        entry: Dict[str, Any] = {
            "id": cid,
            "size": cap.get("size"),
            "image": rel_img,
        }
        if cap.get("posture"):
            entry["posture"] = cap["posture"]
        if cap.get("displayRole"):
            entry["displayRole"] = cap["displayRole"]
        cells.append(entry)

    return {
        "schemaVersion": "1.0",
        "platform": target,
        "os": target,
        "status": "OK",
        "bundleId": f"review.faber.{target}.{product_name.lower()}",
        "windowTitle": "Faber Studio",
        "driver": driver_receipt.get("driver", f"stacks/{target}/capture.py"),
        **({"font_cjk_verified": driver_receipt["font_cjk_verified"]}
           if target == "linux" and "font_cjk_verified" in driver_receipt else {}),
        "states": {name: driver_receipt.get("states", {}).get(name) is True for name in capture.states()},
        "cells": cells,
    }


class AuditRunner:
    """Deterministic 10-phase Faber visual/conformance audit runner."""

    def __init__(
        self,
        *,
        remote_host: Optional[str] = None,
        executor: Optional[ExecutorFn] = None,
        playwright_factory: Optional[Callable[[], Any]] = None,
        settle_seconds: float = 0.2,
    ) -> None:
        self.remote_host = remote_host or os.environ.get("FABER_REMOTE_HOST")
        self.executor: ExecutorFn = executor or default_executor
        self.playwright_factory = playwright_factory
        self.settle_seconds = settle_seconds

    def _run_remote(self, shell_cmd: str, phase_cmds: List[str]) -> CommandResult:
        if not self.remote_host:
            raise RuntimeError("Remote host required for remote SSH execution.")
        cmd = build_ssh_command(self.remote_host, shell_cmd)
        phase_cmds.append(" ".join(cmd))
        return self.executor(cmd)

    def run(
        self,
        spike_dir: Path,
        *,
        target: str,
        out_dir: Path,
        baseline_dir: Optional[Path] = None,
        run_id: Optional[str] = None,
        product_name: str = "FaberHarness",
        browser_name: str = "chromium",
        lima_instance: Optional[str] = None,
        app_cmd: Optional[str] = None,
        serial: Optional[str] = None,
        udid: Optional[str] = None,
        bundle_id: Optional[str] = None,
        url: Optional[str] = None,
        allow_local_headless: bool = False,
        cells: Optional[List[str]] = None,
        windows_transport: str = "ssh",
    ) -> Dict[str, Any]:
        """Execute the full 10-phase lifecycle and emit an immutable EvidenceBundle."""
        rid = run_id or f"run-{dt.datetime.now(dt.timezone.utc).strftime('%Y%m%dT%H%M%SZ')}-{uuid.uuid4().hex[:8]}"
        bundle_dir = out_dir / rid
        cells_dir = bundle_dir / "cells"
        logs_dir = bundle_dir / "logs"
        cells_dir.mkdir(parents=True, exist_ok=True)
        logs_dir.mkdir(parents=True, exist_ok=True)

        log_lines: List[str] = [f"[{_utc_now()}] start run_id={rid} target={target} spike={spike_dir}"]
        phases: List[PhaseRecord] = []
        verdict = Verdict.PASS
        verdict_reason = ""
        grader_report: Dict[str, Any] = {}
        manifest: Dict[str, Any] = {}

        remote_work = f"/tmp/faber-run-{rid}"
        lease_lock = f"/tmp/faber-lease-{target}.lock"
        console_uid = ""
        app_bundle = f"{remote_work}/{product_name}.app"
        leased = False
        aborted = False

        def record_phase(phase: LifecyclePhase, status: str, t0: float, detail: str, cmds: Optional[List[str]] = None) -> None:
            ms = max(0, int((time.monotonic() - t0) * 1000))
            rec = PhaseRecord(phase=phase.value, status=status, duration_ms=ms, detail=detail, commands=cmds or [])
            phases.append(rec)
            log_lines.append(f"[{_utc_now()}] {phase.value} status={status} ({ms}ms) {detail}")

        # Cache the reset plan before acquiring a lease so a lost worker cannot prevent cleanup.
        can_reset = capture.evaluate("runner-step", "RESET", True, target == "macos", bool(self.remote_host), True) == 3
        try:
            for phase in LIFECYCLE_ORDER[:-1]:
                action = capture.evaluate("runner-step", phase.value, aborted, target == "macos", bool(self.remote_host), leased)
                if not action:
                    record_phase(phase, "SKIPPED", time.monotonic(), "Skipped due to prior phase")
                    continue
                if phase == LifecyclePhase.LEASE:
                    # Lease and probe effects run only for the target admitted by Rust.
                    t0 = time.monotonic()
                    cmds: List[str] = []
                    lease_reason = capture.evaluate("runner-lease", quote(target) or "-", bool(self.remote_host), allow_local_headless)
                    if lease_reason:
                        verdict = Verdict.SKIPPED
                        verdict_reason = lease_reason
                        record_phase(LifecyclePhase.LEASE, "SKIPPED", t0, f"{target}: {lease_reason}")
                        aborted = True
                    elif target == "macos":
                        res = self._run_remote(
                            f"mkdir {shlex.quote(lease_lock)} && mkdir -p {shlex.quote(remote_work)}", cmds,
                        )
                        leased = res.returncode == 0
                        if not leased:
                            verdict = Verdict.INFRA_ERROR
                            verdict_reason = "LEASE_ACQUIRE_FAILED"
                            record_phase(LifecyclePhase.LEASE, "INFRA_ERROR", t0, res.stderr.strip() or "lease busy", cmds)
                            aborted = True
                        else:
                            record_phase(LifecyclePhase.LEASE, "OK", t0, f"Acquired remote lease on {self.remote_host}", cmds)
                    else:
                        leased = True
                        record_phase(LifecyclePhase.LEASE, "OK", t0, f"Acquired {target} capture lease")
                elif phase == LifecyclePhase.PREFLIGHT:
                    t0 = time.monotonic()
                    cmds = []
                    mac = target == "macos"
                    exists = mac or spike_dir.is_dir()
                    valid = True
                    font = True
                    if mac:
                        res = self._run_remote("stat -f %u /dev/console && which swift screencapture osascript plutil", cmds)
                        console_uid = (res.stdout.strip().splitlines() or [""])[0].strip()
                        ready, valid = res.returncode == 0, console_uid.isdigit()
                        detail = res.stderr.strip() or f"console_uid={console_uid}"
                    elif exists:
                        probes = {
                            "web": lambda: {"ready": True, "reason": f"Web spike verified at {spike_dir}"},
                            "linux": lambda: linux_capture.probe_environment(lima_instance=lima_instance),
                            "ios": lambda: ios_capture.probe_environment(remote_host=self.remote_host),
                            "android": lambda: android_capture.probe_environment(serial=serial),
                            "windows": lambda: windows_capture.probe_environment(remote_host=self.remote_host, transport=windows_transport),
                            "harmonyos": lambda: harmonyos_capture.probe_environment(target=serial),
                        }
                        env = probes[target]()
                        ready = bool(env.get("ready"))
                        font = "Noto Sans CJK SC" not in env.get("missing", [])
                        detail = str(env.get("reason", f"{target} preflight"))
                    else:
                        ready, detail = False, f"Missing spike dir: {spike_dir}"
                    outcome, verdict_reason = capture.evaluate("runner-probe", mac, exists, ready, valid, target == "linux", font)
                    verdict = Verdict(outcome)
                    aborted = bool(verdict_reason)
                    record_phase(LifecyclePhase.PREFLIGHT, outcome if aborted else "OK", t0, detail, cmds)
                elif phase == LifecyclePhase.BUILD:
                    t0 = time.monotonic()
                    cmds = []
                    if target == "macos":
                        build_cmd = build_harness_app_command(str(spike_dir), app_bundle, product_name=product_name)
                        res = self._run_remote(build_cmd, cmds)
                        if res.returncode != 0:
                            verdict = Verdict.INFRA_ERROR
                            verdict_reason = "BUILD_FAILED"
                            record_phase(LifecyclePhase.BUILD, "INFRA_ERROR", t0, res.stderr.strip() or "swift build failed", cmds)
                            aborted = True
                        else:
                            record_phase(LifecyclePhase.BUILD, "OK", t0, f"Built {app_bundle}", cmds)
                    elif target == "web":
                        record_phase(LifecyclePhase.BUILD, "OK", t0, "Static HTML5/CSS web spike requires no native compile")
                    else:
                        record_phase(LifecyclePhase.BUILD, "OK", t0, f"Delegated {target} build stage to stack capture driver")
                elif phase == LifecyclePhase.INSTALL:
                    t0 = time.monotonic()
                    cmds = []
                    if target == "macos":
                        res = self._run_remote(f"test -d {shlex.quote(app_bundle)}", cmds)
                        if res.returncode != 0:
                            verdict = Verdict.INFRA_ERROR
                            verdict_reason = "INSTALL_VERIFY_FAILED"
                            record_phase(LifecyclePhase.INSTALL, "INFRA_ERROR", t0, "App bundle missing after build", cmds)
                            aborted = True
                        else:
                            record_phase(LifecyclePhase.INSTALL, "OK", t0, f"Verified bundle at {app_bundle}", cmds)
                    elif target == "web":
                        record_phase(LifecyclePhase.INSTALL, "OK", t0, "Web assets staged for headless browser")
                    else:
                        record_phase(LifecyclePhase.INSTALL, "OK", t0, f"Staged {target} spike for capture driver")
                elif phase == LifecyclePhase.DRIVE:
                    t0 = time.monotonic()
                    cmds = []
                    if target == "macos":
                        # Each fixture launches its own process during capture.
                        record_phase(LifecyclePhase.DRIVE, "OK", t0, f"Prepared process-scoped capture for UID {console_uid}")
                    elif target == "web":
                        record_phase(LifecyclePhase.DRIVE, "OK", t0, f"Prepared Playwright {browser_name} driver")
                    else:
                        record_phase(LifecyclePhase.DRIVE, "OK", t0, f"Prepared {target} capture driver")
                elif phase == LifecyclePhase.SETTLE:
                    t0 = time.monotonic()
                    if self.settle_seconds > 0:
                        time.sleep(self.settle_seconds)
                    record_phase(LifecyclePhase.SETTLE, "OK", t0, f"Settled UI animations ({self.settle_seconds}s)")
                elif phase == LifecyclePhase.CAPTURE:
                    t0 = time.monotonic()
                    cmds = []
                    if target == "macos":
                        captured_cells: List[Dict[str, Any]] = []
                        states_map = capture.states()
                        frames = set()
                        for cell in SPARSE_8_CELLS:
                            cid = cell["id"]
                            png_remote = f"{remote_work}/{cid}.png"
                            ax_remote = f"{remote_work}/{cid}.ax.json"
                            cap_inner = build_cell_command(app_bundle, product_name, cell, png_remote, ax_remote)
                            res = self._run_remote(build_launchctl_asuser_cmd(console_uid, cap_inner), cmds)
                            if res.returncode != 0:
                                verdict = Verdict.INFRA_ERROR
                                verdict_reason = f"CAPTURE_FAILED:{cid}"
                                record_phase(LifecyclePhase.CAPTURE, "INFRA_ERROR", t0, res.stderr.strip() or cid, cmds)
                                aborted = True
                                break
                            png, tree = cells_dir / f"{cid}.png", cells_dir / f"{cid}.ax.json"
                            pulls = [
                                self.executor(["scp", "-o", "BatchMode=yes", f"{self.remote_host}:{remote}", str(local)])
                                for remote, local in ((png_remote, png), (ax_remote, tree))
                            ]
                            issue = capture.record_frame(states_map, frames, cell["appearance"], cell["state"], png, tree,
                                                         pulled=all(result.returncode == 0 for result in pulls))
                            if issue:
                                verdict = Verdict.INFRA_ERROR
                                verdict_reason = f"{issue}:{cid}"
                                record_phase(LifecyclePhase.CAPTURE, "INFRA_ERROR", t0, verdict_reason, cmds)
                                aborted = True
                                break
                            captured_cells.append(
                                {
                                    "id": cid,
                                    "appearance": cell["appearance"],
                                    "state": cell["state"],
                                    "image": f"cells/{cid}.png",
                                    "axTree": f"cells/{cid}.ax.json",
                                    "geometry": f"cells/{cid}.ax.json",
                                }
                            )
                        if not aborted:
                            manifest = {
                                "schemaVersion": "1.0",
                                "platform": "macos",
                                "os": "macos",
                                "status": "OK",
                                "bundleId": f"review.faber.harness.{product_name.lower()}",
                                "windowTitle": "Faber Studio",
                                "states": states_map,
                                "cells": captured_cells,
                            }
                            (bundle_dir / "capture-manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
                            record_phase(LifecyclePhase.CAPTURE, "OK", t0, f"Captured {len(captured_cells)} macOS cells", cmds)
                    elif target == "web":
                        manifest = capture_web(
                            spike_dir,
                            bundle_dir,
                            browser_name=browser_name,
                            playwright_factory=self.playwright_factory,
                        )
                        outcome = capture.evaluate("runner-device", manifest.get("status") == "OK",
                                                   manifest.get("status") == "SKIPPED", False, False, bool(manifest.get("cells")))
                        if outcome == "SKIPPED":
                            verdict = Verdict.SKIPPED
                            verdict_reason = str(manifest.get("reason", "UNSUPPORTED_ENV"))
                            record_phase(LifecyclePhase.CAPTURE, "SKIPPED", t0, manifest.get("message", "Playwright unavailable"))
                            aborted = True
                        elif outcome != "PASS":
                            verdict = Verdict.INFRA_ERROR
                            verdict_reason = str(manifest.get("reason", "WEB_CAPTURE_ERROR"))
                            record_phase(LifecyclePhase.CAPTURE, "INFRA_ERROR", t0, manifest.get("message", "Web capture error"))
                            aborted = True
                        else:
                            record_phase(LifecyclePhase.CAPTURE, "OK", t0, f"Captured {len(manifest.get('cells', []))} web cells")
                    else:
                        if target == "linux":
                            driver_receipt = linux_capture.run_capture(
                                spike_dir=spike_dir,
                                out_dir=cells_dir,
                                cells=cells,
                                lima_instance=lima_instance,
                                app_cmd=app_cmd,
                            )
                        elif target == "ios":
                            driver_receipt = ios_capture.run_capture(
                                spike_dir=spike_dir,
                                out_dir=cells_dir,
                                cells=cells,
                                remote_host=self.remote_host,
                                udid=udid,
                                bundle_id=bundle_id,
                                url=url,
                                allow_local_headless=allow_local_headless,
                            )
                        elif target == "windows":
                            driver_receipt = windows_capture.run_capture(
                                spike_dir=spike_dir,
                                out_dir=cells_dir,
                                cells=cells,
                                remote_host=self.remote_host,
                                transport=windows_transport,
                                app_exe=app_cmd,
                                url=url,
                            )
                        elif target == "harmonyos":
                            driver_receipt = harmonyos_capture.run_capture(
                                spike_dir=spike_dir,
                                out_dir=cells_dir,
                                cells=cells,
                                target=serial,
                            )
                        else:
                            driver_receipt = android_capture.run_capture(
                                spike_dir=spike_dir,
                                out_dir=cells_dir,
                                cells=cells,
                                serial=serial,
                                url=url,
                            )

                        raw_verdict = driver_receipt.get("verdict")
                        d_verdict = capture.evaluate("runner-device", raw_verdict == "PASS", raw_verdict == "SKIPPED",
                                                     raw_verdict == "FAIL", raw_verdict == "REVIEW_REQUIRED",
                                                     bool(driver_receipt.get("captures")))
                        if d_verdict == Verdict.SKIPPED.value:
                            verdict = Verdict.SKIPPED
                            verdict_reason = str(driver_receipt.get("status", "UNSUPPORTED_ENV"))
                            record_phase(LifecyclePhase.CAPTURE, "SKIPPED", t0, str(driver_receipt.get("reason", f"{target} skipped")))
                            aborted = True
                        elif d_verdict != Verdict.PASS.value:
                            verdict = Verdict(d_verdict)
                            verdict_reason = str(driver_receipt.get("status", f"{target.upper()}_CAPTURE_FAILED"))
                            record_phase(LifecyclePhase.CAPTURE, verdict.value, t0, str(driver_receipt.get("reason", f"{target} capture failed")))
                            aborted = True
                        else:
                            manifest = _manifest_from_driver_receipt(
                                target,
                                driver_receipt,
                                bundle_dir,
                                product_name=product_name,
                            )
                            (bundle_dir / "capture-manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
                            record_phase(LifecyclePhase.CAPTURE, "OK", t0, f"Captured {len(manifest.get('cells', []))} {target} cells")
                elif phase == LifecyclePhase.ASSERT:
                    t0 = time.monotonic()
                    grader_report = grade_bundle(bundle_dir, baseline_dir=baseline_dir)
                    verdict = Verdict(grader_report["verdict"])
                    verdict_reason = grader_report.get("reason") or verdict_reason
                    status_str = "OK" if verdict in (Verdict.PASS, Verdict.SKIPPED) else verdict.value
                    record_phase(
                        LifecyclePhase.ASSERT,
                        status_str,
                        t0,
                        f"Grader verdict={verdict.value}, findings={grader_report.get('summary', {}).get('findingCount', 0)}",
                    )
                elif phase == LifecyclePhase.COLLECT:
                    t0 = time.monotonic()
                    if capture.evaluate("runner-commit", aborted, bool(manifest), manifest.get("status") == "OK"):
                        state_matrix = {
                            "schemaVersion": "1.0",
                            "runId": rid,
                            "platform": target,
                            "bundleId": manifest.get("bundleId", f"review.faber.{target}.app"),
                            "windowTitle": manifest.get("windowTitle", "Faber Studio"),
                            "states": manifest.get("states", {}),
                            "contrast": grader_report.get(
                                "contrast",
                                {
                                    "contrastStatus": "UNMEASURED",
                                    "checkedColorPairs": 0,
                                    "minTextRatio": None,
                                    "minUIRatio": None,
                                },
                            ),
                            "minFrameEntropy": grader_report.get("minFrameEntropy"),
                            "reason": verdict_reason or None,
                            "verdict": verdict.value,
                        }
                        (bundle_dir / "state-matrix.json").write_text(json.dumps(state_matrix, indent=2), encoding="utf-8")
                    record_phase(LifecyclePhase.COLLECT, "OK", t0, f"Sealed EvidenceBundle at {bundle_dir}")

        finally:
            # 10. RESET (ALWAYS runs, even on exception or abort)
            t0 = time.monotonic()
            cmds = []
            if can_reset and leased:
                reset_cmd = f"rm -rf {shlex.quote(remote_work)} {shlex.quote(lease_lock)}"
                res = self._run_remote(reset_cmd, cmds)
                r_status = "OK" if res.returncode == 0 else "INFRA_ERROR"
                if res.returncode != 0:
                    verdict = Verdict.INFRA_ERROR
                    verdict_reason = verdict_reason or "RESET_FAILED"
                record_phase(LifecyclePhase.RESET, r_status, t0, res.stderr.strip() or "Remote cleanup completed", cmds)
            else:
                record_phase(LifecyclePhase.RESET, "OK", t0, "Reset complete (no remote lease held)")

        # Finalize logs + immutable SHA-256 receipt
        (logs_dir / "runner.log").write_text("\n".join(log_lines) + "\n", encoding="utf-8")

        artifacts: Dict[str, str] = {}
        for p in sorted(bundle_dir.rglob("*")):
            if p.is_file() and p.name not in ("receipt.json", "BUNDLE_SHA256"):
                rel = str(p.relative_to(bundle_dir))
                artifacts[rel] = _sha256_file(p)

        bundle_digest = _compute_bundle_digest(bundle_dir, artifacts)
        (bundle_dir / "BUNDLE_SHA256").write_text(bundle_digest + "\n", encoding="utf-8")

        receipt: Dict[str, Any] = {
            "schemaVersion": "1.0",
            "runId": rid,
            "timestamp": _utc_now(),
            "target": target,
            "platform": target,
            "remoteHost": self.remote_host if target in ("macos", "ios", "windows") else None,
            "spikeDir": str(spike_dir),
            "bundleDir": str(bundle_dir),
            "verdict": verdict.value,
            "reason": verdict_reason or None,
            "lifecycle": [p.to_dict() for p in phases],
            "grader": grader_report,
            "artifacts": artifacts,
            "bundleDigestSHA256": bundle_digest,
        }
        (bundle_dir / "receipt.json").write_text(json.dumps(receipt, indent=2), encoding="utf-8")
        return receipt


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber Layer 3 Remote Audit Runner")
    parser.add_argument("spike_dir", type=Path, help="Path to compiled spike directory")
    parser.add_argument("--target", required=True, choices=SUPPORTED_TARGETS, help="Target platform")
    parser.add_argument("--remote", type=str, default=None, help="Remote Mac mini SSH host (or FABER_REMOTE_HOST)")
    parser.add_argument("--out", type=Path, default=Path("evidence"), help="Output directory for EvidenceBundle")
    parser.add_argument("--baseline", type=Path, default=None, help="Same-OS baseline directory for dHash diff")
    parser.add_argument("--browser", choices=("chromium", "webkit"), default="chromium")
    parser.add_argument("--lima-instance", type=str, default=None, help="Lima ARM64 VM name for Linux Wayland capture")
    parser.add_argument("--app-cmd", type=str, default=None, help="Explicit app command for Linux Wayland capture")
    parser.add_argument("--serial", type=str, default=None, help="Android adb device/AVD serial")
    parser.add_argument("--udid", type=str, default=None, help="iOS Simulator device UDID")
    parser.add_argument("--bundle-id", type=str, default=None, help="iOS app bundle ID to launch")
    parser.add_argument("--url", type=str, default=None, help="Deep link URL to open during capture")
    parser.add_argument("--allow-local-headless", action="store_true", help="Allow CLI-only headless simctl locally")
    parser.add_argument("--cells", type=str, default="", help="Comma-separated fixture IDs")
    parser.add_argument("--windows-transport", choices=("ssh", "winrm"), default="ssh", help="Transport for remote faber-win-agent")
    parser.add_argument("--json", action="store_true", help="Output JSON receipt")
    args = parser.parse_args(argv)

    cells = [c.strip() for c in args.cells.split(",") if c.strip()] or None
    runner = AuditRunner(remote_host=args.remote)
    receipt = runner.run(
        args.spike_dir,
        target=args.target,
        out_dir=args.out,
        baseline_dir=args.baseline,
        browser_name=args.browser,
        lima_instance=args.lima_instance,
        app_cmd=args.app_cmd,
        serial=args.serial,
        udid=args.udid,
        bundle_id=args.bundle_id,
        url=args.url,
        allow_local_headless=args.allow_local_headless,
        cells=cells,
        windows_transport=args.windows_transport,
    )
    if args.json:
        print(json.dumps(receipt, indent=2))
    else:
        print(f"Faber Runner [{args.target}]: {receipt['verdict']} -> {receipt['bundleDir']}")
    return capture.evaluate("grade-status", receipt["verdict"] == Verdict.INFRA_ERROR.value,
                            receipt["grader"].get("exitCodeHint") == 3, receipt["verdict"] == Verdict.PASS.value,
                            receipt["verdict"] == Verdict.SKIPPED.value)


if __name__ == "__main__":
    sys.exit(main())
