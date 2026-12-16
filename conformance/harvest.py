#!/usr/bin/env python3
"""Faber Layer 3 Structured-SDK Spec Harvester (`conformance/harvest.py`).

Reads authoritative local structured SDK artifacts:
- `.swiftinterface` (macOS / iOS SwiftUI SDK symbols & `@available` versions)
- `.gir` (Linux GTK4 / Libadwaita GObject Introspection XML)
- Maven metadata (`maven-metadata.xml` for Android Compose M3E / Jetpack WindowManager)
- `@mdn/browser-compat-data` JSON (Web CSS/HTML feature support)

Compares harvested facts against `stacks/*/pins.lock.json` and optional `faber.lock.json`
and emits a proposed diff report (JSON / Markdown).

HARD INVARIANT:
- NEVER auto-mutates `faber.lock.json` or any `stacks/*/pins.lock.json`.
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

SWIFT_AVAILABLE_RE = re.compile(
    r"@available\(\s*(macOS|iOS|iPadOS)\s+(\d+(?:\.\d+)*)",
    re.IGNORECASE,
)
SWIFT_SYMBOL_RE = re.compile(
    r"^\s*public\s+(?:final\s+)?(struct|class|protocol|enum|func|actor)\s+([A-Za-z_][A-Za-z0-9_]*)",
    re.MULTILINE,
)
SWIFT_DEPRECATED_RE = re.compile(
    r"@available\([^)]*deprecated[^)]*\)\s*(?:\n\s*)?public\s+(?:final\s+)?(?:struct|class|protocol|enum|func)\s+([A-Za-z_][A-Za-z0-9_]*)",
    re.MULTILINE,
)


def _version_tuple(ver: str) -> Tuple[int, ...]:
    nums = re.findall(r"\d+", ver)
    return tuple(int(n) for n in nums) if nums else (0,)


def _sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def parse_swiftinterface(path: Path) -> Dict[str, Any]:
    """Parse a `.swiftinterface` file for platform availability versions, symbols, and deprecations."""
    text = path.read_text(encoding="utf-8", errors="replace")
    platform_versions: Dict[str, List[str]] = {}
    for m in SWIFT_AVAILABLE_RE.finditer(text):
        plat = m.group(1).lower()
        ver = m.group(2)
        platform_versions.setdefault(plat, []).append(ver)

    max_versions = {
        plat: max(vers, key=_version_tuple) for plat, vers in platform_versions.items() if vers
    }
    symbols = sorted({f"{m.group(1)}:{m.group(2)}" for m in SWIFT_SYMBOL_RE.finditer(text)})
    deprecated = sorted({m.group(1) for m in SWIFT_DEPRECATED_RE.finditer(text)})
    return {
        "source": str(path),
        "kind": "swiftinterface",
        "maxPlatformVersions": max_versions,
        "symbolCount": len(symbols),
        "symbols": symbols[:200],
        "deprecatedSymbols": deprecated[:100],
    }


def parse_gir(path: Path) -> Dict[str, Any]:
    """Parse a GObject Introspection `.gir` XML file (e.g. `Gtk-4.0.gir`, `Adw-1.gir`)."""
    tree = ET.parse(path)
    root = tree.getroot()
    ns_info: List[Dict[str, Any]] = []
    symbols: List[str] = []
    deprecated: List[str] = []

    for elem in root.iter():
        tag = elem.tag.split("}")[-1]
        if tag == "namespace":
            ns_info.append(
                {
                    "name": elem.attrib.get("name", ""),
                    "version": elem.attrib.get("version", ""),
                }
            )
        elif tag in ("class", "interface", "enumeration", "function", "record"):
            name = elem.attrib.get("name")
            if name:
                symbols.append(f"{tag}:{name}")
                if elem.attrib.get("deprecated") == "1":
                    deprecated.append(name)

    return {
        "source": str(path),
        "kind": "gir",
        "namespaces": ns_info,
        "symbolCount": len(set(symbols)),
        "symbols": sorted(set(symbols))[:200],
        "deprecatedSymbols": sorted(set(deprecated))[:100],
    }


def parse_maven_metadata(path: Path) -> Dict[str, Any]:
    """Parse a Maven `maven-metadata.xml` file for Android Jetpack/Compose artifact versions."""
    tree = ET.parse(path)
    root = tree.getroot()

    def _find_text(tag: str) -> str:
        el = root.find(tag)
        return (el.text or "").strip() if el is not None else ""

    group_id = _find_text("groupId")
    artifact_id = _find_text("artifactId")
    versioning = root.find("versioning")
    latest = ""
    release = ""
    versions: List[str] = []
    if versioning is not None:
        el_l = versioning.find("latest")
        el_r = versioning.find("release")
        latest = (el_l.text or "").strip() if el_l is not None else ""
        release = (el_r.text or "").strip() if el_r is not None else ""
        for v in versioning.findall("./versions/version"):
            if v.text and v.text.strip():
                versions.append(v.text.strip())

    return {
        "source": str(path),
        "kind": "maven-metadata",
        "coordinate": f"{group_id}:{artifact_id}" if group_id or artifact_id else path.stem,
        "latest": latest or (versions[-1] if versions else ""),
        "release": release or latest or (versions[-1] if versions else ""),
        "versionCount": len(versions),
        "versions": versions[-20:],
    }


def parse_mdn_bcd(path: Path) -> Dict[str, Any]:
    """Parse an `@mdn/browser-compat-data` JSON file for web feature support & deprecations."""
    data = json.loads(path.read_text(encoding="utf-8"))
    features: List[Dict[str, Any]] = []
    deprecated: List[str] = []

    def _walk(node: Any, prefix: str) -> None:
        if not isinstance(node, dict):
            return
        if "__compat" in node and isinstance(node["__compat"], dict):
            compat = node["__compat"]
            status = compat.get("status", {}) if isinstance(compat.get("status"), dict) else {}
            support = compat.get("support", {}) if isinstance(compat.get("support"), dict) else {}
            browsers: Dict[str, Any] = {}
            for b in ("chrome", "safari", "firefox"):
                entry = support.get(b)
                if isinstance(entry, list) and entry:
                    entry = entry[0]
                if isinstance(entry, dict):
                    browsers[b] = entry.get("version_added")
            features.append(
                {
                    "feature": prefix,
                    "standardTrack": bool(status.get("standard_track", True)),
                    "deprecated": bool(status.get("deprecated", False)),
                    "support": browsers,
                }
            )
            if status.get("deprecated"):
                deprecated.append(prefix)
        for k, v in node.items():
            if k == "__compat":
                continue
            child_prefix = f"{prefix}.{k}" if prefix else k
            _walk(v, child_prefix)

    _walk(data, "")
    return {
        "source": str(path),
        "kind": "mdn-bcd",
        "featureCount": len(features),
        "features": features[:200],
        "deprecatedFeatures": sorted(deprecated)[:100],
    }


def _read_pins_readonly(stacks_dir: Path) -> Dict[str, Dict[str, Any]]:
    pins: Dict[str, Dict[str, Any]] = {}
    if not stacks_dir.is_dir():
        return pins
    for pin_file in sorted(stacks_dir.glob("*/pins.lock.json")):
        try:
            data = json.loads(pin_file.read_text(encoding="utf-8"))
            plat = str(data.get("platform") or pin_file.parent.name)
            pins[plat] = {
                "path": str(pin_file),
                "sha256": _sha256_file(pin_file),
                "data": data,
            }
        except Exception:
            continue
    return pins


def harvest_specs(
    *,
    stacks_dir: Optional[Path] = None,
    faber_lock_path: Optional[Path] = None,
    swiftinterface_paths: Sequence[Path] = (),
    gir_paths: Sequence[Path] = (),
    maven_paths: Sequence[Path] = (),
    mdn_bcd_paths: Sequence[Path] = (),
) -> Dict[str, Any]:
    """Harvest structured SDK facts and emit a non-mutating proposed diff report."""
    repo_root = Path(__file__).resolve().parent.parent
    sdir = stacks_dir or (repo_root / "stacks")
    current_pins = _read_pins_readonly(sdir)

    lock_snapshot: Optional[Dict[str, Any]] = None
    if faber_lock_path and faber_lock_path.is_file():
        lock_snapshot = {
            "path": str(faber_lock_path),
            "sha256": _sha256_file(faber_lock_path),
            "readOnly": True,
        }

    harvested: Dict[str, List[Dict[str, Any]]] = {
        "swiftinterface": [],
        "gir": [],
        "maven": [],
        "mdnBcd": [],
    }
    proposals: List[Dict[str, Any]] = []

    for p in swiftinterface_paths:
        if p.is_file():
            parsed = parse_swiftinterface(p)
            harvested["swiftinterface"].append(parsed)
            for plat_key, target_plat in (("macos", "macos"), ("ios", "ios")):
                detected = parsed["maxPlatformVersions"].get(plat_key)
                if not detected:
                    continue
                pinned = str(current_pins.get(target_plat, {}).get("data", {}).get("sdkVersion", ""))
                if pinned and _version_tuple(detected) != _version_tuple(pinned):
                    proposals.append(
                        {
                            "platform": target_plat,
                            "field": "sdkVersion",
                            "current": pinned,
                            "proposed": detected,
                            "source": str(p),
                            "kind": "sdk-version-delta",
                        }
                    )
            if parsed["deprecatedSymbols"]:
                proposals.append(
                    {
                        "platform": "macos",
                        "field": "deprecatedSymbols",
                        "current": [],
                        "proposed": parsed["deprecatedSymbols"],
                        "source": str(p),
                        "kind": "deprecation-notice",
                    }
                )

    for p in gir_paths:
        if p.is_file():
            parsed = parse_gir(p)
            harvested["gir"].append(parsed)
            pinned_runtime = current_pins.get("linux", {}).get("data", {}).get("runtimePins", {})
            for ns in parsed["namespaces"]:
                ns_name = ns["name"].lower()
                ns_ver = ns["version"]
                current_val = str(pinned_runtime.get(ns_name, ""))
                if ns_ver and current_val != ns_ver:
                    proposals.append(
                        {
                            "platform": "linux",
                            "field": f"runtimePins.{ns_name}",
                            "current": current_val or None,
                            "proposed": ns_ver,
                            "source": str(p),
                            "kind": "gir-namespace-delta",
                        }
                    )

    for p in maven_paths:
        if p.is_file():
            parsed = parse_maven_metadata(p)
            harvested["maven"].append(parsed)
            coord = parsed["coordinate"]
            release_ver = parsed["release"]
            pinned_runtime = current_pins.get("android", {}).get("data", {}).get("runtimePins", {})
            current_val = str(pinned_runtime.get(coord, ""))
            if release_ver and current_val != release_ver:
                proposals.append(
                    {
                        "platform": "android",
                        "field": f"runtimePins.{coord}",
                        "current": current_val or None,
                        "proposed": release_ver,
                        "source": str(p),
                        "kind": "maven-release-delta",
                    }
                )

    for p in mdn_bcd_paths:
        if p.is_file():
            parsed = parse_mdn_bcd(p)
            harvested["mdnBcd"].append(parsed)
            if parsed["deprecatedFeatures"]:
                proposals.append(
                    {
                        "platform": "web",
                        "field": "deprecatedFeatures",
                        "current": [],
                        "proposed": parsed["deprecatedFeatures"],
                        "source": str(p),
                        "kind": "mdn-deprecation-notice",
                    }
                )
            elif parsed["featureCount"] > 0:
                proposals.append(
                    {
                        "platform": "web",
                        "field": "mdnCompatSnapshot",
                        "current": None,
                        "proposed": f"{parsed['featureCount']} features verified",
                        "source": str(p),
                        "kind": "mdn-compat-snapshot",
                    }
                )

    return {
        "schemaVersion": "1.0",
        "generatedAt": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "mode": "PROPOSED_DIFF_ONLY",
        "mutatedLockfiles": [],
        "stacksDir": str(sdir),
        "faberLock": lock_snapshot,
        "pinsChecked": {k: v["sha256"] for k, v in current_pins.items()},
        "harvested": harvested,
        "proposalCount": len(proposals),
        "proposals": proposals,
    }


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber Structured-SDK Spec Harvester (Read-Only Diff Proposal)")
    parser.add_argument("--stacks-dir", type=Path, default=None, help="Path to stacks/ directory")
    parser.add_argument("--lockfile", type=Path, default=None, help="Optional faber.lock.json (read-only)")
    parser.add_argument("--swiftinterface", type=Path, action="append", default=[], help="Path to .swiftinterface file")
    parser.add_argument("--gir", type=Path, action="append", default=[], help="Path to .gir XML file")
    parser.add_argument("--maven", type=Path, action="append", default=[], help="Path to maven-metadata.xml")
    parser.add_argument("--mdn-bcd", type=Path, action="append", default=[], help="Path to @mdn/browser-compat-data JSON")
    parser.add_argument("--out", type=Path, default=None, help="Optional path to write proposed diff JSON report")
    parser.add_argument("--json", action="store_true", help="Print JSON report to stdout")
    parser.add_argument(
        "--check",
        action="store_true",
        help="Dry-run drift check: never writes files; exits 0 if 0 proposals, 2 if spec drift proposals exist.",
    )
    args = parser.parse_args(argv)

    report = harvest_specs(
        stacks_dir=args.stacks_dir,
        faber_lock_path=args.lockfile,
        swiftinterface_paths=args.swiftinterface,
        gir_paths=args.gir,
        maven_paths=args.maven,
        mdn_bcd_paths=args.mdn_bcd,
    )

    if args.check:
        report["mode"] = "CHECK_DRY_RUN"
        if args.json:
            print(json.dumps(report, indent=2))
        else:
            status = "DRIFT_DETECTED" if report["proposalCount"] > 0 else "CLEAN"
            print(
                f"Faber Harvest Check [{status}]: "
                f"{len(report['pinsChecked'])} stack pins checked, "
                f"{report['proposalCount']} proposals (dry-run, 0 files written)"
            )
        return 2 if report["proposalCount"] > 0 else 0

    if args.out is not None:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(json.dumps(report, indent=2), encoding="utf-8")

    if args.json or args.out is None:
        print(json.dumps(report, indent=2))
    else:
        print(f"Faber Harvest: {report['proposalCount']} proposals written to {args.out} (0 lockfiles mutated)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
