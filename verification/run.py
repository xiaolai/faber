"""Build and compare independent Review implementations on a verification host."""
import argparse
import contextlib
import re
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import preflight
from console import assurance
from parity import check as parity_check

ROOT = Path(__file__).resolve().parents[1]
DEPTH = 8
# Coverage changes require an explicit review of the comparison space.
DOMAINS = {
    "host": dict(cases=448),
    "visual": dict(cases=143258, pixelCases=131072),
    "policy": dict(opticalCases=15625),
    "resources": dict(cases=168602),
    "workbench": dict(workbenchCases=35680),
    "parity": dict(cases=parity_check.EXPECTED_FULL_CASES, flagCombinations=64),
    "project": dict(cases=3920),
    "evidence": dict(cases=32768, flagCombinations=32768),
    "conformance": dict(conformanceCases=8192, stackCases=448, receiptCases=384, gradingCases=320, ruleCases=384, catalogCases=448, registryCases=576, analyzerCases=256, guidelineCases=320, evidenceCases=384, controlCases=320, captureCases=384, projectAuditCases=384, staticAuditCases=384, updateCases=512, measurementCases=448, geometryCases=128, visualCases=576, provenanceCases=384, desktopAnalyzerCases=384, auditWorkflowCases=512, iconAuditCases=448, captureProbeCases=512, runnerCases=384, nativeGeometryCases=384, cliAuditCases=576, repoInitCases=448, auditScopeCases=704, renderCheckCases=640, cliDiscoveryCases=512, sourceCheckCases=704, cliOperationCases=832, cliOptionCases=384, auditBaselineCases=384, mcpResultCases=256, inventoryCases=128, targetCommandCases=128),
    "icon": dict(iconCases=25739),
    "history": dict(historyCases=24192),
    "storage": dict(storageCases=5268),
    "live": dict(cases=2048),
}
ATLAS = ROOT / "verification/ux_atlas_out/ux_atlas_state.json"


def check_coverage(report):
    def require_hash(record, key):
        value = record.get(key)
        if not isinstance(value, str) or not re.fullmatch("[0-9a-f]{64}", value):
            raise ValueError(f"Missing or invalid {key}")

    console = report.get("console", {})
    assurance.validate(console)
    require_hash(console, "binarySha256")
    for mutant in console["rejected"].values():
        require_hash(mutant, "binarySha256")
    cached = json.loads(ATLAS.read_text())
    ux = report.get("uxAtlas", {})
    preflight.validate(ux)
    require_hash(ux, "rustSha256")
    if (report.get("rattleCommit") != cached["rattle_commit"]
            or ux.get("models") != cached["models"] or ux.get("sweeps") != cached["sweeps"]
            or len(ux["rejected"]) != len(cached["negative_controls"])):
        raise ValueError("Interaction proofs differ from reviewed Atlas")
    comparison = report.get("comparison", {})
    if (report.get("depth") != DEPTH or comparison.get("ok") is not True
            or comparison.get("transitions") != 5031 or comparison.get("searchStates") != 50):
        raise ValueError("Incomplete Review state search")
    require_hash(comparison, "traceSha256")
    domains = report.get("domains", {})
    if domains.keys() != DOMAINS.keys():
        raise ValueError("Missing domain results")
    for name, coverage in DOMAINS.items():
        result = domains[name]
        if result.get("ok") is not True or any(result.get(k) != v for k, v in coverage.items()):
            raise ValueError(f"Incomplete comparison for {name}")
    for record in (report, *domains.values()):
        require_hash(record, "modelSha256")
        require_hash(record, "rustSha256")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def sources():
    files = {}
    for folder in ("core", "verification"):
        for path in sorted((ROOT / folder).rglob("*")):
            if {"target", "__pycache__"}.intersection(path.relative_to(ROOT).parts):
                continue
            if path.is_file() and path.suffix != ".md":
                files[str(path.relative_to(ROOT))] = digest(path)
    return files


def run(*cmd):
    return subprocess.check_output(cmd, cwd=ROOT, text=True).strip()


def verify(upstream, artifacts):
    inputs = sources()
    pin = run("git", "-C", upstream, "rev-parse", "HEAD")
    with tempfile.TemporaryDirectory() as folder:
        target = Path(folder)
        model = target / "review-model"
        rust = target / "release/faber-review-core"
        subprocess.run(["bash", "verification/rattle/prove.sh", upstream, model],
                       cwd=ROOT, stdout=sys.stderr, check=True)
        preflight.atlas.OUT_DIR = target / "atlas"
        preflight.atlas.STATE_FILE = target / "atlas/ux_atlas_state.json"
        state = preflight.prove(upstream, target)
        for domain in DOMAINS:
            directory = ROOT / "verification" / domain
            binary = target / (domain + "-model")
            subprocess.run(["bash", directory / "prove.sh", upstream, binary],
                           cwd=ROOT, stdout=sys.stderr, check=True)
            negative = directory / "negative.sh"
            if negative.exists():
                subprocess.run(["bash", negative, upstream], cwd=ROOT, stdout=sys.stderr, check=True)
        for command in ("test", "build"):
            subprocess.run(["cargo", command, "--release", "--frozen", "--target-dir", target],
                           cwd=ROOT / "core", stdout=sys.stderr, check=True)
        subprocess.run([sys.executable, "-m", "unittest", "discover", "-s",
                        "verification/differential"], cwd=ROOT, check=True)
        result = json.loads(run(sys.executable, "verification/differential/check.py",
                                "--rust", rust, "--model", model, "--depth", str(DEPTH),
                                "--counterexamples", artifacts))
        interaction = target / "release/faber-interaction"
        ux = dict(cases=preflight.compare(target, interaction), rustSha256=digest(interaction),
                  rejected=[n["model"] for n in state["negative_controls"]],
                  models=state["models"], sweeps=state["sweeps"])
        preflight.validate(ux)
        domains = {}
        for domain in DOMAINS:
            directory = ROOT / "verification" / domain
            binary = target / (domain + "-model")
            cli = target / "release" / ("faber-" + domain)
            report = json.loads(run(sys.executable, directory / "check.py", "--model", binary,
                                    "--rust", cli))
            if report.get("ok") is not True:
                sys.exit(f"Failed comparison for {domain}")
            domains[domain] = dict(report, modelSha256=digest(binary), rustSha256=digest(cli))
        console = assurance.compare(target / "workbench-model")
        if not result.get("ok") or not result.get("transitions") or inputs != sources():
            sys.exit("Incomplete comparison or changed inputs")
        return dict(schema="faber-verification.v3", utc=datetime.now(timezone.utc).isoformat(),
                    rattleCommit=pin, rustc=run("rustc", "--version"), depth=DEPTH,
                    comparison=result, uxAtlas=ux, console=console, domains=domains, sources=inputs, modelSha256=digest(model), rustSha256=digest(rust))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--upstream", type=Path, help="Rattle language checkout directory")
    mode.add_argument("--check-inputs", type=Path, help="Compare current sources with a saved run")
    args = parser.parse_args()
    with contextlib.redirect_stdout(sys.stderr):
        preflight.atlas.run_check()
    if args.check_inputs:
        report = json.loads(args.check_inputs.read_text())
        if report.get("schema") != "faber-verification.v3" or report.get("sources") != sources():
            sys.exit("Verification inputs differ from the report")
        check_coverage(report)
        print("Verification inputs match")
    else:
        report = verify(args.upstream.resolve(strict=True), Path.cwd())
        check_coverage(report)
        print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
