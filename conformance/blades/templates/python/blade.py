#!/usr/bin/env python3
"""Standalone Faber Python Plugin (`stdio-jsonrpc`) implementing all 5 universal hooks.

Hooks:
  - match:   Magic-byte fail-closed header sniffing (INV_CAPABILITY_FAIL_CLOSED)
  - inspect: Honest audit-receipt.v2 (PASS=0 / FAIL=1 / SKIPPED=3, SHA-256 digest)
  - render:  review-view.v1 declarative IR
  - edit:    Dry-run-first ReviewPatch with baseDigest conflict guard (INV_ZERO_SILENT_MUTATION)
  - scar:    Stage B scar check (bad fails, good passes, clean 0 FP)
"""

from __future__ import annotations

import hashlib
import json
import re
import sys
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple

MANIFEST: Dict[str, Any] = json.loads((Path(__file__).with_name("blade.json")).read_text(encoding="utf-8"))
MAGIC_HEADER = b"FABER-PLUGIN-V1"


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _safe_file(raw: str) -> Optional[Path]:
    if not raw or "\x00" in raw:
        return None
    path = Path(raw)
    if ".." in path.parts or not path.exists() or path.is_symlink() or not path.is_file():
        return None
    return path.resolve()


def _build_receipt(status: str, findings: List[Dict[str, Any]], summary: str = "") -> Dict[str, Any]:
    if status not in ("PASS", "FAIL", "SKIPPED"):
        raise ValueError(f"Unsupported receipt status: {status}")
    blocking = sum(1 for item in findings if item.get("severity") == "blocking")
    advisory = sum(1 for item in findings if item.get("severity") != "blocking")
    payload: Dict[str, Any] = {
        "schema": "audit-receipt.v2",
        "source": MANIFEST["id"],
        "status": status,
        "exitCode": 0 if status == "PASS" else (3 if status == "SKIPPED" else 1),
        "blocking": blocking,
        "advisory": advisory,
        "summary": summary,
        "findings": findings,
    }
    payload["digest"] = _sha256_bytes(json.dumps(payload, sort_keys=True, separators=(",", ":")).encode("utf-8"))
    return payload


def _has_valid_magic(path: Path) -> Tuple[bool, str]:
    try:
        with path.open("rb") as handle:
            head = handle.read(512)
    except OSError:
        return False, "unreadable"
    if not head or b"\x00" in head:
        return False, "binaryOrEmpty"
    if not head.startswith(MAGIC_HEADER):
        return False, "missingMagicHeader"
    if b"%PDF-" in head[:128] or b"\x89PNG\r\n\x1a\n" in head[:128]:
        return False, "polyglotRejected"
    return True, "ok"


def handle_match(params: Dict[str, Any]) -> Dict[str, Any]:
    path = _safe_file(str(params.get("path") or ""))
    if path is None:
        return {"matches": False, "confidence": 0, "mediaType": ""}
    valid_magic, _ = _has_valid_magic(path)
    if not valid_magic:
        return {"matches": False, "confidence": 0, "mediaType": ""}
    return {"matches": True, "confidence": 96, "mediaType": "application/x-faber-custom"}


def handle_inspect(params: Dict[str, Any]) -> Dict[str, Any]:
    path = _safe_file(str(params.get("sourcePath") or ""))
    if path is None:
        return _build_receipt("SKIPPED", [], "Source artifact missing or unreadable.")
    valid_magic, reason = _has_valid_magic(path)
    if not valid_magic:
        return _build_receipt(
            "FAIL",
            [{"id": "MAGIC-REJECTED", "anchor": f"ext:{MANIFEST['id']}:header", "severity": "blocking", "detail": reason}],
            "Magic-byte verification failed.",
        )
    lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    findings: List[Dict[str, Any]] = []
    for idx, line in enumerate(lines, 1):
        if "TODO:BLOCK" in line or "SCAR_FAIL" in line:
            findings.append(
                {
                    "id": "CUSTOM-BLOCKING-MARKER",
                    "anchor": f"ext:{MANIFEST['id']}:line-{idx}",
                    "severity": "blocking",
                    "detail": f"Blocking marker on line {idx}",
                }
            )
        elif "TODO:" in line:
            findings.append(
                {
                    "id": "CUSTOM-ADVISORY-TODO",
                    "anchor": f"ext:{MANIFEST['id']}:line-{idx}",
                    "severity": "advisory",
                    "detail": f"Advisory TODO on line {idx}",
                }
            )
    status = "FAIL" if any(f["severity"] == "blocking" for f in findings) else "PASS"
    return _build_receipt(status, findings, f"Inspected {len(lines)} lines.")


