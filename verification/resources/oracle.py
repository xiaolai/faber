"""Independent Python oracle for host resource admission, eviction, lease recovery, and checkpoints."""
import argparse
import hashlib
import itertools
import json
from pathlib import Path
import subprocess

HERE = Path(__file__).resolve().parent
MAX = (1 << 64) - 1


def cases():
    rows = []
    # Governor admission boundaries: pressure, heavy/slots, ram overflow, disk mode/free
    for pressure, heavy, active, slots in itertools.product(range(3), range(2), (0, 1, 2), (1, 2)):
        for used, adding, limit in ((0, 1, 1), (1, 1, 1), (MAX, 1, MAX), (1, 2, 2)):
            for mode, free in ((0, 0), (1, 1), (2, 0), (2, 1)):
                rows.append((pressure, heavy, active, slots, used, adding, limit, mode, free, 1, 1, 0, 0, 0, 1, 1, 0) + (0,) * 20)
    # Eviction eligibility & ordering (all 24 pressure/bg/suspended/web combos + priority/age pairs)
    for pressure, bg, suspended, web in itertools.product(range(3), range(2), range(2), range(2)):
        for pair in ((0, 1, 0, 2), (0, 2, 0, 1), (0, 2, 1, 1), (1, 1, 0, 2), (MAX, 0, MAX, 1)):
            rows.append((pressure, 0, 0, 2, 1, 2, 3, 2, MAX, MAX, bg, suspended, web, *pair) + (0,) * 20)
    # Lease recovery, cancellation, refund, schedule across all states & probes
    for state, lease_web, zero, probe, cancel in itertools.product(range(9), range(2), range(2), range(4), range(2)):
        rows.append((0,) * 17 + (state, lease_web, zero, probe, cancel, 1, 1, 0, 0, 1, 0, state % 5) + (0,) * 8)
    for verified, release, queued, occupied, fg, blocked, stage in itertools.product(
        range(2), range(2), range(2), range(2), range(2), range(2), (0, 1, 4)
    ):
        rows.append((0,) * 17 + (1, 0, 0, 0, verified ^ release, verified, release, queued, occupied, fg, blocked, stage) + (0,) * 8)
    # Full (verified, blocked, lease_web) matrix for release_idle standalone override & linux_preview(1, 1)
    for verified, blocked, lease_web in itertools.product(range(2), range(2), range(2)):
        rows.append((0,) * 17 + (1, lease_web, 0, 0, 0, verified, 1, 0, 0, 1, blocked, 0) + (0,) * 8)
    # VM checkpoint transitions
    for op, status, step, outcome in itertools.product(range(4), range(2), range(13), range(3)):
        rows.append((0,) * 29 + (op, status, step, outcome) + (0,) * 4)
    # Reservation launch plan
    for phase, durable, flag, kind in itertools.product(range(4), range(2), range(2), (0, 1, 8, 9, 13)):
        rows.append((0,) * 33 + (phase, durable, flag, kind))
    return rows


def checkpoint(op, status, step, outcome):
    if status != int(op == 3):
        return 16
    if outcome:
        if op != 3:
            return 14
        return {3: 15 if outcome == 2 else 10, 6: 12, 7: 11}.get(step, 14)
    path = [[0, 1, 3, 13], [0, 1, 2, 3, 13], [0, 1, 2, 3, 4, 13],
            [0, 5, 6, 7, 3, 8, 9, 13]][op]
    edges = dict(zip(path, path[1:]))
    if op == 3:
        edges.update({10: 11, 11: 12})
    return edges.get(step, 14)


