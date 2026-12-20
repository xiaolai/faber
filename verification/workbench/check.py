"""Compare workbench admission, posture broadcast, and policy rules against frozen vectors and live mutants."""
import argparse
import itertools
import json
from pathlib import Path
import subprocess
import sys

HERE = Path(__file__).resolve().parent
VERIF = HERE.parent
for p in (str(HERE), str(VERIF)):
    if p not in sys.path:
        sys.path.insert(0, p)

import crate_replay
import oracle

MUTATIONS = {
    "admitDuplicate": ("duplicate != 0 || (same_class != 1 && cross_class != 1)", "same_class != 1 && cross_class != 1"),
    "admitColumnLimit": ("else if count >= COLUMNS {", "else if count > COLUMNS {"),
    "postureDeclared": ("else if declared == POSTURES {", "else if declared >= POSTURES {"),
    "posturePlatform": ("!matches!(platform, 1 | 2) || declared == 0", "declared == 0"),
    "broadcastScope": ("if scope != 2 || !(1..=6).contains(&selected) || current > 6 {", "if scope == 0 || !(1..=6).contains(&selected) || current > 6 {"),
    "broadcastDesktopDefault": ("(1, 0) => 2,", "(1, 0) => 1,"),
    "broadcastDesktopKeep": ("(1, previous) => previous,", "(1, previous) => 2,"),
    "consoleStepDismiss": ("core/workbench/src/console.rs", "(3, true) if token_matches => 4,", "(3, true) => 4,"),
    "consoleStepStatusFrozen": ("core/workbench/src/console.rs", "(4, true) => 6,", "(4, true) => 5,"),
    "consoleStepStatusLive": ("core/workbench/src/console.rs", "(4, false) => 5,", "(4, false) => 0,"),
    "consoleNoteEmpty": ("core/workbench/src/console.rs", "(1..=4096).contains(&note_bytes)", "(0..=4096).contains(&note_bytes)"),
    "consoleNoteMax": ("core/workbench/src/console.rs", "(1..=4096).contains(&note_bytes)", "(1..=4097).contains(&note_bytes)"),
    "preset3Width": ("core/workbench/src/browser.rs", "3 => 1280,", "3 => 0,"),
    "preset3Height": ("core/workbench/src/browser.rs", "3 => 720,", "3 => 0,"),
}


def run_model_compare(model, rust):
    flag = range(2)
    maximum = (1 << 64) - 1
    rows = list(itertools.product((0, 2, 3, 4, maximum), flag, flag, flag,
                                  range(3), (0, 1, 5, 6, 7, maximum), range(1, 7), range(7)))
    rows = [row + (0, 0, 0) for row in rows]
    rows += [(n, d, s, x, 1, 1, 1, 1, a, b, c)
             for n, d, s, x, a, b, c in itertools.product((0, 1, 2, 127, 128, 4096, 4097, maximum), *([flag] * 6))]
    rows += [(n, d, s, x, platform, 1, 1, stage, a, b, c)
             for n, d, s, x, a, b, c, platform, stage in itertools.product((0, 1, 2), *([flag] * 6), range(3), range(7))]
    rows += [(n, d, s, x, 0, 0, 1, 0, a, b, c)
             for n, d, s, x, a, b, c in itertools.product(range(8), *([flag] * 6))]
    rows += [(n, d, s, x, 2, 0, 1, 1, a, b, c)
             for n, d, s, x, a, b, c in itertools.product(range(1, 9), *([flag] * 6))]
    data = "".join(" ".join(map(str, row)) + "\n" for row in rows)

    def run(*args):
        return subprocess.check_output(args, text=True, input=data, timeout=60).splitlines()

    actual, expected = run(rust, "--json"), run(model)
    if len(actual) != len(rows) or len(expected) != len(rows):
        raise ValueError("incomplete comparison")
    for row, got, want in zip(rows, actual, expected):
        admission, scope, broadcast, *policy = map(int, want.split())
        ref = oracle.reference_row(row)
        if [admission, scope, broadcast, *policy] != ref:
            raise ValueError((row, want, ref))
        if json.loads(got) != dict(admission=admission, scope=scope, broadcast=broadcast, policy=policy):
            raise ValueError((row, want, got))
    print(json.dumps({"ok": True, "workbenchCases": len(rows)}))


def parse_rust_line(line: str):
    obj = json.loads(line)
    return [obj["admission"], obj["scope"], obj["broadcast"], *obj["policy"]]


def check_local():
    oracle_receipt = oracle.verify_frozen()
    rows = oracle.cases()
    expected = json.loads((HERE / "vectors.json").read_bytes())
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    receipt = crate_replay.replay_and_mutate(
        domain="workbench",
        bin_name="faber-workbench",
        cli_args=["--json"],
        source_rel="core/workbench/src/lib.rs",
        vectors_sha256=oracle_receipt["vectorsSha256"],
        stdin_data=stdin_data,
        expected=expected,
        parse_line=parse_rust_line,
        mutations=MUTATIONS,
    )
    print(json.dumps(receipt, sort_keys=True))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--model")
    parser.add_argument("--rust")
    args = parser.parse_args()
    if args.model or args.rust:
        if not (args.model and args.rust):
            raise SystemExit("Both --model and --rust are required together")
        run_model_compare(args.model, args.rust)
    else:
        check_local()
