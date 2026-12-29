"""Shared 5-method Blade Protocol, manifest validator, and stdio JSON-RPC server loop."""

from __future__ import annotations

import hashlib
import json
import os
import re
import sys
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Sequence, Tuple

ANCHOR_SCHEMES = ("ui", "doc.v1", "code", "asset", "score", "video", "media", "ext")
VIEW_SURFACES = (
    "image",
    "icon-layers",
    "document",
    "diff-hunks",
    "score-staves",
    "timeline-lanes",
    "waveform",
    "generic",
)
COMPARE_MODES = ("single", "side-by-side", "overlay", "wipe", "a-b-audio", "structural", "playback")
UI_TIERS = ("tier0_ir", "tier1_html", "tier2_native")
BLADE_HOOKS = ("match", "inspect", "render", "edit", "scar")
INSPECTOR_FIELD_KINDS = ("text", "number", "boolean", "enum", "color", "badge", "anchor", "path")

_BLADE_ID_RE = re.compile(r"^[a-z][a-z0-9._-]{1,63}$")
_SECTION_ID_RE = re.compile(r"^[a-z][a-z0-9._-]{0,63}$")
_SEMVER_RE = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+(?:-[a-zA-Z0-9.-]+)?$")


class BladeError(Exception):
    """Structured fail-closed blade error."""

    def __init__(self, code: str, message: str, exit_code: int = 1) -> None:
        super().__init__(message)
        self.code = code
        self.message = message
        self.exit_code = exit_code


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def safe_rel_path(raw: str) -> bool:
    if not raw or raw.startswith("/") or "\x00" in raw or "\\" in raw:
        return False
    parts = raw.split("/")
    return not any(p in ("", ".", "..") for p in parts)


def validate_anchor_uri(uri: str) -> Tuple[bool, str]:
    """Basic structural guard mirroring Rust core/anchor validation."""
    if not uri or len(uri.encode("utf-8")) > 512:
        return False, "Anchor URI must be 1..512 UTF-8 bytes."
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in uri):
        return False, "Anchor URI must not contain control characters."
    if ":" not in uri:
        return False, "Anchor URI missing scheme separator ':'."
    scheme, rest = uri.split(":", 1)
    if scheme not in ANCHOR_SCHEMES:
        return False, f"Unsupported anchor scheme '{scheme}'."
    if scheme in ("code", "doc.v1"):
        target = rest.split(":", 1)[0].split("#", 1)[0]
        if target.startswith("/") or ".." in target.split("/"):
            return False, f"Path traversal denied in {scheme} anchor."
    if scheme == "video" and re.search(r"\d+\.\d+\.\.\d+\.\d+", rest):
        return False, "Floating-point timestamps are forbidden in video anchors; use num/den rationals."
    if scheme == "score" and re.search(r":m0(?::|$|\.\.)", rest):
        return False, "Music score measures are 1-indexed."
    return True, scheme


