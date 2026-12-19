"""Exercise all byte thresholds and both sides of the minimum coverage boundary."""
import argparse
import hashlib
import itertools
import json
from pathlib import Path
import subprocess

MAX = 2**64 - 1


def cases():
    for delta, tolerance, mask in itertools.product(range(256), range(256), range(2)):
        yield delta, tolerance, mask, 1, 10, 0
    for total in itertools.chain(range(1, 1001), range(MAX - 20, MAX + 1)):
        threshold = (total + 9) // 10
        for count in sorted({0, 1, threshold - 1, threshold, threshold + 1, total}):
            if count <= total:
                for sparse in range(2):
                    yield 127, 126, 0, count, total, sparse


def reference(delta, tolerance, masked, count, total, sparse):
    pixel = 2 if masked else int(delta > tolerance)
    status = 1 if not count else 2 if not sparse and 10 * count < total else 0
    columns = min(delta, tolerance or (3 if delta <= 6 else 4))
    return [pixel, status, int(delta > tolerance), masked * sparse, columns,
            2 * (delta > 0) + (tolerance > 0), int(delta > 0 and not masked),
            int(count <= total < count + delta),
            2 if delta < tolerance else 1 if delta > tolerance else 3, masked * sparse]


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
    print(json.dumps(dict(ok=True, cases=len(rows), pixelCases=256 * 256 * 2,
                          inputSha256=hashlib.sha256(data).hexdigest(),
                          modelSha256=hashlib.sha256(opts.model.read_bytes()).hexdigest(),
                          rustSha256=hashlib.sha256(opts.rust.read_bytes()).hexdigest())))


if __name__ == "__main__":
    main()
