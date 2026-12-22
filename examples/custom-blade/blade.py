#!/usr/bin/env python3
"""Minimal reference Custom Blade (`example.checklist`) demonstrating the 5-method stdio contract."""
import json
import sys
from pathlib import Path

MANIFEST = json.loads((Path(__file__).with_name("blade.json")).read_text(encoding="utf-8"))


def handle(method: str, params: dict) -> dict:
    if method == "manifest":
        return MANIFEST
    if method == "match":
        p = str(params.get("path") or "")
        ok = p.endswith(".checklist") and ".." not in p and Path(p).is_file()
        return {"matches": ok, "confidence": 80 if ok else 0, "mediaType": "text/plain" if ok else ""}
    if method == "inspect":
        src = Path(str(params.get("sourcePath") or ""))
        if not src.is_file():
            return {"schema": "audit-receipt.v2", "source": MANIFEST["id"], "status": "SKIPPED", "exitCode": 3, "blocking": 0, "advisory": 0, "findings": [], "digest": "0" * 64}
        lines = src.read_text(encoding="utf-8", errors="replace").splitlines()
        unchecked = [i + 1 for i, ln in enumerate(lines) if ln.strip().startswith("- [ ]")]
        findings = [{"id": "CHK-OPEN", "anchor": f"ext:{MANIFEST['id']}:line-{n}", "severity": "advisory", "detail": f"Unchecked item at line {n}"} for n in unchecked]
        return {"schema": "audit-receipt.v2", "source": MANIFEST["id"], "status": "PASS", "exitCode": 0, "blocking": 0, "advisory": len(findings), "findings": findings, "digest": "0" * 64}
    if method == "render":
        pkt = params.get("packet") or {}
        return {
            "schema": "review-view.v1",
            "bladeId": MANIFEST["id"],
            "packetId": pkt.get("packetId", "pkt_local"),
            "revisionId": pkt.get("revisionId", "rev_1"),
            "surface": "generic",
            "compareMode": "single",
            "title": MANIFEST["displayName"],
            "subtitle": "Custom stdio JSON-RPC blade",
            "metrics": [],
            "items": [],
            "overlays": [],
            "controls": ["pin"],
        }
    if method == "edit":
        raise RuntimeError("editUnsupported")
    if method == "scar":
        return {"ok": False, "status": "ADVISORY", "detail": "Not implemented in example blade."}
    raise RuntimeError(f"Unknown method: {method}")


if __name__ == "__main__":
    for line in sys.stdin:
        if not line.strip():
            continue
        req = json.loads(line)
        try:
            res = handle(req["method"], req.get("params") or {})
            sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": req.get("id"), "result": res}) + "\n")
        except Exception as exc:
            sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": req.get("id"), "error": {"code": -32000, "message": str(exc)}}) + "\n")
        sys.stdout.flush()