def _validate_inspector_schema(schema: Any) -> List[str]:
    errors: List[str] = []
    if not isinstance(schema, dict):
        return ["inspectorSchema must be an object."]
    allowed = {"schemaVersion", "title", "sections"}
    extra = sorted(set(schema.keys()) - allowed)
    if extra:
        errors.append(f"Unexpected inspectorSchema keys: {', '.join(extra)}")
    if "title" in schema and (not isinstance(schema["title"], str) or not (1 <= len(schema["title"]) <= 80)):
        errors.append("inspectorSchema.title must be 1..80 characters.")
    if "schemaVersion" in schema and not isinstance(schema["schemaVersion"], str):
        errors.append("inspectorSchema.schemaVersion must be a string.")
    sections = schema.get("sections")
    if not isinstance(sections, list):
        errors.append("inspectorSchema.sections must be an array.")
        return errors
    for s_idx, sec in enumerate(sections):
        if not isinstance(sec, dict):
            errors.append(f"inspectorSchema.sections[{s_idx}] must be an object.")
            continue
        sec_extra = sorted(set(sec.keys()) - {"id", "title", "fields"})
        if sec_extra:
            errors.append(f"Unexpected inspectorSchema.sections[{s_idx}] keys: {', '.join(sec_extra)}")
        sid = sec.get("id")
        if not isinstance(sid, str) or not _SECTION_ID_RE.match(sid):
            errors.append(f"Invalid inspectorSchema.sections[{s_idx}].id.")
        stitle = sec.get("title")
        if not isinstance(stitle, str) or not (1 <= len(stitle) <= 80):
            errors.append(f"inspectorSchema.sections[{s_idx}].title must be 1..80 characters.")
        fields = sec.get("fields")
        if not isinstance(fields, list):
            errors.append(f"inspectorSchema.sections[{s_idx}].fields must be an array.")
            continue
        for f_idx, fld in enumerate(fields):
            if not isinstance(fld, dict):
                errors.append(f"inspectorSchema.sections[{s_idx}].fields[{f_idx}] must be an object.")
                continue
            fld_allowed = {"key", "label", "kind", "readOnly", "unit", "min", "max", "options"}
            fld_extra = sorted(set(fld.keys()) - fld_allowed)
            if fld_extra:
                errors.append(f"Unexpected field keys in sections[{s_idx}].fields[{f_idx}]: {', '.join(fld_extra)}")
            key = fld.get("key")
            if not isinstance(key, str) or not (1 <= len(key) <= 64):
                errors.append(f"sections[{s_idx}].fields[{f_idx}].key must be 1..64 characters.")
            label = fld.get("label")
            if not isinstance(label, str) or not (1 <= len(label) <= 80):
                errors.append(f"sections[{s_idx}].fields[{f_idx}].label must be 1..80 characters.")
            if fld.get("kind") not in INSPECTOR_FIELD_KINDS:
                errors.append(f"sections[{s_idx}].fields[{f_idx}].kind must be one of {', '.join(INSPECTOR_FIELD_KINDS)}.")
            if "readOnly" in fld and not isinstance(fld["readOnly"], bool):
                errors.append(f"sections[{s_idx}].fields[{f_idx}].readOnly must be a boolean.")
            if "unit" in fld and (not isinstance(fld["unit"], str) or len(fld["unit"]) > 16):
                errors.append(f"sections[{s_idx}].fields[{f_idx}].unit must be a string <= 16 chars.")
            for bound in ("min", "max"):
                if bound in fld and (isinstance(fld[bound], bool) or not isinstance(fld[bound], (int, float))):
                    errors.append(f"sections[{s_idx}].fields[{f_idx}].{bound} must be a number.")
            if "options" in fld and (not isinstance(fld["options"], list) or not all(isinstance(o, str) for o in fld["options"])):
                errors.append(f"sections[{s_idx}].fields[{f_idx}].options must be an array of strings.")
    return errors


def _validate_actions(actions: Any) -> List[str]:
    errors: List[str] = []
    if not isinstance(actions, list):
        return ["actions must be an array."]
    allowed = {"id", "label", "hook", "shortcut", "description", "dryRunDefault", "destructive", "paramsSchema"}
    for idx, act in enumerate(actions):
        if not isinstance(act, dict):
            errors.append(f"actions[{idx}] must be an object.")
            continue
        extra = sorted(set(act.keys()) - allowed)
        if extra:
            errors.append(f"Unexpected actions[{idx}] keys: {', '.join(extra)}")
        aid = act.get("id")
        if not isinstance(aid, str) or not _BLADE_ID_RE.match(aid):
            errors.append(f"Invalid actions[{idx}].id.")
        label = act.get("label")
        if not isinstance(label, str) or not (1 <= len(label) <= 80):
            errors.append(f"actions[{idx}].label must be 1..80 characters.")
        if act.get("hook") not in BLADE_HOOKS:
            errors.append(f"actions[{idx}].hook must be one of {', '.join(BLADE_HOOKS)}.")
        if "shortcut" in act and (not isinstance(act["shortcut"], str) or len(act["shortcut"]) > 32):
            errors.append(f"actions[{idx}].shortcut must be a string <= 32 chars.")
        if "description" in act and (not isinstance(act["description"], str) or len(act["description"]) > 240):
            errors.append(f"actions[{idx}].description must be a string <= 240 chars.")
        for bkey in ("dryRunDefault", "destructive"):
            if bkey in act and not isinstance(act[bkey], bool):
                errors.append(f"actions[{idx}].{bkey} must be a boolean.")
        if "paramsSchema" in act and not isinstance(act["paramsSchema"], dict):
            errors.append(f"actions[{idx}].paramsSchema must be an object.")
    return errors


