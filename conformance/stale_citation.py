#!/usr/bin/env python3
"""STALE_CITATION brake for the curated HIG clock.

A changed citation hash marks the rule stale. Stale rules are skipped
instead of failing the project, and the HIG Atlas copy is
"N rule(s) need a look". SDK version bumps never invent HIG rules.
"""

from __future__ import annotations

from .core_adapter import evaluate as decide

import hashlib
import json
import re
from pathlib import Path
from typing import Any, Dict, Iterable, List, Mapping, Optional, Sequence, Tuple


def digest_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def digest_json(value: Any) -> str:
    return digest_bytes(json.dumps(value, sort_keys=True, separators=(",", ":")).encode("utf-8"))


def classify(recorded_sha256: str, observed_sha256: Optional[str], *, verified: bool) -> str:
    status = decide("citation", verified, bool(recorded_sha256), bool(observed_sha256),
                    observed_sha256 != recorded_sha256)
    return ("PARTIAL", "OK", "STALE_CITATION")[status]


def needs_a_look(count: int) -> str:
    if count == 1:
        return "1 rule needs a look"
    return f"{count} rules need a look"


def load_ledger(path: Path) -> Dict[str, Dict[str, Any]]:
    if not path.is_file():
        return {}
    payload = json.loads(path.read_text(encoding="utf-8"))
    citations = payload.get("citations") if isinstance(payload, dict) else None
    if not isinstance(citations, dict):
        raise ValueError("Citation ledger must contain a citations object.")
    return citations


def scan_rule_citations(guidelines: Path) -> Dict[str, str]:
    """Map rule id to official_citation by scanning rules.yaml packs."""
    found: Dict[str, str] = {}
    if not guidelines.is_dir():
        return found
    pattern = re.compile(
        r"(?m)^[ ]*- id: (\S+)\n(?:^[ ]{4}\S.*\n)*?[ ]{4}official_citation: (\S+)"
    )
    for path in sorted(guidelines.rglob("rules.yaml")):
        text = path.read_text(encoding="utf-8", errors="replace")
        for rule_id, citation in pattern.findall(text):
            found[rule_id] = citation
    return found


def evaluate(
    ledger: Mapping[str, Mapping[str, Any]],
    observed: Mapping[str, str],
    rule_citations: Mapping[str, str],
) -> Dict[str, Any]:
    stale_rules: List[str] = []
    partial_rules: List[str] = []
    citations: List[Dict[str, Any]] = []
    for rule_id, citation_id in sorted(rule_citations.items()):
        entry = ledger.get(citation_id, {})
        recorded = str(entry.get("content_sha256") or "")
        verified = bool(entry.get("verified", True))
        observed_sha = observed.get(citation_id)
        status = classify(recorded, observed_sha, verified=verified and citation_id in ledger)
        item = {
            "rule": rule_id,
            "citation": citation_id,
            "status": status,
            "recorded": recorded or None,
            "observed": observed_sha,
        }
        citations.append(item)
        if status == "STALE_CITATION":
            stale_rules.append(rule_id)
        elif status == "PARTIAL":
            partial_rules.append(rule_id)
    return {
        "schemaVersion": "1.0",
        "staleRules": stale_rules,
        "partialRules": partial_rules,
        "atlasNote": needs_a_look(len(stale_rules)) if stale_rules else "",
        "citations": citations,
    }


def brake_findings(
    findings: Sequence[Mapping[str, Any]],
    stale_rule_ids: Iterable[str],
) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]]]:
    """Drop failures whose rule id is stale. The project is not failed for those rules."""
    stale = set(stale_rule_ids)
    kept: List[Dict[str, Any]] = []
    skipped: List[Dict[str, Any]] = []
    for finding in findings:
        primary, secondary = finding.get("id"), finding.get("rule")
        if decide("stale-filter", bool(primary), str(primary) in stale, str(secondary or "") in stale):
            skipped.append(dict(finding))
        else:
            kept.append(dict(finding))
    return kept, skipped


def sdk_bump_creates_rules(before: Mapping[str, Any], after: Mapping[str, Any]) -> bool:
    """The SDK clock must not add HIG rules. Returns True when a bump invented rules."""
    return decide("sdk", before.get("sdkVersion") != after.get("sdkVersion"),
                  list(before.get("rules") or []) != list(after.get("rules") or []))
