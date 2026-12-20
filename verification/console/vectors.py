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
    # Speak verification/console/src/main.rt's standalone 6-field stdin / 1-column stdout protocol.
    rows = [f"0 {op} {bound} {frozen} {frame} {token}"
            for op, bound, frozen, frame, token in transitions()]
    count = len(rows)
    rows += [f"1 {size} {inside} {point} {area} 0"
             for size, inside, point, area in regions()]
    data = "\n".join(rows) + "\n"
    output = subprocess.check_output([model], input=data, text=True, timeout=60).splitlines()
    if len(output) != len(rows) or any(len(row.split()) != 1 for row in output):
        raise ValueError("Incomplete console model")
    step_out = [row.strip() for row in output[:count]]
    shape_out = [row.strip() for row in output[count:]]
    if any(val not in tuple("0123456") for val in step_out) or any(val not in ("0", "1") for val in shape_out):
        raise ValueError("Invalid console model output")
    steps = "".join(step_out)
    shapes = "".join(shape_out)
    return dict(version=1, inputsSha256=digest(data.encode()), steps=steps, shapes=shapes)


if __name__ == "__main__":
    print(json.dumps(reproduce(sys.argv[1]), indent=2))