def validate_blade_manifest(manifest: Dict[str, Any]) -> List[str]:
    """Validate a blade.json dict against blade.v1.schema.json rules."""
    errors: List[str] = []
    optional_top = {"conformanceProfiles", "uiTier", "inspectorSchema", "actions"}
    required_top = {
        "schemaVersion", "id", "version", "displayName", "transport", "match",
        "anchorSchemes", "capabilities", "quotaPolicy", "permissions",
    }
    allowed_top = required_top | optional_top
    extra = sorted(set(manifest.keys()) - allowed_top)
    if extra:
        errors.append(f"Unexpected top-level keys: {', '.join(extra)}")
    for key in sorted(required_top):
        if key not in manifest:
            errors.append(f"Missing required key '{key}'.")
    if manifest.get("schemaVersion") != "1.0":
        errors.append("schemaVersion must be '1.0'.")
    bid = str(manifest.get("id") or "")
    if not _BLADE_ID_RE.match(bid):
        errors.append(f"Invalid blade id '{bid}'.")
    ver = str(manifest.get("version") or "")
    if not _SEMVER_RE.match(ver):
        errors.append(f"Invalid semver version '{ver}'.")
    name = str(manifest.get("displayName") or "")
    if not (1 <= len(name) <= 80):
        errors.append("displayName must be 1..80 characters.")
    transport = manifest.get("transport")
    if not isinstance(transport, dict) or transport.get("kind") not in ("builtin", "stdio-jsonrpc"):
        errors.append("transport.kind must be 'builtin' or 'stdio-jsonrpc'.")
    elif transport.get("kind") == "stdio-jsonrpc":
        cmd = transport.get("command")
        if not isinstance(cmd, list) or not cmd or not all(isinstance(x, str) and x for x in cmd):
            errors.append("stdio-jsonrpc transport requires non-empty command array.")
    match = manifest.get("match")
    if not isinstance(match, dict) or not isinstance(match.get("priority"), int) or not (0 <= match["priority"] <= 1000):
        errors.append("match.priority must be an integer 0..1000.")
    schemes = manifest.get("anchorSchemes")
    if not isinstance(schemes, list) or not schemes or not all(s in ANCHOR_SCHEMES for s in schemes):
        errors.append("anchorSchemes must be a non-empty list of supported anchor schemes.")
    caps = manifest.get("capabilities")
    if not isinstance(caps, dict):
        errors.append("capabilities must be an object.")
    else:
        for flag in ("inspect", "edit", "scar", "stream"):
            if not isinstance(caps.get(flag), bool):
                errors.append(f"capabilities.{flag} must be a boolean.")
        if caps.get("renderIR") != "review-view.v1":
            errors.append("capabilities.renderIR must be 'review-view.v1'.")
    quota = manifest.get("quotaPolicy")
    if not isinstance(quota, dict):
        errors.append("quotaPolicy must be an object.")
    else:
        for qk in ("maxArtifactBytes", "maxFolderBytes"):
            if not isinstance(quota.get(qk), int) or quota[qk] < 1024:
                errors.append(f"quotaPolicy.{qk} must be integer >= 1024.")
    perms = manifest.get("permissions")
    if not isinstance(perms, dict):
        errors.append("permissions must be an object.")
    else:
        if perms.get("fs") not in ("read-packet-only", "none"):
            errors.append("permissions.fs must be 'read-packet-only' or 'none'.")
        for pk in ("network", "exec"):
            if not isinstance(perms.get(pk), bool):
                errors.append(f"permissions.{pk} must be a boolean.")
        if "execPaths" in perms and perms["execPaths"] is not None:
            ep = perms["execPaths"]
            if not isinstance(ep, list) or not all(
                isinstance(p, str) and p.startswith("/") and "\x00" not in p and "\n" not in p and "\r" not in p
                for p in ep
            ):
                errors.append("permissions.execPaths must be a list of absolute paths without NUL or newline characters.")
    if "uiTier" in manifest and manifest["uiTier"] not in UI_TIERS:
        errors.append(f"uiTier must be one of {', '.join(UI_TIERS)}.")
    if "inspectorSchema" in manifest:
        errors.extend(_validate_inspector_schema(manifest["inspectorSchema"]))
    if "actions" in manifest:
        errors.extend(_validate_actions(manifest["actions"]))
    return errors


