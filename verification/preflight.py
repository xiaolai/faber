"""Prove UX contracts and require semantic failures for individual mutants."""
import argparse
from itertools import product
from math import prod
import contextlib
import shutil
import json
from pathlib import Path
import subprocess
import tempfile
import sys
import ux_atlas as atlas

MUTATIONS = {
    "control_lease": ("(owner == 1) & (frozen == 0) & (inflight == 0)", "(owner == 1) & (inflight == 0)", "can_step"),
    "escalation_router": ("(host_opt_in == 0) { 3 }", "(host_opt_in == 0) { 0 }", "route_decision"),
    "action_route": ("if stage == 8 { 2 }", "if stage == 8 { 0 }", "recovery_action"),
    "observation_fence": ("if live_frame != req_frame { 2 }", "if live_frame != req_frame { 0 }", "fence_route"),
    "ui_projection": ("if agent_running != 0 { 11 }", "if agent_running != 0 { 1 }", "primary_cta"),
}

def prove(upstream, folder):
    controls = []
    for name, (old, new, function) in MUTATIONS.items():
        model = atlas.VERIFICATION_DIR / name
        subprocess.run(["bash", model / "prove.sh", upstream, folder / name], check=True, stdout=sys.stderr)
        mutant = folder / "mutants" / name
        shutil.copytree(model, mutant)
        src = mutant / "src/main.rt"
        text = src.read_text()
        if text.count(old) != 1:
            raise ValueError(f"Expected a unique mutation point for {name}")
        src.write_text(text.replace(old, new))
        count, clauses = atlas.MODELS[name]
        result = subprocess.run(["bash", atlas.VERIFICATION_DIR / "prove-model.sh", mutant, name,
                                 str(count), str(clauses), upstream, folder / "rejected"],
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        evidence = [s.strip() for s in result.stdout.splitlines()
                    if f"error: `{function}` has goals" in s or "goal returns" in s]
        if result.returncode != 1 or not any(f"`{function}` has goals" in s for s in evidence):
            print(result.stdout[-2000:], file=sys.stderr)
            raise RuntimeError(f"Expected a failed guarantee for {name}.{function}")
        print(f"Rejected {name}.{function}", file=sys.stderr)
        controls.append(dict(model=name, mutation=new, exit_code=1, caught_by_antt=True, evidence=evidence[:3]))
    controls_file = folder / "negative.json"
    controls_file.write_text(json.dumps(controls))
    state = atlas.run_bfs_and_sweeps(folder, controls_file)
    atlas.write_artifacts(state, None)
    with contextlib.redirect_stdout(sys.stderr):
        atlas.run_check()
    return state

# Independent differential vectors include unreachable states, stale IDs, invalid
# channels and the saturation boundary absent from the bounded workflow graph.

VECTORS = {
    "control_lease": (range(3), range(2), range(2), (0, 1, 2**64-2, 2**64-1), range(1, 9)),
    "action_route": (range(5), range(10), range(1, 11)),
    "observation_fence": (range(1, 4),) + ((0, 2**64-1),) * 8,
    "ui_projection": (range(10), range(3), range(2), range(2), range(4), range(2)),
    "escalation_router": (range(3), range(4), range(2), range(4), range(2), range(2)),
}


def compare(folder, rust):
    counts = {}
    for name, axes in VECTORS.items():
        rows = [" ".join(map(str, row)) for row in product(*axes)]
        expected = atlas.query_binary(folder / name, rows)
        output = subprocess.check_output([rust, "--json", name], text=True, input="\n".join(rows)+"\n")
        lines = output.splitlines()
        if len(lines) != len(rows):
            raise ValueError(f"{name} returned {len(lines)} rows for {len(rows)} cases")
        for row, reference, line in zip(rows, expected, lines):
            actual = json.loads(line)
            if actual != reference or any(type(n) is not int for n in actual):
                raise ValueError(f"{name}({row}) expected {reference}, got {actual}")
        counts[name] = len(rows)
    return counts


def validate(report):
    expected = {name: prod(map(len, axes)) for name, axes in VECTORS.items()}
    if report.get("cases") != expected or set(report.get("rejected", [])) != MUTATIONS.keys():
        raise ValueError("Incomplete interaction verification")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", required=True, type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        prove(args.upstream.resolve(strict=True), Path(tmp))
