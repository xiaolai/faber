"""Independent Python oracle for workbench admission, posture broadcast, and 107 policy rules."""
import argparse
import hashlib
import itertools
import json
from pathlib import Path
import subprocess

HERE = Path(__file__).resolve().parent
MAXIMUM = (1 << 64) - 1


def cases():
    flag = range(2)
    rows = []
    # Compare admission & posture scope/broadcast boundaries
    for count, dup, same, cross in itertools.product((0, 2, 3, 4, MAXIMUM), flag, flag, flag):
        rows.append((count, dup, same, cross, 1, 6, 1, 0, 0, 0, 0))
    for platform, declared, selected, current in itertools.product(range(3), (0, 1, 5, 6, 7), (1, 2, 6), (0, 1, 3, 6)):
        rows.append((2, 0, 1, 0, platform, declared, selected, current, 0, 0, 0))
    # All 64 flag combinations across representative counts, console ops 0..4, presets 0..7, and 4096 note boundary
    for n in (0, 1, 2, 3, 4, 5, 6, 7, 127, 128, 4096, 4097, MAXIMUM):
        for d, s, x, a, b, c in itertools.product(*([flag] * 6)):
            rows.append((n, d, s, x, 1, 1, 1, 1, a, b, c))
    for stage in range(7):
        for d, s, x, a, b, c in ((1, 1, 0, 1, 0, 0), (1, 0, 1, 0, 1, 1), (0, 1, 1, 1, 1, 0)):
            rows.append((2, d, s, x, 2, 1, 1, stage, a, b, c))
    return rows


