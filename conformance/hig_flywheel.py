#!/usr/bin/env python3
"""Scar-to-Rule flywheel: `faber hig learn` then `faber hig promote`.

Promotion shares the Stage B gate. A measured rule enters the pack only
when the bad fixture fails, the good fixture passes, the clean corpus
has zero false positives, and the citation is not STALE_CITATION.
Uncited prose stays advisory. Pinned rules.yaml is not modified unless
`--apply` names an explicit destination.
"""

from __future__ import annotations

import argparse
import json
import re
import shutil
import sys
from pathlib import Path
from typing import Any, Dict, Optional, Sequence

_ROOT = Path(__file__).resolve().parent.parent
if str(_ROOT) not in sys.path:
    sys.path.insert(0, str(_ROOT))

from conformance.core_adapter import evaluate
from conformance import asset_gate
from conformance.stale_citation import classify
from conformance.yaml_compat import loads_yaml

REQUIRED = (
    "id", "rule_id", "platform", "tier", "official_citation", "threshold",
    "since", "native_fix", "golden_snippet",
)


def _quote(value: Any) -> str:
    if value is None:
        return "null"
    text = str(value).replace("\\", "\\\\").replace('"', '\\"')
    return f'"{text}"'


def _emit_yaml(payload: Dict[str, Any]) -> str:
    lines = [f"{key}: {_quote(payload.get(key))}" for key in (
        "id", "rule_id", "platform", "tier", "confidence", "title",
        "official_citation", "citation_sha256", "observed_sha256",
        "threshold", "since", "until", "native_fix", "golden_snippet",
        "detect", "bad", "good", "clean", "note", "status",
    )]
    return "\n".join(lines) + "\n"


def _copy_fixture(source: Optional[str], dest: Path) -> str:
    if not source:
        dest.mkdir(parents=True, exist_ok=True)
        return dest.name
    src = Path(source)
    if not src.exists():
        raise ValueError(f"Fixture does not exist: {source}")
    if dest.exists():
        shutil.rmtree(dest)
    if src.is_dir():
        shutil.copytree(src, dest)
    else:
        dest.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dest / src.name)
    return dest.name


def learn(
    *,
    scar_id: str,
    platform: str,
    note: str,
    tier: str,
    rule_id: str,
    inbox: Path,
    bad: Optional[str] = None,
    good: Optional[str] = None,
    clean: Optional[str] = None,
    title: str = "",
    official_citation: str = "",
    citation_sha256: str = "",
    observed_sha256: str = "",
    threshold: str = "",
    since: str = "",
    until: str = "",
    native_fix: str = "",
    golden_snippet: str = "",
    detect: str = "",
    confidence: str = "measured",
) -> Dict[str, Any]:
    if not scar_id or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,80}", scar_id):
        raise ValueError("Scar id must be a short token.")
    inbox.mkdir(parents=True, exist_ok=True)
    bundle = inbox / scar_id
    bundle.mkdir(parents=True, exist_ok=True)
    bad_name = _copy_fixture(bad, bundle / "bad")
    good_name = _copy_fixture(good, bundle / "good")
    clean_name = _copy_fixture(clean, bundle / "clean") if clean else ""
    payload = {
        "id": scar_id,
        "rule_id": rule_id,
        "platform": platform,
        "tier": tier,
        "confidence": confidence,
        "title": title or note,
        "official_citation": official_citation,
        "citation_sha256": citation_sha256,
        "observed_sha256": observed_sha256 or citation_sha256,
        "threshold": threshold,
        "since": since,
        "until": until or None,
        "native_fix": native_fix,
        "golden_snippet": golden_snippet,
        "detect": detect,
        "bad": bad_name,
        "good": good_name,
        "clean": clean_name,
        "note": note,
        "status": "candidate",
    }
    path = inbox / f"{scar_id}.yaml"
    path.write_text(_emit_yaml(payload), encoding="utf-8")
    return {"schemaVersion": "1.0", "ok": True, "status": "candidate", "id": scar_id, "path": str(path), "exitCode": 0}


