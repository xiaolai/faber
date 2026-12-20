"""Compare host admission, pressure eligibility and eviction ordering."""
import argparse
import hashlib
import itertools
import json
from pathlib import Path
import subprocess

MAX = 2**64 - 1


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


def reference(p, heavy, active, slots, used, adding, limit, disk, free, required,
              background, suspended, web, first, age, second, other_age,
              state, lease_web, zero, probe, cancel, verified, release, queued, occupied, fg, blocked, stage, *vm):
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
    charge = 0 if lease_web and state in (1,4) else 1 if state in (1,4,5) else 3 if state == 7 else 2
    reuse = zero if lease_web else 2
    budget = next((i for i, x in enumerate((lease_web, zero, cancel, verified, release), 1) if x), 0)
    queue = next((i for i, x in enumerate((disk==1, disk==2, cancel, verified, release, queued, occupied, fg), 6) if x), 0)
    fits = int(used + adding + active + slots <= limit)
    denied = (not lease_web, not zero, blocked and state in (1,4,5) and cancel, not verified, not release)
    capacity = next((i for i, failed in enumerate(denied, 1) if failed), 0)
    retained = max(used, adding) if lease_web else adding
    placement = (2 if lease_web else 3 if zero else 4) if state == 7 else int(state in (1,4,5))
    source = 1 if lease_web else 2 if zero else 3 if verified else 0
    return [code, int(eligible), int(before), recovery, cancellation, refund, schedule, checkpoint(*vm[:4]), [1,7,7,7,3,7,7,0,0][state], plan, charge, reuse, budget, queue, fits, capacity, retained, placement, source, max(0, used - adding),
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
            (0 if cancel == 0 else (1 if verified else (2 if release else 0)))]


def compare(rows, model, rust):
    if len(model) != len(rows) or len(rust) != len(rows):
        raise ValueError(f"Expected {len(rows)} rows, got model={len(model)} Rust={len(rust)}")
    for row, m, r in zip(rows, model, rust):
        expected = reference(*row)
        a = list(map(int, m.split()))
        results = json.loads(r)
        b = results[:-1] + results[-1]
        if a != expected or b != expected or any(type(n) is not int for n in b):
            raise ValueError(json.dumps(dict(input=row, expected=expected, model=a, rust=b)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", required=True, type=Path)
    parser.add_argument("--rust", required=True, type=Path)
    opts = parser.parse_args()
    if opts.model.samefile(opts.rust):
        parser.error("Expected distinct executables")
    rows = list(cases())
    data = "".join(" ".join(map(str, row)) + "\n" for row in rows).encode()
    model = subprocess.check_output([opts.model.resolve()], input=data, timeout=120)
    rust = subprocess.check_output([opts.rust.resolve(), "--json"], input=data, timeout=120)
    compare(rows, model.splitlines(), rust.splitlines())
    print(json.dumps(dict(ok=True, cases=len(rows),
                          inputSha256=hashlib.sha256(data).hexdigest(),
                          modelSha256=hashlib.sha256(opts.model.read_bytes()).hexdigest(),
                          rustSha256=hashlib.sha256(opts.rust.read_bytes()).hexdigest())))


if __name__ == "__main__":
    main()
