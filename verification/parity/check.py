"""Exercise hint precedence and adjacent binary64 encodings at each policy threshold."""
import argparse
import hashlib
import itertools
import json
from pathlib import Path
import subprocess
import struct

def cases():
    for flags in itertools.product(range(2), repeat=6):
        for kind, threshold in enumerate((2.0, 0.01, 0.01 + 2**-52)):
            center = struct.unpack(">Q", struct.pack(">d", threshold))[0]
            for bits in (0, 1, center - 1, center, center + 1, 0x7fefffffffffffff, 0x7ff0000000000000):
                yield (*flags, kind, bits)


def reference(history, prior, clipped, missing, control, same, kind, bits):
    delta = struct.unpack(">d", struct.pack(">Q", bits))[0]
    metric = (delta > 2.0, delta > 0.01, delta <= 0.01 + 2**-52)[kind]
    if history and not missing and prior != clipped:
        hint = 1 if clipped else 2
    elif not history and clipped:
        hint = 1
    elif missing and control:
        hint = 3
    elif not missing and not clipped and same:
        hint = 4
    else:
        hint = 0
    return [hint, int(metric)]


def compare(rows, model, rust):
    if len(model) != len(rows) or len(rust) != len(rows):
        raise ValueError(f"Expected {len(rows)} rows, got model={len(model)} Rust={len(rust)}")
    for row, m, r in zip(rows, model, rust):
        expected = reference(*row)
        a = list(map(int, m.split()))
        b = json.loads(r)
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
    print(json.dumps(dict(ok=True, cases=len(rows), flagCombinations=64,
                          inputSha256=hashlib.sha256(data).hexdigest(),
                          modelSha256=hashlib.sha256(opts.model.read_bytes()).hexdigest(),
                          rustSha256=hashlib.sha256(opts.rust.read_bytes()).hexdigest())))


if __name__ == "__main__":
    main()
