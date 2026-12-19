"""Compare host admission, pressure eligibility and eviction ordering."""
import argparse
import hashlib
import itertools
import json
from pathlib import Path
import subprocess

MAX = 2**64 - 1


def cases():
    values = (0, 1, 2, MAX - 1, MAX)
    for pressure, heavy, active, slots in itertools.product(range(3), range(2), range(3), range(3)):
        for ram in itertools.product(values, repeat=3):
            for mode, free in itertools.product(range(3), range(3)):
                yield pressure, heavy, active, slots, *ram, mode, free, 1, 1, 0, 0, 0, 1, 1, 0
    for pressure, bg, suspended, web in itertools.product(range(3), range(2), range(2), range(2)):
        for pair in itertools.product(values, repeat=4):
            yield pressure, 0, 0, 2, 1, 2, 3, 2, MAX, MAX, bg, suspended, web, *pair


def reference(p, heavy, active, slots, used, adding, limit, disk, free, required,
              background, suspended, web, first, age, second, other_age):
    failures = (p == 2, heavy and active >= slots, min(MAX, used + adding) > limit,
                disk == 1, disk == 2 and free < required)
    code = next((i for i, failed in enumerate(failures, 1) if failed), 0)
    eligible = p != 0 and background and not suspended and not web
    before = first < second if p == 2 and first != second else age < other_age
    return [code, int(eligible), int(before)]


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
    print(json.dumps(dict(ok=True, cases=len(rows),
                          inputSha256=hashlib.sha256(data).hexdigest(),
                          modelSha256=hashlib.sha256(opts.model.read_bytes()).hexdigest(),
                          rustSha256=hashlib.sha256(opts.rust.read_bytes()).hexdigest())))


if __name__ == "__main__":
    main()
