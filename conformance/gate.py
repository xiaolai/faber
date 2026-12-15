#!/usr/bin/env python3
"""Faber Layer 3 Fail-Closed Conformance Gate (`conformance/gate.py --strict`).

3-Tier runner:
- Tier 0: Schema validation (`faber.ui.json`) & hash-locked `Generated/DS.*` provenance (`faber.lock.json`)
- Tier 1: Deterministic AST/structural scar lint across Swift, TypeScript/HTML/CSS, Kotlin, ArkTS, XAML, Rust + repo guards
- Tier 2: Visual / a11y / runtime state-matrix evidence gate hook
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Set, Tuple

# Support direct script invocation (`python3 conformance/gate.py ...`) and package import
if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
    from conformance.analyzers import (  # type: ignore[import-not-found]
        analyze_arkts,
        analyze_csharp,
        analyze_css,
        analyze_kotlin,
        analyze_rust,
        analyze_swift,
        analyze_ts_html,
        analyze_xaml,
    )
    from conformance.provenance import verify_provenance  # type: ignore[import-not-found]
    from conformance.rules import ALL_RULES, Finding, make_finding  # type: ignore[import-not-found]
    from conformance.tier2 import evaluate_tier2  # type: ignore[import-not-found]
else:
    from .analyzers import (
        analyze_arkts,
        analyze_csharp,
        analyze_css,
        analyze_kotlin,
        analyze_rust,
        analyze_swift,
        analyze_ts_html,
        analyze_xaml,
    )
    from .provenance import verify_provenance
    from .rules import ALL_RULES, Finding, make_finding
    from .tier2 import evaluate_tier2

IGNORED_DIRS = frozenset({
    ".git",
    ".build",
    ".wt",
    ".factory",
    "node_modules",
    "target",
    "__pycache__",
    ".pytest_cache",
    "dist",
    "build",
})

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


def _load_allowlist(root: Path, allowlist_path: Optional[Path] = None) -> List[Dict[str, str]]:
    candidate = allowlist_path or (root / "faber.allowlist.json")
    if not candidate.is_file():
        return []
    try:
        data = json.loads(candidate.read_text(encoding="utf-8"))
        entries = data.get("allow", []) if isinstance(data, dict) else []
        return [e for e in entries if isinstance(e, dict) and e.get("rule") and e.get("justification")]
    except Exception:
        return []


def _is_allowlisted(finding: Finding, allowlist: Sequence[Dict[str, str]]) -> bool:
    for entry in allowlist:
        if entry.get("rule") != finding.rule_id:
            continue
        pat = entry.get("path", "")
        if not pat or pat in finding.path:
            return True
    return False


def _check_repo_level_guards(root: Path) -> List[Finding]:
    """SDK-004: Reject Tauri/Electron manifests or deps in native desktop targets."""
    findings: List[Finding] = []
    if not root.is_dir():
        return findings

    for p in sorted(root.rglob("*")):
        rel_parts = p.relative_to(root).parts
        if any(part in IGNORED_DIRS for part in rel_parts):
            continue
        if p.name == "tauri.conf.json":
            findings.append(
                make_finding(
                    "SDK-004",
                    "Tauri manifest 'tauri.conf.json' forbidden in pure native desktop target (Decision #197).",
                    path=str(p),
                    snippet=p.name,
                )
            )
        elif p.name == "package.json":
            try:
                pkg = json.loads(p.read_text(encoding="utf-8"))
                all_deps = {}
                for sec in ("dependencies", "devDependencies"):
                    if isinstance(pkg.get(sec), dict):
                        all_deps.update(pkg[sec])
                for forbidden in ("electron", "@tauri-apps/api", "@tauri-apps/cli"):
                    if forbidden in all_deps:
                        findings.append(
                            make_finding(
                                "SDK-004",
                                f"Forbidden non-native desktop wrapper dependency '{forbidden}' in package.json.",
                                path=str(p),
                                snippet=forbidden,
                            )
                        )
            except Exception:
                pass
        elif p.name == "Cargo.toml":
            try:
                cargo_text = p.read_text(encoding="utf-8")
                for forbidden in ("tauri", "tauri-build", "wry"):
                    if any(
                        line.strip().startswith(f"{forbidden} ") or line.strip().startswith(f"{forbidden}=")
                        for line in cargo_text.splitlines()
                    ):
                        findings.append(
                            make_finding(
                                "SDK-004",
                                f"Forbidden Tauri/WebView-shell Rust crate '{forbidden}' in Cargo.toml (Decision #197: pure GTK4/Libadwaita only).",
                                path=str(p),
                                snippet=forbidden,
                            )
                        )
            except Exception:
                pass
        elif p.suffix.lower() == ".csproj":
            try:
                csproj_text = p.read_text(encoding="utf-8")
                for legacy_tag in ("<UseWPF>true</UseWPF>", "<UseWindowsForms>true</UseWindowsForms>"):
                    if legacy_tag in csproj_text:
                        findings.append(
                            make_finding(
                                "SDK-004",
                                f"Forbidden legacy Windows UI framework '{legacy_tag}' in {p.name}; use pure WinUI 3 (<UseWinUI>true</UseWinUI>).",
                                path=str(p),
                                snippet=legacy_tag,
                            )
                        )
            except Exception:
                pass
    return findings


def _collect_source_files(target: Path) -> List[Path]:
    if target.is_file():
        return [target] if target.suffix.lower() in EXTENSION_ANALYZERS else []
    files: List[Path] = []
    for p in sorted(target.rglob("*")):
        if not p.is_file():
            continue
        rel_parts = p.relative_to(target).parts
        if any(part in IGNORED_DIRS for part in rel_parts):
            continue
        if p.suffix.lower() in EXTENSION_ANALYZERS:
            files.append(p)
    return files


def run_gate(
    target: Path,
    *,
    strict: bool = True,
    require_tier2: bool = False,
    allowlist_path: Optional[Path] = None,
) -> Dict[str, Any]:
    """Execute the 3-tier fail-closed conformance gate and return a structured receipt."""
    target = target.resolve()
    if not target.exists():
        missing = make_finding("PROV-002", f"Target path does not exist: {target}", path=str(target))
        return {
            "verdict": "FAIL",
            "strict": strict,
            "target": str(target),
            "files_scanned": 0,
            "tiers": {"tier0": "FAIL", "tier1": "SKIPPED", "tier2": "SKIPPED"},
            "provenance": {},
            "tier2_meta": {},
            "rules_total": len(ALL_RULES),
            "findings": [missing.to_dict()],
        }

    root = target if target.is_dir() else target.parent
    allowlist = _load_allowlist(root, allowlist_path)

    # --- Tier 0: Schema & Hash-Locked Provenance ---
    tier0_findings, provenance_info = verify_provenance(root) if target.is_dir() else ([], {})

    # --- Tier 1: AST / Structural Scar Lint ---
    tier1_findings: List[Finding] = []
    tier1_findings.extend(_check_repo_level_guards(target))
    files = _collect_source_files(target)
    for fpath in files:
        analyzer = EXTENSION_ANALYZERS[fpath.suffix.lower()]
        try:
            src = fpath.read_text(encoding="utf-8")
        except Exception as exc:
            tier1_findings.append(
                make_finding("TOK-001", f"Fail-closed: unable to read source file: {exc}", path=str(fpath))
            )
            continue
        tier1_findings.extend(analyzer(fpath, src))

    # --- Tier 2: Visual / A11y / Runtime Evidence Hook ---
    if target.is_dir():
        tier2_status, tier2_findings, tier2_meta = evaluate_tier2(root, require_tier2=require_tier2)
    else:
        tier2_status, tier2_findings, tier2_meta = "SKIPPED", [], {"evidence_found": False}

    # Filter allowlisted findings (never allowlist Tier 0 provenance tampering!)
    all_raw = tier0_findings + tier1_findings + tier2_findings
    filtered: List[Finding] = []
    for f in all_raw:
        if f.tier != "tier0" and _is_allowlisted(f, allowlist):
            continue
        filtered.append(f)

    t0_fail = any(f.tier == "tier0" for f in filtered)
    t1_fail = any(f.tier == "tier1" for f in filtered)
    t2_fail = any(f.tier == "tier2" for f in filtered)

    tier0_status = "FAIL" if t0_fail else "PASS"
    tier1_status = "FAIL" if t1_fail else "PASS"
    if t2_fail:
        tier2_status = "FAIL"

    if strict:
        failed = bool(filtered)
    else:
        failed = any(f.severity == "error" for f in filtered)

    return {
        "verdict": "FAIL" if failed else "PASS",
        "strict": strict,
        "target": str(target),
        "files_scanned": len(files),
        "tiers": {
            "tier0": tier0_status,
            "tier1": tier1_status,
            "tier2": tier2_status,
        },
        "provenance": provenance_info,
        "tier2_meta": tier2_meta,
        "rules_total": len(ALL_RULES),
        "findings": [f.to_dict() for f in filtered],
    }


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        prog="faber-gate",
        description="Faber Layer 3 fail-closed 3-tier conformance gate.",
    )
    parser.add_argument("target", type=Path, help="Spike directory or source file to audit")
    parser.add_argument("--strict", action="store_true", help="Fail closed on any error or warning")
    parser.add_argument("--json", action="store_true", dest="as_json", help="Emit machine-readable JSON receipt")
    parser.add_argument(
        "--require-tier2",
        action="store_true",
        help="Fail closed if Tier 2 visual/runtime evidence bundle is missing",
    )
    parser.add_argument("--allowlist", type=Path, default=None, help="Optional faber.allowlist.json path")
    args = parser.parse_args(argv)

    receipt = run_gate(
        args.target,
        strict=args.strict,
        require_tier2=args.require_tier2,
        allowlist_path=args.allowlist,
    )

    if args.as_json:
        print(json.dumps(receipt, indent=2))
    else:
        print(
            f"[{receipt['verdict']}] target={receipt['target']} "
            f"files={receipt['files_scanned']} "
            f"tiers={receipt['tiers']} "
            f"findings={len(receipt['findings'])}"
        )
        for f in receipt["findings"]:
            loc = f"{f['path']}:{f['line']}" if f["line"] else f["path"]
            print(f"  {f['rule_id']} ({f['tier']}/{f['severity']}) {loc}: {f['message']}")

    return 0 if receipt["verdict"] == "PASS" else 1


if __name__ == "__main__":
    raise SystemExit(main())
