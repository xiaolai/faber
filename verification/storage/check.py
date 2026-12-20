"""Compare storage transaction, capacity, pagination, and gate rules against frozen vectors and live mutants."""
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
    "beginToApply": ("(Begin, true) => Apply,", "(Begin, true) => Commit,"),
    "commitToDone": ("(Commit, true) => Done,", "(Commit, true) => Rollback,"),
    "rollbackOnFail": ("(Apply | Commit, false) => Rollback,", "(Apply | Commit, false) => Failed,"),
    "zeroBytesFit": ("bytes > 0 && used.checked_add(bytes)", "used.checked_add(bytes)"),
    "capacityBound": ("v <= 1 << 31", "v < 1 << 31"),
    "pageMore": ("count > PAGE", "count >= PAGE"),
    "watchForeground": ("following && (!foreground || recent)", "following && (!foreground && recent)"),
    "updateGateUnknown": ("if !known {\n        4", "if !known {\n        0"),
}


def run_model_compare(model, rust):
    limit = 2**31
    maximum = 2**64 - 1
    amounts = [0, 1, limit - 1, limit, limit + 1, maximum]
    rows = list(itertools.product([0, 1, 2, 3, 4, 5, maximum], [0, 1, 2], amounts, amounts, [0, 99, 100, 101, maximum]))
    rows = [row + (0,) * 8 for row in rows]
    rows.extend((0,) * 5 + flags for flags in itertools.product(range(2), repeat=8))
    rows.extend((0, 1, 0, 0, 0) + flags for flags in itertools.product(range(2), repeat=8))
    rows.extend((2, 1, 1, 1, 1) + flags for flags in itertools.product(range(2), repeat=8))
    bounds = [0, 1, 2**63 - 2, 2**63 - 1, 2**63, maximum]
    rows.extend(
        (step, 1, now, expiry, captured, 1, 0, 1, 0, 0, 0, 1, 1)
        for step, now, expiry, captured in itertools.product(range(6, 10), bounds, bounds, [0, 5000, 5001, 5002, maximum])
    )
    data = "".join(" ".join(map(str, row)) + "\n" for row in rows)

    def run(command):
        return subprocess.check_output([command], text=True, input=data, timeout=30).splitlines()

    for row, m, r in zip(rows, run(model), run(rust), strict=True):
        if list(map(int, m.split())) != json.loads(r):
            raise ValueError((row, m, r))
    print(json.dumps({"ok": True, "storageCases": len(rows)}))


def check_local():
    oracle_receipt = oracle.verify_frozen()
    rows = oracle.cases()
    expected = json.loads((HERE / "vectors.json").read_bytes())
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    receipt = crate_replay.replay_and_mutate(
        domain="storage",
        bin_name="faber-storage",
        cli_args=[],
        source_rel="core/review/src/storage.rs",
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
