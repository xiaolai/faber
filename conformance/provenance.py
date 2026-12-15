"""Tier 0: Schema validation & hash-locked Generated/DS.* provenance verifier."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
from typing import Any, Dict, List, Tuple

from .rules import Finding, make_finding

VALID_ARCHETYPES = frozenset({
    "studio.three-pane",
    "list-detail",
    "settings.grouped",
    "utility.menu-bar",
})

VALID_PLATFORMS = frozenset({
    "macos",
    "ios",
    "web",
    "android",
    "linux",
    "windows",
    "harmonyos",
})

ALLOWED_UI_TOP_KEYS = frozenset({
    "schemaVersion",
    "$schema",
    "app",
    "archetype",
    "targets",
    "symbols",
    "regions",
    "panes",
    "sections",
    "actions",
    "states",
    "fixtures",
    "foldablePolicy",
    "tokensRef",
})

# Keys whose values may legitimately be string identifiers or booleans, never raw numbers
NUMERIC_EXEMPT_KEYS = frozenset({"schemaVersion", "version", "cellCount"})

GENERATED_DS_NAMES = frozenset({
    "DS.swift",
    "tokens.css",
    "DSTokens.kt",
    "DSResources.xaml",
    "ds_tokens.rs",
    "gtk-tokens.css",
    "DSTokens.ets",
})


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def _scan_raw_numbers(obj: Any, path_prefix: str, file_str: str, findings: List[Finding]) -> None:
    """Recursively reject raw numeric literals in faber.ui.json."""
    if isinstance(obj, dict):
        for k, v in obj.items():
            child = f"{path_prefix}.{k}" if path_prefix else k
            if k in NUMERIC_EXEMPT_KEYS:
                continue
            _scan_raw_numbers(v, child, file_str, findings)
    elif isinstance(obj, list):
        for idx, item in enumerate(obj):
            _scan_raw_numbers(item, f"{path_prefix}[{idx}]", file_str, findings)
    elif isinstance(obj, (int, float)) and not isinstance(obj, bool):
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
    if archetype not in VALID_ARCHETYPES:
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
        for t in targets:
            if t not in VALID_PLATFORMS:
                findings.append(
                    make_finding(
                        "SCHEMA-002",
                        f"Unknown target platform '{t}' in faber.ui.json.",
                        path=file_str,
                    )
                )
        if archetype == "utility.menu-bar":
            non_mac = [t for t in targets if t != "macos"]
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
        if generated_files:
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

    if not isinstance(lock_data, dict):
        findings.append(make_finding("PROV-002", "faber.lock.json must be a JSON object.", path=str(lock_path)))
        return findings, info

    # Accept either {"generated": {"Generated/DS.swift": "<sha>"}} or {"files": {...}} or {"hashes": {...}}
    hash_map = lock_data.get("generated") or lock_data.get("files") or lock_data.get("hashes")
    if not isinstance(hash_map, dict) or not hash_map:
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
            expected_sha = expected_entry.get("sha256", "")
        else:
            expected_sha = str(expected_entry)
        expected_sha = expected_sha.removeprefix("sha256:").strip().lower()
        target = root / rel_path
        if not target.is_file():
            findings.append(
                make_finding(
                    "PROV-001",
                    f"Locked generated file '{rel_path}' is missing on disk.",
                    path=str(target),
                )
            )
            continue
        actual_sha = sha256_file(target)
        info["verified_files"][rel_path] = {
            "expected": expected_sha,
            "actual": actual_sha,
            "match": actual_sha == expected_sha,
        }
        if actual_sha != expected_sha:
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
        if gf.resolve() not in locked_paths:
            findings.append(
                make_finding(
                    "PROV-001",
                    f"Unregistered generated file '{gf.relative_to(root)}' is not locked in faber.lock.json.",
                    path=str(gf),
                )
            )

    return findings, info
