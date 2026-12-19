"""Tier 0: Schema validation & hash-locked Generated/DS.* provenance verifier."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
from typing import Any, Dict, List, Tuple
from urllib.parse import quote

from .core_adapter import evaluate
from .rules import Finding, make_finding

VALID_ARCHETYPES = frozenset(evaluate("schema-table", "VALID_ARCHETYPES"))

VALID_PLATFORMS = frozenset(evaluate("schema-table", "VALID_PLATFORMS"))

ALLOWED_UI_TOP_KEYS = frozenset(evaluate("schema-table", "ALLOWED_UI_TOP_KEYS"))

# Keys whose values may legitimately be string identifiers or booleans, never raw numbers
NUMERIC_EXEMPT_KEYS = frozenset(evaluate("schema-table", "NUMERIC_EXEMPT_KEYS"))

GENERATED_DS_NAMES = frozenset(evaluate("schema-table", "GENERATED_DS_NAMES"))


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def _scan_raw_numbers(obj: Any, path_prefix: str, file_str: str, findings: List[Finding], exempt: bool = False) -> None:
    """Recursively reject raw numeric literals in faber.ui.json."""
    if isinstance(obj, dict):
        for k, v in obj.items():
            child = f"{path_prefix}.{k}" if path_prefix else k
            _scan_raw_numbers(v, child, file_str, findings, exempt or k in NUMERIC_EXEMPT_KEYS)
    elif isinstance(obj, list):
        for idx, item in enumerate(obj):
            _scan_raw_numbers(item, f"{path_prefix}[{idx}]", file_str, findings, exempt)
    elif isinstance(obj, (int, float)) and evaluate("schema-number", True, isinstance(obj, bool), exempt):
        findings.append(
            make_finding(
                "SCHEMA-001",
                f"Raw numeric literal {obj!r} forbidden in faber.ui.json at '{path_prefix}' — reference a semantic token instead.",
                path=file_str,
                snippet=f"{path_prefix}: {obj!r}",
            )
        )


def validate_ui_ir(ui_path: Path) -> List[Finding]:
    findings: List[Finding] = []
    file_str = str(ui_path)
    try:
        data = json.loads(ui_path.read_text(encoding="utf-8"))
    except Exception as exc:
        findings.append(make_finding("SCHEMA-001", f"Failed to parse faber.ui.json: {exc}", path=file_str))
        return findings

    if not isinstance(data, dict):
        findings.append(make_finding("SCHEMA-001", "faber.ui.json root must be a JSON object.", path=file_str))
        return findings

    # Strict additionalProperties: false at top-level
    unknown_keys = sorted(set(data.keys()) - ALLOWED_UI_TOP_KEYS)
    for k in unknown_keys:
        findings.append(
            make_finding(
                "SCHEMA-001",
                f"Disallowed top-level property '{k}' in faber.ui.json (additionalProperties: false).",
                path=file_str,
                snippet=k,
            )
        )

    archetype = data.get("archetype")
    if not isinstance(archetype, str) or archetype not in VALID_ARCHETYPES:
        findings.append(
            make_finding(
                "SCHEMA-002",
                f"Invalid archetype '{archetype}'. Must be one of {sorted(VALID_ARCHETYPES)}.",
                path=file_str,
                snippet=f"archetype={archetype}",
            )
        )

    targets = data.get("targets", [])
    if isinstance(targets, str):
        targets = [targets]
    if isinstance(targets, list):
        non_mac = []
        for t in targets:
            issue = evaluate("schema-target", quote(str(archetype)) or "-", quote(str(t)) or "-")
            if issue & 2:
                non_mac.append(t)
            if issue & 1:
                findings.append(
                    make_finding(
                        "SCHEMA-002",
                        f"Unknown target platform '{t}' in faber.ui.json.",
                        path=file_str,
                    )
                )
        if non_mac:
            findings.append(
                make_finding(
                    "SCHEMA-002",
                    f"Archetype 'utility.menu-bar' is macOS-only; unsupported targets: {non_mac}.",
                    path=file_str,
                    snippet=f"targets={non_mac}",
                )
            )

    _scan_raw_numbers(data, "", file_str, findings)
    return findings


def verify_provenance(root: Path) -> Tuple[List[Finding], Dict[str, Any]]:
    """Verify faber.lock.json, Generated/DS.* SHA-256 hashes, and faber.ui.json schema."""
    findings: List[Finding] = []
    info: Dict[str, Any] = {
        "lockfile_found": False,
        "verified_files": {},
        "ui_ir_found": False,
    }

    ui_path = root / "faber.ui.json"
    if ui_path.is_file():
        info["ui_ir_found"] = True
        findings.extend(validate_ui_ir(ui_path))

    lock_path = root / "faber.lock.json"
    gen_dir = root / "Generated"

    # Collect any Generated/DS.* files present
    generated_files: List[Path] = []
    if gen_dir.is_dir():
        for p in sorted(gen_dir.rglob("*")):
            if p.is_file() and p.name in GENERATED_DS_NAMES:
                generated_files.append(p)

    if not lock_path.is_file():
        if evaluate("schema-lock", False, bool(generated_files), False, False) == 1:
            findings.append(
                make_finding(
                    "PROV-002",
                    "Generated/DS.* files exist without a faber.lock.json provenance lockfile.",
                    path=str(gen_dir),
                )
            )
        return findings, info

    info["lockfile_found"] = True
    try:
        lock_data = json.loads(lock_path.read_text(encoding="utf-8"))
    except Exception as exc:
        findings.append(make_finding("PROV-002", f"Corrupt faber.lock.json: {exc}", path=str(lock_path)))
        return findings, info

    record = lock_data if isinstance(lock_data, dict) else {}
    hash_map = record.get("generated") or record.get("files") or record.get("hashes")
    plan = evaluate("schema-lock", True, bool(generated_files), isinstance(lock_data, dict),
                    isinstance(hash_map, dict) and bool(hash_map))
    if plan == 2:
        findings.append(make_finding("PROV-002", "faber.lock.json must be a JSON object.", path=str(lock_path)))
        return findings, info
    if plan == 3:
        findings.append(
            make_finding(
                "PROV-002",
                "faber.lock.json missing non-empty 'generated' (or 'files'/'hashes') SHA-256 map.",
                path=str(lock_path),
            )
        )
        return findings, info

    # Check every entry recorded in lockfile
    for rel_path, expected_entry in hash_map.items():
        if isinstance(expected_entry, dict):
            expected_sha = str(expected_entry.get("sha256", ""))
        else:
            expected_sha = str(expected_entry)
        expected_sha = expected_sha.removeprefix("sha256:").strip().lower()
        target = root / rel_path
        internal = not Path(rel_path).is_absolute() and target.resolve().is_relative_to(root.resolve())
        exists = internal and target.is_file()
        actual_sha = sha256_file(target) if exists else None
        issue = evaluate("schema-entry", True, internal, exists, actual_sha == expected_sha)
        if issue == 2:
            findings.append(make_finding("PROV-001", f"Locked file '{rel_path}' must be inside the project.", path=str(lock_path)))
            continue
        if issue == 3:
            findings.append(
                make_finding(
                    "PROV-001",
                    f"Locked generated file '{rel_path}' is missing on disk.",
                    path=str(target),
                )
            )
            continue
        info["verified_files"][rel_path] = {
            "expected": expected_sha,
            "actual": actual_sha,
            "match": issue == 0,
        }
        if issue == 4:
            findings.append(
                make_finding(
                    "PROV-001",
                    f"Provenance hash mismatch for '{rel_path}': expected {expected_sha[:12]}..., got {actual_sha[:12]}... (manual edit of Generated/DS.* is forbidden).",
                    path=str(target),
                )
            )

    # Fail closed if any Generated/DS.* file on disk is NOT listed in faber.lock.json
    locked_paths = {(root / rp).resolve() for rp in hash_map.keys()}
    for gf in generated_files:
        if evaluate("schema-entry", gf.resolve() in locked_paths, True, True, True) == 1:
            findings.append(
                make_finding(
                    "PROV-001",
                    f"Unregistered generated file '{gf.relative_to(root)}' is not locked in faber.lock.json.",
                    path=str(gf),
                )
            )

    return findings, info
