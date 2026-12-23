"""Enforce Faber architectural boundaries without mandating direct micro-FFI in UI view models."""
from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parents[1]
rules = {
    "conditional Rust implementation": r"\bFABER_RUST_CORE\b",
    "proof dependency": r"\bimport\s+(?:Rattle|AnTT)\b",
    "SQLite access outside the Rust storage adapter": r"\bimport\s+SQLite3\b|\bsqlite3_\w+\s*\(",
    "inline ledger statement": r"\b(?:SELECT\s+[^\n]*\s+FROM|INSERT\s+(?:OR\s+\w+\s+)?INTO|UPDATE\s+\w+\s+SET|DELETE\s+FROM)\s+\w+",
    "retired write-only FaberPluginRegistry": r"\bFaberPluginRegistry\b",
}

RATTLE_DEP = re.compile(r"\b(?:rattle|antt)\b", re.IGNORECASE)
FORBIDDEN_BRIDGES = ("core/bridge", "core/kernel-bridge", "core/plugin-bridge")
ACYCLIC_LEAF_CRATES = ("policy", "conformance", "icon")

violations = []

# 1. Swift static rules.
for source in sorted((root / "Sources").rglob("*.swift")):
    for n, line in enumerate(source.read_text().splitlines(), 1):
        if line.lstrip().startswith("//"):
            continue
        for reason, pattern in rules.items():
            if re.search(pattern, line):
                violations.append(f"{source.relative_to(root)}:{n} {reason}")

# 2. Zero Rattle/AnTT runtime dependencies in core/ Cargo manifests.
for manifest in sorted((root / "core").glob("Cargo.toml")) + sorted((root / "core").glob("*/Cargo.toml")):
    for n, line in enumerate(manifest.read_text().splitlines(), 1):
        if line.lstrip().startswith("#"):
            continue
        if RATTLE_DEP.search(line):
            violations.append(f"{manifest.relative_to(root)}:{n} forbidden Rattle/AnTT dependency in core/")

# 3. Forbid reintroducing retired pass-through bridge crates.
for rel in FORBIDDEN_BRIDGES:
    if (root / rel).exists():
        violations.append(f"{rel}: retired pass-through bridge crate must stay removed (use core/ffi)")

# 4. Enforce icon-agnostic, acyclic policy/conformance/icon leaf crates.
for crate in ACYCLIC_LEAF_CRATES:
    manifest = root / "core" / crate / "Cargo.toml"
    text = manifest.read_text()
    for other in ACYCLIC_LEAF_CRATES:
        if other == crate:
            continue
        if re.search(rf"\bfaber-{other}\b", text):
            violations.append(f"core/{crate}/Cargo.toml: forbidden cross-edge to faber-{other}")

# 5. Forbid reintroducing DirectStudio dual-graph trait in Package.swift.
package_text = (root / "Package.swift").read_text()
if "DirectStudio" in package_text:
    violations.append("Package.swift: retired DirectStudio dual-graph trait must stay removed")

if violations:
    sys.exit("\n".join(violations))
print("Swift storage, single-bridge DAG, and core/ boundary checks passed")