def build_receipt(
    *,
    source: str,
    status: str,
    findings: List[Dict[str, Any]],
    summary: str = "",
    engine: Optional[str] = None,
) -> Dict[str, Any]:
    if status not in ("PASS", "FAIL", "SKIPPED"):
        raise ValueError(f"Invalid receipt status {status}")
    blocking = sum(1 for f in findings if f.get("severity") == "blocking")
    advisory = sum(1 for f in findings if f.get("severity") != "blocking")
    payload: Dict[str, Any] = {
        "schema": "audit-receipt.v2",
        "source": source,
        "status": status,
        "exitCode": 0 if status == "PASS" else (3 if status == "SKIPPED" else 1),
        "blocking": blocking,
        "advisory": advisory,
        "summary": summary,
        "findings": findings,
    }
    if engine is not None:
        payload["engine"] = engine
    digest = sha256_bytes(json.dumps(payload, sort_keys=True, separators=(",", ":")).encode("utf-8"))
    payload["digest"] = digest
    return payload


def build_review_view(
    *,
    blade_id: str,
    packet_id: str,
    revision_id: str,
    surface: str,
    compare_mode: str,
    title: str,
    subtitle: str = "",
    metrics: Optional[List[Dict[str, Any]]] = None,
    items: Optional[List[Dict[str, Any]]] = None,
    overlays: Optional[List[Dict[str, Any]]] = None,
    controls: Optional[List[str]] = None,
    patch_preview: Optional[Dict[str, Any]] = None,
    web_bundle: Optional[str] = None,
) -> Dict[str, Any]:
    if surface not in VIEW_SURFACES:
        raise ValueError(f"Unknown surface '{surface}'")
    if compare_mode not in COMPARE_MODES:
        raise ValueError(f"Unknown compareMode '{compare_mode}'")
    doc: Dict[str, Any] = {
        "schema": "review-view.v1",
        "bladeId": blade_id,
        "packetId": packet_id,
        "revisionId": revision_id,
        "surface": surface,
        "compareMode": compare_mode,
        "title": title,
        "subtitle": subtitle,
        "metrics": metrics or [],
        "items": items or [],
        "overlays": overlays or [],
        "controls": controls or [],
    }
    if patch_preview is not None:
        doc["patchPreview"] = patch_preview
    if web_bundle is not None:
        doc["webBundle"] = web_bundle
    return doc


def is_binary_spoof(head: bytes) -> bool:
    """Return True if header bytes look like a binary/executable/polyglot spoof rather than text/JSON."""
    if not head:
        return True
    if b"\x00" in head:
        return True
    binary_prefixes = (
        b"\x7fELF",
        b"\x89PNG\r\n\x1a\n",
        b"%PDF-",
        b"GIF8",
        b"\xff\xd8\xff",
        b"PK\x03\x04",
        b"\xfe\xed\xfa\xce",
        b"\xce\xfa\xed\xfe",
        b"\xfe\xed\xfa\xcf",
        b"\xcf\xfa\xed\xfe",
        b"\xca\xfe\xba\xbe",
        b"icns",
        b"RIFF",
        b"fLaC",
        b"MThd",
    )
    if head.startswith(binary_prefixes):
        return True
    if head.startswith(b"MZ") and len(head) >= 4:
        return True
    # Reject PNG/PDF polyglot markers embedded in early header bytes.
    if b"%PDF-" in head[:128] or b"\x89PNG\r\n\x1a\n" in head[:128]:
        return True
    return False


