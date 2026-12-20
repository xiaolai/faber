"""Compare host resource admission, eviction, and lease rules against frozen vectors, production Rust, and live mutants."""
import argparse
import hashlib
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

MAX = 2**64 - 1

MUTATIONS = {
    "pressureLimit": ("if pressure >= 2 {", "if pressure > 2 {"),
    "heavySlots": ("else if heavy != 0 && active >= slots {", "else if heavy != 0 && active > slots {"),
    "ramOverflow": ("reserved.saturating_add(request) > limit", "reserved.saturating_add(request) >= limit"),
    "diskRequired": ("else if available < required {", "else if available <= required {"),
    "evictWeb": ("suspended == 0 && web == 0", "suspended == 0"),
    "evictBackground": ("matches!(pressure, 1 | 2) && background == 1", "matches!(pressure, 1 | 2)"),
    "evictOrderPressure": ("if pressure == 2 {", "if pressure == 1 {"),
    "releaseIdleVerified": ("core/resources/src/lease_workflow.rs", "verified && (!job_only || owns_host)", "!job_only || owns_host"),
    "releaseIdleOwnsHost": ("core/resources/src/lease_workflow.rs", "verified && (!job_only || owns_host)", "verified && !job_only"),
    "linuxPreviewXor": ("core/resources/src/lease_workflow.rs", "managed || remote", "managed != remote"),
    "linuxPreviewAnd": ("core/resources/src/lease_workflow.rs", "managed || remote", "managed && remote"),
}


def governor_cases():
    values = (0, 1, 2, MAX - 1, MAX)
    for pressure, heavy, active, slots in itertools.product(range(3), range(2), range(3), range(3)):
        for ram in itertools.product(values, repeat=3):
            for mode, free in itertools.product(range(3), range(3)):
                yield pressure, heavy, active, slots, *ram, mode, free, 1, 1, 0, 0, 0, 1, 1, 0
    for pressure, bg, suspended, web in itertools.product(range(3), range(2), range(2), range(2)):
        for pair in itertools.product(values, repeat=4):
            yield pressure, 0, 0, 2, 1, 2, 3, 2, MAX, MAX, bg, suspended, web, *pair


def lease_cases():
    for row in governor_cases():
        yield row + (0,) * 12
    for facts in itertools.product(range(9), range(2), range(2), range(4), *([range(2)] * 7), range(5)):
        yield (0,) * 17 + facts


def cases():
    for row in lease_cases():
        yield row + (0,) * 8
    for vm in itertools.product(range(4), range(3), range(13), range(3)):
        yield (0,) * 29 + vm + (0,) * 4
    for facts in itertools.product(range(4), range(2), range(2), range(14)):
        yield (0,) * 33 + facts


def compare(rows, model, rust):
    if len(model) != len(rows) or len(rust) != len(rows):
        raise ValueError(f"Expected {len(rows)} rows, got model={len(model)} Rust={len(rust)}")
    for row, m, r in zip(rows, model, rust):
        expected = oracle.reference_row(row)
        a = list(map(int, m.split()))
        results = json.loads(r)
        b = results[:-1] + results[-1]
        if a != expected or b != expected or any(type(n) is not int for n in b):
            raise ValueError(json.dumps(dict(input=row, expected=expected, model=a, rust=b)))


def run_model_compare(model: Path, rust: Path):
    if model.samefile(rust):
        raise SystemExit("Expected distinct executables")
    rows = list(cases())
    data = "".join(" ".join(map(str, row)) + "\n" for row in rows).encode()
    m_out = subprocess.check_output([model.resolve()], input=data, timeout=120)
    r_out = subprocess.check_output([rust.resolve(), "--json"], input=data, timeout=120)
    compare(rows, m_out.splitlines(), r_out.splitlines())
    print(json.dumps(dict(
        ok=True, cases=len(rows),
        inputSha256=hashlib.sha256(data).hexdigest(),
        modelSha256=hashlib.sha256(model.read_bytes()).hexdigest(),
        rustSha256=hashlib.sha256(rust.read_bytes()).hexdigest(),
    )))


def parse_rust_line(line: str):
    results = json.loads(line)
    return results[:-1] + results[-1]


def check_local():
    oracle_receipt = oracle.verify_frozen()
    rows = oracle.cases()
    expected = json.loads((HERE / "vectors.json").read_bytes())
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    receipt = crate_replay.replay_and_mutate(
        domain="resources",
        bin_name="faber-resources",
        cli_args=["--json"],
        source_rel="core/resources/src/lib.rs",
        vectors_sha256=oracle_receipt["vectorsSha256"],
        stdin_data=stdin_data,
        expected=expected,
        parse_line=parse_rust_line,
        mutations=MUTATIONS,
    )
    print(json.dumps(receipt, sort_keys=True))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", type=Path)
    parser.add_argument("--rust", type=Path)
    opts = parser.parse_args()
    if opts.model or opts.rust:
        if not (opts.model and opts.rust):
            raise SystemExit("Both --model and --rust are required together")
        run_model_compare(opts.model, opts.rust)
    else:
        check_local()
