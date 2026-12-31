#!/usr/bin/env python3
"""First-party reference precision & sabotage benchmark for Faber.

Runs Faber's real unified static audit (`conformance/audit.py`) and asset gate
(`conformance/asset_gate.py`) against pinned, unmodified official first-party
reference apps fetched read-only into `~/.cache/faber-bench/`, plus deterministic
anchor-verified single-defect sabotage mutations in isolated temp directories.

Safety invariants:
- Never executes upstream git hooks, build scripts, or binaries.
- Verifies SHA-256 checksums for archives and blocks zip traversal/symlink escapes.
- Never mutates cached upstream sources during sabotage runs.
- Computes exact finding deltas (sabotaged - baseline) so pre-existing findings
  never inflate sabotage recall.
"""

from __future__ import annotations

import argparse
from collections import Counter
from datetime import datetime, timezone
import fnmatch
import hashlib
import html
import json
import os
from pathlib import Path, PurePosixPath, PureWindowsPath
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from typing import Any, Dict, List, Optional, Sequence, Tuple
import urllib.request
import zipfile

REPO_ROOT = Path(__file__).resolve().parents[1]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from conformance.analyzers.common import is_test_file, walk_files  # noqa: E402
from conformance.asset_gate import audit_assets  # noqa: E402
from conformance.audit import (  # noqa: E402
    PLATFORM_EXTENSIONS,
    _enrich_static_finding,
    run_unified_audit,
)
from conformance.gate import _check_repo_level_guards  # noqa: E402
from conformance.guidelines import get_rule_metadata_map  # noqa: E402

DEFAULT_MANIFEST = REPO_ROOT / "benchmarks" / "first-party" / "manifest.json"
DEFAULT_SABOTAGES = REPO_ROOT / "benchmarks" / "first-party" / "sabotages.json"
DEFAULT_CACHE_DIR = Path.home() / ".cache" / "faber-bench"
SUPPORTED_PLATFORMS = ("macos", "ios", "linux", "windows", "android")
SAMPLE_LIMIT = 3
_CHUNK_BYTES = 1024 * 1024


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        while True:
            chunk = fh.read(_CHUNK_BYTES)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def _validate_zip_member(info: zipfile.ZipInfo, dest_root: Path) -> Optional[Path]:
    """Validate a ZipInfo entry against path traversal, absolute paths, and symlinks."""
    raw = info.filename
    if "\x00" in raw:
        raise ValueError(f"Zip entry contains NUL byte: {raw!r}")

    # Reject symlinks (POSIX mode bits in upper 16 bits of external_attr).
    unix_mode = (info.external_attr >> 16) & 0o170000
    if unix_mode == stat.S_IFLNK:
        raise ValueError(f"Zip entry is a forbidden symlink: {raw!r}")

    if raw.startswith("/") or raw.startswith("\\"):
        raise ValueError(f"Zip entry uses an absolute path: {raw!r}")

    win_path = PureWindowsPath(raw)
    if win_path.is_absolute() or win_path.drive or win_path.root:
        raise ValueError(f"Zip entry uses a rooted/drive path: {raw!r}")

    posix = PurePosixPath(raw.replace("\\", "/"))
    if posix.is_absolute():
        raise ValueError(f"Zip entry uses an absolute POSIX path: {raw!r}")
    for part in posix.parts:
        if part == "..":
            raise ValueError(f"Zip entry contains path traversal '..': {raw!r}")

    norm_parts = [p for p in posix.parts if p not in ("", ".")]
    if not norm_parts:
        return None
    if norm_parts[0] == "__MACOSX":
        return None

    dest_resolved = dest_root.resolve()
    target = (dest_resolved / Path(*norm_parts)).resolve()
    try:
        target.relative_to(dest_resolved)
    except ValueError as exc:
        raise ValueError(f"Zip entry escapes extraction root: {raw!r}") from exc
    return target


def safe_extract_zip(zip_path: Path, dest_dir: Path) -> Path:
    """Safely extract a zip archive into `dest_dir`, rejecting traversal and symlinks."""
    dest_dir.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(zip_path, "r") as zf:
        infos = zf.infolist()
        # Validate every member before writing a single byte.
        plan: List[Tuple[zipfile.ZipInfo, Path]] = []
        for info in infos:
            target = _validate_zip_member(info, dest_dir)
            if target is not None:
                plan.append((info, target))
        for info, target in plan:
            if info.is_dir():
                target.mkdir(parents=True, exist_ok=True)
                continue
            target.parent.mkdir(parents=True, exist_ok=True)
            with zf.open(info, "r") as src, target.open("wb") as dst:
                shutil.copyfileobj(src, dst, length=_CHUNK_BYTES)
    return dest_dir


