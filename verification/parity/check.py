"""Compare parity hint precedence, thresholds, and lifecycle rules against frozen vectors and live mutants."""
import argparse
import hashlib
import itertools
import json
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

EXPECTED_FULL_CASES = 2667
EXPECTED_LOCAL_CASES = 1125

MUTATIONS = {
    "frameDigest": ("ok && board && revision && bytes && digest", "ok && board && revision && bytes"),
    "hintInitialClip": ("if !history && clipped {", "if false {"),
    "hintMissingControl": ("return if control { Hint::Absent } else { Hint::None };", "return Hint::Absent;"),
    "hintRestored": ("if history && prior != clipped {", "if history && prior == clipped {"),
    "geometryThreshold": ("spread > 2.0", "spread >= 2.0"),
    "styleThreshold": ("spread > 0.01", "spread >= 0.01"),
    "scrollThreshold": ("distance.abs() <= 0.01 + f64::EPSILON", "distance.abs() < 0.01 + f64::EPSILON"),
    "webBusy": ("(0, _) if busy => 1,", "(0, _) if busy => 0,"),
    "webBound": ("if bound {\n                8", "if !bound {\n                8"),
    "cellSelected": ("(false, _, _) => 0,", "(false, _, _) => 1,"),
}


def cases():
    for flags in itertools.product(range(2), repeat=6):
        for kind, threshold in enumerate((2.0, 0.01, 0.01 + 2**-52)):
            center = struct.unpack(">Q", struct.pack(">d", threshold))[0]
            for bits in (0, 1, center - 1, center, center + 1, 0x7fefffffffffffff, 0x7ff0000000000000):
                yield (*flags, kind, bits, *([0] * 22))
    for values in itertools.product(range(6), range(2), range(2), range(2), range(3), range(2)):
        yield (0,) * 8 + values + (0,) * 16
    for values in itertools.product(range(2), repeat=3):
        yield (0,) * 14 + values + (0,) * 13
    for values in itertools.product(range(6), *([range(2)] * 6)):
        yield (0,) * 17 + values + (0,) * 6
    for values in itertools.product(range(2), repeat=6):
        yield (0,) * 24 + values
    for event in range(12):
        for facts in itertools.product(range(2), repeat=5):
            yield (1,) + (0,) * 16 + (event % 6,) + facts + (event // 6,) + (1,) * 6


def compare(rows, model, rust):
    if len(model) != len(rows) or len(rust) != len(rows):
        raise ValueError(f"Expected {len(rows)} rows, got model={len(model)} Rust={len(rust)}")
    for row, m, r in zip(rows, model, rust):
        expected = oracle.reference_row(row)
        a = list(map(int, m.split()))
        b = json.loads(r)
        if a != expected or b != expected or any(type(n) is not int for n in b):
            raise ValueError(json.dumps(dict(input=row, expected=expected, model=a, rust=b)))


def full_model_rows():
    """Canonical full Rattle-vs-Rust sweep matching verification/run.py."""
    rows = [(*row, i % 12, (i // 12) % 14) for i, row in enumerate(cases())]
    # Include the full (op, key) boundary matrix (0..12 x 0..14) covering out-of-range tags.
    rows.extend((0,) * 30 + (op, key) for op in range(13) for key in range(15))
    return rows


def run_model_compare(model, rust):
    rows = full_model_rows()
    if len(rows) != EXPECTED_FULL_CASES:
        raise ValueError(f"Parity full case count drifted: got {len(rows)}, expected {EXPECTED_FULL_CASES}")
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    m_out = subprocess.check_output([model], input=stdin_data, text=True, timeout=60).splitlines()
    r_out = subprocess.check_output([rust, "--json"], input=stdin_data, text=True, timeout=60).splitlines()
    compare(rows, m_out, r_out)
    print(json.dumps({"ok": True, "cases": len(rows), "localCases": EXPECTED_LOCAL_CASES, "flagCombinations": 64}))


def check_local():
    oracle_receipt = oracle.verify_frozen()
    rows = oracle.cases()
    if len(rows) != EXPECTED_LOCAL_CASES:
        raise ValueError(f"Parity local case count drifted: got {len(rows)}, expected {EXPECTED_LOCAL_CASES}")
    expected = json.loads((HERE / "vectors.json").read_bytes())
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    receipt = crate_replay.replay_and_mutate(
        domain="parity",
        bin_name="faber-parity",
        cli_args=["--json"],
        source_rel="core/parity/src/lib.rs",
        vectors_sha256=oracle_receipt["vectorsSha256"],
        stdin_data=stdin_data,
        expected=expected,
        parse_line=json.loads,
        mutations=MUTATIONS,
    )
    receipt["fullModelCases"] = EXPECTED_FULL_CASES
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