def reference_row(row):
    (p, heavy, active, slots, used, adding, limit, disk, free, required,
     background, suspended, web, first, age, second, other_age,
     state, lease_web, zero, probe, cancel, verified, release, queued, occupied, fg, blocked, stage, *vm) = row
    failures = (p == 2, heavy and active >= slots, min(MAX, used + adding) > limit,
                disk == 1, disk == 2 and free < required)
    code = next((i for i, failed in enumerate(failures, 1) if failed), 0)
    eligible = p != 0 and background and not suspended and not web
    before = first < second if p == 2 and first != second else age < other_age
    recovery = [9, 2, 5, 8 - cancel][probe]
    if state in (0, 7, 8):
        recovery = state
    elif lease_web and (zero or state == 6):
        recovery = 6
    elif state in (3, 4):
        recovery = state
    cancellation = [1, 2, 2, 2, 2, 2, 2, 0, 0][state]
    refund = verified * (1 + cancel + 2 * int(release and not (queued or occupied)))
    schedule = [int(not cancel and not (fg and blocked)), 2 * fg, 3, 2, 4 + fg][stage]
    phase, durable, flag, kind = vm[4:]
    plan = [2 if flag else durable, 2 if kind < 9 else 3 * durable,
            3, 2 if flag and kind == 1 else 0][phase]
    charge = 0 if lease_web and state in (1, 4) else 1 if state in (1, 4, 5) else 3 if state == 7 else 2
    reuse = zero if lease_web else 2
    budget = next((i for i, x in enumerate((lease_web, zero, cancel, verified, release), 1) if x), 0)
    queue = next((i for i, x in enumerate((disk == 1, disk == 2, cancel, verified, release, queued, occupied, fg), 6) if x), 0)
    fits = int(used + adding + active + slots <= limit)
    denied = (not lease_web, not zero, blocked and state in (1, 4, 5) and cancel, not verified, not release)
    capacity = next((i for i, failed in enumerate(denied, 1) if failed), 0)
    retained = max(used, adding) if lease_web else adding
    placement = (2 if lease_web else 3 if zero else 4) if state == 7 else int(state in (1, 4, 5))
    source = 1 if lease_web else 2 if zero else 3 if verified else 0
    return [
        code, int(eligible), int(before), recovery, cancellation, refund, schedule, checkpoint(*vm[:4]),
        [1, 7, 7, 7, 3, 7, 7, 0, 0][state], plan, charge, reuse, budget, queue, fits, capacity, retained,
        placement, source, max(0, used - adding),
        (1 if lease_web and zero and cancel else 0),
        (1 if zero and cancel and verified and release else 0),
        (1 if cancel and verified else 0),
        (1 if verified and release else 0),
        (1 if release and queued and occupied and fg else 0),
        (1 if queued and occupied else 0),
        (1 if occupied and fg and blocked and lease_web else 0),
        (1 if fg and blocked and lease_web else 0),
        (1 if blocked and lease_web and zero and cancel else 0),
        (1 if lease_web and zero else 0),
        (1 if zero and cancel and verified else 0),
        (1 if cancel and verified else 0),
        (1 if verified and release else 0),
        (1 if release and queued and occupied else 0),
        (1 if queued and occupied else 0),
        (1 if occupied and fg else 0),
        (1 if fg and blocked else 0),
        (1 if blocked and lease_web else 0),
        (1 if lease_web and zero else 0),
        (1 if zero and cancel else 0),
        (1 if cancel and verified else 0),
        (1 if verified and release and queued else 0),
        (1 if release and queued and occupied and fg else 0),
        (1 if queued and occupied and fg and blocked else 0),
        (1 if occupied and fg else 0),
        (1 if fg and blocked and lease_web else 0),
        (1 if blocked and lease_web else 0),
        (1 if lease_web and zero else 0),
        (1 if zero and cancel else 0),
        (1 if cancel and verified and release else 0),
        (1 if verified and release else 0),
        (1 if release and queued else 0),
        (1 if queued and occupied else 0),
        (1 if occupied and fg else 0),
        (1 if fg and blocked else 0),
        (1 if blocked and lease_web else 0),
        int(verified and (not blocked or lease_web)),
        int(blocked or lease_web),
        (1 if lease_web and zero else 0),
        (1 if zero else (2 if cancel else 0)),
        (1 if cancel or verified else (2 if release else 0)),
        (1 if release else (0 if verified == 0 and queued == 0 else (2 if occupied else 3))),
        (1 if release and queued else (1 if release == 0 and occupied and fg else 0)),
        (1 if queued else (2 if occupied else 0)),
        (1 if occupied and fg == 0 else (2 if blocked == 0 else (3 if occupied == 0 and lease_web == 0 else 0))),
        (1 if fg else (2 if blocked else (3 if lease_web else (4 if zero else 0)))),
        (1 if blocked else (2 if lease_web else (3 if zero and cancel else 0))),
        (0 if lease_web else (5 if zero else 1)),
        (1 if zero == 0 or cancel else (2 if verified == 0 else 0)),
        (0 if cancel == 0 else (1 if verified else (2 if release else 0))),
    ]


def expected_outputs():
    return [reference_row(row) for row in cases()]


def check_binary(binary: str):
    rows = cases()
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    out = subprocess.check_output([binary], input=stdin_data, text=True, timeout=60).splitlines()
    if len(out) != len(rows):
        raise ValueError(f"Incomplete resources model output ({len(out)} != {len(rows)})")
    actual = [list(map(int, line.split())) for line in out]
    want = expected_outputs()
    if actual != want:
        idx = next(i for i, (a, b) in enumerate(zip(actual, want)) if a != b)
        raise ValueError(f"Resources model diverged from oracle at case {idx}")
    return actual


def verify_frozen():
    raw = (HERE / "vectors.json").read_bytes()
    pin = (HERE / "vectors.json.sha256").read_text().split()[0]
    if hashlib.sha256(raw).hexdigest() != pin:
        raise ValueError("Resources vector checksum mismatch")
    frozen = json.loads(raw)
    want = expected_outputs()
    if frozen != want:
        raise ValueError("Frozen resources vectors diverged from independent oracle")
    return dict(ok=True, vectorsSha256=pin, cases=len(want))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", help="Proved resources Rattle executable")
    parser.add_argument("--verify-vectors", action="store_true")
    args = parser.parse_args()
    if args.binary:
        print(json.dumps(check_binary(args.binary), separators=(",", ":")))
    else:
        print(json.dumps(verify_frozen()))
