#!/usr/bin/env python3
"""Reference Custom Blade (`example.checklist`) implementing all 5 universal stdio JSON-RPC hooks."""

from __future__ import annotations

import hashlib
import json
import re
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional

MANIFEST = json.loads((Path(__file__).with_name("blade.json")).read_text(encoding="utf-8"))
CHECKLIST_MAGIC = b"CHECKLIST-V1"


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _safe_file(raw: str) -> Optional[Path]:
    if not raw or "\x00" in raw:
        return None
    p = Path(raw)
    if ".." in p.parts or not p.exists() or p.is_symlink() or not p.is_file():
        return None
    return p.resolve()


def _valid_checklist_header(p: Path) -> bool:
    try:
        with p.open("rb") as handle:
            head = handle.read(512)
    except OSError:
        return False
    if not head or b"\x00" in head:
        return False
    if b"%PDF-" in head[:128] or b"\x89PNG\r\n\x1a\n" in head[:128]:
        return False
    return head.startswith(CHECKLIST_MAGIC)


def _receipt(status: str, findings: List[Dict[str, Any]], summary: str) -> Dict[str, Any]:
    blocking = sum(1 for f in findings if f.get("severity") == "blocking")
    advisory = len(findings) - blocking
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


def _match_scar(path: Path, rule: Dict[str, Any]) -> bool:
    pattern = re.compile(str(rule.get("detect") or "SCAR_FAIL"))
    if path.is_file():
        return bool(pattern.search(path.read_text(encoding="utf-8", errors="replace")))
    return any(
        pattern.search(child.read_text(encoding="utf-8", errors="replace"))
        for child in sorted(path.rglob("*"))
        if child.is_file() and not child.is_symlink()
    )


def handle(method: str, params: Dict[str, Any]) -> Dict[str, Any]:
    if method == "manifest":
        return MANIFEST
    if method == "match":
        p = _safe_file(str(params.get("path") or ""))
        ok = p is not None and p.suffix.lower() == ".checklist" and _valid_checklist_header(p)
        return {"matches": ok, "confidence": 92 if ok else 0, "mediaType": "text/plain" if ok else ""}
    if method == "inspect":
        src = _safe_file(str(params.get("sourcePath") or ""))
        if src is None:
            return _receipt("SKIPPED", [], "Checklist file missing or unreadable.")
        if not _valid_checklist_header(src):
            return _receipt(
                "FAIL",
                [{"id": "CHK-MAGIC-REJECTED", "anchor": f"ext:{MANIFEST['id']}:header", "severity": "blocking", "detail": "Missing CHECKLIST-V1 header."}],
                "Invalid checklist header.",
            )
        lines = src.read_text(encoding="utf-8", errors="replace").splitlines()
        unchecked = [i + 1 for i, ln in enumerate(lines) if ln.strip().startswith("- [ ]")]
        findings = [
            {"id": "CHK-OPEN", "anchor": f"ext:{MANIFEST['id']}:line-{n}", "severity": "advisory", "detail": f"Unchecked item at line {n}"}
            for n in unchecked
        ]
        return _receipt("PASS", findings, f"Found {len(findings)} open item(s).")
    if method == "render":
        pkt = params.get("packet") or {}
        src = _safe_file(str(params.get("sourcePath") or ""))
        items: List[Dict[str, Any]] = []
        if src is not None and _valid_checklist_header(src):
            for idx, ln in enumerate(src.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
                if ln.strip().startswith("- ["):
                    items.append({"id": f"line-{idx}", "kind": "task", "anchor": f"ext:{MANIFEST['id']}:line-{idx}", "text": ln.strip()})
        return {
            "schema": "review-view.v1",
            "bladeId": MANIFEST["id"],
            "packetId": str(pkt.get("packetId") or "pkt_local"),
            "revisionId": str(pkt.get("revisionId") or "rev_1"),
            "surface": "generic",
            "compareMode": "structural",
            "title": MANIFEST["displayName"],
            "subtitle": f"{len(items)} checklist item(s)",
            "metrics": [{"id": "items", "label": "Items", "value": str(len(items)), "status": "info"}],
            "items": items,
            "overlays": [],
            "controls": ["pin", "diff"],
        }
    if method == "edit":
        src = _safe_file(str(params.get("sourcePath") or ""))
        if src is None:
            raise RuntimeError("notFound: sourcePath missing")
        raw = src.read_bytes()
        digest = _sha256_bytes(raw)
        expected = str(params.get("baseDigest") or "")
        if expected and expected != digest:
            raise RuntimeError(f"conflict: stale baseDigest ({expected[:12]} != {digest[:12]})")
        dry_run = bool(params.get("dryRun", True)) and not bool(params.get("apply", False))
        if not dry_run:
            raise RuntimeError("applyRequiresHostCAS: commit edits through host CAS review.patch")
        before = raw.decode("utf-8", errors="replace")
        after = before.replace("- [ ]", "- [x]", 1)
        if after == before:
            after = before.rstrip("\n") + "\n- [x] Reviewed\n"
        return {
            "ok": True,
            "bladeId": MANIFEST["id"],
            "dryRun": True,
            "mutatedSource": False,
            "op": "checkFirst",
            "baseDigest": digest,
            "candidateDigest": _sha256_bytes(after.encode("utf-8")),
            "forwardPatch": {"anchor": f"ext:{MANIFEST['id']}:line-1", "beforeText": before, "afterText": after},
            "reversePatch": {"anchor": f"ext:{MANIFEST['id']}:line-1", "beforeText": after, "afterText": before},
        }
    if method == "scar":
        bundle = params.get("fixtureBundle") or {}
        if str(bundle.get("mode") or "check") == "scaffold":
            return {"ok": True, "mode": "scaffold", "candidateRule": {"rule_id": "CHK-SCAR", "blade_id": MANIFEST["id"], "detect": "SCAR_FAIL"}}
        bad, good, clean = bundle.get("badPath"), bundle.get("goodPath"), bundle.get("cleanPath")
        rule = bundle.get("rule") or {}
        if not bad or not good or not clean:
            return {"ok": False, "status": "REJECTED", "detail": "badPath, goodPath, and cleanPath required."}
        if not _match_scar(Path(bad), rule):
            return {"ok": False, "status": "REJECTED", "detail": "bad fixture did not fail."}
        if _match_scar(Path(good), rule):
            return {"ok": False, "status": "REJECTED", "detail": "good fixture failed."}
        if _match_scar(Path(clean), rule):
            return {"ok": False, "status": "REJECTED", "detail": "clean corpus false positive."}
        return {"ok": True, "status": "PROMOTABLE", "detail": "Stage B passed."}
    raise RuntimeError(f"Unknown method: {method}")


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--manifest":
        print(json.dumps(MANIFEST, indent=2))
        raise SystemExit(0)
    for line in sys.stdin:
        if not line.strip():
            continue
        req = json.loads(line)
        try:
            if req.get("method") == "shutdown":
                sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": req.get("id"), "result": {"ok": True}}) + "\n")
                sys.stdout.flush()
                break
            res = handle(req["method"], req.get("params") or {})
            sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": req.get("id"), "result": res}) + "\n")
        except Exception as exc:
            sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": req.get("id"), "error": {"code": -32000, "message": str(exc)}}) + "\n")
        sys.stdout.flush()