def _load_candidate(inbox: Path, scar_id: str) -> Dict[str, Any]:
    path = inbox / f"{scar_id}.yaml"
    if not path.is_file():
        raise ValueError(f"No candidate at {path}")
    loaded = loads_yaml(path.read_text(encoding="utf-8"))
    if not isinstance(loaded, dict):
        raise ValueError("Candidate YAML must be a mapping.")
    loaded["_path"] = str(path)
    return loaded


def _asset_ids(root: Path, platform: str) -> List[str]:
    report = asset_gate.audit_assets(root, platform)
    return [item["id"] for item in report["checks"] if item["status"] == "FAIL"]


def _static_hits(root: Path, pattern: str) -> bool:
    regex = re.compile(pattern)
    for path in root.rglob("*"):
        if path.is_file():
            if regex.search(path.read_text(encoding="utf-8", errors="replace")):
                return True
    return False


def promote(
    scar_id: str,
    *,
    inbox: Path,
    apply: bool = False,
    rules_path: Optional[Path] = None,
) -> Dict[str, Any]:
    candidate = _load_candidate(inbox, scar_id)
    missing = [key for key in REQUIRED if not candidate.get(key)]
    confidence = str(candidate.get("confidence") or "measured")
    citation = str(candidate.get("official_citation") or "")
    status = classify(
        str(candidate.get("citation_sha256") or ""),
        candidate.get("observed_sha256"),
        verified=bool(candidate.get("citation_sha256")),
    )
    tier = str(candidate.get("tier") or "")
    plan = evaluate("candidate", confidence == "advisory", bool(citation), status == "STALE_CITATION",
                    bool(missing), tier == "assets", tier == "static")
    if plan == 0:
        return _result(candidate, False, "ADVISORY", "Uncited prose stays advisory and is not a rule.", 0)
    if plan == 1:
        return _result(candidate, False, "STALE_CITATION", "Citation hash changed. The rule was not promoted.", 1)
    if plan == 2:
        return _result(candidate, False, "REJECTED", f"Missing fields: {', '.join(missing)}", 1)

    bundle = inbox / scar_id
    platform = str(candidate["platform"])
    rule_id = str(candidate["rule_id"])
    bad = bundle / str(candidate.get("bad") or "bad")
    good = bundle / str(candidate.get("good") or "good")
    clean_name = candidate.get("clean") or ""
    clean = bundle / str(clean_name) if clean_name else None

    if plan == 3:
        bad_ids = _asset_ids(bad, platform)
        good_ids = _asset_ids(good, platform)
        bad_hit, good_hit = rule_id in bad_ids, bool(good_ids)
        has_clean = clean is not None and clean.exists()
        clean_ids = _asset_ids(clean, platform) if has_clean and bad_hit and not good_hit else []
        clean_hit = bool(clean_ids)
        problems = (f"bad fixture did not fail {rule_id} (got {bad_ids})",
                    f"good fixture failed: {good_ids}", f"clean corpus false positives: {clean_ids}")
    elif plan == 4:
        pattern = str(candidate.get("detect") or "")
        if not pattern:
            return _result(candidate, False, "REJECTED", "Static scars need a detect pattern.", 1)
        bad_hit = _static_hits(bad, pattern)
        good_hit = bad_hit and _static_hits(good, pattern)
        has_clean = clean is not None and any(clean.rglob("*"))
        clean_hit = has_clean and bad_hit and not good_hit and _static_hits(clean, pattern)
        problems = ("bad fixture did not match the detect pattern.", "good fixture still matches the detect pattern.",
                    "clean corpus false positive: detect pattern matched.")
    else:
        return _result(candidate, False, "REJECTED", f"Unsupported tier '{tier}'.", 1)

    action = evaluate("promote", bad_hit, good_hit, has_clean, clean_hit, apply, rules_path is not None)
    reasons = (problems[0], problems[1], "A clean corpus is required for 0 false positives.",
               problems[2], "--apply requires --rules.")
    if action < len(reasons):
        return _result(candidate, False, "REJECTED", reasons[action], 1)
    applied = ""
    if action == 6:
        _append_rule(rules_path, candidate)
        applied = str(rules_path)
    _mark(Path(candidate["_path"]), "promoted" if action == 6 else "promotable")
    return _result(candidate, True, "PROMOTED" if action == 6 else "PROMOTABLE", "Stage B gate passed.", 0, applied)


