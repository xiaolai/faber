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
        resolve_token_prefixes,
        walk_files,
    )
    from conformance.analyzers.rust_ast import analyze_gtk_css  # type: ignore[import-not-found]
    from conformance.analyzers.swift_ast import extract_swift_view_structs, is_swift_file_for_platform  # type: ignore[import-not-found]
    from conformance.analyzers.ts_backend import get_backend_name  # type: ignore[import-not-found]
    from conformance.guidelines import PLATFORMS, platform_key  # type: ignore[import-not-found]
    from conformance.provenance import verify_provenance  # type: ignore[import-not-found]
    from conformance.core_adapter import evaluate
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
        resolve_token_prefixes,
        walk_files,
    )
    from .analyzers.rust_ast import analyze_gtk_css
    from .analyzers.swift_ast import extract_swift_view_structs, is_swift_file_for_platform
    from .analyzers.ts_backend import get_backend_name
    from .guidelines import PLATFORMS, platform_key
    from .provenance import verify_provenance
    from .core_adapter import evaluate
    from .rules import ALL_RULES, Finding, make_finding
    from .tier2 import evaluate_tier2

EXTENSION_ANALYZERS = {
    ".swift": analyze_swift,
    ".css": analyze_css,
    ".js": analyze_ts_html,
    ".mjs": analyze_ts_html,
    ".cjs": analyze_ts_html,
    ".ts": analyze_ts_html,
    ".tsx": analyze_ts_html,
    ".jsx": analyze_ts_html,
    ".vue": analyze_ts_html,
    ".svelte": analyze_ts_html,
    ".html": analyze_ts_html,
    ".htm": analyze_ts_html,
    ".kt": analyze_kotlin,
    ".ets": analyze_arkts,
    ".xaml": analyze_xaml,
    ".cs": analyze_csharp,
    ".rs": analyze_rust,
}

PLATFORM_EXTENSIONS = {key: set(items) for key, items in evaluate("audit-extensions").items()}
WRAPPERS = evaluate("audit-wrappers")

META_ANALYZERS: Dict[str, Tuple[str, Callable[[Path, str], Tuple[List[Finding], Dict[str, Any]]]]] = {
    ".swift": ("swift", analyze_swift_with_meta),
    ".rs": ("rust", analyze_rust_with_meta),
    ".cs": ("csharp", analyze_csharp_with_meta),
}


ALL_PLATFORM_DIR_NAMES = {key: set(items) for key, items in evaluate("audit-directories").items()}


def _is_other_platform_path(rel_path: str, platform: str) -> bool:
    """Return True if `rel_path`'s leading directory explicitly names a different platform."""
    norm = rel_path.replace("\\", "/").lstrip("/")
    while norm.startswith("./"):
        norm = norm[2:]
    if "/" not in norm:
        return False
    first = norm.split("/", 1)[0].lower()
    allowed = ALL_PLATFORM_DIR_NAMES.get(platform, {platform})
    all_plat_dirs = {d for ds in ALL_PLATFORM_DIR_NAMES.values() for d in ds}
    return first in all_plat_dirs and first not in allowed


def _load_allowlist(
    root: Path,
    allowlist_path: Optional[Path] = None,
    *,
    platform: Optional[str] = None,
) -> List[Dict[str, str]]:
    entries: List[Dict[str, str]] = []
    candidate = allowlist_path or (root / "faber.allowlist.json")
    if candidate.is_file():
        try:
            data = json.loads(candidate.read_text(encoding="utf-8"))
            raw = data.get("allow", []) if isinstance(data, dict) else []
            entries.extend(e for e in raw if isinstance(e, dict) and e.get("rule") and e.get("justification"))
        except Exception:
            pass
    if allowlist_path is None and platform is not None:
        for pdir_name in ALL_PLATFORM_DIR_NAMES.get(platform, {platform}):
            sub_cand = root / pdir_name / "faber.allowlist.json"
            if sub_cand.is_file():
                try:
                    sub_data = json.loads(sub_cand.read_text(encoding="utf-8"))
                    sub_raw = sub_data.get("allow", []) if isinstance(sub_data, dict) else []
                    for e in sub_raw:
                        if not isinstance(e, dict) or not e.get("rule") or not e.get("justification"):
                            continue
                        copied = dict(e)
                        copied["_scope_dir"] = str((root / pdir_name).resolve())
                        entries.append(copied)
                except Exception:
                    pass
    return entries


