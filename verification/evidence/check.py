"""Compare design ledger write/replay and pin evidence rules against frozen vectors, production Rust, and live mutants."""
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

MUTATIONS = {
    "writeExpired": ("if closed || expired {", "if closed && expired {"),
    "writeFrozen": ("else if frozen && !allow_frozen {", "else if frozen && allow_frozen {"),
    "writeUnauthorized": ("else if !writer {\n        Write::Unauthorized", "else if !writer {\n        Write::Granted"),
    "writeIdentity": ("else if !identity {\n        Write::Stale", "else if !identity {\n        Write::Granted"),
    "replayFrozen": ("else if frozen {\n        Replay::Frozen", "else if frozen {\n        Replay::Current"),
    "replayIdentity": ("else if !identity {\n        Replay::Superseded", "else if !identity {\n        Replay::Current"),
    "pinGateFrame": ("unique && visible && enabled && gradable && rules && route && frame", "unique && visible && enabled && gradable && rules && route"),
    "pinVerdictFailed": ("else if failed {\n        Verdict::StillFailing", "else if failed {\n        Verdict::Cleared"),
}


def cases():
    return itertools.product((0, 1), repeat=15)


def compare(rows, model, rust):
    if len(model) != len(rows) or len(rust) != len(rows):
        raise ValueError(f"Expected {len(rows)} rows, got model={len(model)} Rust={len(rust)}")
    for row, m, r in zip(rows, model, rust):
        expected = oracle.reference_row(*row)
        a = list(map(int, m.split()))
        data = json.loads(r)
        b = data[:-1] + data[-1]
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
        ok=True, cases=len(rows), flagCombinations=len(rows),
        inputSha256=hashlib.sha256(data).hexdigest(),
        modelSha256=hashlib.sha256(model.read_bytes()).hexdigest(),
        rustSha256=hashlib.sha256(rust.read_bytes()).hexdigest(),
    )))


def parse_rust_line(line: str):
    data = json.loads(line)
    return data[:-1] + data[-1]


def check_local():
    oracle_receipt = oracle.verify_frozen()
    rows = oracle.cases()
    expected = json.loads((HERE / "vectors.json").read_bytes())
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    receipt = crate_replay.replay_and_mutate(
        domain="evidence",
        bin_name="faber-evidence",
        cli_args=["--json"],
        source_rel="core/evidence/src/lib.rs",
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
