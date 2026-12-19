"""Exercise the full target input matrix."""
import argparse
import hashlib
import itertools
import json
from pathlib import Path
import subprocess


def cases():
    return itertools.product(range(1, 8), range(7), range(2), range(2), range(5), range(2), range(2))


def reference(p, s, flow, profile, op, pt, payload):
    legal = ("01", "023", "023456", "01", "01", "023456", "0123")
    valid = int(str(s) in legal[p-1])
    folded = int(p in (3, 6) and (s in (4, 5, 6) or flow))
    rank = (1, 2, 3, 6, 4, 5, 7).index(p)
    kind = int(p in (2, 3, 6) or (p == 7 and s not in (0, 1)))
    if p == 5 and profile:
        kind = 2
    sizes = [(1440, 900), (390, 844), (1120, 740)]
    allowed = (flow or pt, pt and profile, payload, 1, 0)[op]
    priority = (0, 1 + min(s, 2), 4 + min(s, 2), 10, 0)[op]
    recipe = int(flow and profile and pt) * (1 + payload)
    desktop = 1 if not flow and (profile or pt) else 2 if pt and not (profile and payload) else 0
    command = int(flow and not profile and not pt and payload)
    document = 0 if flow else 2 if profile and pt else 1
    publish = int(flow and profile and pt)
    pairs = int((flow or pt) and flow == profile and pt == payload)
    window = 2 if not flow else int(profile and pt)
    scope = next((i for i, v in enumerate((flow, profile, pt, payload), 1) if v), 0)
    manifest = (1 + pt) if flow else 3 * int(profile and not pt)
    selection = (2 - pt) * payload if profile and not flow else 4 - pt
    editable = int(pt and (flow or profile))
    return [valid, folded, rank, kind, *sizes[kind], allowed, priority, recipe, int(not flow or profile or pt or payload), desktop, command, document, publish, pairs, window, scope, manifest, selection, editable]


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
    rust = subprocess.check_output([opts.rust.resolve(), "--json"], input=data.replace(b"\n", b" probe\n"), timeout=120)
    compare(rows, model.splitlines(), rust.splitlines())
    print(json.dumps(dict(ok=True, cases=len(rows),
                          inputSha256=hashlib.sha256(data).hexdigest(),
                          modelSha256=hashlib.sha256(opts.model.read_bytes()).hexdigest(),
                          rustSha256=hashlib.sha256(opts.rust.read_bytes()).hexdigest())))


if __name__ == "__main__":
    main()
