#!/usr/bin/env python3
"""Custom Blade SDK: scaffold, validate, and run 5-method conformance tests on any Blade."""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence

_ROOT = Path(__file__).resolve().parents[2]
if str(_ROOT) not in sys.path:
    sys.path.insert(0, str(_ROOT))

from conformance.blades.protocol import validate_blade_manifest


def validate_manifest_file(path: Path) -> Dict[str, Any]:
    if not path.is_file():
        return {"ok": False, "errors": [f"Missing manifest: {path}"]}
    data = json.loads(path.read_text(encoding="utf-8"))
    errors = validate_blade_manifest(data)
    return {"ok": not errors, "id": data.get("id"), "errors": errors}


def init_blade(blade_id: str, dest_dir: Path, display_name: Optional[str] = None) -> Dict[str, Any]:
    dest_dir.mkdir(parents=True, exist_ok=True)
    manifest = {
        "schemaVersion": "1.0",
        "id": blade_id,
        "version": "0.1.0",
        "displayName": display_name or f"Custom Blade ({blade_id})",
        "transport": {
            "kind": "stdio-jsonrpc",
            "command": ["python3", "blade.py"],
            "timeoutMs": 10000,
        },
        "match": {"extensions": [".custom"], "mediaTypes": ["application/octet-stream"], "priority": 50},
        "anchorSchemes": ["ext"],
        "capabilities": {
            "inspect": True,
            "renderIR": "review-view.v1",
            "diff": ["structural"],
            "edit": False,
            "scar": False,
            "stream": False,
        },
        "quotaPolicy": {"maxArtifactBytes": 16777216, "maxFolderBytes": 268435456},
        "permissions": {"fs": "read-packet-only", "network": False, "exec": False},
        "conformanceProfiles": ["custom-v1"],
    }
    errors = validate_blade_manifest(manifest)
    if errors:
        return {"ok": False, "errors": errors, "exitCode": 2}
    (dest_dir / "blade.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    blade_py = '''#!/usr/bin/env python3
"""Custom Faber Blade scaffold implementing the 5-method stdio JSON-RPC contract."""
import json
import sys
from pathlib import Path

MANIFEST = json.loads((Path(__file__).with_name("blade.json")).read_text(encoding="utf-8"))

def handle(method, params):
    if method == "manifest":
        return MANIFEST
    if method == "match":
        p = str(params.get("path") or "")
        ok = p.endswith(".custom") and ".." not in p
        return {"matches": ok, "confidence": 80 if ok else 0, "mediaType": "application/octet-stream" if ok else ""}
    if method == "inspect":
        return {"schema": "audit-receipt.v2", "source": MANIFEST["id"], "status": "PASS", "exitCode": 0, "blocking": 0, "advisory": 0, "findings": [], "digest": "0" * 64}
    if method == "render":
        pkt = params.get("packet") or {}
        return {
            "schema": "review-view.v1",
            "bladeId": MANIFEST["id"],
            "packetId": pkt.get("packetId", "pkt_custom"),
            "revisionId": pkt.get("revisionId", "rev_1"),
            "surface": "generic",
            "compareMode": "single",
            "title": MANIFEST["displayName"],
            "subtitle": "Custom blade output",
            "metrics": [],
            "items": [],
            "overlays": [],
            "controls": ["pin"],
        }
    if method == "edit":
        raise RuntimeError("editUnsupported")
    if method == "scar":
        return {"ok": False, "status": "ADVISORY", "detail": "Custom scar hook not implemented."}
    raise RuntimeError(f"Unknown method: {method}")

def main():
    args = sys.argv[1:]
    if args and args[0] == "--call":
        method = args[1]
        params = json.loads(args[args.index("--params") + 1]) if "--params" in args else {}
        print(json.dumps(handle(method, params)))
        return 0
    for line in sys.stdin:
        if not line.strip():
            continue
        req = json.loads(line)
        try:
            res = handle(req["method"], req.get("params") or {})
            sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": req.get("id"), "result": res}) + "\\n")
        except Exception as exc:
            sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": req.get("id"), "error": {"code": -32000, "message": str(exc)}}) + "\\n")
        sys.stdout.flush()
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
'''
    script_path = dest_dir / "blade.py"
    script_path.write_text(blade_py, encoding="utf-8")
    script_path.chmod(0o755)
    return {"ok": True, "id": blade_id, "dir": str(dest_dir), "manifest": str(dest_dir / "blade.json"), "exitCode": 0}


def _rpc_call(cmd: List[str], cwd: Path, method: str, params: Dict[str, Any]) -> Dict[str, Any]:
    req = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}) + "\n"
    proc = subprocess.run(cmd, cwd=str(cwd), input=req, text=True, capture_output=True, timeout=10, check=False)
    if proc.returncode != 0:
        raise RuntimeError(f"Blade exited {proc.returncode}: {proc.stderr.strip()}")
    line = next((ln for ln in proc.stdout.splitlines() if ln.strip()), "")
    if not line:
        raise RuntimeError("Empty JSON-RPC response")
    payload = json.loads(line)
    if "error" in payload:
        raise RuntimeError(payload["error"].get("message", "RPC error"))
    return payload["result"]


def test_blade(blade_dir: Path, sample_path: Optional[Path] = None) -> Dict[str, Any]:
    manifest_path = blade_dir / "blade.json"
    validation = validate_manifest_file(manifest_path)
    if not validation["ok"]:
        return {"ok": False, "checks": [{"name": "manifest", "status": "FAIL", "detail": validation["errors"]}], "exitCode": 1}
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    cmd = list(manifest["transport"]["command"])
    # Resolve relative script path against either blade_dir or repo root.
    cwd = blade_dir if (blade_dir / cmd[-1]).exists() else _ROOT
    checks: List[Dict[str, Any]] = [{"name": "manifest", "status": "PASS"}]
    try:
        m_resp = _rpc_call(cmd, cwd, "manifest", {})
        checks.append({"name": "rpc.manifest", "status": "PASS" if m_resp.get("id") == manifest["id"] else "FAIL"})
        bad_match = _rpc_call(cmd, cwd, "match", {"path": "/nonexistent/../../escape.bin"})
        checks.append({"name": "rpc.match.negative", "status": "PASS" if not bad_match.get("matches") else "FAIL"})
        if sample_path and sample_path.exists():
            pos_match = _rpc_call(cmd, cwd, "match", {"path": str(sample_path)})
            checks.append({"name": "rpc.match.sample", "status": "PASS" if pos_match.get("matches") else "FAIL"})
            insp = _rpc_call(cmd, cwd, "inspect", {"sourcePath": str(sample_path)})
            checks.append({"name": "rpc.inspect", "status": "PASS" if insp.get("status") in ("PASS", "FAIL", "SKIPPED") else "FAIL"})
            rend = _rpc_call(cmd, cwd, "render", {"sourcePath": str(sample_path), "packet": {"packetId": "pkt_test", "revisionId": "rev_1"}})
            checks.append({"name": "rpc.render", "status": "PASS" if rend.get("schema") == "review-view.v1" else "FAIL"})
    except Exception as exc:
        checks.append({"name": "rpc", "status": "FAIL", "detail": str(exc)})
    ok = all(c["status"] == "PASS" for c in checks)
    return {"ok": ok, "id": manifest["id"], "checks": checks, "exitCode": 0 if ok else 1}


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber Custom Blade SDK")
    sub = parser.add_subparsers(dest="cmd", required=True)
    p_val = sub.add_parser("validate")
    p_val.add_argument("manifest", type=Path)
    p_init = sub.add_parser("init")
    p_init.add_argument("id")
    p_init.add_argument("--dir", type=Path, required=True)
    p_init.add_argument("--name")
    p_test = sub.add_parser("test")
    p_test.add_argument("dir", type=Path)
    p_test.add_argument("--sample", type=Path)
    args = parser.parse_args(argv)
    if args.cmd == "validate":
        res = validate_manifest_file(args.manifest)
        print(json.dumps(res, indent=2))
        return 0 if res["ok"] else 1
    if args.cmd == "init":
        res = init_blade(args.id, args.dir, args.name)
        print(json.dumps(res, indent=2))
        return int(res.get("exitCode", 0))
    res = test_blade(args.dir, args.sample)
    print(json.dumps(res, indent=2))
    return int(res.get("exitCode", 0))


if __name__ == "__main__":
    raise SystemExit(main())
