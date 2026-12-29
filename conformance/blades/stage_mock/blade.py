#!/usr/bin/env python3
"""Stage Mocks Blade (`faber.stage-mock`): blade.v1 stdio-jsonrpc verifier for `stage.mock.v1` packets."""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional

_ROOT = Path(__file__).resolve().parents[3]
if str(_ROOT) not in sys.path:
    sys.path.insert(0, str(_ROOT))

from conformance.blades.protocol import (
    BladeError,
    build_receipt,
    build_review_view,
    check_scar_regex,
    is_safe_input_file,
    read_header,
    run_stdio_blade,
    sha256_file,
    stage_b_scar_check,
)

MANIFEST = json.loads((Path(__file__).with_name("blade.json")).read_text(encoding="utf-8"))
ALLOWED_EXTENSIONS = {".json", ".yaml", ".yml"}
MAX_FILE_BYTES = 1_048_576


def _find_faber_bin() -> Optional[str]:
    explicit = os.environ.get("FABER_CLI_BIN", "").strip()
    if explicit:
        explicit_path = os.path.abspath(explicit)
        if Path(explicit_path).is_file() and os.access(explicit_path, os.X_OK):
            return explicit_path
        # Fail closed when caller explicitly overrides FABER_CLI_BIN to a missing/non-executable path.
        return None
    for cand in (
        _ROOT / ".build" / "out" / "Products" / "Debug" / "faber",
        _ROOT / ".build" / "debug" / "faber",
        _ROOT / ".build" / "release" / "faber",
        _ROOT / ".build" / "arm64-apple-macosx" / "debug" / "faber",
        _ROOT / ".build" / "arm64-apple-macosx" / "release" / "faber",
        Path.home() / ".local" / "bin" / "faber",
    ):
        if cand.is_file() and os.access(cand, os.X_OK):
            return str(cand)
    return shutil.which("faber")


def _load_stage_doc(path: Path) -> Dict[str, Any]:
    try:
        st = path.stat()
    except OSError as exc:
        raise BladeError("invalidMedia", f"Failed to stat stage mock file: {exc}") from exc
    if not path.is_file():
        raise BladeError("invalidMedia", "Stage mock path must be a regular file.")
    if st.st_size == 0 or st.st_size > MAX_FILE_BYTES:
        raise BladeError("invalidMedia", "Stage mock file must be 1...1048576 bytes.")
    raw = path.read_bytes()
    if len(raw) == 0 or len(raw) > MAX_FILE_BYTES:
        raise BladeError("invalidMedia", "Stage mock file must be 1...1048576 bytes.")
    if b"<script" in raw.lower():
        raise BladeError("invalidMedia", "Rejected HTML/script payload inside stage mock.")
    try:
        if path.suffix.lower() in {".yaml", ".yml"}:
            out = subprocess.check_output(
                ["/usr/bin/ruby", "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.safe_load(File.read(ARGV[0])))", str(path)],
                stderr=subprocess.PIPE,
                timeout=10,
            )
            data = json.loads(out.decode("utf-8"))
        else:
            data = json.loads(raw.decode("utf-8"))
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired, OSError, UnicodeDecodeError, json.JSONDecodeError, RecursionError) as exc:
        raise BladeError("invalidMedia", f"Failed to parse stage mock document: {exc}") from exc
    if not isinstance(data, dict):
        raise BladeError("invalidMedia", "Stage mock root must be an object.")
    return data


def _run_native_validate(path: Path) -> Optional[Dict[str, Any]]:
    faber_bin = _find_faber_bin()
    if not faber_bin:
        return None
    try:
        proc = subprocess.run(
            [faber_bin, "stage", "validate", str(path), "--json"],
            capture_output=True,
            text=True,
            timeout=10,
        )
    except (FileNotFoundError, OSError, subprocess.SubprocessError):
        return None
    stdout = proc.stdout.strip()
    if stdout:
        try:
            parsed = json.loads(stdout)
        except json.JSONDecodeError:
            parsed = None
        if isinstance(parsed, dict):
            if "schemaCode" in parsed:
                return parsed
            if parsed.get("ok") is False and (parsed.get("error") or parsed.get("errors")):
                errs = list(parsed.get("errors") or [])
                if parsed.get("error"):
                    errs.insert(0, str(parsed["error"]))
                return {"ok": False, "errors": errs, "variantStats": list(parsed.get("variantStats") or [])}
    if proc.returncode != 0:
        detail = (proc.stderr.strip() or stdout or f"faber stage validate exited {proc.returncode}")
        return {"ok": False, "errors": [detail], "variantStats": []}
    return None


