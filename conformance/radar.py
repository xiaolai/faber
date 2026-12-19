#!/usr/bin/env python3
"""Local radar refresh used by review.faber.radar.

This is the Wave 3 clock. It reports STALE_CITATION and records whether a
candidate would be eligible. It does not modify rules.yaml or any
pins.lock.json. `--auto-promote-safe` stays report-only until the Wave 4
corpus gate exists. A second overlapping run exits quietly as LOCKED.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import sqlite3
import subprocess
import sys
import time
from pathlib import Path
from typing import Any, Dict, Optional, Sequence

_ROOT = Path(__file__).resolve().parent.parent
if str(_ROOT) not in sys.path:
    sys.path.insert(0, str(_ROOT))

from conformance.core_adapter import evaluate as decide
from conformance.stale_citation import evaluate, load_ledger, scan_rule_citations

RADAR_LABEL = "review.faber.radar"
LEGACY_RADAR_LABELS = ("com.lixiaolai.faber.radar",)


def cleanup_legacy_radar_agents(launch_agents_dir: Optional[Path] = None) -> list[str]:
    """Best-effort one-time cleanup of legacy radar LaunchAgent plists on macOS."""
    if sys.platform != "darwin":
        return []
    target_dir = launch_agents_dir or (Path.home() / "Library" / "LaunchAgents")
    cleaned: list[str] = []
    uid = os.getuid() if hasattr(os, "getuid") else None
    for legacy_label in LEGACY_RADAR_LABELS:
        legacy_plist = target_dir / f"{legacy_label}.plist"
        if uid is not None:
            try:
                subprocess.run(
                    ["/bin/launchctl", "bootout", f"gui/{uid}/{legacy_label}"],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    check=False,
                    timeout=5,
                )
            except Exception:
                pass
        if legacy_plist.exists():
            try:
                legacy_plist.unlink()
                cleaned.append(legacy_label)
            except OSError:
                pass
    return cleaned

INTERVAL_SECONDS = decide("interval")
CADENCE = {
    "runAtLoad": True,
    "startIntervalSeconds": INTERVAL_SECONDS,
    "daily": "03:15",
    "weekly": "Sunday 04:00",
    "monthly": "day 1 02:30",
}


def _now() -> dt.datetime:
    return dt.datetime.now(dt.timezone.utc)


def _parse_observed(values: Sequence[str]) -> Dict[str, str]:
    observed: Dict[str, str] = {}
    for item in values:
        if "=" not in item:
            raise ValueError(f"Expected citation=sha256, got '{item}'")
        citation, digest = item.split("=", 1)
        if len(digest) != 64 or any(ch not in "0123456789abcdef" for ch in digest):
            raise ValueError(f"Observed digest for {citation} is not 64 hex characters.")
        observed[citation] = digest
    return observed


def _lock(path: Path):
    """SQLite reserved lock so two LaunchAgent runs cannot refresh at once."""
    path.parent.mkdir(parents=True, exist_ok=True)
    database = path.with_suffix(".sqlite")
    delay = 0.01
    for _ in range(4):
        connection = sqlite3.connect(database, timeout=0.05)
        try:
            connection.execute("BEGIN IMMEDIATE")
            return connection
        except sqlite3.OperationalError:
            connection.close()
            time.sleep(delay)
            delay *= 2
    return None


def refresh(
    *,
    guidelines: Path,
    state_path: Path,
    due: bool = False,
    force: bool = False,
    auto_promote_safe: bool = False,
    observed: Optional[Dict[str, str]] = None,
    now: Optional[dt.datetime] = None,
) -> Dict[str, Any]:
    moment = now or _now()
    stamp = moment.strftime("%Y-%m-%dT%H:%M:%SZ")
    handle = _lock(state_path.with_suffix(".lock"))
    if handle is None:
        return _receipt("LOCKED", stamp, alerts=[], detail="Another radar refresh holds the lock.")

    try:
        previous: Dict[str, Any] = {}
        if state_path.is_file():
            try:
                loaded = json.loads(state_path.read_text(encoding="utf-8"))
                if isinstance(loaded, dict):
                    previous = loaded
            except ValueError:
                previous = {}
        last_run = previous.get("lastRun")
        then = None
        if isinstance(last_run, str):
            try:
                then = dt.datetime.strptime(last_run, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=dt.timezone.utc)
            except ValueError:
                then = None
        age = (moment - then).total_seconds() if then is not None else "never"
        action = decide("refresh", due, force, guidelines.is_dir(), age)
        if action == 0:
            return _receipt("NOT_DUE", stamp, alerts=[], detail="The 6h radar interval has not elapsed.")
        if action == 1:
            return _receipt("INFRA", stamp, alerts=[], detail=f"Guidelines directory is missing: {guidelines}", exit_code=3)

        ledger_path = guidelines / "citations.lock.json"
        ledger = load_ledger(ledger_path) if ledger_path.is_file() else {}
        judged = evaluate(ledger, observed or {}, scan_rule_citations(guidelines))
        alerts = []
        if judged["staleRules"]:
            alerts.append({"kind": "STALE_CITATION", "message": judged["atlasNote"]})
        quarantine = []
        if auto_promote_safe:
            quarantine.append({
                "reason": "auto-promote-safe is report-only in Wave 3. rules.yaml and pins.lock.json were not modified.",
            })
        receipt = _receipt("OK", stamp, alerts=alerts, detail="Radar refresh completed.", quarantine=quarantine)
        receipt["staleRules"] = judged["staleRules"]
        receipt["partialRules"] = judged["partialRules"]
        receipt["atlasNote"] = judged["atlasNote"]
        receipt["citations"] = judged["citations"]
        receipt["autoPromoted"] = []
        receipt["promotionPolicy"] = "report-only"
        state_path.parent.mkdir(parents=True, exist_ok=True)
        state_path.write_text(json.dumps({"lastRun": stamp, "status": receipt["status"]}, indent=2), encoding="utf-8")
        return receipt
    finally:
        handle.rollback()
        handle.close()


def _receipt(
    status: str,
    stamp: str,
    *,
    alerts: list,
    detail: str,
    exit_code: Optional[int] = None,
    quarantine: Optional[list] = None,
) -> Dict[str, Any]:
    code = exit_code if exit_code is not None else {"INFRA": 3, "USAGE": 2}.get(status, 0)
    return {
        "schemaVersion": "1.0",
        "status": status,
        "checkedAt": stamp,
        "exitCode": code,
        "cadence": CADENCE,
        "alerts": alerts,
        "quarantine": quarantine or [],
        "autoPromoted": [],
        "mutatedLockfiles": [],
        "mutatedRules": [],
        "detail": detail,
        "promotionPolicy": "report-only",
    }


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber radar refresh (report-only)")
    parser.add_argument("--guidelines", type=Path, default=Path(__file__).resolve().parent.parent / "guidelines")
    parser.add_argument("--state", type=Path, default=Path.home() / ".faber" / "radar" / "state.json")
    parser.add_argument("--due", action="store_true")
    parser.add_argument("--force", action="store_true")
    parser.add_argument("--auto-promote-safe", action="store_true")
    parser.add_argument("--observe", action="append", default=[], help="citation=sha256 of a newly fetched source")
    parser.add_argument("--compact", action="store_true", help="Emit compact summary (default when --json is set)")
    parser.add_argument("--full", action="store_true", help="Emit full unbounded citations and partialRules lists")
    parser.add_argument("--limit", type=int, default=20, help="Maximum items per list in compact mode (default: 20)")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    cleanup_legacy_radar_agents()
    try:
        observed = _parse_observed(args.observe)
        report = refresh(
            guidelines=args.guidelines,
            state_path=args.state,
            due=args.due,
            force=args.force,
            auto_promote_safe=args.auto_promote_safe,
            observed=observed,
        )
    except ValueError as error:
        report = _receipt("USAGE", _now().strftime("%Y-%m-%dT%H:%M:%SZ"), alerts=[], detail=str(error), exit_code=2)
    use_compact = (not args.full) and (args.compact or args.json)
    if use_compact and report.get("status") == "OK":
        cap = max(0, min(500, args.limit))
        stale = report.get("staleRules", [])
        partial = report.get("partialRules", [])
        citations = report.get("citations", [])
        report["staleCount"] = len(stale)
        report["partialCount"] = len(partial)
        report["citationCount"] = len(citations)
        report["compact"] = True
        report["limit"] = cap
        report["truncated"] = len(stale) > cap or len(partial) > cap or len(citations) > cap
        report["staleRules"] = stale[:cap]
        report["partialRules"] = partial[:cap]
        report["citations"] = [
            {"ruleId": c.get("ruleId"), "status": c.get("status")} if isinstance(c, dict) else c
            for c in citations[:cap]
        ]
    if args.json:
        print(json.dumps(report, indent=2, sort_keys=True))
    else:
        print(f"Faber radar [{report['status']}] {report['detail']}")
        for alert in report["alerts"]:
            print(f"  {alert['kind']}: {alert['message']}")
    return int(report["exitCode"])


if __name__ == "__main__":
    sys.exit(main())
