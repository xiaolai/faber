"""Independent Python oracle for history observation, session, record, and contract rules."""
import argparse
import hashlib
import itertools
import json
from pathlib import Path
import subprocess

HERE = Path(__file__).resolve().parent


def cases():
    rows = []
    # All 64 flag combinations with representative op/key
    for flags in itertools.product(range(2), repeat=6):
        rows.append((*flags, 9, 0))
    # Full (op, key) matrix with both permitted=0 and permitted=1
    for same, op, key in itertools.product(range(2), range(21), range(18)):
        rows.append((same, 0, 1, 1, 0, 1, op, key))
    return rows


def reference_field(op, key):
    if op > 19:
        return 0
    if key == 0:
        return 2
    if key == 1 and op > 7:
        return 2
    if key == 2 and op not in (0, 2, 8):
        return 2
    if key == 3 and op == 8:
        return 2
    if key == 4 and op in (5, 13):
        return 2
    if key in (5, 9) and 13 < op < 19:
        return 2
    if key == 6 and op in (13, 14):
        return 2
    if key == 6 and op == 18:
        return 1
    if key in (7, 8, 14) and op == 13:
        return 1
    if key == 10 and 13 < op < 19 and op != 15:
        return 2
    if key == 11 and op == 4:
        return 1
    if key == 12 and op == 18:
        return 2
    if key == 12 and op == 19:
        return 1
    if key == 13 and op == 8:
        return 1
    if key == 15 and op in (8, 9):
        return 1
    if key == 16 and op in (3, 6, 7):
        return 1
    return 0


def raw_reference_row(row):
    same, automatic, following, success, duplicate, changed, op, key = row
    conflict = int(same == 0 or (automatic == 1 and following == 0))
    added = int(success == 1 and duplicate == 0)
    emit = int(automatic == 0 or added == 1 or changed == 1)
    install = int(same == 0 and automatic == 0 and following == 0 and success == 1)
    reload_v = int(same == 0 and (duplicate == 1 or changed == 1))
    bind = int(same == 1 and automatic == 1 and following == 1 and success == 1)
    obj = 1 if same != 0 else 3 if automatic != 1 else 0 if duplicate != 1 else 2 if changed == 1 else 1
    img = int(success == 1 and duplicate == 1 and same == 1 and following == 1)
    fetch = 0 if (same != 1 or automatic != 1 or following != 1) else (2 if success == 1 and duplicate == 1 else 1)
    acc = 0 if (op in (8, 12) or op > 19) else (1 if op < 8 else 2)
    fld = reference_field(op, key)
    coords = int(same == 1 and automatic == 1 and following == 1 and success == 1 and duplicate == 1)
    resp = 0 if same == 1 else 2 if automatic == 1 else 3 if following == 1 else 4 if success == 1 else 5
    if same == 1 or automatic == 1:
        ref = 0
    elif following == 1:
        ref = 1
    elif success == 0:
        ref = 2
    elif duplicate == 1:
        ref = 3
    else:
        ref = 4
    amend = 0 if same != 1 else {9: 1, 11: 2, 12: 3}.get(op, 0)
    adv = int(same == 1 and automatic == 1 and following == 1 and success == 0)
    prev = 0 if (same == 1 and automatic == 1 and following == 1) else 1
    return [conflict, added, emit, install, reload_v, bind, obj, img, fetch, acc, fld, coords, resp, ref, amend, adv, prev]


def reference_row(row):
    raw = raw_reference_row(row)
    head = [1, 0, 0] if raw[0] == 1 else [0, raw[1], raw[2]]
    return head + raw[3:]


def expected_outputs():
    return [reference_row(row) for row in cases()]


def check_binary(binary: str):
    rows = cases()
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    out = subprocess.check_output([binary], input=stdin_data, text=True, timeout=60).splitlines()
    if len(out) != len(rows):
        raise ValueError(f"Incomplete history model output ({len(out)} != {len(rows)})")
    actual_raw = [list(map(int, line.split())) for line in out]
    want_raw = [raw_reference_row(row) for row in rows]
    if actual_raw != want_raw:
        idx = next(i for i, (a, b) in enumerate(zip(actual_raw, want_raw)) if a != b)
        raise ValueError(f"History model diverged from oracle at case {idx}: row={rows[idx]} model={actual_raw[idx]} want={want_raw[idx]}")
    return [([1, 0, 0] if r[0] == 1 else [0, r[1], r[2]]) + r[3:] for r in actual_raw]


def verify_frozen():
    raw = (HERE / "vectors.json").read_bytes()
    pin = (HERE / "vectors.json.sha256").read_text().split()[0]
    if hashlib.sha256(raw).hexdigest() != pin:
        raise ValueError("History vector checksum mismatch")
    frozen = json.loads(raw)
    want = expected_outputs()
    if frozen != want:
        raise ValueError("Frozen history vectors diverged from independent oracle")
    return dict(ok=True, vectorsSha256=pin, cases=len(want))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", help="Proved history Rattle executable")
    parser.add_argument("--verify-vectors", action="store_true")
    args = parser.parse_args()
    if args.binary:
        print(json.dumps(check_binary(args.binary), separators=(",", ":")))
    else:
        print(json.dumps(verify_frozen()))
