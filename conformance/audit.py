#!/usr/bin/env python3
"""Unified Executable HIG Audit Engine (`conformance/audit.py`).

Unifies static AST/structural checks (`conformance/gate.py` + analyzers),
live runtime `inspect` / `EvidenceBundle` grading (`conformance/grader.py` + `tier2.py`),
and optional advisory rubric rows into one deterministic JSON receipt matching
`Sources/FaberConformance/UnifiedAuditBridge.swift` 1:1.

Exit codes (RFC Section 1.5.1 & 2.4):
- 0: PASS (or advisory/inferred-only findings)
- 1: FAIL (one or more measured error/strict findings)
- 2: Usage / invalid arguments
- 3: EXIT_INFRA (unsettled frame, missing file, or infra error)
"""

from __future__ import annotations

import argparse
from collections import Counter
import json
import re
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Set, Tuple

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
    from conformance.analyzers import (  # type: ignore[import-not-found]
        analyze_arkts,
        analyze_css,
        analyze_csharp,
        analyze_kotlin,
        analyze_rust,
        analyze_swift,
        analyze_ts_html,
        analyze_xaml,
    )
    from conformance.gate import (  # type: ignore[import-not-found]
        _check_repo_level_guards,
        _collect_source_files,
        _get_git_changed_files,
        _is_allowlisted,
        _load_allowlist,
        _normalize_finding_path,
    )
    from conformance.grader import (  # type: ignore[import-not-found]
        EXIT_FAIL,
        EXIT_INFRA,
        EXIT_PASS,
        EXIT_USAGE,
        Verdict,
        clean_frame_path,
        grade_bundle,
        grade_inspect_payload,
    )
    from conformance.analyzers.common import (  # type: ignore[import-not-found]
        is_token_definition_file,
        load_faber_yaml_config,
    )
    from conformance.analyzers.rust_ast import analyze_gtk_css
    from conformance.analyzers.swift_ast import is_swift_file_for_platform
    from conformance.rubric import build_rubric, MAX_SCREENS
    from conformance.guidelines import PLATFORMS, get_rule_metadata_map, platform_key  # type: ignore[import-not-found]
    from conformance.rules import ALL_RULES, Finding  # type: ignore[import-not-found]
else:
    from .analyzers import (
        analyze_arkts,
        analyze_css,
        analyze_csharp,
        analyze_kotlin,
        analyze_rust,
        analyze_swift,
        analyze_ts_html,
        analyze_xaml,
    )
    from .gate import (
        _check_repo_level_guards,
        _collect_source_files,
        _get_git_changed_files,
        _is_allowlisted,
        _load_allowlist,
        _normalize_finding_path,
    )
    from .grader import (
        EXIT_FAIL,
        EXIT_INFRA,
        EXIT_PASS,
        EXIT_USAGE,
        Verdict,
        clean_frame_path,
        grade_bundle,
        grade_inspect_payload,
    )
    from .analyzers.common import is_token_definition_file, load_faber_yaml_config
    from .analyzers.rust_ast import analyze_gtk_css
    from .analyzers.swift_ast import is_swift_file_for_platform
    from .rubric import build_rubric, MAX_SCREENS
    from .guidelines import PLATFORMS, get_rule_metadata_map, platform_key
    from .rules import ALL_RULES, Finding

PLATFORM_EXTENSIONS: Dict[str, Set[str]] = {
    "web": {".html", ".htm", ".css", ".ts", ".tsx", ".jsx"},
    "macos": {".swift"},
    "ios": {".swift"},
    "android": {".kt"},
    "windows": {".xaml", ".cs"},
    "linux": {".rs", ".css"},
    "harmony": {".ets"},
}

EXTENSION_ANALYZERS = {
    ".swift": analyze_swift,
    ".css": analyze_css,
    ".ts": analyze_ts_html,
    ".tsx": analyze_ts_html,
    ".jsx": analyze_ts_html,
    ".html": analyze_ts_html,
    ".htm": analyze_ts_html,
    ".kt": analyze_kotlin,
    ".ets": analyze_arkts,
    ".xaml": analyze_xaml,
    ".cs": analyze_csharp,
    ".rs": analyze_rust,
}

