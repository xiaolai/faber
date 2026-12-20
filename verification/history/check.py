"""Compare history observation and session rules against frozen vectors, production Rust, and live mutants."""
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
    "conflictSameHead": ("!image.same_head || (self.automatic && !self.current.following)", "self.automatic && !self.current.following"),
    "conflictAutoFollow": ("!image.same_head || (self.automatic && !self.current.following)", "!image.same_head"),
    "insertRevisionSuccess": ("capture && image.success && !image.same_digest", "capture && !image.same_digest"),
    "insertRevisionDigest": ("capture && image.success && !image.same_digest", "capture && image.success"),
    "appendEventAuto": ("!self.automatic || insert_revision || image.problem_changed", "insert_revision || image.problem_changed"),
    "appendEventChanged": ("!self.automatic || insert_revision || image.problem_changed", "!self.automatic || insert_revision"),
}


def run_model_compare(model, rust):
    rows = list(itertools.product(*([range(2)] * 6), range(21), range(18)))
    data = "".join(" ".join(map(str, row)) + "\n" for row in rows)

    def run(*cmd):
        result = subprocess.check_output(cmd, text=True, input=data, timeout=30).splitlines()
        if len(result) != len(rows):
            raise ValueError("incomplete history comparison")
        return result

    for row, reference, result in zip(rows, run(model), run(rust, "--json")):
        conflict, added, event, install, reload_v, *records = map(int, reference.split())
        expected = [1, 0, 0] if conflict else [0, added, event]
        expected.extend([install, reload_v, *records])
        if expected != json.loads(result):
            raise ValueError((row, expected, result))
    print(json.dumps({"ok": True, "historyCases": len(rows)}))


def check_local():
    oracle_receipt = oracle.verify_frozen()
    rows = oracle.cases()
    expected = json.loads((HERE / "vectors.json").read_bytes())
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    receipt = crate_replay.replay_and_mutate(
        domain="history",
        bin_name="faber-history",
        cli_args=["--json"],
        source_rel="core/review/src/history.rs",
        vectors_sha256=oracle_receipt["vectorsSha256"],
        stdin_data=stdin_data,
        expected=expected,
        parse_line=json.loads,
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
