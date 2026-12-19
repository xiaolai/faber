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
violations = []
for source in sorted((root / "Sources").rglob("*.swift")):
    for n, line in enumerate(source.read_text().splitlines(), 1):
        if line.lstrip().startswith("//"):
            continue
        for reason, pattern in rules.items():
            if re.search(pattern, line):
                violations.append(f"{source.relative_to(root)}:{n} {reason}")
if violations:
    sys.exit("\n".join(violations))
print("Swift storage and Rust dependency checks passed")