INLINE_ALLOW_COMMENT_RE = re.compile(
    r"(?://|#|/\*|<!--)\s*faber-allow:\s*([A-Za-z0-9_.-]+)(?:\s+(.*?))?(?:\*/|-->|$)"
)


def _scan_inline_allows(file_path: Path, root: Path) -> List[Dict[str, Any]]:
    records: List[Dict[str, Any]] = []
    try:
        lines = file_path.read_text(encoding="utf-8").splitlines()
    except OSError:
        return records
    rel = _normalize_finding_path(str(file_path), root)
    for idx, line in enumerate(lines, start=1):
        m = INLINE_ALLOW_COMMENT_RE.search(line)
        if m:
            records.append(
                {
                    "ruleId": m.group(1).strip(),
                    "reason": (m.group(2) or "explicit faber-allow").strip(),
                    "source": "static",
                    "path": rel,
                    "line": idx,
                }
            )
    return records


def _lower_level(detector: str, metadata: Dict[str, Any], key: str) -> str:
    """Neither the detector nor a pinned policy can promote the other's evidence."""
    levels = ("info", "warning", "error") if key == "severity" else ("advisory", "inferred", "measured")
    configured = metadata.get(key, detector)
    return next(level for level in levels if level in (detector, configured))


def _enrich_static_finding(
    finding: Finding,
    root: Path,
    rule_meta: Dict[str, Dict[str, Any]],
) -> Dict[str, Any]:
    meta = rule_meta.get(finding.rule_id, {})
    spec = ALL_RULES.get(finding.rule_id)
    legacy_alias = finding.legacy_alias or (spec.legacy_alias if spec else None)
    if not legacy_alias and meta.get("legacy_aliases"):
        legacy_alias = str(meta["legacy_aliases"][0])
    return {
        "ruleId": meta.get("id", finding.rule_id),
        "legacyAlias": legacy_alias,
        "source": "static",
        "tier": "static",
        "severity": _lower_level(finding.severity, meta, "severity"),
        "confidence": _lower_level(finding.confidence, meta, "confidence"),
        "message": finding.message,
        "path": _normalize_finding_path(finding.path, root) if finding.path else "",
        "line": int(finding.line or 0),
        "snippet": finding.snippet,
        "elementId": "",
        "officialCitation": meta.get("official_citation"),
        "nativeFix": meta.get("native_fix"),
    }


def _enrich_live_finding(
    raw: Dict[str, Any],
    rule_meta: Dict[str, Dict[str, Any]],
) -> Dict[str, Any]:
    code = str(raw.get("code") or raw.get("ruleId") or "UNKNOWN")
    meta = rule_meta.get(code, {})
    spec = ALL_RULES.get(code)
    legacy_alias = raw.get("legacy_alias") or (spec.legacy_alias if spec else None)
    if not legacy_alias and meta.get("legacy_aliases"):
        legacy_alias = str(meta["legacy_aliases"][0])
    raw_sev = str(raw.get("severity") or "error").lower()
    severity = "error" if raw_sev in ("fail", "error") else ("warning" if raw_sev in ("warn", "warning", "review_required") else "info")
    return {
        "ruleId": meta.get("id", code),
        "legacyAlias": legacy_alias,
        "source": "live",
        "tier": "runtime",
        "severity": _lower_level(severity, meta, "severity"),
        "confidence": _lower_level(raw.get("confidence") or "measured", meta, "confidence"),
        "message": str(raw.get("message") or ""),
        "path": "",
        "line": 0,
        "snippet": str(raw.get("element_id") or raw.get("cell_id") or ""),
        "cellId": str(raw.get("cell_id") or ""),
        "metrics": raw.get("metrics") or {},
        "elementId": str(raw.get("element_id") or ""),
        "officialCitation": meta.get("official_citation"),
        "nativeFix": meta.get("native_fix"),
    }