def handle_render(params: Dict[str, Any]) -> Dict[str, Any]:
    pkt = params.get("packet") or {}
    path = _safe_file(str(params.get("sourcePath") or ""))
    items: List[Dict[str, Any]] = []
    line_count = 0
    if path is not None:
        valid_magic, _ = _has_valid_magic(path)
        if valid_magic:
            lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
            line_count = len(lines)
            for idx, line in enumerate(lines[:50], 1):
                items.append(
                    {
                        "id": f"line-{idx}",
                        "kind": "text",
                        "anchor": f"ext:{MANIFEST['id']}:line-{idx}",
                        "text": line,
                    }
                )
    return {
        "schema": "review-view.v1",
        "bladeId": MANIFEST["id"],
        "packetId": str(pkt.get("packetId") or "pkt_local"),
        "revisionId": str(pkt.get("revisionId") or "rev_1"),
        "surface": "generic",
        "compareMode": "structural",
        "title": MANIFEST["displayName"],
        "subtitle": f"{line_count} line(s) parsed",
        "metrics": [{"id": "lines", "label": "Lines", "value": str(line_count), "status": "info"}],
        "items": items,
        "overlays": [],
        "controls": ["pin", "diff"],
    }


def handle_edit(params: Dict[str, Any]) -> Dict[str, Any]:
    path = _safe_file(str(params.get("sourcePath") or ""))
    if path is None:
        raise RuntimeError("notFound: sourcePath missing or unreadable")
    base_bytes = path.read_bytes()
    actual_digest = _sha256_bytes(base_bytes)
    expected = str(params.get("baseDigest") or "")
    if expected and expected != actual_digest:
        raise RuntimeError(f"conflict: stale baseDigest ({expected[:12]} != {actual_digest[:12]})")
    # Default strictly to dry-run preview (INV_ZERO_SILENT_MUTATION).
    dry_run = bool(params.get("dryRun", True)) and not bool(params.get("apply", False))
    if not dry_run:
        raise RuntimeError("applyRequiresHostCAS: commit edits through host CAS review.patch")
    note = str(params.get("note") or "Reviewed by Faber")
    before_text = base_bytes.decode("utf-8", errors="replace")
    after_text = before_text.rstrip("\n") + f"\n# {note}\n"
    candidate_digest = _sha256_bytes(after_text.encode("utf-8"))
    return {
        "ok": True,
        "bladeId": MANIFEST["id"],
        "dryRun": True,
        "mutatedSource": False,
        "op": str(params.get("op") or "appendNote"),
        "baseDigest": actual_digest,
        "candidateDigest": candidate_digest,
        "forwardPatch": {
            "anchor": f"ext:{MANIFEST['id']}:eof",
            "beforeText": before_text,
            "afterText": after_text,
            "fullText": after_text,
        },
        "reversePatch": {
            "anchor": f"ext:{MANIFEST['id']}:eof",
            "beforeText": after_text,
            "afterText": before_text,
            "fullText": before_text,
        },
    }


def _match_scar_rule(path: Path, rule: Dict[str, Any]) -> bool:
    pattern = str(rule.get("detect") or "SCAR_FAIL")
    compiled = re.compile(pattern)
    if path.is_file():
        return bool(compiled.search(path.read_text(encoding="utf-8", errors="replace")))
    for child in sorted(path.rglob("*")):
        if child.is_file() and not child.is_symlink():
            if compiled.search(child.read_text(encoding="utf-8", errors="replace")):
                return True
    return False