def _run_git_safe(args: Sequence[str], *, cwd: Optional[Path] = None) -> subprocess.CompletedProcess[str]:
    cmd = ["git", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", *args]
    proc = subprocess.run(
        cmd,
        cwd=str(cwd) if cwd else None,
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        raise RuntimeError(f"Git command failed ({proc.returncode}): {' '.join(cmd)}\n{proc.stderr.strip()}")
    return proc


def _download_archive(url: str, dest: Path) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_suffix(dest.suffix + ".tmp")
    req = urllib.request.Request(url, headers={"User-Agent": "faber-first-party-bench/1.0"})
    try:
        with urllib.request.urlopen(req, timeout=180) as resp, tmp.open("wb") as out:
            shutil.copyfileobj(resp, out, length=_CHUNK_BYTES)
        tmp.replace(dest)
    except Exception:
        if tmp.exists():
            tmp.unlink()
        raise


def _tree_sha256(root: Path) -> str:
    """Compute a deterministic digest of all extracted regular files (excluding bench stamps)."""
    stamp_names = {".faber-bench-sha256", ".faber-bench-tree-sha256"}
    h = hashlib.sha256()
    root_resolved = root.resolve()
    files = sorted(
        p for p in root_resolved.rglob("*")
        if p.is_file() and not (p.parent == root_resolved and p.name in stamp_names)
    )
    for fpath in files:
        rel = fpath.relative_to(root_resolved).as_posix()
        h.update(rel.encode("utf-8"))
        h.update(b"\0")
        h.update(sha256_file(fpath).encode("ascii"))
        h.update(b"\n")
    return h.hexdigest()


def _verify_git_clean(repo_dir: Path, app_id: str, commit: Optional[str]) -> None:
    """Verify working tree has zero tracked, untracked, or ignored files (and optionally matches commit)."""
    if commit is not None:
        verified_head = _run_git_safe(["rev-parse", "HEAD"], cwd=repo_dir).stdout.strip()
        if verified_head != commit:
            raise RuntimeError(f"Repo {app_id} HEAD {verified_head} != pinned {commit}")
    status = _run_git_safe(
        ["status", "--porcelain", "--untracked-files=all", "--ignored=matching"],
        cwd=repo_dir,
    ).stdout
    if status.strip():
        raise RuntimeError(
            f"Cached repo {app_id} is dirty (refusing to run unmodified baseline):\n{status.strip()[:400]}"
        )


def _git_worktree_empty(repo_dir: Path) -> bool:
    return not any(p.name != ".git" for p in repo_dir.iterdir())


def fetch_app(app: Dict[str, Any], cache_dir: Path, *, offline: bool = False) -> Path:
    """Return local read-only checkout/extracted root for a pinned manifest app."""
    app_id = str(app["id"])
    source_type = str(app["sourceType"])

    if source_type == "archive":
        archive_path = cache_dir / "archives" / f"{app_id}.zip"
        expected_sha = str(app.get("sha256") or "").lower().strip()
        if not archive_path.is_file():
            if offline:
                raise RuntimeError(f"Offline mode: missing cached archive {archive_path}")
            _download_archive(str(app["url"]), archive_path)
        actual_sha = sha256_file(archive_path)
        if not expected_sha or expected_sha == "pending":
            raise RuntimeError(f"Archive {app_id} lacks pinned sha256 in manifest (computed: {actual_sha})")
        if actual_sha != expected_sha:
            raise RuntimeError(
                f"SHA-256 mismatch for archive {app_id}: expected {expected_sha}, got {actual_sha}"
            )
        extract_root = cache_dir / "extracted" / app_id
        stamp = extract_root / ".faber-bench-sha256"
        tree_stamp = extract_root / ".faber-bench-tree-sha256"
        needs_extract = (
            not extract_root.is_dir()
            or not stamp.is_file()
            or stamp.read_text(encoding="utf-8").strip() != actual_sha
        )
        if not needs_extract:
            actual_tree = _tree_sha256(extract_root)
            if not tree_stamp.is_file() or tree_stamp.read_text(encoding="utf-8").strip() != actual_tree:
                if offline:
                    raise RuntimeError(
                        f"Offline mode: extracted cache for {app_id} failed integrity check (modified or missing tree stamp)"
                    )
                needs_extract = True
        if needs_extract:
            tmp_dir = cache_dir / "extracted" / f".{app_id}.tmp.{os.getpid()}"
            if tmp_dir.exists():
                shutil.rmtree(tmp_dir)
            safe_extract_zip(archive_path, tmp_dir)
            (tmp_dir / ".faber-bench-sha256").write_text(actual_sha + "\n", encoding="utf-8")
            (tmp_dir / ".faber-bench-tree-sha256").write_text(_tree_sha256(tmp_dir) + "\n", encoding="utf-8")
            if extract_root.exists():
                shutil.rmtree(extract_root)
            tmp_dir.replace(extract_root)
        return extract_root

    if source_type == "git":
        repo_dir = cache_dir / "repos" / app_id
        commit = str(app["commit"]).strip()
        just_cloned = False
        if not (repo_dir / ".git").exists():
            if offline:
                raise RuntimeError(f"Offline mode: missing cached repo {repo_dir}")
            repo_dir.parent.mkdir(parents=True, exist_ok=True)
            _run_git_safe(["clone", "--filter=blob:none", "--no-checkout", str(app["url"]), str(repo_dir)])
            just_cloned = True
        head_proc = subprocess.run(
            ["git", "-c", "core.hooksPath=/dev/null", "-C", str(repo_dir), "rev-parse", "--verify", "HEAD"],
            capture_output=True,
            text=True,
            check=False,
        )
        cur_head = head_proc.stdout.strip() if head_proc.returncode == 0 else ""
        needs_checkout = just_cloned or _git_worktree_empty(repo_dir) or cur_head != commit
        if needs_checkout:
            if offline:
                raise RuntimeError(
                    f"Offline mode: cached repo {app_id} not checked out at pinned {commit} (head={cur_head or 'none'})"
                )
            if not just_cloned and not _git_worktree_empty(repo_dir):
                _verify_git_clean(repo_dir, app_id, commit=None)
            proc = subprocess.run(
                ["git", "-c", "core.hooksPath=/dev/null", "-C", str(repo_dir), "checkout", "--detach", commit],
                capture_output=True,
                text=True,
                check=False,
            )
            if proc.returncode != 0:
                _run_git_safe(["fetch", "origin", commit], cwd=repo_dir)
                _run_git_safe(["checkout", "--detach", commit], cwd=repo_dir)
        _verify_git_clean(repo_dir, app_id, commit)
        return repo_dir

    raise ValueError(f"Unsupported sourceType {source_type!r} for app {app_id}")


def _glob_to_regex_match(rel_posix: str, pattern: str) -> bool:
    """Match a POSIX relative path against a glob supporting `**/` segments."""
    pat = pattern.replace("\\", "/").lstrip("./")
    if pat.endswith("/**"):
        prefix = pat[:-3]
        if rel_posix == prefix or rel_posix.startswith(prefix + "/"):
            return True
    # Normalize `**/foo` to match both `foo` and `a/b/foo`.
    candidates = [pat]
    if "**/" in pat:
        candidates.append(pat.replace("**/", ""))
    for cand in candidates:
        if fnmatch.fnmatchcase(rel_posix, cand):
            return True
    parts = pat.split("/**/")
    if len(parts) == 2:
        left, right = parts
        if rel_posix.startswith(left + "/"):
            tail = rel_posix[len(left) + 1 :]
            if fnmatch.fnmatchcase(tail, right) or any(
                fnmatch.fnmatchcase("/".join(tail.split("/")[i:]), right)
                for i in range(len(tail.split("/")))
            ):
                return True
    return False


def matches_any_glob(rel_posix: str, globs: Sequence[str]) -> bool:
    return any(_glob_to_regex_match(rel_posix, g) for g in globs)


def is_token_rule(rule_id: str, severity: str = "error") -> bool:
    """Split precision hits into token-rule hits vs HIG/correctness findings."""
    if rule_id == "linux.tokens.named-colors":
        return severity.lower() == "info"
    return (
        rule_id in ("TOK-001", "TOK-002")
        or rule_id.endswith(".layout.tokens")
        or rule_id.endswith(".color.semantic")
    )


def collect_app_files(
    app_root: Path,
    platform: str,
    subpaths: Sequence[str],
    exclude_globs: Sequence[str],
) -> Tuple[List[Path], List[Path]]:
    """Collect allowed source files under `subpaths` excluding `exclude_globs` and tests."""
    root_resolved = app_root.resolve()
    allowed_exts = PLATFORM_EXTENSIONS[platform]
    effective_subpaths = list(subpaths) if subpaths else ["."]
    guard_dirs: List[Path] = []
    seen_files: set[Path] = set()
    files: List[Path] = []

    for raw_sp in effective_subpaths:
        sp_path = (root_resolved / raw_sp).resolve()
        try:
            sp_path.relative_to(root_resolved)
        except ValueError as exc:
            raise ValueError(f"Subpath escapes app root: {raw_sp!r}") from exc
        if not sp_path.exists():
            raise FileNotFoundError(f"Configured subpath not found in {app_root}: {raw_sp!r}")
        if sp_path.is_dir():
            guard_dirs.append(sp_path)
        for cand in walk_files(sp_path, manifest_dir=root_resolved):
            if cand.suffix.lower() not in allowed_exts:
                continue
            rel = cand.resolve().relative_to(root_resolved).as_posix()
            if matches_any_glob(rel, exclude_globs):
                continue
            if is_test_file(cand, root=root_resolved):
                continue
            resolved = cand.resolve()
            if resolved not in seen_files:
                seen_files.add(resolved)
                files.append(resolved)

    files.sort(key=lambda p: p.as_posix())
    return files, guard_dirs


def _group_precision_findings(findings: Sequence[Dict[str, Any]]) -> Dict[str, Any]:
    hig_total = 0
    token_total = 0
    info_total = 0
    blocking_total = 0
    sev_rank = {"info": 0, "warning": 1, "error": 2}
    by_rule: Dict[Tuple[str, str], Dict[str, Any]] = {}
    for item in findings:
        rid = str(item.get("ruleId") or "UNKNOWN")
        sev = str(item.get("severity") or "error").lower()
        tok = is_token_rule(rid, sev)
        if tok:
            token_total += 1
        else:
            hig_total += 1
        if sev == "info":
            info_total += 1
        else:
            blocking_total += 1
        bucket = "tokenRule" if tok else "higCorrectness"
        rkey = (rid, bucket)
        entry = by_rule.get(rkey)
        if entry is None:
            entry = {
                "ruleId": rid,
                "bucket": bucket,
                "severity": sev,
                "count": 0,
                "infoCount": 0,
                "blockingCount": 0,
                "samples": [],
            }
            by_rule[rkey] = entry
        elif sev_rank.get(sev, 2) > sev_rank.get(entry["severity"], 0):
            entry["severity"] = sev
        entry["count"] += 1
        if sev == "info":
            entry["infoCount"] += 1
        else:
            entry["blockingCount"] += 1
        sample = {
            "path": str(item.get("path") or ""),
            "line": int(item.get("line") or 0),
            "snippet": str(item.get("snippet") or "")[:180],
            "message": str(item.get("message") or "")[:220],
            "severity": sev,
        }
        samples = entry["samples"]
        if len(samples) < SAMPLE_LIMIT:
            samples.append(sample)
        elif sev != "info":
            for idx, existing in enumerate(samples):
                if existing.get("severity") == "info":
                    samples[idx] = sample
                    break
    sorted_rules = sorted(by_rule.values(), key=lambda r: (-r["count"], r["ruleId"], r["bucket"]))
    return {
        "totalFindings": len(findings),
        "blockingFindings": blocking_total,
        "infoFindings": info_total,
        "higCorrectnessFindings": hig_total,
        "tokenRuleFindings": token_total,
        "adjudicationStatus": "unadjudicated-candidate-fp",
        "byRule": sorted_rules,
    }


def _collect_asset_summary(app_root: Path, platform: str) -> Dict[str, Any]:
    """Run Faber's asset gate for `platform`, distinguishing INFRA and missing families from real failures."""
    try:
        report = audit_assets(app_root, platform=platform)
    except Exception as exc:  # pragma: no cover - defensive runtime guard
        return {
            "status": "INFRA",
            "assetsFound": False,
            "iconBundles": [],
            "totalChecks": 0,
            "failCount": 0,
            "checks": [],
            "failChecks": [],
            "error": str(exc),
        }
    return _summarize_asset_report(report, app_root)


def _summarize_asset_report(report: Dict[str, Any], app_root: Path) -> Dict[str, Any]:
    checks = report.get("checks") or []
    infra_ids = {"ASSETS-PILLOW", "ASSETS-UNREADABLE"}
    if str(report.get("status") or "").upper() == "INFRA" or any(
        str(c.get("id") or "") in infra_ids for c in checks
    ):
        details = "; ".join(
            str(c.get("detail") or c.get("id") or "infra error")
            for c in checks
            if str(c.get("id") or "") in infra_ids or c.get("status") == "FAIL"
        )
        return {
            "status": "INFRA",
            "assetsFound": False,
            "iconBundles": [],
            "totalChecks": 0,
            "failCount": 0,
            "checks": [],
            "failChecks": [],
            "error": details or "Asset gate returned INFRA",
        }
    missing_only = bool(checks) and all(
        str(c.get("id") or "").endswith("-ASSETS-MISSING") or c.get("id") == "ASSETS-NONE"
        for c in checks
    )
    real_fails = [
        {
            "id": str(c.get("id") or ""),
            "status": str(c.get("status") or ""),
            "path": _safe_rel_path(str(c.get("path") or ""), app_root),
            "detail": str(c.get("detail") or "")[:240],
        }
        for c in checks
        if c.get("status") == "FAIL"
        and not str(c.get("id") or "").endswith("-ASSETS-MISSING")
        and c.get("id") != "ASSETS-NONE"
    ]
    icon_bundles = sorted(
        p.relative_to(app_root).as_posix()
        for p in app_root.rglob("*.icon")
        if p.is_dir()
    )
    return {
        "status": "NO_ASSETS" if missing_only else str(report.get("status") or "UNKNOWN"),
        "assetsFound": not missing_only,
        "iconBundles": icon_bundles,
        "totalChecks": 0 if missing_only else len(checks),
        "failCount": len(real_fails),
        "checks": [
            {
                "id": str(c.get("id") or ""),
                "status": str(c.get("status") or ""),
                "path": _safe_rel_path(str(c.get("path") or ""), app_root),
                "detail": str(c.get("detail") or "")[:240],
            }
            for c in checks
        ] if not missing_only else [],
        "failChecks": real_fails,
    }


def _safe_rel_path(raw: str, root: Path) -> str:
    if not raw:
        return ""
    try:
        return Path(raw).resolve().relative_to(root.resolve()).as_posix()
    except ValueError:
        return raw


def run_precision_for_app(
    app: Dict[str, Any],
    app_root: Path,
    platform: str,
    *,
    token_mode: str = "auto",
) -> Dict[str, Any]:
    """Run static precision audit + asset check for a single app/platform pair."""
    subpaths = list(app.get("subpathsByPlatform", {}).get(platform, app.get("subpaths", ["."])))
    exclude_globs = list(app.get("excludeGlobs", []))
    files, guard_dirs = collect_app_files(app_root, platform, subpaths, exclude_globs)
    if not files:
        raise RuntimeError(
            f"Zero scannable source files found for app={app['id']} platform={platform} subpaths={subpaths}"
        )

    t0 = time.monotonic()
    receipt = run_unified_audit(
        target_path=app_root,
        source_paths=files,
        platform=platform,
        static=True,
        live=False,
        strict=True,
        token_mode=token_mode,
        skip_surface_coverage=True,
    )
    findings = list(receipt.get("findings") or [])

    # Repo-level guards (e.g. SDK-004) are skipped by audit.py when source_paths
    # holds individual files, so run them once per subpath directory with parity.
    if platform in ("windows", "macos", "linux"):
        rule_meta = get_rule_metadata_map(platform)
        seen_keys = {
            (f.get("ruleId"), f.get("path"), int(f.get("line") or 0), f.get("message"))
            for f in findings
        }
        for gd in guard_dirs:
            for gf in _check_repo_level_guards(gd):
                enriched = _enrich_static_finding(gf, app_root, rule_meta)
                if enriched.get("path") and matches_any_glob(str(enriched["path"]), exclude_globs):
                    continue
                key = (
                    enriched.get("ruleId"),
                    enriched.get("path"),
                    int(enriched.get("line") or 0),
                    enriched.get("message"),
                )
                if key not in seen_keys:
                    seen_keys.add(key)
                    findings.append(enriched)

    elapsed = round(time.monotonic() - t0, 3)
    grouped = _group_precision_findings(findings)
    files_scanned = int((receipt.get("summary") or {}).get("filesScanned") or 0)
    if files_scanned == 0:
        raise RuntimeError(f"Audit scanned 0 files for app={app['id']} platform={platform}")

    assets = _collect_asset_summary(app_root, platform) if app.get("checkAssets", True) else {
        "status": "SKIPPED",
        "assetsFound": False,
        "iconBundles": [],
        "totalChecks": 0,
        "failCount": 0,
        "checks": [],
        "failChecks": [],
    }

    pinned_ref = str(app["commit"]) if app["sourceType"] == "git" else f"sha256:{str(app['sha256'])[:12]}"
    return {
        "appId": str(app["id"]),
        "name": str(app.get("name") or app["id"]),
        "platform": platform,
        "sourceType": str(app["sourceType"]),
        "pinnedRef": pinned_ref,
        "subpaths": subpaths,
        "excludeGlobs": exclude_globs,
        "filesScanned": files_scanned,
        "scanSeconds": elapsed,
        "suppressedCount": int((receipt.get("summary") or {}).get("suppressedCount") or 0),
        "tokenMode": str(receipt.get("tokenMode") or token_mode),
        **grouped,
        "assets": assets,
    }


def apply_sabotage(content: str, sabotage: Dict[str, Any]) -> str:
    """Apply a deterministic anchor-verified single-defect mutation."""
    anchor = sabotage.get("anchor")
    replacement = sabotage.get("replacement")
    if not isinstance(anchor, str) or not anchor:
        raise ValueError(f"Sabotage {sabotage.get('id')!r} missing non-empty string 'anchor'")
    if not isinstance(replacement, str):
        raise ValueError(f"Sabotage {sabotage.get('id')!r} missing string 'replacement'")
    count = content.count(anchor)
    if count != 1:
        raise ValueError(
            f"Sabotage {sabotage.get('id')!r}: anchor matched {count} times (expected exactly 1)"
        )
    return content.replace(anchor, replacement, 1)


def _md_escape_cell(text: str) -> str:
    """Escape raw HTML/pipes/newlines for safe Markdown table cells."""
    return html.escape(text, quote=False).replace("|", "\\|").replace("\n", " ")


def compute_finding_delta(
    baseline_findings: Sequence[Dict[str, Any]],
    sabotaged_findings: Sequence[Dict[str, Any]],
) -> List[Dict[str, Any]]:
    """Return only newly excess findings per ruleId using 4-pass 1-for-1 matching.

    Matches exact (ruleId, path, line, snippet, message) first so unchanged findings
    (e.g. pre-existing L90) are consumed before newly introduced duplicates (e.g. L95),
    then falls back through line-shifted, reworded, and ruleId-only consumption so
    neither line shifts nor diagnostic rewording can inflate sabotage recall.
    """
    key_extractors = (
        lambda f: (
            str(f.get("ruleId") or ""),
            str(f.get("path") or ""),
            int(f.get("line") or 0),
            str(f.get("snippet") or "").strip(),
            str(f.get("message") or "").strip(),
        ),
        lambda f: (
            str(f.get("ruleId") or ""),
            str(f.get("path") or ""),
            str(f.get("snippet") or "").strip(),
            str(f.get("message") or "").strip(),
        ),
        lambda f: (
            str(f.get("ruleId") or ""),
            str(f.get("path") or ""),
            str(f.get("snippet") or "").strip(),
        ),
        lambda f: (str(f.get("ruleId") or ""),),
    )

    unmatched_base = list(baseline_findings)
    unmatched_sab = list(sabotaged_findings)
    for key_fn in key_extractors:
        base_counts = Counter(key_fn(f) for f in unmatched_base)
        next_sab: List[Dict[str, Any]] = []
        consumed_base = Counter()
        for item in unmatched_sab:
            k = key_fn(item)
            if base_counts[k] > 0:
                base_counts[k] -= 1
                consumed_base[k] += 1
            else:
                next_sab.append(item)
        next_base: List[Dict[str, Any]] = []
        for item in unmatched_base:
            k = key_fn(item)
            if consumed_base[k] > 0:
                consumed_base[k] -= 1
            else:
                next_base.append(item)
        unmatched_base = next_base
        unmatched_sab = next_sab

    return unmatched_sab


def evaluate_sabotage_result(
    sabotage: Dict[str, Any],
    baseline_findings: Sequence[Dict[str, Any]],
    sabotaged_findings: Sequence[Dict[str, Any]],
) -> Dict[str, Any]:
    """Score one sabotage strictly from newly introduced delta findings."""
    expected_rules = list(sabotage.get("expectedRules") or [])
    expected_set = set(expected_rules)
    new_findings = compute_finding_delta(baseline_findings, sabotaged_findings)
    killed = any(str(f.get("ruleId") or "") in expected_set for f in new_findings)
    killed_any_new = len(new_findings) > 0
    return {
        "id": str(sabotage["id"]),
        "platform": str(sabotage["platform"]),
        "app": str(sabotage["app"]),
        "targetFile": str(sabotage["targetFile"]),
        "category": str(sabotage.get("category") or "defect"),
        "gapKind": str(sabotage.get("gapKind") or "detectorGap"),
        "description": str(sabotage.get("description") or ""),
        "expectedRules": expected_rules,
        "baselineCount": len(baseline_findings),
        "sabotagedCount": len(sabotaged_findings),
        "newFindingCount": len(new_findings),
        "newFindings": [
            {
                "ruleId": str(f.get("ruleId") or ""),
                "severity": str(f.get("severity") or ""),
                "line": int(f.get("line") or 0),
                "snippet": str(f.get("snippet") or "")[:180],
                "message": str(f.get("message") or "")[:220],
            }
            for f in new_findings
        ],
        "killed": killed,
        "killedAnyNewFinding": killed_any_new,
        "blindSpot": not killed,
    }


def run_single_sabotage(
    sabotage: Dict[str, Any],
    app_root: Path,
    *,
    token_mode: str = "auto",
) -> Dict[str, Any]:
    """Execute one anchor-verified sabotage inside an isolated TemporaryDirectory."""
    rel_target = str(sabotage["targetFile"]).replace("\\", "/").lstrip("./")
    src_file = (app_root / rel_target).resolve()
    try:
        src_file.relative_to(app_root.resolve())
    except ValueError as exc:
        raise ValueError(f"Sabotage target escapes app root: {rel_target!r}") from exc
    if not src_file.is_file():
        raise FileNotFoundError(f"Sabotage {sabotage['id']}: target file not found: {rel_target}")

    platform = str(sabotage["platform"])
    original = src_file.read_text(encoding="utf-8")
    mutated = apply_sabotage(original, sabotage)
    if mutated == original:
        raise ValueError(f"Sabotage {sabotage['id']}: mutation produced no change")

    with tempfile.TemporaryDirectory(prefix=f"faber-sabotage-{sabotage['id']}-") as tmp:
        tmp_root = Path(tmp)
        tmp_file = tmp_root / rel_target
        tmp_file.parent.mkdir(parents=True, exist_ok=True)
        tmp_file.write_text(original, encoding="utf-8")

        base_receipt = run_unified_audit(
            target_path=tmp_root,
            source_paths=[tmp_file],
            platform=platform,
            static=True,
            live=False,
            strict=True,
            token_mode=token_mode,
            skip_surface_coverage=True,
        )
        base_scanned = int((base_receipt.get("summary") or {}).get("filesScanned") or 0)
        if base_scanned != 1:
            raise RuntimeError(
                f"Sabotage {sabotage['id']}: baseline audit scanned {base_scanned} files (expected 1)"
            )

        tmp_file.write_text(mutated, encoding="utf-8")
        sab_receipt = run_unified_audit(
            target_path=tmp_root,
            source_paths=[tmp_file],
            platform=platform,
            static=True,
            live=False,
            strict=True,
            token_mode=token_mode,
            skip_surface_coverage=True,
        )
        sab_scanned = int((sab_receipt.get("summary") or {}).get("filesScanned") or 0)
        if sab_scanned != 1:
            raise RuntimeError(
                f"Sabotage {sabotage['id']}: sabotaged audit scanned {sab_scanned} files (expected 1)"
            )

        return evaluate_sabotage_result(
            sabotage,
            base_receipt.get("findings") or [],
            sab_receipt.get("findings") or [],
        )


def _summarize_sabotages(results: Sequence[Dict[str, Any]]) -> Dict[str, Any]:
    by_plat: Dict[str, Dict[str, Any]] = {}
    for res in results:
        p = res["platform"]
        slot = by_plat.setdefault(p, {"platform": p, "killed": 0, "killedAnyNew": 0, "total": 0})
        slot["total"] += 1
        if res["killed"]:
            slot["killed"] += 1
        if res["killedAnyNewFinding"]:
            slot["killedAnyNew"] += 1
    for slot in by_plat.values():
        slot["killRate"] = round(slot["killed"] / slot["total"], 4) if slot["total"] else 0.0
    total = len(results)
    killed = sum(1 for r in results if r["killed"])
    killed_any = sum(1 for r in results if r["killedAnyNewFinding"])
    return {
        "total": total,
        "killed": killed,
        "killedAnyNew": killed_any,
        "killRate": round(killed / total, 4) if total else None,
        "byPlatform": [by_plat[k] for k in sorted(by_plat)],
        "blindSpots": [r for r in results if not r["killed"]],
    }


def _git_head_short(repo: Path) -> str:
    proc = subprocess.run(
        ["git", "-C", str(repo), "rev-parse", "--short=12", "HEAD"],
        capture_output=True,
        text=True,
        check=False,
    )
    return proc.stdout.strip() if proc.returncode == 0 else "unknown"


def render_markdown(report: Dict[str, Any]) -> str:
    lines: List[str] = []
    lines.append("# Faber First-Party Reference Precision & Sabotage Baseline Report")
    lines.append("")
    lines.append(f"- **Generated (UTC):** `{report['generatedAt']}`")
    lines.append(f"- **Faber commit:** `{report['faberCommit']}`")
    lines.append(f"- **Mode:** `{report['mode']}` | **Token mode:** `{report.get('tokenMode', 'auto')}` | **Platform filter:** `{report['platformFilter']}`")
    lines.append("- **Isolation:** Upstream apps fetched read-only into `~/.cache/faber-bench/` (zero upstream code vendored, zero hooks/build scripts run). Sabotages run on single-file copies inside `tempfile.TemporaryDirectory()`.")
    lines.append("")

    prec_rows = report.get("precision") or []
    sab_results = report.get("sabotages") or []
    sab_summary = report.get("sabotageSummary") or {}
    sab_by_plat = {row["platform"]: row for row in (sab_summary.get("byPlatform") or [])}
    sab_by_app_plat: Dict[Tuple[str, str], List[Dict[str, Any]]] = {}
    for sr in sab_results:
        sab_by_app_plat.setdefault((sr["app"], sr["platform"]), []).append(sr)

    lines.append("## Executive Scorecard")
    lines.append("")
    lines.append("| Platform | App | Pinned Ref | Files | Time (s) | Total Hits | Non-Token Hits (Candidate FPs) | Token-Rule Hits | Asset Fails | Sabotage Killed | Kill % |")
    lines.append("| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
    if prec_rows:
        for row in prec_rows:
            app_sabs = sab_by_app_plat.get((row["appId"], row["platform"]))
            if app_sabs:
                k_cnt = sum(1 for r in app_sabs if r["killed"])
                t_cnt = len(app_sabs)
                sab_cell = f"{k_cnt}/{t_cnt}"
                pct_cell = f"{(k_cnt / t_cnt) * 100:.1f}%"
            else:
                sab_cell = "n/a"
                pct_cell = "n/a"
            asset_cell = (
                f"{row['assets']['failCount']} ({len(row['assets'].get('iconBundles') or [])} .icon)"
                if row["assets"]["assetsFound"]
                else row["assets"]["status"]
            )
            lines.append(
                f"| `{row['platform']}` | `{row['appId']}` | `{row['pinnedRef'][:12]}` | "
                f"{row['filesScanned']} | {row['scanSeconds']:.2f} | {row['totalFindings']} | "
                f"{row['higCorrectnessFindings']} | {row['tokenRuleFindings']} | "
                f"{asset_cell} | {sab_cell} | {pct_cell} |"
            )
    else:
        for p, sab in sorted(sab_by_plat.items()):
            lines.append(
                f"| `{p}` | — | — | — | — | — | — | — | — | "
                f"{sab['killed']}/{sab['total']} | {sab['killRate'] * 100:.1f}% |"
            )
    if sab_summary.get("total"):
        plat_bits = ", ".join(
            f"`{row['platform']}`: {row['killed']}/{row['total']} ({row['killRate'] * 100:.1f}%)"
            for row in (sab_summary.get("byPlatform") or [])
        )
        lines.append("")
        lines.append(
            f"**Sabotage Rollup by Platform:** {plat_bits} — "
            f"**Total:** `{sab_summary['killed']}/{sab_summary['total']}` "
            f"(`{sab_summary['killRate'] * 100:.1f}%` exact expected-rule delta kill; "
            f"`{sab_summary['killedAnyNew']}/{sab_summary['total']}` triggered any new finding)."
        )
    elif report.get("mode") in ("all", "sabotage"):
        lines.append("")
        lines.append("**Sabotage Rollup:** `n/a` (no sabotage cases matched the selected platform filter).")
    lines.append("")
    lines.append("> **Adjudication note:** `Non-Token Hits (Candidate FPs)` counts all unmodified-source hits outside token rules (`TOK-001`/`TOK-002`/`*.layout.tokens`/`*.color.semantic`, plus non-blocking `info` `linux.tokens.named-colors` entries). These are **unadjudicated candidate FPs**, not confirmed false positives — some hits reflect real patterns in upstream sample code (for example, chained `.sheet` modifiers in Food Truck's `SocialFeedView.swift` or invalid alpha `rgba(0, 0, 0, 200)` in Loupe's CSS).")
    lines.append("")

    if prec_rows:
        lines.append("## Precision Baseline (Unmodified First-Party Source)")
        lines.append("")
        lines.append("Bucket definition: `tokenRule` = `TOK-001`, `TOK-002`, `*.layout.tokens`, `*.color.semantic`, and non-blocking `info` `linux.tokens.named-colors`. Everything else (including `error`/`warning` `linux.tokens.named-colors`) is `higCorrectness` (unadjudicated candidate FPs until triaged).")
        lines.append("")
        for row in prec_rows:
            lines.append(f"### `{row['appId']}` (`{row['platform']}`)")
            lines.append("")
            lines.append(f"- **Pinned ref:** `{row['pinnedRef']}`")
            lines.append(f"- **Subpaths:** `{', '.join(row['subpaths'])}`")
            if row["excludeGlobs"]:
                lines.append(f"- **Exclude globs:** `{', '.join(row['excludeGlobs'])}`")
            lines.append(
                f"- **Scanned:** `{row['filesScanned']}` files in `{row['scanSeconds']:.2f}s` | "
                f"**Total:** `{row['totalFindings']}` "
                f"(`{row['higCorrectnessFindings']}` non-token candidate FPs, `{row['tokenRuleFindings']}` token rules)"
            )
            assets = row["assets"]
            if assets.get("iconBundles"):
                lines.append(f"- **`.icon` bundles:** `{', '.join(assets['iconBundles'])}`")
            if assets["assetsFound"]:
                lines.append(
                    f"- **Asset gate:** status=`{assets['status']}`, checks=`{assets['totalChecks']}`, fails=`{assets['failCount']}`"
                )
            else:
                lines.append(f"- **Asset gate:** `{assets['status']}`")
            lines.append("")
            if row["byRule"]:
                lines.append("| Rule ID | Bucket | Severity | Count | Sample Locations (`path:line`) |")
                lines.append("| --- | --- | --- | ---: | --- |")
                for rule in row["byRule"]:
                    sample_bits = []
                    for s in rule["samples"][:SAMPLE_LIMIT]:
                        snip = s["snippet"].replace("|", "\\|").replace("\n", " ")[:70]
                        loc = f"`{s['path']}:{s['line']}`"
                        sample_bits.append(f"{loc} (`{snip}`)" if snip else loc)
                    sev_cell = (
                        f"{rule['severity']} ({rule['blockingCount']} blk / {rule['infoCount']} info)"
                        if rule.get("infoCount") and rule.get("blockingCount")
                        else str(rule["severity"])
                    )
                    lines.append(
                        f"| `{rule['ruleId']}` | `{rule['bucket']}` | `{sev_cell}` | "
                        f"{rule['count']} | {'<br>'.join(sample_bits)} |"
                    )
            else:
                lines.append("_Zero static findings._")
            lines.append("")
            if assets.get("failChecks"):
                lines.append("**Asset Gate Failures:**")
                lines.append("")
                for chk in assets["failChecks"][:10]:
                    lines.append(f"- `{chk['id']}` `{chk['path']}`: {chk['detail']}")
                lines.append("")

    sab_results = report.get("sabotages") or []
    if sab_results:
        lines.append("## Sabotage Recall Results (Exact Delta)")
        lines.append("")
        lines.append("| ID | Platform | App | Target File | Expected Rules | Base | New Delta | Killed | Any New |")
        lines.append("| --- | --- | --- | --- | --- | ---: | --- | --- | --- |")
        for r in sab_results:
            new_rules = ", ".join(f"`{nf['ruleId']}`" for nf in r["newFindings"]) or "—"
            exp_rules = ", ".join(f"`{er}`" for er in r["expectedRules"])
            lines.append(
                f"| `{r['id']}` | `{r['platform']}` | `{r['app']}` | `{r['targetFile']}` | "
                f"{exp_rules} | {r['baselineCount']} | {new_rules} | "
                f"{'YES' if r['killed'] else 'NO'} | {'YES' if r['killedAnyNewFinding'] else 'NO'} |"
            )
        lines.append("")

        blind_spots = sab_summary.get("blindSpots") or []
        lines.append("## Blind Spots (Survived Sabotages)")
        lines.append("")
        if blind_spots:
            lines.append("| ID | Platform | Gap Kind | Category | Expected Rules | Target File | Why It Matters |")
            lines.append("| --- | --- | --- | --- | --- | --- | --- |")
            for bs in blind_spots:
                exp_rules = ", ".join(f"`{er}`" for er in bs["expectedRules"])
                gap_kind = bs.get("gapKind") or "detectorGap"
                desc = _md_escape_cell(bs["description"])
                lines.append(
                    f"| `{bs['id']}` | `{bs['platform']}` | `{gap_kind}` | `{bs['category']}` | {exp_rules} | "
                    f"`{bs['targetFile']}` | {desc} |"
                )
        else:
            lines.append("_All sabotages were killed by their expected rules._")
        lines.append("")

        partials = []
        for r in sab_results:
            if not r["killed"]:
                continue
            fired = {nf["ruleId"] for nf in r["newFindings"]}
            missing = [er for er in r["expectedRules"] if er not in fired]
            if missing:
                partials.append((r, sorted(fired), missing))
        if partials:
            lines.append("## Partial Expected-Rule Matches")
            lines.append("")
            lines.append("| ID | Platform | Fired Rules | Missing Expected Rules | Note |")
            lines.append("| --- | --- | --- | --- | --- |")
            for r, fired, missing in partials:
                fired_str = ", ".join(f"`{x}`" for x in fired)
                miss_str = ", ".join(f"`{x}`" for x in missing)
                desc = _md_escape_cell(r["description"])
                lines.append(
                    f"| `{r['id']}` | `{r['platform']}` | {fired_str} | {miss_str} | {desc} |"
                )
            lines.append("")

    return "\n".join(lines).rstrip() + "\n"


def _load_json(path: Path) -> Dict[str, Any]:
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"Expected JSON object in {path}")
    return data


def _selected_platforms(platform_arg: str) -> set[str]:
    if platform_arg == "all":
        return set(SUPPORTED_PLATFORMS)
    return {platform_arg}


def run_benchmark(
    *,
    manifest_path: Path,
    sabotages_path: Path,
    cache_dir: Path,
    platform: str = "all",
    mode: str = "all",
    token_mode: str = "auto",
    offline: bool = False,
) -> Dict[str, Any]:
    manifest = _load_json(manifest_path)
    sab_doc = _load_json(sabotages_path)
    apps = list(manifest.get("apps") or [])
    apps_by_id = {str(a["id"]): a for a in apps}
    wanted_platforms = _selected_platforms(platform)

    fetched_roots: Dict[str, Path] = {}

    def get_root(app_id: str) -> Path:
        if app_id not in fetched_roots:
            fetched_roots[app_id] = fetch_app(apps_by_id[app_id], cache_dir, offline=offline)
        return fetched_roots[app_id]

    precision_results: List[Dict[str, Any]] = []
    if mode in ("all", "precision"):
        for app in apps:
            for plat in app.get("platforms") or []:
                if plat not in wanted_platforms:
                    continue
                root = get_root(str(app["id"]))
                precision_results.append(
                    run_precision_for_app(app, root, str(plat), token_mode=token_mode)
                )

    sabotage_results: List[Dict[str, Any]] = []
    if mode in ("all", "sabotage"):
        for sab in sab_doc.get("sabotages") or []:
            if str(sab["platform"]) not in wanted_platforms:
                continue
            app_id = str(sab["app"])
            if app_id not in apps_by_id:
                raise KeyError(f"Sabotage {sab['id']} references unknown app {app_id!r}")
            root = get_root(app_id)
            sabotage_results.append(run_single_sabotage(sab, root, token_mode=token_mode))

    report = {
        "schemaVersion": "1.0",
        "generatedAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "faberCommit": _git_head_short(REPO_ROOT),
        "mode": mode,
        "tokenMode": token_mode,
        "platformFilter": platform,
        "precision": precision_results,
        "sabotages": sabotage_results,
        "sabotageSummary": _summarize_sabotages(sabotage_results),
    }
    return report


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST)
    parser.add_argument("--sabotages", type=Path, default=DEFAULT_SABOTAGES)
    parser.add_argument("--cache-dir", type=Path, default=DEFAULT_CACHE_DIR)
    parser.add_argument("--platform", choices=("all", *SUPPORTED_PLATFORMS), default="all")
    parser.add_argument("--mode", choices=("all", "precision", "sabotage"), default="all")
    parser.add_argument("--token-mode", choices=("auto", "strict", "universal"), default="auto")
    parser.add_argument("--offline", action="store_true")
    parser.add_argument("--json", action="store_true", help="Print JSON report to stdout")
    parser.add_argument("--json-out", type=Path, default=None)
    parser.add_argument("--markdown-out", type=Path, default=None)
    args = parser.parse_args(argv)

    report = run_benchmark(
        manifest_path=args.manifest,
        sabotages_path=args.sabotages,
        cache_dir=args.cache_dir,
        platform=args.platform,
        mode=args.mode,
        token_mode=args.token_mode,
        offline=args.offline,
    )

    if args.json_out:
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        args.json_out.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    md = render_markdown(report)
    if args.markdown_out:
        args.markdown_out.parent.mkdir(parents=True, exist_ok=True)
        args.markdown_out.write_text(md, encoding="utf-8")

    if args.json:
        print(json.dumps(report, indent=2))
    else:
        print(md)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