def _canonical_metrics(value: Any) -> Any:
    # Swift re-encodes integral JSON doubles as integers. Preserve fractional
    # differences, which can represent a regression in the same control.
    if isinstance(value, float) and value.is_integer():
        return int(value)
    if isinstance(value, dict):
        return {k: _canonical_metrics(v) for k, v in value.items()}
    if isinstance(value, list):
        return [_canonical_metrics(v) for v in value]
    return value


def _unified_fingerprint(item: Dict[str, Any]) -> Tuple[str, ...]:
    # One occurrence cannot buy a waiver for another screen or a more severe finding.
    return (
        str(item.get("ruleId") or item.get("rule_id") or item.get("code") or ""),
        str(item.get("source") or ("live" if item.get("element_id") or item.get("elementId") else "static")),
        str(item.get("path") or item.get("elementId") or item.get("element_id") or ""),
        str(item.get("cellId") or item.get("cell_id") or ""),
        str(item.get("snippet") or item.get("message") or ""),
        str(item.get("severity", "error")),
        # Match the actual measured violation, even if a control kept the same ref.
        json.dumps(_canonical_metrics(item.get("metrics") or {}), sort_keys=True, separators=(",", ":")),
    )


def _load_unified_baseline(baseline_path: Path, platform: str) -> Counter[Tuple[str, ...]]:
    data = json.loads(baseline_path.read_text(encoding="utf-8"))
    if isinstance(data, dict):
        if data.get("mode") == "multi-platform" and isinstance(data.get("results"), list):
            matched = next(
                (
                    entry
                    for entry in data["results"]
                    if isinstance(entry, dict)
                    and entry.get("platform")
                    and platform_key(str(entry["platform"])) == platform
                ),
                None,
            )
            entries: List[Any] = list((matched.get("findings") or []) if isinstance(matched, dict) else [])
            # Preserve baseline round-trips when multi-platform output deduplicated shared Apple findings.
            if isinstance(matched, dict) and matched.get("deduplicatedAgainst"):
                against_plat = platform_key(str(matched["deduplicatedAgainst"]))
                against_entry = next(
                    (
                        entry
                        for entry in data["results"]
                        if isinstance(entry, dict)
                        and entry.get("platform")
                        and platform_key(str(entry["platform"])) == against_plat
                    ),
                    None,
                )
                if isinstance(against_entry, dict):
                    src_prefix = f"{against_plat}."
                    dst_prefix = f"{platform}."
                    for item in against_entry.get("findings") or []:
                        if not isinstance(item, dict):
                            continue
                        remapped = dict(item)
                        rid = str(remapped.get("ruleId") or "")
                        if rid.startswith(src_prefix):
                            remapped["ruleId"] = dst_prefix + rid[len(src_prefix):]
                        entries.append(remapped)
            data = entries
        else:
            if data.get("platform") and platform_key(data["platform"]) != platform:
                return Counter()
            data = data.get("findings") or data.get("entries") or []
    if not isinstance(data, list):
        raise ValueError(f"Invalid baseline JSON structure in {baseline_path}")
    return Counter(_unified_fingerprint(item) for item in data
                   if isinstance(item, dict) and item.get("confidence", "measured") == "measured")


