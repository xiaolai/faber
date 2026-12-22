#!/usr/bin/env python3
"""Code & Diff Blade (`faber.code-diff`): unified diffs & source review with line-range anchors."""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path
from typing import Any, Dict, List

_ROOT = Path(__file__).resolve().parents[3]
if str(_ROOT) not in sys.path:
    sys.path.insert(0, str(_ROOT))

from conformance.blades.protocol import (
    BladeError,
    build_receipt,
    build_review_view,
    check_scar_regex,
    is_binary_spoof,
    is_safe_input_file,
    read_header,
    run_stdio_blade,
    safe_rel_path,
    sha256_bytes,
    stage_b_scar_check,
)

MANIFEST = json.loads((Path(__file__).with_name("blade.json")).read_text(encoding="utf-8"))
_SECRET_RE = re.compile(r"(?:sk-[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|ghp_[A-Za-z0-9]{36}|-----BEGIN (?:RSA|EC|OPENSSH) PRIVATE KEY-----)")
_FORCE_UNWRAP_RE = re.compile(r"\.unwrap\(\)|try!")
_DIFF_FILE_RE = re.compile(r"^\+\+\+\s+(?:b/)?(.+)$")
_HUNK_RE = re.compile(r"^@@\s+-\d+(?:,\d+)?\s+\+(\d+)(?:,(\d+))?\s+@@")


def _parse_diff_hunks(text: str, blob_sha: str) -> List[Dict[str, Any]]:
    hunks: List[Dict[str, Any]] = []
    current_file = "patch.diff"
    current: Dict[str, Any] | None = None
    for line in text.splitlines():
        fm = _DIFF_FILE_RE.match(line)
        if fm:
            candidate = fm.group(1).strip()
            if safe_rel_path(candidate):
                current_file = candidate
            continue
        hm = _HUNK_RE.match(line)
        if hm:
            if current:
                hunks.append(current)
            start = int(hm.group(1))
            count = int(hm.group(2) or "1")
            end = max(start, start + count - 1)
            current = {
                "kind": "hunk",
                "file": current_file,
                "startLine": start,
                "endLine": end,
                "header": line,
                "lines": [],
                "anchor": f"code:{current_file}:{start}-{end}@{blob_sha}",
            }
            continue
        if current is not None:
            current["lines"].append(line)
    if current:
        hunks.append(current)
    return hunks


def handle_match(params: Dict[str, Any]) -> Dict[str, Any]:
    p = is_safe_input_file(str(params.get("path") or ""))
    if p is None or not p.is_file():
        return {"matches": False, "confidence": 0, "mediaType": ""}
    head = read_header(p, 512)
    if is_binary_spoof(head):
        return {"matches": False, "confidence": 0, "mediaType": ""}
    try:
        head.decode("utf-8")
    except UnicodeDecodeError:
        return {"matches": False, "confidence": 0, "mediaType": ""}
    ext = p.suffix.lower()
    if ext in (".diff", ".patch"):
        return {"matches": True, "confidence": 96, "mediaType": "text/x-diff"}
    if ext in (".swift", ".rs", ".py", ".ts", ".js", ".go", ".c", ".h"):
        return {"matches": True, "confidence": 85, "mediaType": "text/plain"}
    return {"matches": False, "confidence": 0, "mediaType": ""}


def handle_inspect(params: Dict[str, Any]) -> Dict[str, Any]:
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    if p is None or not p.is_file():
        return build_receipt(source="faber.code-diff", status="SKIPPED", findings=[], summary="Source code/diff missing.")
    raw = p.read_bytes()
    blob_sha = sha256_bytes(raw)[:8]
    text = raw.decode("utf-8", errors="replace")
    rel_name = p.name if safe_rel_path(p.name) else "source.txt"
    findings: List[Dict[str, Any]] = []
    for ln_no, line in enumerate(text.splitlines(), 1):
        if _SECRET_RE.search(line):
            findings.append({
                "id": "CODE-SECRET-LEAK",
                "anchor": f"code:{rel_name}:{ln_no}@{blob_sha}",
                "severity": "blocking",
                "detail": "Potential secret/key material detected.",
            })
        if line.startswith("+") or p.suffix.lower() not in (".diff", ".patch"):
            if _FORCE_UNWRAP_RE.search(line) and "test" not in p.name.lower():
                findings.append({
                    "id": "CODE-UNWRAP",
                    "anchor": f"code:{rel_name}:{ln_no}@{blob_sha}",
                    "severity": "advisory",
                    "detail": "Unchecked unwrap()/try! detected; prefer explicit error handling.",
                })
    status = "FAIL" if any(f["severity"] == "blocking" for f in findings) else "PASS"
    return build_receipt(source="faber.code-diff", status=status, findings=findings, summary=f"{len(text.splitlines())} lines @ {blob_sha}")


