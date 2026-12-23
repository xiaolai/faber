"""Compare optical warning mask against frozen Rattle vectors, production Rust, and live mutants."""
import argparse
import itertools
import json
import math
from pathlib import Path
import struct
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
    "coverageLimit": ("coverage < LIMITS[0],", "coverage <= LIMITS[0],"),
    "survivalLimit": ("survival < LIMITS[1],", "survival <= LIMITS[1],"),
    "androidLimit": ("android > LIMITS[2],", "android >= LIMITS[2],"),
    "pwaLimit": ("pwa > LIMITS[2],", "pwa >= LIMITS[2],"),
    "contrastZero": ("ratio > 0.0 && ratio < LIMITS[3]", "ratio >= 0.0 && ratio < LIMITS[3]"),
    "contrastLimit": ("ratio > 0.0 && ratio < LIMITS[3]", "ratio > 0.0 && ratio <= LIMITS[3]"),
}


def run(args, data):
    return subprocess.check_output(args, input=data, text=True, timeout=60).splitlines()


def bits(value):
    return struct.unpack(">Q", struct.pack(">d", value))[0]


def run_model_compare(model, rust):
    limits = (0.35, 0.60, 0.02, 0.02, 2.5, 2.5)
    cases = list(itertools.product(*[
        (0.0, math.nextafter(x, 0), x, math.nextafter(x, math.inf), 1.0 if i < 4 else 21.0)
        for i, x in enumerate(limits)
    ]))
    reference = run([model], "".join(" ".join(str(bits(x)) for x in row) + "\n" for row in cases))
    actual = run([rust, "--json"], "".join(" ".join(map(str, row)) + "\n" for row in cases))
    if len(reference) != len(cases) or len(actual) != len(cases):
        raise ValueError("incomplete comparison")
    for row, want, got in zip(cases, reference, actual):
        flags = want.split()
        if len(flags) != 6 or not set(flags) <= {"0", "1"}:
            raise ValueError(want)
        if json.loads(got) != {"warnings": sum(int(f) << i for i, f in enumerate(flags))}:
            raise ValueError((row, flags, got))
    print(json.dumps({"ok": True, "opticalCases": len(cases)}))


def check_local():
    oracle_receipt = oracle.verify_frozen()
    rows = oracle.cases()
    expected = json.loads((HERE / "vectors.json").read_bytes())
    stdin_data = "".join(" ".join(repr(x) for x in row) + "\n" for row in rows)
    receipt = crate_replay.replay_and_mutate(
        domain="policy",
        bin_name="faber-policy",
        cli_args=["--json"],
        source_rel="core/policy/src/optical_rules.rs",
        vectors_sha256=oracle_receipt["vectorsSha256"],
        stdin_data=stdin_data,
        expected=expected,
        parse_line=lambda line: json.loads(line)["warnings"],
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