def is_valid_json_object_file(path: Path, required_any_keys: Sequence[str] = ()) -> bool:
    """Verify a JSON artifact is UTF-8 text (no binary spoof) and parses as a dict matching required keys."""
    head = read_header(path, 512)
    if is_binary_spoof(head):
        return False
    low = head.lower()
    if b"<script" in low:
        return False
    try:
        doc = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, ValueError):
        return False
    if not isinstance(doc, dict):
        return False
    if required_any_keys and not any(k in doc for k in required_any_keys):
        return False
    return True


def compute_trust_digest(blade_dir: Path, manifest: Dict[str, Any], base_root: Optional[Path] = None) -> Optional[str]:
    """Compute SHA-256 trust digest for the blade's transport executable matching BladeRegistry."""
    transport = manifest.get("transport") or {}
    cmd = transport.get("command") or []
    if transport.get("kind") != "stdio-jsonrpc" or not cmd:
        return None
    entry = str(cmd[-1])
    root = base_root or blade_dir
    candidates: List[Path] = []
    if entry.startswith("/"):
        candidates.append(Path(entry))
    else:
        candidates.append(root / entry)
        candidates.append(blade_dir / entry)
        candidates.append(blade_dir / Path(entry).name)
    for cand in candidates:
        if cand.is_file():
            return sha256_file(cand)
    return None


def read_header(path: Path, limit: int = 4096) -> bytes:
    with path.open("rb") as handle:
        return handle.read(limit)


def is_safe_input_file(path_str: str) -> Optional[Path]:
    if not path_str or "\x00" in path_str:
        return None
    p = Path(path_str)
    if not p.exists():
        return None
    if p.is_symlink():
        return None
    return p.resolve()


def run_stdio_blade(
    manifest: Dict[str, Any],
    handlers: Dict[str, Callable[[Dict[str, Any]], Dict[str, Any]]],
    argv: Optional[Sequence[str]] = None,
) -> int:
    """Serve either a single JSON-RPC call (`--call <method> --params <json>`) or stdio JSON-RPC loop."""
    args = list(sys.argv[1:] if argv is None else argv)
    if args and args[0] == "--manifest":
        print(json.dumps(manifest, indent=2))
        return 0
    if args and args[0] == "--call":
        if len(args) < 2:
            print(json.dumps({"ok": False, "code": "invalidRequest", "message": "Missing method name."}))
            return 2
        method = args[1]
        raw_params = "{}"
        if "--params" in args:
            idx = args.index("--params")
            if idx + 1 < len(args):
                raw_params = args[idx + 1]
        elif "--params-stdin" in args:
            raw_params = sys.stdin.read()
        try:
            params = json.loads(raw_params)
            if not isinstance(params, dict):
                raise ValueError("params must be a JSON object")
            if method == "manifest":
                result = manifest
            elif method not in handlers:
                raise BladeError("methodNotFound", f"Unknown blade method '{method}'.", exit_code=2)
            else:
                result = handlers[method](params)
            print(json.dumps(result, ensure_ascii=False))
            return 0
        except BladeError as exc:
            print(json.dumps({"ok": False, "code": exc.code, "message": exc.message}))
            return exc.exit_code
        except Exception as exc:
            print(json.dumps({"ok": False, "code": "failed", "message": str(exc)}))
            return 1

    # Line-delimited JSON-RPC 2.0 over stdin/stdout (process-isolated worker pool protocol).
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
            if not isinstance(method, str) or not isinstance(params, dict):
                raise BladeError("invalidRequest", "Invalid JSON-RPC request shape.")
            if method == "manifest":
                res = manifest
            elif method == "shutdown":
                _emit({"jsonrpc": "2.0", "id": req_id, "result": {"ok": True}})
                return 0
            elif method not in handlers:
                _emit({"jsonrpc": "2.0", "id": req_id, "error": {"code": -32601, "message": f"Unknown method '{method}'"}})
                continue
            else:
                res = handlers[method](params)
            _emit({"jsonrpc": "2.0", "id": req_id, "result": res})
        except BladeError as exc:
            _emit({"jsonrpc": "2.0", "id": req_id, "error": {"code": -32000, "message": exc.message, "data": {"code": exc.code}}})
        except Exception as exc:
            _emit({"jsonrpc": "2.0", "id": req_id, "error": {"code": -32603, "message": str(exc)}})
    return 0


