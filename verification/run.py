"""Build and compare independent Review implementations on a verification host."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import preflight

ROOT = Path(__file__).resolve().parents[1]
DEPTH = 8
DOMAINS = ("visual", "policy", "resources", "workbench", "parity", "project", "evidence", "conformance", "icon", "history", "storage", "live")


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
        if not result.get("ok") or not result.get("transitions") or inputs != sources():
            sys.exit("Incomplete comparison or changed inputs")
        return dict(schema="faber-verification.v3", utc=datetime.now(timezone.utc).isoformat(),
                    rattleCommit=pin, rustc=run("rustc", "--version"), depth=DEPTH,
                    comparison=result, uxAtlas=ux, domains=domains, sources=inputs, modelSha256=digest(model), rustSha256=digest(rust))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--upstream", type=Path, help="Rattle language checkout directory")
    mode.add_argument("--check-inputs", type=Path, help="Compare current sources with a saved run")
    args = parser.parse_args()
    if args.check_inputs:
        report = json.loads(args.check_inputs.read_text())
        if report.get("schema") != "faber-verification.v3" or report.get("sources") != sources():
            sys.exit("Verification inputs differ from the report")
        preflight.validate(report.get("uxAtlas", {}))
        domains = report.get("domains", {})
        if (domains.keys() != set(DOMAINS) or any(d.get("ok") is not True for d in domains.values())
                or report.get("comparison", {}).get("ok") is not True or not report["comparison"].get("transitions")):
            sys.exit("Incomplete verification report")
        print("Verification inputs match")
    else:
        print(json.dumps(verify(args.upstream.resolve(strict=True), Path.cwd()), indent=2))


if __name__ == "__main__":
    main()
