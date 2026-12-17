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
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

SWIFT_AVAILABLE_RE = re.compile(r"@available\(([^)]*)\)", re.IGNORECASE)
SWIFT_PLATFORM_RE = re.compile(r"\b(macOS|iOS|iPadOS)\s+(\d+(?:\.\d+)*)", re.IGNORECASE)
PLATFORMS = ("macos", "ios", "android", "linux", "windows", "harmonyos", "web")
EXIT_INFRA = 3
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
    text = path.read_text(encoding="utf-8")
    platform_versions: Dict[str, List[str]] = {}
    for clause in SWIFT_AVAILABLE_RE.findall(text):
        for name, version in SWIFT_PLATFORM_RE.findall(clause):
            platform_versions.setdefault(name.lower(), []).append(version)

    # A module's deployment target and its symbols' availability ceilings
    # are independent of the SDK version that built the module.
    flags = re.search(r"^// swift-module-flags: (.*)$", text, re.MULTILINE)
    target = re.search(r"-target \S+-apple-(macosx?|ios)", flags[1]) if flags else None
    sdk = re.search(r"-target-sdk-version (\d+(?:\.\d+)*)\b", flags[1]) if flags else None

    max_versions = {
        plat: max(vers, key=_version_tuple) for plat, vers in platform_versions.items() if vers
    }
    symbols = sorted({f"{m.group(1)}:{m.group(2)}" for m in SWIFT_SYMBOL_RE.finditer(text)})
    deprecated = sorted({m.group(1) for m in SWIFT_DEPRECATED_RE.finditer(text)})
    return {
        "source": str(path),
        "kind": "swiftinterface",
        "maxPlatformVersions": max_versions,
        "sdkPlatform": ("macos" if target[1].startswith("macos") else "ios") if target else None,
        "sdkVersion": sdk[1] if sdk else None,
        "symbolCount": len(symbols),
        "symbols": symbols[:200],
        "deprecatedSymbols": deprecated[:100],
    }


