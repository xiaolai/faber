"""Inventory shipped host source. A successful build cannot close a review item."""
import argparse
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
REGISTER = ROOT / "scripts/core-host-review.json"
ROOTS = ("Sources", "conformance", "stacks", "guidelines", "schemas", "tools/faber-macos-guest")
CODE = {".swift", ".py", ".m", ".mm", ".c", ".cc", ".cpp", ".js", ".ts", ".mjs", ".sh",
        ".ps1", ".kt", ".cs", ".ets", ".tsx", ".rs", ".h"}
FUNCTION = re.compile(r"\b(?:func|def|fn|function)\s+([\w$]+)")
BRIDGE = re.compile(r"\b(faber_[a-z0-9_]+_v[0-9]+)\s*\(")
REQUIRED_BRIDGED_HOST_FILES = {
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
}


def inventory(root):
    for folder in ROOTS:
        for p in sorted((root / folder).rglob("*")):
            path = p.relative_to(root)
            if path.parts[:2] in (("conformance", "testdata"), ("conformance", "tests")):
                continue
            if p.suffix in CODE and p.is_file():
                yield path.as_posix(), p.read_bytes()


def audit(root, register):
    rows = []
    for path, data in inventory(root):
        digest = sha256(data).hexdigest()
        record = register.get(path, {})
        if not record:
            status = "unreviewed"
        elif record.get("sha256") != digest:
            status = "changed"
        elif record.get("role") == "business":
            status = "business"
        elif record.get("role") in {"presentation", "adapter", "transport", "contract"} and record.get("reason"):
            status = "reviewed"
        else:
            status = "invalid"
        text = data.decode()
        rust_calls = sorted(set(BRIDGE.findall(text)))
        if status == "reviewed" and path in REQUIRED_BRIDGED_HOST_FILES and not rust_calls:
            status = "business"
        rows.append(dict(path=path, sha256=digest, status=status, reason=record.get("reason"),
                         functions=FUNCTION.findall(text), rustCalls=rust_calls))
    counts = Counter(row["status"] for row in rows)
    missing = sorted(register.keys() - {row["path"] for row in rows})
    return dict(hostReviewComplete=bool(rows) and not missing and counts["reviewed"] == len(rows),
                missing=missing, counts=dict(counts), files=rows)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--require-complete", action="store_true")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    report = audit(ROOT, json.loads(REGISTER.read_text()))
    if args.json:
        print(json.dumps(report, indent=2))
    else:
        print(report["counts"])
        for row in report["files"]:
            if row["status"] in {"business", "changed", "invalid"}:
                print(row["status"], row["path"], row["reason"])
    if args.require_complete and not report["hostReviewComplete"]:
        return 1
    return int(bool(report["missing"] or report["counts"].get("invalid")))


if __name__ == "__main__":
    sys.exit(main())