def _is_allowlisted(finding: Finding, allowlist: Sequence[Dict[str, str]], canonical: Optional[str] = None) -> bool:
    candidates = {finding.rule_id}
    if canonical:
        candidates.add(canonical)
    if finding.legacy_alias:
        candidates.add(finding.legacy_alias)
    spec = ALL_RULES.get(finding.rule_id)
    if spec:
        if spec.legacy_alias:
            candidates.add(spec.legacy_alias)
        if spec.canonical_id:
            candidates.add(spec.canonical_id)
    for entry in allowlist:
        scope_dir = entry.get("_scope_dir")
        target_path_str = finding.path
        inside = False
        if scope_dir:
            try:
                target_path_str = Path(finding.path).resolve().relative_to(Path(scope_dir)).as_posix()
                inside = True
            except (OSError, RuntimeError, ValueError):
                pass
        pat = entry.get("path", "")
        if evaluate("audit-allow", entry.get("rule") in candidates, bool(scope_dir), inside,
                    isinstance(pat, str) and (not pat or pat in target_path_str)):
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
        rel = p.as_posix()
        while rel.startswith("./"):
            rel = rel[2:]
        return rel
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


def _load_baseline(
    baseline_path: Path,
    root: Path,
    *,
    platform: Optional[str] = None,
) -> Counter[Tuple[str, ...]]:
    """Load baseline findings from a gate JSON receipt or dedicated baseline JSON file."""
    data = json.loads(baseline_path.read_text(encoding="utf-8"))
    if isinstance(data, dict):
        raw_bp_plat = str(data.get("platform") or "").strip()
        if platform is not None and raw_bp_plat:
            if platform_key(raw_bp_plat.lower()) != platform:
                raise ValueError(
                    f"Baseline platform '{raw_bp_plat}' does not match requested --platform '{platform}'."
                )
        raw_entries = data.get("findings")
        if not isinstance(raw_entries, list):
            raw_entries = data.get("entries", [])
    elif isinstance(data, list):
        raw_entries = data
    else:
        raise ValueError(f"Invalid baseline JSON structure in {baseline_path}")

    allowed_exts = PLATFORM_EXTENSIONS[platform] if platform is not None else None
    counts: Counter[Tuple[str, ...]] = Counter()
    for item in raw_entries:
        if not isinstance(item, dict):
            continue
        rule_id = str(item.get("rule_id") or item.get("ruleId") or item.get("rule") or "").strip()
        if not rule_id:
            continue
        path_str = str(item.get("path", ""))
        if allowed_exts is not None and path_str:
            if platform is not None and _is_other_platform_path(_normalize_finding_path(path_str, root), platform):
                continue
            p_obj = Path(path_str)
            ext = p_obj.suffix.lower()
            name = p_obj.name
            if name in {"Cargo.toml", "tauri.conf.json", "package.json"} and platform not in {"macos", "windows", "linux"}:
                continue
            if ext == ".csproj" and platform != "windows":
                continue
            if ext in EXTENSION_ANALYZERS and ext not in allowed_exts:
                continue
            if ext == ".swift" and platform in {"macos", "ios"}:
                candidate = (root / p_obj) if not p_obj.is_absolute() else p_obj
                src_text = candidate.read_text(encoding="utf-8", errors="replace") if candidate.is_file() else ""
                if not is_swift_file_for_platform(candidate, src_text, platform, root=root):
                    continue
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


