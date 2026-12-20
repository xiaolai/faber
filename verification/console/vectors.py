"""Reproduce the reviewed console vectors using only the checked Rattle executable."""
import hashlib
import itertools
import json
from pathlib import Path
import subprocess
import sys

HERE = Path(__file__).resolve().parent
FROZEN = HERE / "vectors.json"
SIZES = (0, 1, 4096, 4097, (1 << 64) - 1)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def transitions():
    return itertools.product(range(256), *([range(2)] * 4))


def regions():
    return itertools.product(SIZES, *([range(2)] * 3))


def reproduce(model):
    # The Workbench model appends console_step and console_region to every row.
    rows = [f"{op} 0 {token} 0 0 0 1 0 {bound} {frozen} {frame}"
            for op, bound, frozen, frame, token in transitions()]
    count = len(rows)
    rows += [f"{size} 0 0 0 0 0 1 0 {inside} {point} {area}"
             for size, inside, point, area in regions()]
    data = "\n".join(rows) + "\n"
    output = subprocess.check_output([model], input=data, text=True, timeout=60).splitlines()
    if len(output) != len(rows) or any(len(row.split()) != 110 for row in output):
        raise ValueError("Incomplete console model")
    if any(row.split()[-2] not in tuple("0123456") or row.split()[-1] not in ("0", "1") for row in output):
        raise ValueError("Invalid console model output")
    steps = "".join(row.split()[-2] for row in output[:count])
    shapes = "".join(row.split()[-1] for row in output[count:])
    return dict(version=1, inputsSha256=digest(data.encode()), steps=steps, shapes=shapes)


if __name__ == "__main__":
    print(json.dumps(reproduce(sys.argv[1]), indent=2))
