"""Exercise all 32768 combinations of design and pin evidence facts."""
import argparse
import hashlib
import itertools
import json
from pathlib import Path
import subprocess

def cases():
    return itertools.product((0, 1), repeat=15)


def reference(closed, expired, frozen, allow, writer, identity,
              unique, visible, enabled, gradable, rules, route, frame, failed, complete):
    write = next((i for i, test in enumerate(
        [closed or expired, frozen and not allow, not writer, not identity], 1) if test), 0)
    replay = next((i for i, test in enumerate(
        [closed, frozen, expired, not identity], 1) if test), 0)
    gate = int(all((unique, visible, enabled, gradable, rules, route, frame)))
    verdict = gate * (1 if failed else 2 if complete else 0)
    cell = 0
    if closed:
        cell = 4
    elif not expired:
        if frozen and writer:
            cell = 3
        elif not frozen and not identity and allow and writer:
            cell = 2 if failed else complete
    summary = (3 if visible else 4) if frozen else (2 if failed else complete)
    badge = 0
    if closed or expired:
        badge = 3 if closed else 4
    elif identity and (frozen or (allow and writer)):
        badge = 5
    elif not frozen and allow and writer and not unique:
        badge = 1 if complete and not failed else 2
    count = 0 if unique else (2 if not complete else int(allow and writer))
    expose = int(bool((closed and frozen) or (expired and allow)))
    action = next(i for i, valid in enumerate(
        [closed, not enabled, expired, visible, identity, writer, True], 1) if valid)
    dry = 0
    if closed and expired and writer:
        if gradable:
            dry = 1
        elif identity and unique and visible:
            dry = 2 + enabled
    status = next(i for i, valid in enumerate([rules, route, frame, failed, True]) if valid)
    return [write, replay, gate, verdict, cell, summary if unique else 0, badge, count,
            expose, int(enabled and not failed and not complete), action, dry, status,
            int(failed <= complete <= enabled),
            1 if frame else (2 + allow) if route else 4 * allow,
            int(not complete or all((closed, expired, frozen, identity, visible))),
            int(not rules or writer), 1 if not closed else 2 * writer * unique * visible,
            1 if failed else 2 if closed else 3 if expired else 0, frozen * (1 + failed),
            1 if not closed else 0 if not expired else 2 + frozen,
            0 if not identity or unique else 2 - enabled,
            0 if not visible else 1 if frame else 3 - rules]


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
    print(json.dumps(dict(ok=True, cases=len(rows), flagCombinations=len(rows),
                          inputSha256=hashlib.sha256(data).hexdigest(),
                          modelSha256=hashlib.sha256(opts.model.read_bytes()).hexdigest(),
                          rustSha256=hashlib.sha256(opts.rust.read_bytes()).hexdigest())))


if __name__ == "__main__":
    main()