def run_unified_audit(
    *,
    target_path: Optional[Path] = None,
    inspect_payload: Optional[Dict[str, Any]] = None,
    bundle_dir: Optional[Path] = None,
    image_path: Optional[Path] = None,
    platform: str = "web",
    static: Optional[bool] = None,
    live: bool = False,
    rubric: bool = False,
    strict: bool = True,
    include_inferred: bool = False,
    changed_only: bool = False,
    git_ref: str = "HEAD",
    baseline_path: Optional[Path] = None,
    allowlist_path: Optional[Path] = None,
    advisory_findings: Optional[Sequence[Dict[str, Any]]] = None,
    project_rules: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """Run unified static + live + advisory HIG audit and return a structured receipt."""
    if static is None:
        static = not rubric
    platform = platform_key(platform)
    if platform not in PLATFORMS:
        raise ValueError(f"Unknown audit platform: {platform}")
    # The Swift resolver binds this policy to the project's exact release and
    # target era. Filter before applying any allowlist or baseline budget.
    rule_meta = project_rules["metadata"] if project_rules is not None else get_rule_metadata_map(platform)
    excluded = set(project_rules["excluded"]) if project_rules is not None else set()
    if project_rules is not None:
        # A historical pack cannot explicitly exclude rules that did not yet
        # exist. Canonical guideline IDs and their legacy aliases require pack
        # membership. Core checks without a guideline ID (e.g. provenance,
        # token and evidence guards) remain independent of the project era.
        for spec in ALL_RULES.values():
            canonical = spec.canonical_id
            if canonical and (canonical not in rule_meta or canonical in excluded):
                excluded.add(spec.rule_id)
                if spec.legacy_alias:
                    excluded.add(spec.legacy_alias)
    findings: List[Dict[str, Any]] = []
    suppressed: List[Dict[str, Any]] = []
    files_scanned = 0
    elements_inspected = 0
    contrast_report: Optional[Dict[str, Any]] = None
    reason: Optional[str] = None

    # 1. Static pass
    if static and target_path is not None:
        resolved = target_path.resolve()
        if not resolved.exists():
            return {
                "schemaVersion": "1.0",
                "verdict": Verdict.INFRA_ERROR.value,
                "exitCode": EXIT_INFRA,
                "platform": platform,
                "strict": strict,
                "modes": {"static": static, "live": live, "rubric": rubric},
                "summary": {
                    "totalFindings": 0,
                    "measuredCount": 0,
                    "inferredCount": 0,
                    "advisoryCount": 0,
                    "suppressedCount": 0,
                    "filesScanned": 0,
                    "elementsInspected": 0,
                },
                "contrast": None,
                "findings": [],
                "suppressed": [],
                "baseline": None,
                "reason": f"TARGET_NOT_FOUND:{resolved}",
            }

        root = resolved if resolved.is_dir() else resolved.parent
        allowlist = _load_allowlist(root, allowlist_path)
        changed_paths: Optional[Set[Path]] = None
        if changed_only:
            changed_paths = _get_git_changed_files(root, git_ref=git_ref)

        allowed_exts = PLATFORM_EXTENSIONS.get(platform)
        raw_static: List[Finding] = []
        if platform in ("windows", "macos", "linux"):
            raw_static.extend(_check_repo_level_guards(resolved, changed_paths=changed_paths))

        files = _collect_source_files(resolved, changed_paths=changed_paths)
        if allowed_exts is not None:
            files = [f for f in files if f.suffix.lower() in allowed_exts]

        faber_cfg = load_faber_yaml_config(root)
        extra_token_files = faber_cfg["token_files"]
        inline = {}
        files_scanned = 0
        for fpath in files:
            src = fpath.read_text(encoding="utf-8")
            ext = fpath.suffix.lower()
            if ext == ".swift" and not is_swift_file_for_platform(fpath, src, platform, root=root):
                continue
            files_scanned += 1
            for item in _scan_inline_allows(fpath, root):
                if item["ruleId"] not in excluded:
                    inline[(item["path"], item["line"], item["ruleId"])] = item
                    suppressed.append(item)
            if ext == ".swift":
                file_findings = analyze_swift(fpath, src, platform=platform)
            elif platform == "linux" and ext == ".css":
                file_findings = analyze_gtk_css(fpath, src)
            else:
                file_findings = EXTENSION_ANALYZERS[ext](fpath, src)
            if extra_token_files and is_token_definition_file(fpath, src, extra_token_files):
                file_findings = [f for f in file_findings if f.rule_id != "TOK-002"]
            raw_static.extend(file_findings)

        for sf in raw_static:
            if sf.rule_id in excluded or sf.legacy_alias in excluded:
                continue
            enriched = _enrich_static_finding(sf, root, rule_meta)
            ids = (sf.rule_id, sf.legacy_alias, enriched["ruleId"])
            if sf.tier != "tier0" and any(
                (enriched["path"], line, key) in inline for key in ids for line in (sf.line, sf.line - 1)
            ):
                continue
            if sf.tier != "tier0" and (_is_allowlisted(sf, allowlist) or any(
                entry["rule"] == enriched["ruleId"] and (entry.get("path") or "") in sf.path
                for entry in allowlist
            )):
                suppressed.append(
                    {
                        "ruleId": sf.rule_id,
                        "reason": "faber.allowlist.json",
                        "source": "static",
                        "path": _normalize_finding_path(sf.path, root),
                        "line": int(sf.line or 0),
                    }
                )
                continue
            findings.append(enriched)

    # 2. Live pass
    if live:
        live_report: Optional[Dict[str, Any]] = None
        if inspect_payload is not None:
            live_report = grade_inspect_payload(
                inspect_payload,
                image_path=image_path,
                platform_override=platform,
            )
            # Optional inline faberAllow entries inside inspect payload
            raw_allows = inspect_payload.get("faberAllow") or []
            allow_map: Dict[str, str] = {}
            for entry in raw_allows:
                if isinstance(entry, dict) and entry.get("rule"):
                    allow_map[str(entry["rule"])] = str(entry.get("reason") or "explicit faber-allow")
        elif bundle_dir is not None:
            live_report = grade_bundle(bundle_dir, platform_override=platform)
            allow_map = {}
        else:
            live_report = {
                "verdict": Verdict.SKIPPED.value,
                "reason": "NO_LIVE_OBSERVATION",
                "exitCodeHint": EXIT_INFRA,
                "contrast": {
                    "contrastStatus": "UNMEASURED",
                    "checkedColorPairs": 0,
                    "minTextRatio": None,
                    "minUIRatio": None,
                },
                "summary": {"elementsInspected": 0},
                "findings": [],
            }
            allow_map = {}

        contrast_report = live_report.get("contrast")
        elements_inspected = int((live_report.get("summary") or {}).get("elementsInspected") or 0)

        observed = (inspect_payload or {}).get("platform") or live_report.get("platform")
        if observed and observed != "unknown" and platform_key(observed) != platform:
            live_report = {"verdict": Verdict.INFRA_ERROR.value, "reason": "PLATFORM_MISMATCH"}
            contrast_report = None
        if (live_report.get("exitCodeHint") == EXIT_INFRA or
                live_report.get("verdict") in (Verdict.INFRA_ERROR.value, Verdict.SKIPPED.value)):
            reason = str(live_report.get("reason") or "INFRA_ERROR")
            return {
                "schemaVersion": "1.0",
                "verdict": live_report.get("verdict", Verdict.SKIPPED.value),
                "exitCode": EXIT_INFRA,
                "platform": platform,
                "strict": strict,
                "modes": {"static": static, "live": live, "rubric": rubric},
                "summary": {
                    "totalFindings": len(findings),
                    "measuredCount": sum(1 for f in findings if f["confidence"] == "measured"),
                    "inferredCount": 0,
                    "advisoryCount": 0,
                    "suppressedCount": len(suppressed),
                    "filesScanned": files_scanned,
                    "elementsInspected": elements_inspected,
                },
                "contrast": contrast_report,
                "findings": findings,
                "suppressed": suppressed,
                "baseline": None,
                "reason": reason,
            }

        contrast_failed = False
        for lf in live_report.get("findings", []):
            enriched = _enrich_live_finding(lf, rule_meta)
            rid = enriched["ruleId"]
            alias = enriched.get("legacyAlias")
            if rid in excluded or alias in excluded or lf.get("code") in excluded:
                continue
            if str(lf.get("code")).startswith("contrast.") and enriched["confidence"] == "measured":
                contrast_failed = True
            allow_reason = allow_map.get(rid) or allow_map.get(lf.get("code")) or allow_map.get(alias)
            if allow_reason:
                suppressed.append(
                    {
                        "ruleId": rid,
                        "reason": allow_reason,
                        "source": "live",
                        "path": enriched.get("elementId") or "",
                        "line": 0,
                    }
                )
                continue
            findings.append(enriched)

        if project_rules is not None and contrast_report:
            contrast_codes = ("contrast.wcag-aa.text", "contrast.wcag-aa.ui", "contrast.apca.text", "contrast.apca.ui")
            if not any(code in rule_meta and code not in excluded and
                       rule_meta[code].get("confidence") == "measured" for code in contrast_codes):
                contrast_report = {"contrastStatus": "UNMEASURED", "checkedColorPairs": 0,
                                   "minTextRatio": None, "minUIRatio": None}
            elif contrast_report["checkedColorPairs"]:
                contrast_report["contrastStatus"] = "FAIL" if contrast_failed else "PASS"

    # 3. Optional advisory rubric findings (never exit 1)
    shelf = None
    if rubric:
        shelf, prompts = build_rubric(
            platform, rule_meta, excluded, inspect=inspect_payload, image=image_path,
            bundle=bundle_dir or target_path, pinned=project_rules is not None,
        )
        for af in [*prompts, *(advisory_findings or [])[:MAX_SCREENS]]:
            if af.get("ruleId") in excluded:
                continue
            findings.append(
                {
                    "ruleId": str(af.get("ruleId") or "advisory.taste"),
                    "legacyAlias": af.get("legacyAlias"),
                    "source": "rubric",
                    "tier": "rubric",
                    "severity": "info",
                    "confidence": "advisory",
                    "message": str(af.get("message") or ""),
                    "path": str(af.get("path") or ""),
                    "line": int(af.get("line") or 0),
                    "snippet": str(af.get("snippet") or ""),
                    "elementId": str(af.get("elementId") or ""),
                    "officialCitation": af.get("officialCitation"),
                    "nativeFix": af.get("nativeFix"),
                }
            )

    # 4. Hide `inferred` findings unless --include-inferred
    if not include_inferred:
        findings = [f for f in findings if f.get("confidence") != "inferred"]

    # 5. Apply optional --baseline ratchet
    baseline_meta: Optional[Dict[str, Any]] = None
    if baseline_path is not None and (static or live):
        try:
            budget = _load_unified_baseline(baseline_path, platform)
        except (OSError, ValueError):
            reason = "INVALID_BASELINE"
            budget = Counter()
        ratcheted: List[Dict[str, Any]] = []
        suppressed_count = 0
        for item in findings:
            fp = _unified_fingerprint(item)
            if item["confidence"] == "measured" and budget[fp] > 0:
                budget[fp] -= 1
                suppressed_count += 1
                continue
            ratcheted.append(item)
        findings = ratcheted
        baseline_meta = {
            "path": str(baseline_path),
            "suppressedCount": suppressed_count,
            "newFindingsCount": len(findings),
            "resolvedCount": sum(budget.values()),
        }

    measured_count = sum(1 for f in findings if f["confidence"] == "measured")
    inferred_count = sum(1 for f in findings if f["confidence"] == "inferred")
    advisory_count = sum(1 for f in findings if f["confidence"] == "advisory")

    blocking = [
        f
        for f in findings
        if f["confidence"] == "measured" and (f["severity"] == "error" or (strict and f["severity"] == "warning"))
    ]
    verdict = Verdict.FAIL if blocking else Verdict.PASS
    exit_code = EXIT_FAIL if blocking else EXIT_PASS
    if reason == "INVALID_BASELINE":
        verdict, exit_code = Verdict.INFRA_ERROR, EXIT_INFRA

    return {
        "schemaVersion": "1.0",
        "verdict": verdict.value,
        "exitCode": exit_code,
        "platform": platform,
        "strict": strict,
        "modes": {"static": static, "live": live, "rubric": rubric},
        "summary": {
            "totalFindings": len(findings),
            "measuredCount": measured_count,
            "inferredCount": inferred_count,
            "advisoryCount": advisory_count,
            "suppressedCount": len(suppressed),
            "filesScanned": files_scanned,
            "elementsInspected": elements_inspected,
        },
        "contrast": contrast_report,
        "findings": findings,
        "suppressed": suppressed,
        "baseline": baseline_meta,
        **({"rubric": shelf} if shelf is not None else {}),
        "reason": reason,
    }


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        prog="faber-audit",
        description="Faber Unified Executable HIG Audit (static + live + rubric).",
    )
    parser.add_argument("--target", type=Path, default=None, help="Source directory or file for static audit")
    parser.add_argument(
        "--geometry-json",
        "--inspect-json",
        dest="geometry_json",
        type=Path,
        default=None,
        help="Live `faber inspect` or geometry JSON file",
    )
    parser.add_argument("--bundle", type=Path, default=None, help="EvidenceBundle directory for live audit")
    parser.add_argument("--image", type=Path, default=None, help="Captured frame PNG for --geometry-json")
    parser.add_argument("--platform", type=platform_key, choices=PLATFORMS, default="web", help="Target platform (default: web)")
    parser.add_argument("--static", action="store_true", help="Enable static AST/structural checks")
    parser.add_argument("--live", action="store_true", help="Enable live geometry/contrast/tier2 checks")
    parser.add_argument("--rubric", action="store_true", help="Enable Tier 3 advisory rubric checks (exit 0)")
    parser.add_argument("--strict", action="store_true", help="Treat measured warnings as failures")
    parser.add_argument("--include-inferred", action="store_true", help="Include inferred findings (exit 0)")
    parser.add_argument("--changed-only", action="store_true", help="Scan only git-changed files")
    parser.add_argument("--git-ref", type=str, default="HEAD", help="Git ref for --changed-only")
    parser.add_argument("--baseline", type=Path, default=None, help="Baseline ratchet JSON file")
    parser.add_argument("--allowlist", type=Path, default=None, help="Optional faber.allowlist.json")
    parser.add_argument("--project-rules", type=Path, help=argparse.SUPPRESS)
    parser.add_argument("--json", action="store_true", help="Emit machine-readable JSON")
    args = parser.parse_args(argv)

    implicit = not (args.static or args.live or args.rubric)
    run_static = args.static or (implicit and args.target is not None)
    run_live = args.live or (implicit and (args.geometry_json is not None or args.bundle is not None))

    if not run_static and not run_live and not args.rubric:
        parser.error("Provide --target and/or --geometry-json / --bundle")
        return EXIT_USAGE

    inspect_payload = None
    if args.geometry_json is not None:
        try:
            inspect_payload = json.loads(args.geometry_json.read_text(encoding="utf-8"))
            if not isinstance(inspect_payload, dict):
                raise ValueError("Expected an observation object")
            if args.image is None:
                args.image = clean_frame_path(inspect_payload, args.geometry_json.parent)
        except (OSError, ValueError, RuntimeError):
            inspect_payload = {"status": "INFRA_ERROR", "reason": "INVALID_INSPECT_EVIDENCE"}

    receipt = run_unified_audit(
        target_path=args.target,
        inspect_payload=inspect_payload,
        bundle_dir=args.bundle,
        image_path=args.image,
        platform=args.platform,
        static=run_static,
        live=run_live,
        rubric=args.rubric,
        strict=args.strict,
        include_inferred=args.include_inferred,
        changed_only=args.changed_only,
        git_ref=args.git_ref,
        baseline_path=args.baseline,
        allowlist_path=args.allowlist,
        project_rules=json.loads(args.project_rules.read_text(encoding="utf-8")) if args.project_rules else None,
    )

    if args.json:
        print(json.dumps(receipt, indent=2))
    else:
        print(
            f"[{receipt['verdict']}] platform={receipt['platform']} "
            f"findings={receipt['summary']['totalFindings']} "
            f"suppressed={receipt['summary']['suppressedCount']}"
        )
        for f in receipt["findings"]:
            loc = f"{f['path']}:{f['line']}" if f.get("line") else (f.get("elementId") or f.get("path") or "-")
            print(f"  {f['ruleId']} ({f['confidence']}/{f['severity']}) {loc}: {f['message']}")
        if receipt.get("reason"):
            print(receipt["reason"])
        if receipt.get("rubric", {}).get("reason"):
            print(receipt["rubric"]["reason"])
            for criterion in receipt["rubric"]["criteria"]:
                print(f"  {criterion['ruleId']} (advisory) {criterion['prompt']}")

    return int(receipt["exitCode"])


if __name__ == "__main__":
    raise SystemExit(main())