def handle_match(params: Dict[str, Any]) -> Dict[str, Any]:
    p = is_safe_input_file(str(params.get("path") or ""))
    if p is None or not p.is_file() or p.suffix.lower() not in ALLOWED_EXTENSIONS:
        return {"matches": False, "confidence": 0, "mediaType": ""}
    head = read_header(p, 4096)
    lower = head.lower()
    if b"<script" in lower or b"<html" in lower:
        return {"matches": False, "confidence": 0, "mediaType": ""}
    if b"stage.mock.v1" in head:
        return {"matches": True, "confidence": 95, "mediaType": "application/vnd.faber.stage-mock+json"}
    return {"matches": False, "confidence": 0, "mediaType": ""}


def handle_inspect(params: Dict[str, Any]) -> Dict[str, Any]:
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    if p is None or not p.is_file():
        return build_receipt(source="faber.stage-mock", status="SKIPPED", findings=[], summary="Stage mock source missing.")
    native = _run_native_validate(p)
    if native is None:
        return build_receipt(
            source="faber.stage-mock",
            status="SKIPPED",
            findings=[],
            summary="stage.mock.v1 validation unavailable: canonical 'faber stage validate' binary not found.",
            engine="faber-stage-kernel-unavailable",
        )
    errors = list(native.get("errors") or [])
    engine = "faber-stage-kernel"
    stats = list(native.get("variantStats") or [])
    ok = bool(native.get("ok"))
    status = "PASS" if ok else "FAIL"
    summary = f"stage.mock.v1 ({len(stats)} variants, {engine})"
    findings = [
        {
            "id": "STAGE-SCHEMA-INVALID",
            "anchor": "ui:stage:root@0.0,0.0,1.0,1.0",
            "severity": "blocking",
            "detail": str(msg),
        }
        for msg in errors
    ]
    return build_receipt(
        source="faber.stage-mock",
        status=status,
        findings=findings,
        summary=summary,
        engine=engine,
    )


def handle_render(params: Dict[str, Any]) -> Dict[str, Any]:
    packet = params.get("packet") or {}
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    doc = _load_stage_doc(p) if (p and p.is_file()) else {}
    digest = sha256_file(p) if (p and p.is_file()) else str((packet.get("sourceRef") or {}).get("digest") or "")
    variants = doc.get("variants") if isinstance(doc.get("variants"), list) else []
    active = str(doc.get("activeVariant") or (variants[0].get("id") if variants and isinstance(variants[0], dict) else "A"))
    return build_review_view(
        blade_id=MANIFEST["id"],
        packet_id=str(packet.get("packetId") or "pkt_stage"),
        revision_id=str(packet.get("revisionId") or "rev_1"),
        surface="document",
        compare_mode=str(params.get("viewMode") or "side-by-side"),
        title=str(doc.get("title") or (p.name if p else "Stage Mock")),
        subtitle=f"stage.mock.v1 · {len(variants)} variants · active {active}",
        metrics=[
            {"id": "variants", "label": "Variants", "value": str(len(variants)), "status": "info"},
            {"id": "active", "label": "Active", "value": active, "status": "pass"},
            {"id": "mode", "label": "Edit", "value": "Dry-run", "status": "info"},
        ],
        items=[
            {
                "kind": "stage-variant",
                "variantId": str(v.get("id") or ""),
                "label": str(v.get("label") or ""),
                "digest": digest,
                "anchor": f"ui:stage:{v.get('id') or 'A'}@0.0,0.0,1.0,1.0",
            }
            for v in variants
            if isinstance(v, dict)
        ],
        overlays=list(params.get("overlays") or []),
        controls=["variant", "theme", "locale", "export-preview", "promote-scar"],
    )


def handle_edit(_params: Dict[str, Any]) -> Dict[str, Any]:
    raise BladeError("editUnsupported", "Stage Mocks blade is dry-run/read-only; use 'faber stage export' to emit SwiftUI code.", exit_code=1)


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
