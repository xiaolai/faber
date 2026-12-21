"""Independent Python oracle for live Icon Studio reload & live Workbench switching."""
import argparse
import hashlib
import itertools
import json
from pathlib import Path
import subprocess

HERE = Path(__file__).resolve().parent
U64_MAX = (1 << 64) - 1
SEQ_PAIRS = [
    (0, 0),
    (0, 1),
    (1, 0),
    (1, 1),
    (2, 1),
    (1, 2),
    (5, 5),
    (U64_MAX, U64_MAX),
    (U64_MAX, U64_MAX - 1),
    (U64_MAX - 1, U64_MAX),
]


def icon_external_event_ref(active_mode, valid_read, digest_changed, self_echo, pending_autosave, autosave_dirty):
    if not active_mode:
        return [0, 0, 0, 0, 0]
    if not valid_read:
        return [3, 1, 0, 0, 1]
    if not digest_changed or self_echo:
        return [0, 0, 0, 1, 0]
    if pending_autosave and autosave_dirty:
        return [2, 1, 0, 0, 2]
    return [1, int(bool(pending_autosave)), 1, 1, 0]


def icon_autosave_outcome_ref(write_ok, doc_gen_matches, has_conflict):
    if not write_ok or has_conflict:
        return [0, 0, 0]
    return [1, int(bool(doc_gen_matches)), 1]


def workbench_switch_ref(has_valid_manifest, incoming_seq, last_applied_seq, is_self_origin, can_replace_review):
    if incoming_seq <= last_applied_seq:
        return [0]
    if is_self_origin:
        return [1]
    if not has_valid_manifest:
        return [2]
    if not can_replace_review:
        return [3]
    return [4]


def cases():
    rows = []
    # Kind 0: 64 exhaustive icon external event states
    for bits in itertools.product((0, 1), repeat=6):
        rows.append([0, *bits])
    # Kind 1: 8 exhaustive icon autosave outcome states
    for bits in itertools.product((0, 1), repeat=3):
        rows.append([1, *bits])
    # Kind 2: 80 exhaustive workbench switch boundary states
    for valid, self_orig, can_rep in itertools.product((0, 1), repeat=3):
        for inc, last in SEQ_PAIRS:
            rows.append([2, valid, inc, last, self_orig, can_rep])
    return rows


def reference_table():
    out = []
    for row in cases():
        kind = row[0]
        if kind == 0:
            out.append([0, *icon_external_event_ref(*row[1:])])
        elif kind == 1:
            out.append([1, *icon_autosave_outcome_ref(*row[1:])])
        else:
            out.append([2, *workbench_switch_ref(*row[1:])])
    return out


def verify_binary(binary: str):
    rows = cases()
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    output = subprocess.check_output([binary], input=stdin_data, text=True, timeout=60)
    actual = [list(map(int, line.split())) for line in output.splitlines()]
    expected = reference_table()
    if len(actual) != len(expected):
        raise SystemExit(f"live_reload binary returned {len(actual)} rows, expected {len(expected)}")
    for idx, (row, got, want) in enumerate(zip(rows, actual, expected)):
        if got != want:
            raise SystemExit(f"live_reload divergence at case {idx} {row}: got={got} want={want}")
    return expected


def verify_frozen():
    raw = (HERE / "vectors.json").read_bytes()
    digest = hashlib.sha256(raw).hexdigest()
    pinned = (HERE / "vectors.json.sha256").read_text().split()[0]
    if digest != pinned:
        raise ValueError(f"live_reload vector checksum mismatch: {digest} != {pinned}")
    frozen = json.loads(raw)
    expected = reference_table()
    if frozen != expected:
        raise ValueError("live_reload frozen vectors diverged from independent Python oracle")
    return {"cases": len(expected), "vectorsSha256": digest}


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", help="Proved Rattle binary to check before freezing vectors")
    parser.add_argument("--verify-frozen", action="store_true")
    args = parser.parse_args()
    if args.binary:
        expected = verify_binary(args.binary)
        print(json.dumps(expected))
    elif args.verify_frozen:
        print(json.dumps(verify_frozen(), sort_keys=True))
    else:
        print(json.dumps(reference_table()))
