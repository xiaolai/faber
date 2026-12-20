"""Independent Python oracle for icon metadata, plate rules, layer rank reordering, and deletion."""
import argparse
import hashlib
import itertools
import json
from pathlib import Path
import subprocess

HERE = Path(__file__).resolve().parent
MAXIMUM = (1 << 64) - 1


def cases():
    rows = []
    # Metadata issues (schema, name, targets, canvas) + plate (platform, style)
    for schema, name, targets, canvas in itertools.product((0, 1, MAXIMUM), (0, 1), (0, 1, 6), (0, 1, 4096, 4097, MAXIMUM)):
        rows.append((schema, name, targets, canvas, 1, 0, 4, 1, 4, 1, 1, 0, 0, 0, 0, 0))
    for platform, style in itertools.product(range(1, 7), range(3)):
        rows.append((1, 1, 6, 1024, platform, style, 4, 1, 4, 1, 1, 0, 0, 0, 0, 0))
    # Layer rank reordering & deletion boundaries
    for n in (0, 1, 4, 6, MAXIMUM):
        for selected in (0, 1, 2, 4, 7):
            for dest in (0, 1, 3, 5, 7):
                before = min(selected, dest)
                for moving in (0, 1):
                    for rank in (0, 1, 3):
                        rows.append((1, 1, 6, 1024, 3, 0, n, selected, dest, before, moving, rank, moving, selected % 2, dest % 2, rank))
    # Exhaustive 32 state/flag combos for icon workspace/compositor/loader decisions
    for a, b, c, t in itertools.product(range(2), range(2), range(2), (0, 1, 2, 3)):
        rows.append((1, 1, 1, 1024, 1, 0, 5, 1, 2, 1, 1, 0, a, b, c, t))
    return rows


def reference_core(row):
    schema, name, targets, canvas, platform, style, n, selected, dest, before, moving, rank = row[:12]
    issues = (
        int(schema == 0)
        | (int(name != 1) << 1)
        | (int(targets == 0) << 2)
        | (int(not (1 <= canvas <= 4096)) << 3)
    )
    plate = int(style == 2 or (style == 0 and platform in (1, 2, 5)))
    if selected > n or dest > n or before > dest or before > selected:
        pos = n
    else:
        gap = dest - before
        kept = n - selected
        if gap > kept:
            pos = n
        elif moving == 1 and rank < selected:
            pos = gap + rank
        elif moving == 0 and rank < kept:
            pos = rank if rank < gap else rank + selected
        else:
            pos = n
    if n <= dest or n < selected:
        deletion = n
    elif selected == dest:
        deletion = 0
    elif selected < dest:
        deletion = selected
    else:
        deletion = selected - 1
    return issues, plate, pos, deletion


def check_binary(binary: str):
    rows = cases()
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    out = subprocess.check_output([binary], input=stdin_data, text=True, timeout=60).splitlines()
    if len(out) != len(rows):
        raise ValueError(f"Incomplete icon model output ({len(out)} != {len(rows)})")
    actual = []
    for idx, (row, line) in enumerate(zip(rows, out)):
        vals = list(map(int, line.split()))
        schema, name, targets, canvas, plate, pos, deletion = vals[:7]
        issues = schema + 2 * name + 4 * targets + 8 * canvas
        want_core = reference_core(row)
        if (issues, plate, pos, deletion) != want_core:
            raise ValueError(f"Icon model diverged from oracle at case {idx}: model={(issues, plate, pos, deletion)} want={want_core}")
        actual.append(vals)
    return actual


def verify_frozen():
    raw = (HERE / "vectors.json").read_bytes()
    pin = (HERE / "vectors.json.sha256").read_text().split()[0]
    if hashlib.sha256(raw).hexdigest() != pin:
        raise ValueError("Icon vector checksum mismatch")
    frozen = json.loads(raw)
    rows = cases()
    if len(frozen) != len(rows):
        raise ValueError("Icon vector count mismatch")
    for idx, (row, vals) in enumerate(zip(rows, frozen)):
        schema, name, targets, canvas, plate, pos, deletion = vals[:7]
        issues = schema + 2 * name + 4 * targets + 8 * canvas
        if (issues, plate, pos, deletion) != reference_core(row):
            raise ValueError(f"Frozen icon vector diverged from oracle at case {idx}")
    return dict(ok=True, vectorsSha256=pin, cases=len(rows))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", help="Proved icon Rattle executable")
    parser.add_argument("--verify-vectors", action="store_true")
    args = parser.parse_args()
    if args.binary:
        print(json.dumps(check_binary(args.binary), separators=(",", ":")))
    else:
        print(json.dumps(verify_frozen()))