def handle_scar(params: Dict[str, Any]) -> Dict[str, Any]:
    issue = params.get("issue") or {}
    bundle = params.get("fixtureBundle") or {}
    mode = str(bundle.get("mode") or "check")
    if mode == "scaffold":
        return {
            "ok": True,
            "mode": "scaffold",
            "candidateRule": {
                "rule_id": issue.get("ruleId") or f"SCAR-{str(issue.get('id') or 'NEW')[:8].upper()}",
                "blade_id": MANIFEST["id"],
                "tier": "blade",
                "rule_tier": issue.get("ruleTier") or "project_rule",
                "detect": issue.get("detect") or "SCAR_FAIL",
                "anchor": issue.get("anchor") or f"ext:{MANIFEST['id']}:header",
                "note": issue.get("note") or "",
            },
        }
    bad_path = bundle.get("badPath")
    good_path = bundle.get("goodPath")
    clean_path = bundle.get("cleanPath")
    rule = bundle.get("rule") or {}
    if not bad_path or not good_path or not clean_path:
        return {"ok": False, "status": "REJECTED", "detail": "badPath, goodPath, and cleanPath are required for Stage B."}
    bad, good, clean = Path(bad_path), Path(good_path), Path(clean_path)
    if not bad.exists() or not good.exists() or not clean.exists():
        return {"ok": False, "status": "REJECTED", "detail": "All Stage B fixture paths must exist."}
    if not _match_scar_rule(bad, rule):
        return {"ok": False, "status": "REJECTED", "detail": "bad fixture did not fail the candidate rule."}
    if _match_scar_rule(good, rule):
        return {"ok": False, "status": "REJECTED", "detail": "good fixture still failed the candidate rule."}
    if _match_scar_rule(clean, rule):
        return {"ok": False, "status": "REJECTED", "detail": "clean corpus false positive detected."}
    return {"ok": True, "status": "PROMOTABLE", "detail": "Stage B passed (bad failed, good passed, clean 0 FP)."}


HANDLERS: Dict[str, Callable[[Dict[str, Any]], Dict[str, Any]]] = {
    "manifest": lambda _p: MANIFEST,
    "match": handle_match,
    "inspect": handle_inspect,
    "render": handle_render,
    "edit": handle_edit,
    "scar": handle_scar,
}


def main() -> int:
    args = sys.argv[1:]
    if args and args[0] == "--manifest":
        print(json.dumps(MANIFEST, indent=2))
        return 0
    if args and args[0] == "--call":
        if len(args) < 2 or args[1].startswith("--"):
            print(json.dumps({"ok": False, "code": "invalidRequest", "message": "Missing method name."}))
            return 2
        method = args[1]
        raw_params = "{}"
        if "--params" in args:
            idx = args.index("--params")
            if idx + 1 >= len(args):
                print(json.dumps({"ok": False, "code": "invalidRequest", "message": "Missing value for --params."}))
                return 2
            raw_params = args[idx + 1]
        try:
            params = json.loads(raw_params)
        except Exception as exc:
            print(json.dumps({"ok": False, "code": "invalidRequest", "message": f"Invalid --params JSON: {exc}"}))
            return 2
        if not isinstance(params, dict):
            print(json.dumps({"ok": False, "code": "invalidRequest", "message": "--params must decode to a JSON object."}))
            return 2
        if method not in HANDLERS:
            print(json.dumps({"ok": False, "code": "methodNotFound", "message": f"Unknown method '{method}'"}))
            return 2
        try:
            print(json.dumps(HANDLERS[method](params)))
            return 0
        except Exception as exc:
            print(json.dumps({"ok": False, "code": "failed", "message": str(exc)}))
            return 1

    for line in sys.stdin:
        text = line.strip()
        if not text:
            continue
        req_id: Any = None
        try:
            req = json.loads(text)
            req_id = req.get("id")
            method = req.get("method")
            params = req.get("params") or {}
            if method == "shutdown":
                sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": req_id, "result": {"ok": True}}) + "\n")
                sys.stdout.flush()
                return 0
            if method not in HANDLERS:
                sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": req_id, "error": {"code": -32601, "message": f"Unknown method '{method}'"}}) + "\n")
            else:
                result = HANDLERS[method](params)
                sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": req_id, "result": result}) + "\n")
        except Exception as exc:
            sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": req_id, "error": {"code": -32000, "message": str(exc)}}) + "\n")
        sys.stdout.flush()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