def handle_render(params: Dict[str, Any]) -> Dict[str, Any]:
    packet = params.get("packet") or {}
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    items: List[Dict[str, Any]] = []
    metrics: List[Dict[str, Any]] = []
    subtitle = "Unified code diff"
    if p and p.is_file():
        raw = p.read_bytes()
        blob_sha = sha256_bytes(raw)[:8]
        text = raw.decode("utf-8", errors="replace")
        if p.suffix.lower() in (".diff", ".patch") or "@@ -" in text:
            hunks = _parse_diff_hunks(text, blob_sha)
            additions = sum(1 for ln in text.splitlines() if ln.startswith("+") and not ln.startswith("+++"))
            deletions = sum(1 for ln in text.splitlines() if ln.startswith("-") and not ln.startswith("---"))
            metrics = [
                {"id": "hunks", "label": "Hunks", "value": str(len(hunks)), "status": "info"},
                {"id": "added", "label": "Added", "value": f"+{additions}", "status": "pass"},
                {"id": "removed", "label": "Removed", "value": f"-{deletions}", "status": "info"},
            ]
            items = hunks[:80]
            subtitle = f"{len(hunks)} hunks · +{additions}/-{deletions} · @{blob_sha}"
        else:
            lines = text.splitlines()
            rel_name = p.name if safe_rel_path(p.name) else "source.txt"
            metrics = [
                {"id": "lines", "label": "Lines", "value": str(len(lines)), "status": "info"},
                {"id": "blob", "label": "Blob", "value": blob_sha, "status": "info"},
            ]
            items = [{
                "kind": "hunk",
                "file": rel_name,
                "startLine": 1,
                "endLine": min(len(lines), 120),
                "header": f"@@ -1,{min(len(lines), 120)} +1,{min(len(lines), 120)} @@ {rel_name}",
                "lines": [f" {ln}" for ln in lines[:120]],
                "anchor": f"code:{rel_name}:1-{max(1, min(len(lines), 120))}@{blob_sha}",
            }]
            subtitle = f"{len(lines)} lines · @{blob_sha}"
    return build_review_view(
        blade_id=MANIFEST["id"],
        packet_id=str(packet.get("packetId") or "pkt_local"),
        revision_id=str(packet.get("revisionId") or "rev_1"),
        surface="diff-hunks",
        compare_mode=str(params.get("viewMode") or "side-by-side"),
        title=p.name if p else "Code Diff",
        subtitle=subtitle,
        metrics=metrics,
        items=items,
        overlays=list(params.get("overlays") or []),
        controls=["pin-line-range", "split-diff", "patch-hunk", "promote-scar"],
    )


def handle_edit(params: Dict[str, Any]) -> Dict[str, Any]:
    """Optional reversible line-range dry-run patch (`replaceLines`)."""
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    if p is None or not p.is_file():
        raise BladeError("notFound", "Code source file missing.", exit_code=1)
    base_bytes = p.read_bytes()
    actual_digest = sha256_bytes(base_bytes)
    expected = str(params.get("baseDigest") or "")
    if expected and expected != actual_digest:
        raise BladeError("conflict", f"Stale baseDigest ({expected[:12]} != {actual_digest[:12]}).", exit_code=4)
    start_line = int(params.get("startLine") or 1)
    end_line = int(params.get("endLine") or start_line)
    replacement = str(params.get("replacement") if params.get("replacement") is not None else "")
    lines = base_bytes.decode("utf-8", errors="replace").splitlines(keepends=True)
    if start_line < 1 or end_line < start_line or end_line > max(len(lines), 1):
        raise BladeError("invalidRequest", f"Invalid line range {start_line}..{end_line}.", exit_code=2)
    old_slice = lines[start_line - 1 : end_line]
    new_lines = [ln + "\n" for ln in replacement.splitlines()]
    if replacement and not replacement.endswith("\n") and old_slice and not old_slice[-1].endswith("\n"):
        new_lines[-1] = new_lines[-1][:-1]
    updated = lines[: start_line - 1] + new_lines + lines[end_line:]
    after_text = "".join(updated)
    before_text = "".join(lines)
    return {
        "ok": True,
        "valid": True,
        "dryRun": bool(params.get("dryRun", True)),
        "mutatedSource": False,
        "baseDigest": actual_digest,
        "candidateDigest": sha256_bytes(after_text.encode("utf-8")),
        "forwardPatch": {
            "op": "replaceLines",
            "startLine": start_line,
            "endLine": end_line,
            "afterLines": replacement.splitlines(),
            "fullText": after_text,
        },
        "inversePatch": {
            "op": "replaceLines",
            "startLine": start_line,
            "endLine": start_line + max(len(new_lines) - 1, 0),
            "beforeLines": [x.rstrip("\r\n") for x in old_slice],
            "fullText": before_text,
        },
        "previewSummary": f"replaceLines {start_line}..{end_line} in {p.name}",
    }


def handle_scar(params: Dict[str, Any]) -> Dict[str, Any]:
    return stage_b_scar_check(
        params.get("issue") or {},
        params.get("fixtureBundle") or {},
        lambda path, rule: check_scar_regex(str(rule.get("detect") or ""), path) if rule.get("detect") else False,
    )


if __name__ == "__main__":
    raise SystemExit(
        run_stdio_blade(
            MANIFEST,
            {
                "match": handle_match,
                "inspect": handle_inspect,
                "render": handle_render,
                "edit": handle_edit,
                "scar": handle_scar,
            },
        )
    )