def parse_gir(path: Path) -> Dict[str, Any]:
    """Parse a GObject Introspection `.gir` XML file (e.g. `Gtk-4.0.gir`, `Adw-1.gir`)."""
    tree = ET.parse(path)
    root = tree.getroot()
    if root.tag.split("}")[-1] != "repository":
        raise ValueError("Expected a GIR repository")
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

    if root.tag != "metadata":
        raise ValueError("Expected Maven metadata")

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
        "coordinate": f"{group_id}:{artifact_id}",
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
            if not prefix or not (status or support):
                raise ValueError("Expected a named MDN feature with status or support data")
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
            plat = pin_file.parent.name
            if (not isinstance(data, dict) or data.get("platform") != plat
                    or not isinstance(data.get("runtimePins"), dict)
                    or not isinstance(data.get("sdkVersion"), str) or not data["sdkVersion"]):
                continue
            pins[plat] = {
                "path": str(pin_file),
                "sha256": _sha256_file(pin_file),
                "data": data,
            }
        except (OSError, ValueError):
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
    platform: Optional[str] = None,
    source: str = "local",
    xcode_sdk: Optional[str] = None,
) -> Dict[str, Any]:
    """Harvest structured SDK facts and emit a non-mutating proposed diff report."""
    repo_root = Path(__file__).resolve().parent.parent
    sdir = stacks_dir or (repo_root / "stacks")
    current_pins = _read_pins_readonly(sdir)

    requested = "harmonyos" if platform == "harmony" else platform
    required = set(PLATFORMS) if requested == "all" else ({requested} if requested else set())
    findings: List[str] = []
    coverage = set()
    digests: Dict[str, str] = {}
    lock_snapshot: Optional[Dict[str, Any]] = None
    if faber_lock_path is not None:
        try:
            if not isinstance(json.loads(faber_lock_path.read_text(encoding="utf-8")), dict):
                raise ValueError("Expected a JSON object")
            lock_snapshot = {
                "path": str(faber_lock_path),
                "sha256": _sha256_file(faber_lock_path),
                "readOnly": True,
            }
        except (OSError, ValueError) as error:
            findings.append(f"Invalid project lock {faber_lock_path}: {error}")

    harvested: Dict[str, List[Dict[str, Any]]] = {
        "swiftinterface": [], "gir": [], "maven": [], "mdnBcd": [],
    }
    proposals: List[Dict[str, Any]] = []

    def record(plat: str) -> Dict[str, Any]:
        if required and plat not in required:
            raise ValueError(f"Unexpected {plat} evidence for --platform {requested}")
        if plat not in current_pins:
            raise ValueError(f"Missing or invalid {plat} stack lock")
        coverage.add(plat)
        return current_pins[plat]["data"]

    def propose(plat: str, field: str, current: Any, proposed: Any, kind: str, path: Path) -> None:
        proposals.append({
            "platform": plat, "field": field, "current": current,
            "proposed": proposed, "source": str(path), "kind": kind,
        })

    xcode_interface = None
    if xcode_sdk:
        try:
            sdk_root = subprocess.run(
                ["/usr/bin/xcrun", "--sdk", xcode_sdk, "--show-sdk-path"],
                capture_output=True, text=True, check=True, timeout=30,
            ).stdout.strip()
            if not Path(sdk_root).is_absolute():
                raise ValueError("Missing Xcode SDK root")
            settings = Path(sdk_root) / "SDKSettings.json"
            metadata = json.loads(settings.read_text(encoding="utf-8"))
            version = metadata.get("Version") if isinstance(metadata, dict) else None
            if not isinstance(version, str) or not re.fullmatch(r"\d+(?:\.\d+)*", version):
                raise ValueError("Missing Xcode SDK version")
            modules = Path(sdk_root) / "System/Library/Frameworks/SwiftUI.framework/Modules/SwiftUI.swiftmodule"
            suffix = "macos" if xcode_sdk == "macosx" else "ios"
            candidates = sorted(modules.glob(f"*-apple-{suffix}.swiftinterface"))
            if not candidates:
                raise ValueError("Missing SwiftUI module interface")
            xcode_interface = candidates[0]
            digests[str(settings)] = _sha256_file(settings)
            swiftinterface_paths = (*swiftinterface_paths, xcode_interface)
        except (OSError, ValueError, subprocess.SubprocessError) as error:
            findings.append(f"Cannot discover {xcode_sdk} SDK: {error}")

    def swift_facts(parsed: Dict[str, Any], path: Path) -> None:
        if path == xcode_interface:
            parsed["sdkPlatform"] = suffix
            parsed["installedSDKVersion"] = version
        target = parsed["sdkPlatform"]
        detected = parsed.get("installedSDKVersion") or parsed["sdkVersion"]
        platforms = {target} if target else {
            "ios" if key == "ipados" else key for key in parsed["maxPlatformVersions"]
        }
        if required:
            platforms &= required
        if not platforms or not (parsed["symbolCount"] or parsed["maxPlatformVersions"]):
            raise ValueError("No matching Apple SDK evidence")
        for plat in sorted(platforms):
            pinned = record(plat)["sdkVersion"]
            if target == plat and detected and _version_tuple(detected) != _version_tuple(pinned):
                propose(plat, "sdkVersion", pinned, detected, "sdk-version-delta", path)
            if parsed["deprecatedSymbols"]:
                propose(plat, "deprecatedSymbols", [], parsed["deprecatedSymbols"], "deprecation-notice", path)

    def gir_facts(parsed: Dict[str, Any], path: Path) -> None:
        # A GIR namespace is an ABI identifier, not a package or Rust crate version.
        if not parsed["namespaces"] or any(
            not ns["name"] or not re.fullmatch(r"\d+(?:\.\d+)*", ns["version"])
            for ns in parsed["namespaces"]
        ):
            raise ValueError("Missing or invalid GIR namespace")
        record("linux")

    def maven_facts(parsed: Dict[str, Any], path: Path) -> None:
        coord, release = parsed["coordinate"], parsed["release"]
        if not re.fullmatch(r"[\w.-]+:[\w.-]+", coord) or not re.fullmatch(r"\d[\w.+-]*", release):
            raise ValueError("Missing or invalid Maven coordinate or release")
        sources = sdir / "android" / "sources.json"
        metadata = json.loads(sources.read_text(encoding="utf-8"))
        mapping = metadata.get("pinKeyMap") if isinstance(metadata, dict) else None
        key = mapping.get(coord) if isinstance(mapping, dict) else None
        if not isinstance(key, str) or not key:
            raise ValueError(f"No pinKeyMap entry for {coord}")
        current = record("android")["runtimePins"].get(key)
        if not isinstance(current, str) or not current:
            raise ValueError(f"No pinned Android version for {key}")
        parsed["pinKey"] = key
        if current != release:
            propose("android", f"runtimePins.{key}", current, release, "maven-release-delta", path)

    def mdn_facts(parsed: Dict[str, Any], path: Path) -> None:
        if not parsed["featureCount"]:
            raise ValueError("No MDN browser compatibility features")
        record("web")
        if parsed["deprecatedFeatures"]:
            propose("web", "deprecatedFeatures", [], parsed["deprecatedFeatures"], "mdn-deprecation-notice", path)

    inputs = (
        ("swiftinterface", swiftinterface_paths, parse_swiftinterface, swift_facts),
        ("gir", gir_paths, parse_gir, gir_facts),
        ("maven", maven_paths, parse_maven_metadata, maven_facts),
        ("mdnBcd", mdn_bcd_paths, parse_mdn_bcd, mdn_facts),
    )
    if source != "local":
        findings.append("Upstream evidence unavailable in this local harvester")
    if not any(paths for _, paths, _, _ in inputs):
        findings.append("No SDK inputs supplied")
    for kind, paths, parse, collect in inputs:
        for path in paths:
            try:
                if not path.is_file():
                    raise ValueError("Expected a regular SDK input file")
                parsed = parse(path)
                digests[str(path)] = _sha256_file(path)
                collect(parsed, path)
                harvested[kind].append(parsed)
            except (OSError, ValueError, ET.ParseError, RecursionError) as error:
                findings.append(f"{kind} input {path}: {error}")
    for missing in sorted(required - coverage):
        findings.append(f"No usable SDK evidence for {missing}")

    checked_at = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    return {
        "schemaVersion": "1.0",
        "generatedAt": checked_at,
        "checkedAt": checked_at,
        "status": "UNKNOWN" if findings else ("DRIFT" if proposals else "CLEAN"),
        "coverage": sorted(coverage),
        "sourceDigests": digests,
        "findings": findings,
        "remediation": "Supply valid local SDK inputs and matching stack pins." if findings else "",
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
    parser.add_argument("--xcode-sdk", choices=("macosx", "iphoneos"), help="Discover a local Xcode SwiftUI interface and SDK version")
    parser.add_argument("--platform", choices=(*PLATFORMS, "harmony", "all"))
    parser.add_argument("--source", choices=("local", "upstream", "both"), default="local")
    parser.add_argument("--out", type=Path, default=None, help="Optional path to write proposed diff JSON report")
    parser.add_argument("--json", action="store_true", help="Print JSON report to stdout")
    parser.add_argument(
        "--check",
        action="store_true",
        help="Dry run. Exit 0 for clean, 2 for drift, or 3 for missing or invalid evidence.",
    )
    args = parser.parse_args(argv)

    report = harvest_specs(
        stacks_dir=args.stacks_dir,
        faber_lock_path=args.lockfile,
        swiftinterface_paths=args.swiftinterface,
        gir_paths=args.gir,
        maven_paths=args.maven,
        mdn_bcd_paths=args.mdn_bcd,
        platform=args.platform,
        source=args.source,
        xcode_sdk=args.xcode_sdk,
    )

    if args.check:
        report["mode"] = "CHECK_DRY_RUN"
        if args.json:
            print(json.dumps(report, indent=2))
        else:
            status = report["status"]
            print(
                f"Faber Harvest Check [{status}]: "
                f"{len(report['pinsChecked'])} stack pins checked, "
                f"{report['proposalCount']} proposals (dry-run, 0 files written)"
            )
            for finding in report["findings"]:
                print(f"  {finding}")
        return {"UNKNOWN": EXIT_INFRA, "DRIFT": 2, "CLEAN": 0}[report["status"]]

    if args.out is not None:
        # Reject aliases even when the source is corrupt and produced no digest.
        protected = [*args.swiftinterface, *args.gir, *args.maven, *args.mdn_bcd,
                     *(Path(path) for path in report["sourceDigests"])]
        if args.lockfile:
            protected.append(args.lockfile)
        output = args.out.resolve()
        if (output.name.casefold() in {"pins.lock.json", "faber.lock.json", "sources.json"}
                or any(output == path.resolve() for path in protected)
                or (output.exists() and output.stat().st_nlink > 1)):
            parser.error("--out must be a separate report file")
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(json.dumps(report, indent=2), encoding="utf-8")

    if args.json or args.out is None:
        print(json.dumps(report, indent=2))
    else:
        print(f"Faber Harvest [{report['status']}]: {report['proposalCount']} proposals written to {args.out}")
    return EXIT_INFRA if report["status"] == "UNKNOWN" else 0


if __name__ == "__main__":
    sys.exit(main())
