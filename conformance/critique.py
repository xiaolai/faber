#!/usr/bin/env python3
"""Decoupled cross-family 2-step Analyze-then-Judge UI critique (`conformance/critique.py`).

Opt-in only (invoked via `faber matrix --critique` or `faber audit --rubric --critique`).
Never blocks deterministic static/native gates unless `--require-critique` is supplied,
and NEVER fabricates critique when no decoupled cross-family evaluator CLI is available.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Sequence, Tuple

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
    from conformance.guidelines import PLATFORMS, get_rule_metadata_map, platform_key  # type: ignore[import-not-found]
else:
    from .guidelines import PLATFORMS, get_rule_metadata_map, platform_key

MAX_PANELS_PER_SHEET = 4

# Honor Legion Model Scheduling v3.2 3P waterfall (`anthropic -> openai -> xai -> google`).
WATERFALL_FAMILIES: Tuple[str, ...] = ("anthropic", "openai", "xai", "google")
FAMILY_CLI_CANDIDATES: Dict[str, Tuple[str, ...]] = {
    "anthropic": ("agy",),
    "openai": ("codex",),
    "xai": ("grok",),
    "google": ("agy",),
}
_FAMILY_ALIASES: Dict[str, str] = {
    "google": "google",
    "gemini": "google",
    "neon": "google",
    "helium": "google",
    "carbon": "google",
    "openai": "openai",
    "codex": "openai",
    "gpt": "openai",
    "astra": "openai",
    "o1": "openai",
    "o3": "openai",
    "anthropic": "anthropic",
    "claude": "anthropic",
    "opus": "anthropic",
    "sonnet": "anthropic",
    "haiku": "anthropic",
    "xai": "xai",
    "grok": "xai",
}
_DESIGN_ITEM_RE = re.compile(r"^\s*(?:\d+\.|-|\*)\s+(.+?)\s*$")
_DESIGN_SECTION_RE = re.compile(
    r"^##\s+(?:Do-Not-Generate\s+Denylist|Archetype\s+Interaction\s+Invariants|Verification\s+Contract)\b",
    re.IGNORECASE,
)


def infer_model_family(raw: Optional[str]) -> str:
    """Normalize a provider/model identifier into one of google|openai|anthropic|xai|unknown."""
    if not raw:
        return "unknown"
    text = raw.strip().lower()
    if text in _FAMILY_ALIASES:
        return _FAMILY_ALIASES[text]
    for token in re.split(r"[^a-z0-9]+", text):
        if token in _FAMILY_ALIASES:
            return _FAMILY_ALIASES[token]
    return "unknown"


def select_evaluator_family(author_family: str, requested_evaluator: Optional[str] = None) -> str:
    """Pick a strictly cross-family evaluator following Legion Model Scheduling v3.2."""
    norm_author = infer_model_family(author_family)
    if requested_evaluator is not None:
        norm_eval = infer_model_family(requested_evaluator)
        validate_cross_family(norm_author, norm_eval)
        return norm_eval
    for candidate in WATERFALL_FAMILIES:
        if candidate != norm_author:
            return candidate
    raise ValueError(f"No cross-family evaluator available for author family '{author_family}'.")


def validate_cross_family(author_family: str, evaluator_family: str) -> None:
    """Reject same-family or unverifiable evaluator pairings."""
    norm_author = infer_model_family(author_family)
    norm_eval = infer_model_family(evaluator_family)
    if norm_eval == "unknown":
        raise ValueError(
            f"Evaluator model family '{evaluator_family}' is unknown; specify google, openai, anthropic, or xai."
        )
    if norm_author == "unknown":
        raise ValueError(
            "Author model family is unknown; pass --author-family so cross-family independence can be enforced."
        )
    if norm_author == norm_eval:
        raise ValueError(
            f"Cross-family critique violation: evaluator family '{norm_eval}' must differ from author family '{norm_author}'."
        )


def chunk_som_panels(
    panels: Sequence[Dict[str, Any]],
    *,
    max_panels: int = MAX_PANELS_PER_SHEET,
) -> List[List[Dict[str, Any]]]:
    """Partition annotated SoM panels into compact contact sheets (strict cap: 4 panels/sheet)."""
    if max_panels <= 0 or max_panels > MAX_PANELS_PER_SHEET:
        raise ValueError(f"max_panels must be between 1 and {MAX_PANELS_PER_SHEET} (got {max_panels}).")
    sheets: List[List[Dict[str, Any]]] = []
    for idx in range(0, len(panels), max_panels):
        sheets.append([dict(p) for p in panels[idx : idx + max_panels]])
    return sheets


def _load_design_checklist(repo_root: Optional[Path]) -> List[Dict[str, Any]]:
    if repo_root is None:
        return []
    design_md = (repo_root if repo_root.is_dir() else repo_root.parent) / "DESIGN.md"
    if not design_md.is_file():
        return []
    items: List[Dict[str, Any]] = []
    in_section = False
    try:
        lines = design_md.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return []
    idx = 0
    for line in lines:
        if line.startswith("## "):
            in_section = bool(_DESIGN_SECTION_RE.match(line))
            continue
        if not in_section:
            continue
        m = _DESIGN_ITEM_RE.match(line)
        if m:
            idx += 1
            items.append({
                "ruleId": f"DESIGN-{idx:02d}",
                "source": "DESIGN.md",
                "prompt": m.group(1),
                "binaryCheck": True,
            })
    return items


def load_rubric_criteria(
    platform: str,
    *,
    repo_root: Optional[Path] = None,
) -> List[Dict[str, Any]]:
    """Build binary checklist rubric from `DESIGN.md` and `guidelines/<platform>/rules.yaml` (`rubric` tier)."""
    plat = platform_key(platform)
    criteria = list(_load_design_checklist(repo_root))
    rule_meta = get_rule_metadata_map(plat)
    seen: set[str] = set()
    for key, rule in sorted(rule_meta.items()):
        if not isinstance(rule, dict):
            continue
        rid = str(rule.get("id") or "")
        if key != rid or rid in seen or rule.get("tier") != "rubric":
            continue
        seen.add(rid)
        criteria.append({
            "ruleId": rid,
            "source": f"guidelines/{plat}/rules.yaml",
            "prompt": str(rule.get("description") or rid),
            "officialCitation": rule.get("official_citation"),
            "nativeFix": rule.get("native_fix"),
            "binaryCheck": True,
        })
    return criteria


def build_analyze_packet(
    *,
    panels: Sequence[Dict[str, Any]],
    platform: str,
    author_family: str,
    evaluator_family: str,
    detectors_metrics: Optional[Dict[str, Any]] = None,
    som: bool = True,
) -> Dict[str, Any]:
    """Build Step 1 Analyze packet with <=4 SoM panels per sheet referencing deterministic metrics."""
    validate_cross_family(author_family, evaluator_family)
    sheets = chunk_som_panels(panels, max_panels=MAX_PANELS_PER_SHEET)
    return {
        "schemaVersion": "1.0",
        "step": "analyze",
        "platform": platform_key(platform),
        "authorFamily": infer_model_family(author_family),
        "evaluatorFamily": infer_model_family(evaluator_family),
        "somAnnotated": bool(som),
        "maxPanelsPerSheet": MAX_PANELS_PER_SHEET,
        "sheetCount": len(sheets),
        "totalPanels": sum(len(s) for s in sheets),
        "sheets": [
            {"sheetIndex": idx, "panelCount": len(sheet), "panels": sheet}
            for idx, sheet in enumerate(sheets)
        ],
        "deterministicMetrics": dict(detectors_metrics or {}),
        "instructions": (
            "Describe only observable visual facts per annotated SoM panel (no subjective pass/fail verdicts yet). "
            "Emit JSON {\"observations\": [{\"panelId\": str, \"bounds\": [x,y,w,h], \"fact\": str}]}."
        ),
    }


def _resolve_evaluator_cmd(evaluator_family: str, explicit_cmd: Optional[str] = None) -> Optional[List[str]]:
    raw = explicit_cmd if explicit_cmd is not None else os.environ.get("FABER_CRITIQUE_CMD")
    if raw and raw.strip():
        parts = shlex.split(raw.strip())
        if parts and shutil.which(parts[0]):
            return parts
    return None


def _remediation_for(evaluator_family: str) -> List[str]:
    cli_hint = "/".join(FAMILY_CLI_CANDIDATES.get(evaluator_family, ("agy", "codex", "grok")))
    return [
        f"Configure an external cross-family evaluator ({evaluator_family} via {cli_hint}) via FABER_CRITIQUE_CMD or --evaluator-cmd.",
        "Critique is opt-in and non-blocking unless --require-critique is passed; no critique findings were fabricated.",
    ]


def _normalize_judge_items(raw_items: Sequence[Dict[str, Any]]) -> List[Dict[str, Any]]:
    normalized: List[Dict[str, Any]] = []
    allowed = {"PASS", "FAIL", "NEEDS_FOUNDER_REVIEW"}
    for entry in raw_items:
        if not isinstance(entry, dict):
            continue
        status = str(entry.get("status") or "NEEDS_FOUNDER_REVIEW").upper()
        if status not in allowed:
            status = "NEEDS_FOUNDER_REVIEW"
        normalized.append({
            "ruleId": str(entry.get("ruleId") or "RUBRIC-UNKNOWN"),
            "status": status,
            "panelId": str(entry.get("panelId") or ""),
            "bounds": entry.get("bounds"),
            "citation": str(entry.get("citation") or ""),
            "rationale": str(entry.get("rationale") or ""),
        })
    return normalized


def _invoke_external_evaluator(cmd: Sequence[str], packet: Dict[str, Any], timeout_sec: int = 90) -> Dict[str, Any]:
    proc = subprocess.run(
        list(cmd),
        input=json.dumps(packet),
        capture_output=True,
        text=True,
        timeout=timeout_sec,
        check=False,
    )
    if proc.returncode != 0:
        raise RuntimeError(f"Evaluator exited {proc.returncode}: {proc.stderr.strip()[:240]}")
    payload = json.loads(proc.stdout)
    if not isinstance(payload, dict):
        raise ValueError("Evaluator must emit a JSON object.")
    return payload


def run_critique(
    *,
    platform: str,
    panels: Sequence[Dict[str, Any]] = (),
    author_family: str = "google",
    evaluator_family: Optional[str] = None,
    repo_root: Optional[Path] = None,
    detectors_metrics: Optional[Dict[str, Any]] = None,
    evaluator_cmd: Optional[str] = None,
    evaluator_runner: Optional[Callable[[Dict[str, Any]], Dict[str, Any]]] = None,
    require_critique: bool = False,
    som: bool = True,
) -> Dict[str, Any]:
    """Run decoupled 2-step Analyze-then-Judge critique or return honest `UNMEASURED`."""
    plat = platform_key(platform)
    if plat not in PLATFORMS:
        raise ValueError(f"Unknown critique platform: {plat}")

    norm_author = infer_model_family(author_family)
    chosen_eval = select_evaluator_family(norm_author, evaluator_family)
    analyze_packet = build_analyze_packet(
        panels=panels,
        platform=plat,
        author_family=norm_author,
        evaluator_family=chosen_eval,
        detectors_metrics=detectors_metrics,
        som=som,
    )
    checklist = load_rubric_criteria(plat, repo_root=repo_root)

    if evaluator_runner is None:
        resolved_cmd = _resolve_evaluator_cmd(chosen_eval, explicit_cmd=evaluator_cmd)
        if resolved_cmd is None:
            return {
                "schemaVersion": "1.0",
                "status": "UNMEASURED",
                "platform": plat,
                "authorFamily": norm_author,
                "evaluatorFamily": chosen_eval,
                "requireCritique": require_critique,
                "analyzePacket": analyze_packet,
                "judgePacket": None,
                "rubricChecklist": checklist,
                "items": [],
                "founderSignoffRequired": False,
                "founderSignoffPacket": None,
                "remediation": _remediation_for(chosen_eval),
                "exitCode": 1 if require_critique else 0,
            }
        runner: Callable[[Dict[str, Any]], Dict[str, Any]] = lambda pkt: _invoke_external_evaluator(resolved_cmd, pkt)
    else:
        runner = evaluator_runner

    # Step 1: Analyze (factual inventory)
    analyze_result = runner(analyze_packet)
    observations = list(analyze_result.get("observations") or [])

    # Step 2: Judge (binary rubric scoring over factual inventory)
    judge_packet = {
        "schemaVersion": "1.0",
        "step": "judge",
        "platform": plat,
        "authorFamily": norm_author,
        "evaluatorFamily": chosen_eval,
        "observations": observations,
        "rubricChecklist": checklist,
        "deterministicMetrics": dict(detectors_metrics or {}),
        "instructions": (
            "Score each rubricChecklist item strictly against the factual observations. "
            "Emit JSON {\"items\": [{\"ruleId\": str, \"status\": \"PASS|FAIL|NEEDS_FOUNDER_REVIEW\", "
            "\"panelId\": str, \"bounds\": [x,y,w,h], \"citation\": str, \"rationale\": str}]}."
        ),
    }
    judge_result = runner(judge_packet)
    items = _normalize_judge_items(judge_result.get("items") or [])
    review_items = [i for i in items if i["status"] == "NEEDS_FOUNDER_REVIEW"]
    fail_items = [i for i in items if i["status"] == "FAIL"]
    founder_required = bool(review_items)
    founder_packet = (
        {
            "platform": plat,
            "authorFamily": norm_author,
            "evaluatorFamily": chosen_eval,
            "items": review_items,
            "failCount": len(fail_items),
        }
        if founder_required
        else None
    )

    return {
        "schemaVersion": "1.0",
        "status": "MEASURED",
        "platform": plat,
        "authorFamily": norm_author,
        "evaluatorFamily": chosen_eval,
        "requireCritique": require_critique,
        "analyzePacket": analyze_packet,
        "judgePacket": judge_packet,
        "rubricChecklist": checklist,
        "items": items,
        "founderSignoffRequired": founder_required,
        "founderSignoffPacket": founder_packet,
        "remediation": [],
        "exitCode": 1 if (require_critique and fail_items) else 0,
    }


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber decoupled cross-family Analyze-then-Judge critique.")
    parser.add_argument("--platform", type=platform_key, choices=PLATFORMS, required=True)
    parser.add_argument("--repo", type=Path, default=None, help="Repository root containing DESIGN.md")
    parser.add_argument("--panels-json", type=Path, default=None, help="JSON file containing SoM panels array or object")
    parser.add_argument("--author-family", type=str, default="google", help="Author model family (google|openai|anthropic|xai)")
    parser.add_argument("--evaluator-family", type=str, default=None, help="Explicit cross-family evaluator family")
    parser.add_argument("--evaluator-cmd", type=str, default=None, help="External evaluator command accepting JSON stdin")
    parser.add_argument("--require-critique", action="store_true", help="Exit 1 if UNMEASURED or any FAIL item")
    parser.add_argument("--json", action="store_true", help="Emit JSON output")
    args = parser.parse_args(argv)

    panels: List[Dict[str, Any]] = []
    detectors_metrics: Dict[str, Any] = {}
    if args.panels_json is not None and args.panels_json.is_file():
        raw = json.loads(args.panels_json.read_text(encoding="utf-8"))
        if isinstance(raw, list):
            panels = [p for p in raw if isinstance(p, dict)]
        elif isinstance(raw, dict):
            raw_panels = raw.get("panels") or raw.get("cells") or raw.get("screens") or []
            if isinstance(raw_panels, list):
                panels = [p for p in raw_panels if isinstance(p, dict)]
            if isinstance(raw.get("metrics"), dict):
                detectors_metrics = raw["metrics"]

    try:
        result = run_critique(
            platform=args.platform,
            panels=panels,
            author_family=args.author_family,
            evaluator_family=args.evaluator_family,
            repo_root=args.repo,
            detectors_metrics=detectors_metrics,
            evaluator_cmd=args.evaluator_cmd,
            require_critique=args.require_critique,
        )
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    if args.json:
        print(json.dumps(result, indent=2))
    else:
        print(
            f"CRITIQUE {result['status']} ({result['authorFamily']} -> {result['evaluatorFamily']}): "
            f"items={len(result['items'])} founderSignoffRequired={result['founderSignoffRequired']}"
        )
        for rem in result.get("remediation") or []:
            print(f"  hint: {rem}")
    return int(result["exitCode"])


if __name__ == "__main__":
    raise SystemExit(main())
