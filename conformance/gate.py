#!/usr/bin/env python3
"""Faber Layer 3 Fail-Closed Conformance Gate (`conformance/gate.py --strict`).

3-Tier runner:
- Tier 0: Schema validation (`faber.ui.json`) & hash-locked `Generated/DS.*` provenance (`faber.lock.json`)
- Tier 1: Deterministic AST/structural scar lint across Swift, TypeScript/HTML/CSS, Kotlin, ArkTS, XAML, Rust + repo guards
- Tier 2: Visual / a11y / runtime state-matrix evidence gate hook

Supports brownfield adoption via:
- `--changed-only [--git-ref HEAD]`: scan only git-modified / untracked files
- `--baseline <baseline.json>`: ratchet mode suppressing known legacy findings while failing closed on any new regression
"""

from __future__ import annotations

import argparse
from collections import Counter
import json
import subprocess
import sys
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Sequence, Set, Tuple

# Support direct script invocation (`python3 conformance/gate.py ...`) and package import
if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
    from conformance.analyzers import (  # type: ignore[import-not-found]
        analyze_arkts,
        analyze_csharp,
        analyze_csharp_with_meta,
        analyze_css,
        analyze_kotlin,
        analyze_rust,
        analyze_rust_with_meta,
        analyze_swift,
        analyze_swift_with_meta,
        analyze_ts_html,
        analyze_xaml,
    )
    from conformance.analyzers.common import (  # type: ignore[import-not-found]
        IGNORED_DIRS,
        find_project_root,
        is_test_dir_name,
        is_test_file,
        is_token_definition_file,
        load_faber_yaml_config,
        walk_files,
    )
    from conformance.analyzers.ts_backend import get_backend_name  # type: ignore[import-not-found]
    from conformance.provenance import verify_provenance  # type: ignore[import-not-found]
    from conformance.rules import ALL_RULES, Finding, make_finding  # type: ignore[import-not-found]
    from conformance.tier2 import evaluate_tier2  # type: ignore[import-not-found]
else:
    from .analyzers import (
        analyze_arkts,
        analyze_csharp,
        analyze_csharp_with_meta,
        analyze_css,
        analyze_kotlin,
        analyze_rust,
        analyze_rust_with_meta,
        analyze_swift,
        analyze_swift_with_meta,
        analyze_ts_html,
        analyze_xaml,
    )
    from .analyzers.common import (
        IGNORED_DIRS,
        find_project_root,
        is_test_dir_name,
        is_test_file,
        is_token_definition_file,
        load_faber_yaml_config,
        walk_files,
    )
    from .analyzers.ts_backend import get_backend_name
    from .provenance import verify_provenance
    from .rules import ALL_RULES, Finding, make_finding
    from .tier2 import evaluate_tier2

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