def _check_repo_level_guards(
    root: Path,
    *,
    changed_paths: Optional[Set[Path]] = None,
    platform: Optional[str] = None,
) -> List[Finding]:
    """SDK-004: Reject Tauri/Electron manifests or deps in native desktop targets."""
    findings: List[Finding] = []
    if not root.is_dir():
        return findings
    if is_test_dir_name(root.name):
        return findings
    mode = evaluate("audit-desktop", platform is not None, platform in {"macos", "windows", "linux"}, platform == "windows")
    if not mode:
        return findings

    cfg = load_faber_yaml_config(root)
    proj_root = cfg["manifest_dir"] or find_project_root(root)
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
                for forbidden in WRAPPERS["package.json"]:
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
                for forbidden in WRAPPERS["Cargo.toml"]:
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
        elif p.suffix.lower() == ".csproj" and mode == 2:
            try:
                csproj_text = p.read_text(encoding="utf-8")
                for legacy_tag in WRAPPERS["csproj"]:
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


def _collect_source_files(
    target: Path,
    *,
    changed_paths: Optional[Set[Path]] = None,
    platform: Optional[str] = None,
) -> List[Path]:
    allowed_exts = PLATFORM_EXTENSIONS[platform] if platform is not None else set(EXTENSION_ANALYZERS.keys())
    if target.is_file():
        if target.suffix.lower() not in allowed_exts:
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
    proj_root = cfg["manifest_dir"] or find_project_root(target)
    if is_test_file(target, root=proj_root):
        return []
    files: List[Path] = []
    for p in walk_files(target, extra_excludes=cfg["exclude"], manifest_dir=cfg["manifest_dir"]):
        if p.suffix.lower() not in allowed_exts:
            continue
        if platform is not None and _is_other_platform_path(_normalize_finding_path(str(p), target), platform):
            continue
        if is_test_file(p, root=proj_root):
            continue
        if changed_paths is not None and p.resolve() not in changed_paths:
            continue
        files.append(p)
    return files


def _serialize_gate_finding(finding: Finding, root: Path) -> Dict[str, Any]:
    """Serialize a Finding for gate JSON receipts with repo-relative path and ruleId parity."""
    payload = finding.to_dict()
    payload["ruleId"] = payload["rule_id"]
    if finding.path:
        payload["path"] = _normalize_finding_path(finding.path, root)
    return payload