def _emit(payload: Dict[str, Any]) -> None:
    sys.stdout.write(json.dumps(payload, ensure_ascii=False, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def check_scar_regex(pattern: str, root: Path) -> bool:
    compiled = re.compile(pattern)
    if root.is_file():
        return bool(compiled.search(root.read_text(encoding="utf-8", errors="replace")))
    for path in sorted(root.rglob("*")):
        if path.is_file() and not path.is_symlink():
            if compiled.search(path.read_text(encoding="utf-8", errors="replace")):
                return True
    return False


def stage_b_scar_check(
    issue: Dict[str, Any],
    fixture_bundle: Dict[str, Any],
    matcher: Callable[[Path, Dict[str, Any]], bool],
) -> Dict[str, Any]:
    mode = str(fixture_bundle.get("mode") or "check")
    if mode == "scaffold":
        return {
            "ok": True,
            "mode": "scaffold",
            "candidateRule": {
                "rule_id": issue.get("ruleId") or f"SCAR-{issue.get('id', 'NEW')[:8].upper()}",
                "blade_id": issue.get("bladeId") or "",
                "tier": "blade",
                "rule_tier": issue.get("ruleTier") or "project_rule",
                "detect": issue.get("detect") or "",
                "anchor": issue.get("anchor") or "",
                "note": issue.get("note") or "",
                "badRevisionId": issue.get("revisionId") or "",
            },
        }
    bad_path = fixture_bundle.get("badPath")
    good_path = fixture_bundle.get("goodPath")
    clean_path = fixture_bundle.get("cleanPath")
    rule = fixture_bundle.get("rule") or {}
    if not bad_path or not good_path:
        return {"ok": False, "status": "REJECTED", "detail": "badPath and goodPath are required for Stage B."}
    bad_hit = matcher(Path(bad_path), rule)
    good_hit = matcher(Path(good_path), rule)
    if not bad_hit:
        return {"ok": False, "status": "REJECTED", "detail": "bad fixture did not fail the candidate rule."}
    if good_hit:
        return {"ok": False, "status": "REJECTED", "detail": "good fixture still failed the candidate rule."}
    if not clean_path or not Path(clean_path).exists():
        return {"ok": False, "status": "REJECTED", "detail": "A clean corpus is required for 0 false positives."}
    if matcher(Path(clean_path), rule):
        return {"ok": False, "status": "REJECTED", "detail": "clean corpus false positive detected."}
    return {"ok": True, "status": "PROMOTABLE", "detail": "Stage B gate passed (bad failed, good passed, clean 0 FP)."}


def check_zip_ratio(path: Path, max_ratio: float = 100.0, max_total_bytes: int = 64 * 1024 * 1024) -> Tuple[bool, str]:
    """Protect against zip/MXL decompression bombs before extracting entries."""
    import zipfile

    try:
        with zipfile.ZipFile(path, "r") as zf:
            total_uncompressed = 0
            total_compressed = 0
            for info in zf.infolist():
                if info.file_size < 0 or ".." in Path(info.filename).parts or info.filename.startswith("/"):
                    return False, f"Unsafe archive member '{info.filename}'."
                total_uncompressed += info.file_size
                total_compressed += max(info.compress_size, 1)
                if total_uncompressed > max_total_bytes:
                    return False, f"Archive uncompressed size exceeds {max_total_bytes} bytes."
            if total_uncompressed / max(total_compressed, 1) > max_ratio:
                return False, f"Archive compression ratio exceeds {max_ratio}:1 bomb ceiling."
            return True, "ok"
    except zipfile.BadZipFile:
        return False, "Corrupt or invalid zip archive."