def _append_rule(path: Path, candidate: Dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    block = (
        f"  - id: {candidate['rule_id']}\n"
        f"    tier: {candidate['tier']}\n"
        f"    severity: error\n"
        f"    confidence: measured\n"
        f"    title: {_quote(candidate.get('title') or candidate['rule_id'])}\n"
        f"    official_citation: {candidate['official_citation']}\n"
        f"    threshold: {_quote(candidate['threshold'])}\n"
        f"    since: {_quote(candidate['since'])}\n"
        f"    native_fix: {_quote(candidate['native_fix'])}\n"
        f"    golden_snippet: {_quote(candidate['golden_snippet'])}\n"
    )
    if path.is_file() and "rules:" in path.read_text(encoding="utf-8"):
        with path.open("a", encoding="utf-8") as handle:
            handle.write(block)
        return
    path.write_text(
        "schema_version: \"1.0\"\n"
        f"platform: {candidate['platform']}\n"
        "rules:\n" + block,
        encoding="utf-8",
    )


def _mark(path: Path, status: str) -> None:
    text = path.read_text(encoding="utf-8")
    if "\nstatus:" in text:
        text = re.sub(r'(?m)^status:.*$', f"status: {_quote(status)}", text)
    else:
        text += f"status: {_quote(status)}\n"
    path.write_text(text, encoding="utf-8")


def _result(candidate: Dict[str, Any], promoted: bool, status: str, detail: str, exit_code: int, applied: str = "") -> Dict[str, Any]:
    return {
        "schemaVersion": "1.0",
        "ok": exit_code == 0,
        "promoted": promoted,
        "status": status,
        "id": candidate.get("id"),
        "rule": candidate.get("rule_id"),
        "detail": detail,
        "appliedTo": applied or None,
        "exitCode": exit_code,
        "mutatedPinnedRules": False,
    }


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber scar-to-rule flywheel")
    parser.add_argument("verb", choices=("learn", "promote"))
    parser.add_argument("--id")
    parser.add_argument("--platform", default="macos")
    parser.add_argument("--note", default="")
    parser.add_argument("--tier", default="assets")
    parser.add_argument("--rule-id", default="")
    parser.add_argument("--inbox", type=Path, required=True)
    parser.add_argument("--bad")
    parser.add_argument("--good")
    parser.add_argument("--clean")
    parser.add_argument("--title", default="")
    parser.add_argument("--citation", default="")
    parser.add_argument("--citation-sha256", default="")
    parser.add_argument("--observed-sha256", default="")
    parser.add_argument("--threshold", default="")
    parser.add_argument("--since", default="")
    parser.add_argument("--native-fix", default="")
    parser.add_argument("--golden", default="")
    parser.add_argument("--detect", default="")
    parser.add_argument("--confidence", default="measured")
    parser.add_argument("--apply", action="store_true")
    parser.add_argument("--rules", type=Path)
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    try:
        if args.verb == "learn":
            if not args.id:
                raise ValueError("--id is required.")
            report = learn(
                scar_id=args.id, platform=args.platform, note=args.note, tier=args.tier,
                rule_id=args.rule_id, inbox=args.inbox, bad=args.bad, good=args.good,
                clean=args.clean, title=args.title, official_citation=args.citation,
                citation_sha256=args.citation_sha256, observed_sha256=args.observed_sha256,
                threshold=args.threshold, since=args.since, native_fix=args.native_fix,
                golden_snippet=args.golden, detect=args.detect, confidence=args.confidence,
            )
        else:
            scar_id = args.id
            if not scar_id:
                raise ValueError("--id is required.")
            report = promote(scar_id, inbox=args.inbox, apply=args.apply, rules_path=args.rules)
    except ValueError as error:
        report = {"schemaVersion": "1.0", "ok": False, "status": "USAGE", "detail": str(error), "exitCode": 2}
    if args.json:
        print(json.dumps(report, indent=2, sort_keys=True))
    else:
        print(f"{report.get('status')}: {report.get('detail', '')}")
    return int(report["exitCode"])


if __name__ == "__main__":
    sys.exit(main())