def reference_row(row):
    n, d, s, x, minimum, old, seq, generation, a, b, c = row
    admission = 0 if (d != 0 or (s != 1 and x != 1)) else (2 if n >= 3 else 1)
    scope = 0 if (minimum not in (1, 2) or old == 0) else (2 if old == 6 else 1)
    if scope != 2 or not (1 <= seq <= 6) or generation > 6:
        broadcast = 0
    elif seq == 1:
        broadcast = 2 if generation == 0 else generation
    else:
        broadcast = seq

    valid = int(not d and minimum <= generation and (generation, n) > (old, seq))
    policy = [
        valid,
        (2 if x else 1 if n < 128 else 3) if s else 0,
        int(not d and not s and x and a and b),
        (3 if c and not x else 2) if a else b,
        1 if not d or ((s or a) and not x) else 2 if a and b else 3 if a and not c else 0,
    ]
    inspect = (5 if x else generation + 1) if d and s and generation < 4 else 0
    result = (1 if not b else 2 if c else 3 if d else 4) if a and old <= n else 0
    formal = minimum == 2 or (minimum == 0 and x)
    matrix = 1 if a else 0 if not b or not c else 3 if formal else 2
    binding = 0 if x and old > n else 2 if not a else 4 if n > (old if x else 0) else 3
    policy.extend([inspect, result, matrix, binding if d else 1 - s])
    sync = (1, 2, 3 if s else 4 if x else 5, 5, 0, 0, 0)
    lifecycle = (
        1 if s and x else 9, 2 if s and x else 0,
        3 + a if s and x else 5, 6 if s else 9,
        8 - b if s and x else 9, 0, 0,
    )
    policy.extend([
        sync[generation] if d else 0, lifecycle[generation] if d else 0,
        1 if a else 2 if b and (c or not d) else 0,
    ])
    policy.extend([a * b * (1 - c), x * (1 - c) if d else s, (1 - d) * max(a, b), a * s * x * (1 - c), min(n, 3)])
    policy.extend([
        a * b * c * s, a * (1 + b * c * s), a * (1 + b),
        {2: 0, 3: 1, 6: 2, 7: 3}.get(n, 4), int(n > 1 and a),
        int(a or b and n in (1, 2)), 1 if a else 2 * b,
        0 if a else 1 if b or c else 2,
        a * b * (1 + c), (1 - a) * (1 + b), 2 * a + b,
    ])
    policy.extend([
        0 if a else 1 if b else 2 * c * (1 - s),
        0 if not a else 2 if b * c * s * x else 1 if n < 128 else 3,
        a * b * c * s, a * (1 - b), a * max(b, 1 - c) * (1 + s),
        b if a else s if c else x,
    ])
    policy.extend([b if a else s * (1 + c), a * b * (2 * s if c else 1), max(a, b)])
    policy.extend([int(generation != 3 and not (generation == 2 and a)), max(a, b, c)])
    policy.extend([a * (31 + 32 * b), int(n > 0), 1 if a else 2 if b else 3 * c])
    policy.extend([1 if a else 2 if b else 3 * c, 3 if a * c else 1 + a * b, a * b * c * s * (1 + x)])
    policy.extend([0 if a else 5 if b else min(4, n), a * b, 31 + a * 32 + a * b * 64])
    policy.extend([a * {1: 1, 2: 2, 3: 3, 6: 4}.get(n, 0), a * b * (2 - c), 1 if a else 2 * b, a * (1 - b)])
    policy.extend([
        0 if a or b else 3 if c else 1 + max(s, x),
        a * b * (1 - c) * (1 + s * (2 - x)), a * (1 if b else 2 * c), (1 - a) * (1 + max(b, c)),
    ])
    policy.extend([a * (1 - b), a * b * c * s * x, a * b * c * (1 + s)])
    policy.extend([
        0 if a != b else 1 + 2 * s * (1 - c) if a else 1 + s * x,
        a * b * (1 + c * (1 + 2 * s + x)), a * max(1 - b, c),
    ])
    policy.extend([
        4 if a else min(3, n),
        0 if a != b else 1 if not a else {2: 1, 3: 2, 6: 3, 7: 4}.get(n, 5),
        int(n == 6), (1 - a) * b * c,
    ])
    policy.extend([(1 - a) * (2 if c else b), 1 + 2 * max(a, b), a * b * (1 + c * (2 - s)), 3 if c else 2 if a else b])
    driver = 0 if n > 5 else 1 if n == 5 else 5 * a if n else 2 if a else 3 + b
    policy.extend([
        a * b * c * (1 + s), a * b * (1 - c) * (1 - s) * (1 + x), driver,
        a * b * c * {0: 1, 1: 1, 2: 2, 3: 3 * s, 4: 4}.get(n, 0), a * b * c,
        1 - a + 2 * (1 - b) + 4 * c * (1 - s), 1200 * (1 - a) * b,
        {0: 1440, 1: 768, 2: 390, 3: 1280}.get(n, 0), {0: 900, 1: 1024, 2: 844, 3: 720}.get(n, 0),
    ])
    policy.extend([1 if a else 2 if b else 3 if c else 4 * s, a * (1 + (1 - b) * c), a * (1 - b) * (1 + c), a * (1 + b * c * s)])
    policy.extend([
        a * (1 + b * c * s),
        1 if a else 2 * b * c,
        2 if a * b else 1 if c else 2 * b,
        1 if not a else b * (2 - c),
        a * b * c * (1 + s * (1 - x)),
        1 if a else 2 * b,
        1 if not a else 2 * (1 - b),
        1 if a else 2 if not b else 3 if not c else 4 * (1 - s),
        1 if not a else 2 if not b else 3 if not c else 4 * (1 - s),
        1 if a * b else 2 * c * s,
        3 - a - 2 * b,
        0 if a else 4 - b if s else 5 if b * c else 2 - x,
        1 if a else 2 * max(b, c),
    ])
    policy.extend([
        a * b * c * s,
        a * b * c * s * x,
        a * (1 if b else 2 * c),
        a * (1 + b * (2 - c)),
        a * b * c * s,
        int(n >= 2),
        1 if a else 2 * int(n < MAXIMUM),
        a * b * c * s * x,
        int((not a or b) and (not c or s)),
    ])
    console = {(0, 0): c, (1, 0): 2 * c, (2, 1): 3 * c * s, (3, 1): 4 * s, (4, 0): 5, (4, 1): 6}
    policy.extend([a * console.get((n, b), 0), int(a and (b or c) and 1 <= n <= 4096)])
    return [admission, scope, broadcast, *policy]


def expected_outputs():
    return [reference_row(row) for row in cases()]


def check_binary(binary: str):
    rows = cases()
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    out = subprocess.check_output([binary], input=stdin_data, text=True, timeout=60).splitlines()
    if len(out) != len(rows):
        raise ValueError(f"Incomplete workbench model output ({len(out)} != {len(rows)})")
    actual = [list(map(int, line.split())) for line in out]
    want = expected_outputs()
    if actual != want:
        idx = next(i for i, (a, b) in enumerate(zip(actual, want)) if a != b)
        raise ValueError(f"Workbench model diverged from oracle at case {idx}")
    return actual


def verify_frozen():
    raw = (HERE / "vectors.json").read_bytes()
    pin = (HERE / "vectors.json.sha256").read_text().split()[0]
    if hashlib.sha256(raw).hexdigest() != pin:
        raise ValueError("Workbench vector checksum mismatch")
    frozen = json.loads(raw)
    want = expected_outputs()
    if frozen != want:
        raise ValueError("Frozen workbench vectors diverged from independent oracle")
    return dict(ok=True, vectorsSha256=pin, cases=len(want))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", help="Proved workbench Rattle executable")
    parser.add_argument("--verify-vectors", action="store_true")
    args = parser.parse_args()
    if args.binary:
        print(json.dumps(check_binary(args.binary), separators=(",", ":")))
    else:
        print(json.dumps(verify_frozen()))
