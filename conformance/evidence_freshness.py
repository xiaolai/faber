#!/usr/bin/env python3
"""SHA-bound visual/native receipt freshness checker (`AUD-STALE-EVIDENCE`).

Compares `visualEvidenceSha` in saved visual/matrix receipts against the current
git `HEAD` commit (`headSha`). When they differ AND tracked UI files changed
between `<visualEvidenceSha>..HEAD`, emits `AUD-STALE-EVIDENCE`.
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence

_SHA_RE = re.compile(r"^[0-9a-fA-F]{7,40}$")
_UI_EXTENSIONS = frozenset({
    ".swift", ".html", ".htm", ".css", ".ts", ".tsx", ".jsx",
    ".kt", ".ets", ".xaml", ".cs", ".rs", ".xcstrings", ".storyboard", ".xib",
})
_NON_UI_DIR_SEGMENTS = frozenset({
    "docs", "dev-docs", "tests", "test", "__tests__", "conformance",
})


def get_head_sha(repo: Path) -> Optional[str]:
    """Return full `git rev-parse HEAD` SHA, or `None` when not in a git repository."""
    if not repo.exists():
        return None
    cwd = repo if repo.is_dir() else repo.parent
    try:
        proc = subprocess.run(
            ["git", "-C", str(cwd), "rev-parse", "HEAD"],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if proc.returncode != 0:
        return None
    sha = proc.stdout.strip()
    return sha if _SHA_RE.fullmatch(sha) else None


def is_ui_file(rel_path: str) -> bool:
    """Return True if a repo-relative path can alter rendered UI or visual contracts."""
    norm = rel_path.replace("\\", "/").strip().lstrip("./")
    if not norm:
        return False
    p = Path(norm)
    parts_low = {part.lower() for part in p.parts}
    if p.name in ("faber.yaml", "DESIGN.md"):
        return True
    if any(part.endswith(".icon") or part.endswith(".xcassets") for part in p.parts):
        return True
    if parts_low & _NON_UI_DIR_SEGMENTS:
        return False
    if p.suffix.lower() in _UI_EXTENSIONS:
        return True
    return False


def discover_evidence_receipts(repo: Path, explicit_path: Optional[Path] = None) -> List[Path]:
    """Locate saved visual/matrix receipts under `contracts/proofs/*.json` and `.faber/snapshots/receipt.json`."""
    if explicit_path is not None:
        return [explicit_path] if explicit_path.is_file() else []
    root = repo if repo.is_dir() else repo.parent
    found: List[Path] = []
    proofs_dir = root / "contracts" / "proofs"
    if proofs_dir.is_dir():
        found.extend(sorted(p for p in proofs_dir.glob("*.json") if p.is_file()))
    snap_receipt = root / ".faber" / "snapshots" / "receipt.json"
    if snap_receipt.is_file():
        found.append(snap_receipt)
    return found


def _changed_files_between(repo: Path, base_sha: str, head_sha: str) -> Optional[List[str]]:
    if not _SHA_RE.fullmatch(base_sha) or not _SHA_RE.fullmatch(head_sha):
        return None
    cwd = repo if repo.is_dir() else repo.parent
    try:
        proc = subprocess.run(
            ["git", "-C", str(cwd), "diff", "--name-only", f"{base_sha}..{head_sha}"],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if proc.returncode != 0:
        return None
    return [line.strip() for line in proc.stdout.splitlines() if line.strip()]


def _extract_visual_sha(payload: Dict[str, Any], *, explicit: bool) -> Optional[str]:
    raw = payload.get("visualEvidenceSha")
    if raw is None and explicit:
        raw = payload.get("headSha")
    if isinstance(raw, str):
        cleaned = raw.strip()
        if _SHA_RE.fullmatch(cleaned):
            return cleaned
    return None


def check_evidence_freshness(
    repo: Path,
    *,
    evidence_receipt_path: Optional[Path] = None,
    strict: bool = False,
    require_full: bool = False,
) -> Dict[str, Any]:
    """Check whether saved visual/matrix receipts match current `headSha` over UI file diffs."""
    root = repo.resolve()
    root_dir = root if root.is_dir() else root.parent
    head_sha = get_head_sha(root_dir)
    receipts = discover_evidence_receipts(root_dir, explicit_path=evidence_receipt_path)

    stale_receipts: List[Dict[str, Any]] = []
    fresh_count = 0
    latest_visual_sha: Optional[str] = None
    unmeasured_reason: Optional[str] = None

    if evidence_receipt_path is not None and not receipts:
        unmeasured_reason = f"RECEIPT_NOT_FOUND:{evidence_receipt_path}"

    for receipt_path in receipts:
        try:
            payload = json.loads(receipt_path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if not isinstance(payload, dict):
            continue
        visual_sha = _extract_visual_sha(payload, explicit=(evidence_receipt_path is not None))
        if not visual_sha:
            continue
        latest_visual_sha = visual_sha
        if head_sha is None:
            unmeasured_reason = "NOT_A_GIT_REPO"
            continue
        if visual_sha.lower() == head_sha.lower() or head_sha.lower().startswith(visual_sha.lower()):
            fresh_count += 1
            continue
        changed = _changed_files_between(root_dir, visual_sha, head_sha)
        if changed is None:
            unmeasured_reason = "DIFF_UNAVAILABLE"
            continue
        changed_ui = [p for p in changed if is_ui_file(p)]
        try:
            rel = receipt_path.resolve().relative_to(root_dir).as_posix()
        except ValueError:
            rel = str(receipt_path)
        if changed_ui:
            stale_receipts.append({
                "receipt": rel,
                "visualEvidenceSha": visual_sha,
                "headSha": head_sha,
                "changedUIFiles": sorted(set(changed_ui)),
            })
        else:
            fresh_count += 1

    if stale_receipts:
        status = "STALE"
    elif fresh_count > 0:
        status = "FRESH"
    else:
        status = "UNMEASURED"

    findings: List[Dict[str, Any]] = []
    severity = "error" if (strict or require_full) else "warning"
    for item in stale_receipts:
        sample = ", ".join(item["changedUIFiles"][:5])
        suffix = f" (+{len(item['changedUIFiles']) - 5} more)" if len(item["changedUIFiles"]) > 5 else ""
        findings.append({
            "ruleId": "AUD-STALE-EVIDENCE",
            "legacyAlias": None,
            "source": "audit",
            "tier": "runtime",
            "severity": severity,
            "confidence": "measured",
            "message": (
                f"Visual evidence receipt '{item['receipt']}' was captured at "
                f"{item['visualEvidenceSha'][:7]}, but HEAD is {item['headSha'][:7]} "
                f"with {len(item['changedUIFiles'])} changed UI file(s): {sample}{suffix}."
            ),
            "path": item["receipt"],
            "line": 0,
            "snippet": item["visualEvidenceSha"][:12],
            "elementId": "",
            "officialCitation": None,
            "nativeFix": "Re-run `faber matrix` or `faber check --native` on HEAD to refresh visualEvidenceSha.",
        })

    return {
        "status": status,
        "headSha": head_sha,
        "visualEvidenceSha": latest_visual_sha,
        "receiptsChecked": fresh_count + len(stale_receipts),
        "staleReceipts": stale_receipts,
        "reason": unmeasured_reason,
        "findings": findings,
    }


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber visual receipt SHA freshness checker.")
    parser.add_argument("--repo", type=Path, required=True, help="Repository root directory")
    parser.add_argument("--evidence-receipt", type=Path, default=None, help="Explicit receipt JSON path")
    parser.add_argument("--strict", action="store_true", help="Treat AUD-STALE-EVIDENCE as error")
    parser.add_argument("--require-full", action="store_true", help="Treat AUD-STALE-EVIDENCE as error")
    parser.add_argument("--json", action="store_true", help="Emit JSON output")
    args = parser.parse_args(argv)

    result = check_evidence_freshness(
        args.repo,
        evidence_receipt_path=args.evidence_receipt,
        strict=args.strict,
        require_full=args.require_full,
    )
    if args.json:
        print(json.dumps(result, indent=2))
    else:
        print(
            f"EVIDENCE_FRESHNESS {result['status']}: "
            f"head={result['headSha'] or 'none'} "
            f"visual={result['visualEvidenceSha'] or 'none'} "
            f"stale={len(result['staleReceipts'])}"
        )
        for f in result["findings"]:
            print(f"WARNING: {f['ruleId']} ({f['severity']}) {f['path']}: {f['message']}")
    has_error = any(f["severity"] == "error" for f in result["findings"])
    return 1 if has_error else 0


if __name__ == "__main__":
    raise SystemExit(main())
