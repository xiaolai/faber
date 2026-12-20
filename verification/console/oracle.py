"""Independent Python oracle for console transitions and region predicates."""
import argparse
import hashlib
import itertools
import json
from pathlib import Path
import subprocess

HERE = Path(__file__).resolve().parent
SIZES = (0, 1, 4096, 4097, (1 << 64) - 1)


def expected_step(op, bound, frozen, frame, token):
    if not bound:
        return 0
    if op == 4:
        return 6 if frozen else 5
    if not frozen:
        if not frame:
            return 0
        if op == 0:
            return 1
        if op == 1:
            return 2
        return 0
    if not token:
        return 0
    if op == 3:
        return 4
    if op == 2 and frame:
        return 3
    return 0


def expected_region(size, inside, point, area):
    return int(bool(inside) and (bool(point) or bool(area)) and 1 <= size <= 4096)


def reference_vectors():
    steps = "".join(
        str(expected_step(op, bound, frozen, frame, token))
        for op, bound, frozen, frame, token in itertools.product(range(256), *([range(2)] * 4))
    )
    shapes = "".join(
        str(expected_region(size, inside, point, area))
        for size, inside, point, area in itertools.product(SIZES, *([range(2)] * 3))
    )
    return steps, shapes


def check_binary(binary):
    rows = [
        f"0 {op} {bound} {frozen} {frame} {token}"
        for op, bound, frozen, frame, token in itertools.product(range(256), *([range(2)] * 4))
    ]
    count = len(rows)
    rows += [
        f"1 {size} {inside} {point} {area} 0"
        for size, inside, point, area in itertools.product(SIZES, *([range(2)] * 3))
    ]
    out = subprocess.check_output([binary], input="\n".join(rows) + "\n", text=True, timeout=60).splitlines()
    if len(out) != len(rows):
        raise ValueError("Incomplete console model output")
    steps = "".join(out[:count])
    shapes = "".join(out[count:])
    want_steps, want_shapes = reference_vectors()
    if steps != want_steps or shapes != want_shapes:
        raise ValueError("Standalone console Rattle model diverged from independent oracle")
    frozen = json.loads((HERE / "vectors.json").read_text())
    if frozen["steps"] != steps or frozen["shapes"] != shapes:
        raise ValueError("Frozen console vectors diverged from standalone Rattle model")
    return dict(ok=True, transitionCases=len(steps), regionCases=len(shapes))


def verify_frozen():
    raw = (HERE / "vectors.json").read_bytes()
    pin = (HERE / "vectors.json.sha256").read_text().split()[0]
    if hashlib.sha256(raw).hexdigest() != pin:
        raise ValueError("Console vector checksum mismatch")
    frozen = json.loads(raw)
    want_steps, want_shapes = reference_vectors()
    if frozen["steps"] != want_steps or frozen["shapes"] != want_shapes:
        raise ValueError("Frozen console vectors diverged from independent oracle")
    return dict(ok=True, vectorsSha256=pin, transitionCases=len(want_steps), regionCases=len(want_shapes))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", help="Standalone proved console Rattle executable")
    parser.add_argument("--verify-vectors", action="store_true")
    args = parser.parse_args()
    if args.binary:
        print(json.dumps(check_binary(args.binary)))
    else:
        print(json.dumps(verify_frozen()))