def run_gate(
    target: Path,
    *,
    strict: bool = True,
    require_tier2: bool = False,
    allowlist_path: Optional[Path] = None,
    changed_only: bool = False,
    git_ref: str = "HEAD",
    baseline_path: Optional[Path] = None,
    platform: Optional[str] = None,
) -> Dict[str, Any]:
    """Execute the 3-tier fail-closed conformance gate and return a structured receipt."""
    target = target.resolve()
    norm_platform: Optional[str] = None
    if platform is not None:
        norm_platform = platform_key(platform)
        if norm_platform not in PLATFORM_EXTENSIONS:
            raise ValueError(f"Unknown platform '{platform}'. Expected one of: {', '.join(PLATFORMS)}")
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
        err_receipt: Dict[str, Any] = {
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
            "findings": [_serialize_gate_finding(missing, target.parent)],
        }
        if norm_platform is not None:
            err_receipt["platform"] = norm_platform
        return err_receipt

    root = target if target.is_dir() else target.parent
    allowlist = _load_allowlist(root, allowlist_path, platform=norm_platform)

    # Optional git diff filter (--changed-only)
    changed_paths: Optional[Set[Path]] = None
    if changed_only:
        try:
            changed_paths = _get_git_changed_files(root, git_ref=git_ref)
        except Exception as exc:
            err = make_finding("PROV-002", f"--changed-only failed: {exc}", path=str(target))
            err_receipt = {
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
                "findings": [_serialize_gate_finding(err, root)],
            }
            if norm_platform is not None:
                err_receipt["platform"] = norm_platform
            return err_receipt

    # Optional baseline ratchet (--baseline <file>)
    baseline_counts: Optional[Counter[Tuple[str, ...]]] = None
    if baseline_path is not None:
        try:
            baseline_counts = _load_baseline(baseline_path, root, platform=norm_platform)
        except Exception as exc:
            err = make_finding("PROV-002", f"Failed to load baseline '{baseline_path}': {exc}", path=str(baseline_path))
            err_receipt = {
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
                "findings": [_serialize_gate_finding(err, root)],
            }
            if norm_platform is not None:
                err_receipt["platform"] = norm_platform
            return err_receipt

    # --- Tier 0: Schema & Hash-Locked Provenance ---
    tier0_findings, provenance_info = verify_provenance(root) if target.is_dir() else ([], {})
    plat_dir_names = (
        ((norm_platform, "harmonyos") if norm_platform == "harmony" else (norm_platform,))
        if norm_platform is not None
        else ()
    )
    if target.is_dir() and norm_platform is not None:
        # Always verify nested `<root>/<platform>` provenance when it has a Generated dir, lockfile, or faber.ui.json,
        # and merge its verified provenance metadata into the receipt.
        for pdir_name in plat_dir_names:
            pdir = root / pdir_name
            if pdir.is_dir() and (
                (pdir / "Generated").is_dir()
                or (pdir / "faber.lock.json").is_file()
                or (pdir / "faber.ui.json").is_file()
            ):
                sub_t0, sub_info = verify_provenance(pdir)
                tier0_findings.extend(sub_t0)
                if sub_info.get("lockfile_found"):
                    provenance_info["lockfile_found"] = True
                if sub_info.get("ui_ir_found"):
                    provenance_info["ui_ir_found"] = True
                sub_verified = sub_info.get("verified_files") or {}
                if sub_verified:
                    vf_map = provenance_info.setdefault("verified_files", {})
                    for rel_k, rec_v in sub_verified.items():
                        full_k = f"{pdir_name}/{rel_k}"
                        existing = vf_map.get(full_k)
                        if existing is None or existing.get("match") is not False:
                            vf_map[full_k] = rec_v

    # --- Tier 1: AST / Structural Scar Lint ---
    tier1_findings: List[Finding] = []
    tier1_findings.extend(_check_repo_level_guards(target, changed_paths=changed_paths, platform=norm_platform))
    files = _collect_source_files(target, changed_paths=changed_paths, platform=norm_platform)
    faber_cfg = load_faber_yaml_config(root)
    extra_token_files = faber_cfg["token_files"]
    extra_token_prefixes = resolve_token_prefixes(faber_cfg, norm_platform)
    observed_backends: Dict[str, str] = dict(default_backends)
    used_backends: Set[str] = set()
    scanned_count = 0

    swift_module_views: Dict[str, str] = {}
    cached_swift: Dict[Path, str] = {}
    for fpath in files:
        if fpath.suffix.lower() != ".swift":
            continue
        try:
            src = fpath.read_text(encoding="utf-8")
        except Exception:
            continue
        if norm_platform is not None and not is_swift_file_for_platform(fpath, src, norm_platform, root=root):
            continue
        cached_swift[fpath] = src
        swift_module_views.update(extract_swift_view_structs(src, platform=norm_platform))

    for fpath in files:
        ext = fpath.suffix.lower()
        if ext == ".swift" and fpath in cached_swift:
            src = cached_swift[fpath]
        else:
            try:
                src = fpath.read_text(encoding="utf-8")
            except Exception as exc:
                tier1_findings.append(
                    make_finding("TOK-001", f"Fail-closed: unable to read source file: {exc}", path=str(fpath))
                )
                continue

        if ext == ".swift" and norm_platform is not None and not is_swift_file_for_platform(fpath, src, norm_platform, root=root):
            continue

        scanned_count += 1
        if ext == ".swift" and norm_platform is not None:
            f_list, meta = analyze_swift_with_meta(
                fpath,
                src,
                platform=norm_platform,
                mask_platform_branches=True,
                extra_token_prefixes=extra_token_prefixes,
                module_views=swift_module_views,
            )
            b_name = str(meta.get("parser_backend", "fallback"))
            observed_backends["swift"] = b_name
            used_backends.add(b_name)
        elif ext in META_ANALYZERS:
            lang_key, meta_fn = META_ANALYZERS[ext]
            f_list, meta = meta_fn(fpath, src, extra_token_prefixes=extra_token_prefixes)
            b_name = str(meta.get("parser_backend", "fallback"))
            observed_backends[lang_key] = b_name
            used_backends.add(b_name)
        elif norm_platform == "linux" and ext == ".css":
            f_list = analyze_gtk_css(fpath, src, extra_token_prefixes=extra_token_prefixes)
        else:
            analyzer = EXTENSION_ANALYZERS[ext]
            f_list = analyzer(fpath, src, extra_token_prefixes=extra_token_prefixes)
        if extra_token_files and is_token_definition_file(fpath, src, extra_token_files):
            f_list = [f for f in f_list if f.rule_id != "TOK-002"]
        tier1_findings.extend(f_list)

    use_tree = evaluate("audit-backend", bool(used_backends), used_backends == {"tree-sitter"},
                        overall_default_backend == "tree-sitter")
    parser_backend = "tree-sitter" if use_tree else "fallback"

    # --- Tier 2: Visual / A11y / Runtime Evidence Hook ---
    if target.is_dir():
        tier2_status, tier2_findings, tier2_meta = evaluate_tier2(
            root,
            require_tier2=require_tier2,
            platform=norm_platform,
            # The combined gate applies the budget once, after allowlisting.
        )
        if not tier2_meta.get("evidence_found") and plat_dir_names:
            for pdir_name in plat_dir_names:
                pdir = root / pdir_name
                if pdir.is_dir():
                    sub_s, sub_f, sub_m = evaluate_tier2(
                        pdir,
                        require_tier2=require_tier2,
                        platform=norm_platform,
                    )
                    if sub_m.get("evidence_found"):
                        tier2_status, tier2_findings, tier2_meta = sub_s, sub_f, sub_m
                        break
    else:
        tier2_status, tier2_findings, tier2_meta = "SKIPPED", [], {"evidence_found": False}

    # Filter allowlisted findings (never allowlist Tier 0 provenance tampering!)
    all_raw = tier0_findings + tier1_findings + tier2_findings
    after_allowlist: List[Finding] = []
    for f in all_raw:
        if evaluate("gate-filter", f.tier == "tier0", _is_allowlisted(f, allowlist), False, False) == 1:
            continue
        after_allowlist.append(f)

    # Apply baseline ratchet (never suppress Tier 0 provenance tampering!)
    baseline_meta: Optional[Dict[str, Any]] = None
    if baseline_counts is not None:
        remaining_budget = Counter(baseline_counts)
        filtered: List[Finding] = []
        suppressed_count = 0
        for f in after_allowlist:
            fp = _finding_fingerprint(f.path, f.rule_id, f.snippet, root, f.message)
            if evaluate("gate-filter", f.tier == "tier0", False, remaining_budget[fp] > 0, True) == 2:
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

    tiers = {f.tier for f in filtered}
    tier0_status = evaluate("tier-status", "tier0" in tiers, False, False)
    tier1_status = evaluate("tier-status", "tier1" in tiers, False, False)
    mandatory = evaluate("audit-required", require_tier2, bool(tier2_meta.get("evidence_found")),
                         bool(tier2_meta.get("platform_mismatch")))
    tier2_status = evaluate("tier-status", "tier2" in tiers, mandatory,
                            tier2_status == "SKIPPED")

    failed = any(evaluate("blocks", f.confidence == "measured", f.severity == "error",
                          f.severity == "warning", strict) for f in filtered)
    exit_code = evaluate("gate", tier2_meta.get("exit_code") == 3, failed or mandatory)

    receipt: Dict[str, Any] = {
        "verdict": {0: "PASS", 1: "FAIL", 3: "SKIPPED"}[exit_code],
        "exitCode": exit_code,
        "strict": strict,
        "target": str(target),
        "files_scanned": scanned_count,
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
        "findings": [_serialize_gate_finding(f, root) for f in filtered],
    }
    if norm_platform is not None:
        receipt["platform"] = norm_platform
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
    parser.add_argument(
        "--platform",
        type=platform_key,
        choices=PLATFORMS,
        default=None,
        help="Optional target platform filter (macos, ios, windows, android, linux, harmony, web)",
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
        platform=args.platform,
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
