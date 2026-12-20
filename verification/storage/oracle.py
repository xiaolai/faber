"""Independent Python oracle for storage transaction, capacity, pagination, and gate rules."""
import argparse
import hashlib
import itertools
import json
from pathlib import Path
import subprocess

HERE = Path(__file__).resolve().parent
LIMIT = 1 << 31
I64_MAX = (1 << 63) - 1
U64_MAX = (1 << 64) - 1


def cases():
    rows = []
    # Transaction step transitions + watch + outcome (including 6, 7 boundaries and (step=1, ok=0, used=0))
    for step, ok in itertools.product((0, 1, 2, 3, 4, 5, 6, 7, 8, 9, U64_MAX), (0, 1, 2)):
        rows.append((step, ok, 1, 1, 100, 0, 0, 0, 0, 0, 0, 0, 0))
    for ok, used in itertools.product((0, 1), (0, 1)):
        rows.append((1, ok, used, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    # Capacity fits, available, advance, pagination more
    amounts = (0, 1, LIMIT - 1, LIMIT, LIMIT + 1, I64_MAX - 1, I64_MAX, U64_MAX)
    for used, b in itertools.product(amounts, amounts):
        rows.append((1, 1, used, b, 101 if b > 100 else b, 0, 0, 0, 0, 0, 0, 0, 0))
    for count in (0, 99, 100, 101, U64_MAX):
        rows.append((0, 1, 0, 1, count, 0, 0, 0, 0, 0, 0, 0, 0))
    # All 256 8-bit flag combinations across two capture contexts (second has used=0 < b=1 for fresh())
    for flags in itertools.product(range(2), repeat=8):
        rows.append((0, 0, 0, 0, 0) + flags)
        rows.append((0, 1, 0, 1, 0) + flags)
    # Provenance & fresh time boundaries (including 2**63 and U64_MAX)
    time_bounds = (0, 1, 5000, 5001, I64_MAX, 1 << 63, U64_MAX)
    for now, expiry, captured in itertools.product(time_bounds, time_bounds, (0, 5000, 5001, 5002, 10001, U64_MAX)):
        rows.append((5, 1, now, expiry, captured, 1, 0, 1, 0, 1, 1, 1, 1))
    return rows


def reference_row(row):
    step, ok, used, b, count, queued, cancel, deadline, lease, frozen, valid, writer, current = row
    probe = 2 if (frozen == 1 and valid == 1) else 1 if (frozen == 1 or valid == 1) else 0
    # 1. next
    if step > 2:
        r_next = 5
    elif ok != 1:
        r_next = 5 if step == 0 else 3
    elif step == 2:
        r_next = 4
    else:
        r_next = step + 1
    # 2. fits
    r_fits = int(b > 0 and used <= LIMIT and b <= LIMIT - used)
    # 3. more
    r_more = int(count > 100)
    # 4. available
    r_avail = 0 if b >= used else used - b
    # 5. watch
    r_watch = int(step == 1 and (ok == 0 or used == 1))
    # 6. dispatch
    if queued != 1:
        r_disp = 0
    elif cancel != 0:
        r_disp = 1
    elif deadline != 1:
        r_disp = 2
    elif lease != 1:
        r_disp = 3
    elif frozen != 0:
        r_disp = 4
    elif valid != 1:
        r_disp = 5
    elif writer != 1:
        r_disp = 6
    elif current != 1:
        r_disp = 7
    else:
        r_disp = 8
    # 7. update_gate
    if queued != 1:
        r_upd = 4
    elif cancel != 0:
        r_upd = 1
    elif deadline != 0 or probe == 1:
        r_upd = 2
    elif lease != 0:
        r_upd = 3
    elif probe != 0:
        r_upd = 5
    else:
        r_upd = 0
    # 8. advance
    r_adv = 0 if (used > I64_MAX or b == 0 or b > I64_MAX - used) else used + b
    # 9. schedule
    r_sched = int(queued == 1 and cancel == 0 and deadline == 1)
    # 10. outcome
    r_out = 5 if step >= 8 else 1 if step == 5 else 0
    # 11. provenance
    if writer != 1 or current != 1:
        r_prov = 1
    elif b <= used or (count > used and count - used > 5000):
        r_prov = 2
    else:
        r_prov = 0
    # 12. invariant
    r_inv = int(lease == 0 and frozen == 0 and valid == 0 and writer == 0)
    # 13. workload
    if queued != 1:
        r_work = 0
    elif cancel == 1 and deadline == 0:
        r_work = 0 if (lease == 1 and frozen != 1) else 2
    else:
        r_work = 1 if lease == 1 else 0
    # 14. binding
    r_bind = 0 if valid != 1 else (1 if writer == 1 and current == 1 else 2)
    # 15. capture(ok, queued, cancel, deadline, lease, frozen, valid, writer)
    if ok != 1 or queued != 0:
        r_cap = 0
    elif cancel != 1:
        r_cap = 2
    elif deadline == 1 and lease != 1:
        r_cap = 3
    elif frozen != 1:
        r_cap = 0
    elif valid != 0 or writer != 0:
        r_cap = 4
    else:
        r_cap = 1
    # 16. live
    r_live = int(queued == 1 and cancel == 1 and deadline == 1)
    # 17. observed
    r_obs = int(all(x == 1 for x in (queued, cancel, deadline, lease, frozen, valid, writer, current)))
    # 18. readback
    if queued != 1:
        r_rb = 1
    elif cancel != 1:
        r_rb = 2
    elif deadline == 1 and lease != 1:
        r_rb = 3
    else:
        r_rb = 0
    # 19. identity
    r_id = int(frozen == 1 and valid == 1)
    # 20. expired
    r_exp = int(writer == 1 or current == 1)
    # 21. receipt
    r_rec = int(all(x == 1 for x in (queued, cancel, deadline, lease, frozen, valid, writer)))
    # 22. replay
    if queued == 0:
        r_rep = 0 if (writer == 1 and current == 1) else 2
    elif queued != 1 or cancel != 1:
        r_rep = 3
    elif deadline == 1 and lease == 1 and frozen == 0:
        r_rep = 2
    elif frozen == 1 and valid == 1:
        r_rep = 1
    else:
        r_rep = 3
    # 23. acknowledge
    r_ack = 1 if queued != 0 else 0 if cancel != 1 else 2 if deadline != 0 else 3
    # 24. session_start
    if queued != 1 or cancel != 0:
        r_ss = 0
    elif lease == 1:
        r_ss = 4 if deadline == 0 else 3 if deadline == 1 else 1
    else:
        r_ss = 2 if deadline == 0 else 1
    # 25. cached
    if frozen != 1:
        r_cached = 0
    elif valid == 1 and writer == 1:
        r_cached = 1
    elif current == 1:
        r_cached = 2
    else:
        r_cached = 0
    # 26. fresh
    r_fresh = int(used < b and frozen == 1 and valid == 1 and writer == 1 and current == 1)
    return [
        r_next, r_fits, r_more, r_avail, r_watch, r_disp, r_upd, r_adv, r_sched, r_out,
        r_prov, r_inv, r_work, r_bind, r_cap, r_live, r_obs, r_rb, r_id, r_exp,
        r_rec, r_rep, r_ack, r_ss, r_cached, r_fresh,
    ]


def expected_outputs():
    return [reference_row(row) for row in cases()]


def check_binary(binary: str):
    rows = cases()
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    out = subprocess.check_output([binary], input=stdin_data, text=True, timeout=60).splitlines()
    if len(out) != len(rows):
        raise ValueError(f"Incomplete storage model output ({len(out)} != {len(rows)})")
    actual = [list(map(int, line.split())) for line in out]
    want = expected_outputs()
    if actual != want:
        idx = next(i for i, (a, b) in enumerate(zip(actual, want)) if a != b)
        raise ValueError(f"Storage model diverged from oracle at case {idx}: row={rows[idx]} model={actual[idx]} want={want[idx]}")
    return actual


def verify_frozen():
    raw = (HERE / "vectors.json").read_bytes()
    pin = (HERE / "vectors.json.sha256").read_text().split()[0]
    if hashlib.sha256(raw).hexdigest() != pin:
        raise ValueError("Storage vector checksum mismatch")
    frozen = json.loads(raw)
    want = expected_outputs()
    if frozen != want:
        raise ValueError("Frozen storage vectors diverged from independent oracle")
    return dict(ok=True, vectorsSha256=pin, cases=len(want))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", help="Proved storage Rattle executable")
    parser.add_argument("--verify-vectors", action="store_true")
    args = parser.parse_args()
    if args.binary:
        print(json.dumps(check_binary(args.binary), separators=(",", ":")))
    else:
        print(json.dumps(verify_frozen()))
