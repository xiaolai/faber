"""Detect regressions into duplicate Swift implementations of migrated services."""
from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parents[1]
rules = {
    "conditional Rust implementation": r"\bFABER_RUST_CORE\b",
    "proof dependency": r"\bimport\s+(?:Rattle|AnTT)\b",
    "SQLite access outside the Rust storage adapter": r"\bimport\s+SQLite3\b|\bsqlite3_\w+\s*\(",
    "inline ledger statement": r"\b(?:SELECT\s+[^\n]*\s+FROM|INSERT\s+(?:OR\s+\w+\s+)?INTO|UPDATE\s+\w+\s+SET|DELETE\s+FROM)\s+\w+",
}

# Swift coordinators/view-models/adapters that MUST delegate core decisions to Rust C-ABI (`faber_*`)
# and never regress back to 0-FFI pure-Swift business reducers.
REQUIRED_RUST_FFI_FILES = (
    "Sources/FaberDaemonCore/ResourceControl.swift",
    "Sources/FaberDaemonCore/RuntimeSessions.swift",
    "Sources/FaberDaemonCore/CapabilityGate.swift",
    "Sources/FaberPluginUICraft/Workbench/WorkbenchDaemonCoordinator.swift",
    "Sources/FaberPluginUICraft/Workbench/WorkbenchViewModel.swift",
    "Sources/FaberPluginUICraft/Workbench/WorkbenchPinCoordinator.swift",
    "Sources/FaberPluginUICraft/Workbench/ConsoleSurface.swift",
    "Sources/FaberPluginUICraft/Workbench/WorkbenchModels.swift",
    "Sources/FaberPluginIconStudio/UI/StudioViewModel.swift",
    "Sources/FaberPluginIconStudio/Engine/IconWorkspace.swift",
)
RUST_FFI_CALL = re.compile(r"\bfaber_[a-z0-9_]+_v[0-9]+\s*\(")
RATTLE_DEP = re.compile(r"\b(?:rattle|antt)\b", re.IGNORECASE)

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

# 3. Required Swift-to-Rust C-ABI delegation enforcement (no 0-FFI regressions).
for rel in REQUIRED_RUST_FFI_FILES:
    path = root / rel
    if not path.is_file():
        violations.append(f"{rel}: missing required Rust-bridged Swift file")
        continue
    text = "\n".join(
        line for line in path.read_text().splitlines() if not line.lstrip().startswith("//")
    )
    if not RUST_FFI_CALL.search(text):
        violations.append(f"{rel}: 0 Rust C-ABI (`faber_*_v*`) calls — regressed to pure-Swift reducer")

if violations:
    sys.exit("\n".join(violations))
print("Swift storage, Rust FFI delegation, and core/ dependency checks passed")