META_ANALYZERS: Dict[str, Tuple[str, Callable[[Path, str], Tuple[List[Finding], Dict[str, Any]]]]] = {
    ".swift": ("swift", analyze_swift_with_meta),
    ".rs": ("rust", analyze_rust_with_meta),
    ".cs": ("csharp", analyze_csharp_with_meta),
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
    candidates = {finding.rule_id}
    if finding.legacy_alias:
        candidates.add(finding.legacy_alias)
    spec = ALL_RULES.get(finding.rule_id)
    if spec:
        if spec.legacy_alias:
            candidates.add(spec.legacy_alias)
        if spec.canonical_id:
            candidates.add(spec.canonical_id)
    for entry in allowlist:
        if entry.get("rule") not in candidates:
            continue
        pat = entry.get("path", "")
        if not pat or pat in finding.path:
            return True
    return False


def _normalize_finding_path(raw_path: str, root: Path) -> str:
    """Normalize a finding path relative to `root` so baselines are portable across checkouts."""
    if not raw_path:
        return ""
    p = Path(raw_path)
    try:
        if p.is_absolute():
            return p.resolve().relative_to(root.resolve()).as_posix()
        return p.as_posix().lstrip("./")
    except ValueError:
        return p.as_posix()


def _finding_fingerprint(path_str: str, rule_id: str, snippet: str, root: Path, message: str = '') -> Tuple[str, ...]:
    return (
        _normalize_finding_path(path_str, root),
        rule_id.strip(),
        snippet.strip(),
        # A smaller target or worse contrast on the same screen is new debt.
        message.strip() if rule_id in ALL_RULES and ALL_RULES[rule_id].tier == "tier2" else "",
    )


def _load_baseline(baseline_path: Path, root: Path) -> Counter[Tuple[str, ...]]:
    """Load baseline findings from a gate JSON receipt or dedicated baseline JSON file."""
    data = json.loads(baseline_path.read_text(encoding="utf-8"))
    if isinstance(data, dict):
        raw_entries = data.get("findings")
        if not isinstance(raw_entries, list):
            raw_entries = data.get("entries", [])
    elif isinstance(data, list):
        raw_entries = data
    else:
        raise ValueError(f"Invalid baseline JSON structure in {baseline_path}")

    counts: Counter[Tuple[str, ...]] = Counter()
    for item in raw_entries:
        if not isinstance(item, dict):
            continue
        rule_id = str(item.get("rule_id") or item.get("rule") or "").strip()
        if not rule_id:
            continue
        path_str = str(item.get("path", ""))
        snippet = str(item.get("snippet", ""))
        counts[_finding_fingerprint(path_str, rule_id, snippet, root, str(item.get("message") or ""))] += 1
    return counts


def _get_git_changed_files(root: Path, git_ref: str = "HEAD") -> Set[Path]:
    """Return resolved paths of git-modified, staged, and untracked files under the repo."""
    repo_proc = subprocess.run(
        ["git", "-C", str(root), "rev-parse", "--show-toplevel"],
        capture_output=True,
        text=True,
        check=False,
    )
    if repo_proc.returncode != 0:
        raise RuntimeError(repo_proc.stderr.strip() or f"Not a git repository: {root}")
    repo_root = Path(repo_proc.stdout.strip()).resolve()

    changed: Set[Path] = set()
    commands = [
        ["git", "-C", str(repo_root), "diff", "--name-only", "--diff-filter=ACMR", git_ref],
        ["git", "-C", str(repo_root), "diff", "--name-only", "--diff-filter=ACMR", "--cached"],
        ["git", "-C", str(repo_root), "ls-files", "--others", "--exclude-standard"],
    ]
    for idx, cmd in enumerate(commands):
        proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
        if proc.returncode != 0:
            # Allow empty/unborn HEAD only if untracked/staged check succeeds; fail closed for explicit invalid ref
            if idx == 0 and git_ref != "HEAD":
                raise RuntimeError(proc.stderr.strip() or f"git diff failed for ref '{git_ref}'")
            continue
        for rel in proc.stdout.splitlines():
            rel = rel.strip()
            if not rel:
                continue
            full = (repo_root / rel).resolve()
            if full.is_file():
                changed.add(full)
    return changed


def _check_repo_level_guards(root: Path, *, changed_paths: Optional[Set[Path]] = None) -> List[Finding]:
    """SDK-004: Reject Tauri/Electron manifests or deps in native desktop targets."""
    findings: List[Finding] = []
    if not root.is_dir():
        return findings
    if is_test_dir_name(root.name):
        return findings

    cfg = load_faber_yaml_config(root)
    proj_root = cfg["manifest_dir"] or find_project_root(root) or root
    if is_test_file(root, root=proj_root):
        return findings
    for p in walk_files(root, extra_excludes=cfg["exclude"], manifest_dir=cfg["manifest_dir"]):
        if is_test_file(p, root=proj_root):
            continue
        if changed_paths is not None and p.resolve() not in changed_paths:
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


def _collect_source_files(target: Path, *, changed_paths: Optional[Set[Path]] = None) -> List[Path]:
    if target.is_file():
        if target.suffix.lower() not in EXTENSION_ANALYZERS:
            return []
        proj_root = find_project_root(target)
        if is_test_file(target, root=proj_root):
            return []
        if changed_paths is not None and target.resolve() not in changed_paths:
            return []
        return [target]
    if is_test_dir_name(target.name):
        return []
    cfg = load_faber_yaml_config(target)
    proj_root = cfg["manifest_dir"] or find_project_root(target) or target
    if is_test_file(target, root=proj_root):
        return []
    files: List[Path] = []
    for p in walk_files(target, extra_excludes=cfg["exclude"], manifest_dir=cfg["manifest_dir"]):
        if p.suffix.lower() not in EXTENSION_ANALYZERS:
            continue
        if is_test_file(p, root=proj_root):
            continue
        if changed_paths is not None and p.resolve() not in changed_paths:
            continue
        files.append(p)
    return files


def run_gate(
    target: Path,
    *,
    strict: bool = True,
    require_tier2: bool = False,
    allowlist_path: Optional[Path] = None,
    changed_only: bool = False,
    git_ref: str = "HEAD",
    baseline_path: Optional[Path] = None,
) -> Dict[str, Any]:
    """Execute the 3-tier fail-closed conformance gate and return a structured receipt."""
    target = target.resolve()
    default_backends = {
        "swift": get_backend_name("swift"),
        "rust": get_backend_name("rust"),
        "csharp": get_backend_name("c_sharp"),
    }
    overall_default_backend = (
        "tree-sitter" if all(v == "tree-sitter" for v in default_backends.values()) else "fallback"
    )

    if not target.exists():
        missing = make_finding("PROV-002", f"Target path does not exist: {target}", path=str(target))
        return {
            "verdict": "FAIL",
            "strict": strict,
            "target": str(target),
            "files_scanned": 0,
            "parser_backend": overall_default_backend,
            "parser_backends": default_backends,
            "tiers": {"tier0": "FAIL", "tier1": "SKIPPED", "tier2": "SKIPPED"},
            "provenance": {},
            "tier2_meta": {},
            "rules_total": len(ALL_RULES),
            "findings": [missing.to_dict()],
        }

    root = target if target.is_dir() else target.parent
    allowlist = _load_allowlist(root, allowlist_path)

    # Optional git diff filter (--changed-only)
    changed_paths: Optional[Set[Path]] = None
    if changed_only:
        try:
            changed_paths = _get_git_changed_files(root, git_ref=git_ref)
        except Exception as exc:
            err = make_finding("PROV-002", f"--changed-only failed: {exc}", path=str(target))
            return {
                "verdict": "FAIL",
                "strict": strict,
                "target": str(target),
                "files_scanned": 0,
                "changed_only": True,
                "git_ref": git_ref,
                "parser_backend": overall_default_backend,
                "parser_backends": default_backends,
                "tiers": {"tier0": "FAIL", "tier1": "SKIPPED", "tier2": "SKIPPED"},
                "provenance": {},
                "tier2_meta": {},
                "rules_total": len(ALL_RULES),
                "findings": [err.to_dict()],
            }

    # Optional baseline ratchet (--baseline <file>)
    baseline_counts: Optional[Counter[Tuple[str, ...]]] = None
    if baseline_path is not None:
        try:
            baseline_counts = _load_baseline(baseline_path, root)
        except Exception as exc:
            err = make_finding("PROV-002", f"Failed to load baseline '{baseline_path}': {exc}", path=str(baseline_path))
            return {
                "verdict": "FAIL",
                "strict": strict,
                "target": str(target),
                "files_scanned": 0,
                "parser_backend": overall_default_backend,
                "parser_backends": default_backends,
                "tiers": {"tier0": "FAIL", "tier1": "SKIPPED", "tier2": "SKIPPED"},
                "provenance": {},
                "tier2_meta": {},
                "rules_total": len(ALL_RULES),
                "findings": [err.to_dict()],
            }

    # --- Tier 0: Schema & Hash-Locked Provenance ---
    tier0_findings, provenance_info = verify_provenance(root) if target.is_dir() else ([], {})

    # --- Tier 1: AST / Structural Scar Lint ---
    tier1_findings: List[Finding] = []
    tier1_findings.extend(_check_repo_level_guards(target, changed_paths=changed_paths))
    files = _collect_source_files(target, changed_paths=changed_paths)
    faber_cfg = load_faber_yaml_config(root)
    extra_token_files = faber_cfg["token_files"]
    observed_backends: Dict[str, str] = dict(default_backends)
    used_backends: Set[str] = set()

    for fpath in files:
        ext = fpath.suffix.lower()
        try:
            src = fpath.read_text(encoding="utf-8")
        except Exception as exc:
            tier1_findings.append(
                make_finding("TOK-001", f"Fail-closed: unable to read source file: {exc}", path=str(fpath))
            )
            continue

        if ext in META_ANALYZERS:
            lang_key, meta_fn = META_ANALYZERS[ext]
            f_list, meta = meta_fn(fpath, src)
            b_name = str(meta.get("parser_backend", "fallback"))
            observed_backends[lang_key] = b_name
            used_backends.add(b_name)
        else:
            analyzer = EXTENSION_ANALYZERS[ext]
            f_list = analyzer(fpath, src)
        if extra_token_files and is_token_definition_file(fpath, src, extra_token_files):
            f_list = [f for f in f_list if f.rule_id != "TOK-002"]
        tier1_findings.extend(f_list)

    if used_backends:
        parser_backend = "tree-sitter" if used_backends == {"tree-sitter"} else "fallback"
    else:
        parser_backend = overall_default_backend

    # --- Tier 2: Visual / A11y / Runtime Evidence Hook ---
    if target.is_dir():
        tier2_status, tier2_findings, tier2_meta = evaluate_tier2(
            root,
            require_tier2=require_tier2,
            # The combined gate applies the budget once, after allowlisting.
        )
    else:
        tier2_status, tier2_findings, tier2_meta = "SKIPPED", [], {"evidence_found": False}

    # Filter allowlisted findings (never allowlist Tier 0 provenance tampering!)
    all_raw = tier0_findings + tier1_findings + tier2_findings
    after_allowlist: List[Finding] = []
    for f in all_raw:
        if f.tier != "tier0" and _is_allowlisted(f, allowlist):
            continue
        after_allowlist.append(f)

    # Apply baseline ratchet (never suppress Tier 0 provenance tampering!)
    baseline_meta: Optional[Dict[str, Any]] = None
    if baseline_counts is not None:
        remaining_budget = Counter(baseline_counts)
        filtered: List[Finding] = []
        suppressed_count = 0
        for f in after_allowlist:
            if f.tier != "tier0":
                fp = _finding_fingerprint(f.path, f.rule_id, f.snippet, root, f.message)
                if remaining_budget[fp] > 0:
                    remaining_budget[fp] -= 1
                    suppressed_count += 1
                    continue
            filtered.append(f)
        resolved_count = sum(remaining_budget.values())
        baseline_meta = {
            "path": str(baseline_path),
            "suppressed_count": suppressed_count,
            "new_findings_count": len(filtered),
            "resolved_count": resolved_count,
        }
    else:
        filtered = after_allowlist

    t0_fail = any(f.tier == "tier0" for f in filtered)
    t1_fail = any(f.tier == "tier1" for f in filtered)
    t2_fail = any(f.tier == "tier2" for f in filtered)

    tier0_status = "FAIL" if t0_fail else "PASS"
    tier1_status = "FAIL" if t1_fail else "PASS"
    if t2_fail:
        tier2_status = "FAIL"
    elif tier2_status == "FAIL":
        tier2_status = "PASS"

    failed = any(f.confidence == "measured" and (f.severity == "error" or
                 (strict and f.severity == "warning")) for f in filtered)
    infrastructure = tier2_meta.get("exit_code") == 3

    receipt: Dict[str, Any] = {
        "verdict": "SKIPPED" if infrastructure else "FAIL" if failed else "PASS",
        "exitCode": 3 if infrastructure else int(failed),
        "strict": strict,
        "target": str(target),
        "files_scanned": len(files),
        "parser_backend": parser_backend,
        "parser_backends": observed_backends,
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
    if changed_only:
        receipt["changed_only"] = True
        receipt["git_ref"] = git_ref
    if baseline_meta is not None:
        receipt["baseline"] = baseline_meta
    return receipt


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
    parser.add_argument(
        "--changed-only",
        action="store_true",
        help="Scan only files modified/untracked relative to --git-ref (for brownfield repos)",
    )
    parser.add_argument(
        "--git-ref",
        type=str,
        default="HEAD",
        help="Git ref for --changed-only diff base (default: HEAD)",
    )
    parser.add_argument(
        "--baseline",
        type=Path,
        default=None,
        help="Baseline JSON receipt/entries file for ratchet mode (fail only on new regressions)",
    )
    args = parser.parse_args(argv)

    receipt = run_gate(
        args.target,
        strict=args.strict,
        require_tier2=args.require_tier2,
        allowlist_path=args.allowlist,
        changed_only=args.changed_only,
        git_ref=args.git_ref,
        baseline_path=args.baseline,
    )

    if args.as_json:
        print(json.dumps(receipt, indent=2))
    else:
        print(
            f"[{receipt['verdict']}] target={receipt['target']} "
            f"files={receipt['files_scanned']} "
            f"backend={receipt['parser_backend']} "
            f"tiers={receipt['tiers']} "
            f"findings={len(receipt['findings'])}"
        )
        for f in receipt["findings"]:
            loc = f"{f['path']}:{f['line']}" if f["line"] else f["path"]
            print(f"  {f['rule_id']} ({f['tier']}/{f['severity']}) {loc}: {f['message']}")

    return receipt.get("exitCode", 0 if receipt["verdict"] == "PASS" else 1)


if __name__ == "__main__":
    raise SystemExit(main())
