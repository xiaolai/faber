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
            0 if not visible else 1 if frame else 3 - rules,
            (1 if closed else (2 if expired and frozen and allow else 0)),
            (1 if expired else (2 if frozen else 0)),
            (1 if frozen and (allow == 0 or writer == 0) else (2 if writer and identity == 0 else 0)),
            0 if allow else (1 if identity else 2) if writer else 3 if identity else 4,
            (1 if writer else (2 if identity else (0 if unique == 0 else (4 if visible and enabled == 0 else 3)))),
            (1 if identity and unique and visible and enabled else 0),
            (1 if unique and (visible or enabled) else 0),
            (1 if gradable and (visible or enabled) else 0),
            (1 if gradable and rules else 2) if enabled else 3 if route or frame else 1,
            (1 if gradable and rules and route else 0),
            (1 if rules and route and frame and failed else 0),
            (1 if route and frame and failed and complete else 0),
            (1 if frame and failed and complete else 0),
            (1 if failed else (2 if complete else 3)),
            (1 if complete and (closed or expired) else 0),
            (1 if expired else 2) if closed else 3 if expired else 4,
            (1 if expired and frozen and allow and writer and identity else 0),
            (1 if frozen == 0 else (2 if allow == 0 else (3 if writer == 0 else (4 if identity == 0 else 0)))),
            (1 if allow else (2 if writer else (3 if identity == 0 else (4 if unique == 0 else 0)))),
            (1 if writer else (2 if identity else (3 if unique else 4))),
            (1 if identity == 0 else (2 if unique else (3 if visible else 4))),
            (0 if expired else (1 if closed else 2)),
            (1 if expired else (2 if frozen == 0 or allow else (3 if writer else 0))),
            (0 if frozen == 0 else (1 if identity and allow else (2 if unique and writer else 0))),
            (1 if allow == 0 and writer == 0 else (2 if identity else (3 if allow else 4))),
            (1 if writer and identity and unique and visible else 0),
            (1 if identity else 2),
            (1 if unique and visible else (2 if unique else (3 if visible else (4 if enabled else 5)))),
            (0 if visible == 0 else (1 if enabled else (0 if rules and gradable == 0 else 2))),
            (1 if enabled and gradable else 0),
            (0 if gradable == 0 or rules == 0 else (2 if route == 0 or frame == 0 else 1)),
            (1 if rules == 0 and route == 0 else (1 if rules and route and frame else 0)),
            (0 if route == 0 else (1 if frame == 0 and failed == 0 else (1 if complete else 0))),
            (1 if frame == 0 else (0 if failed == 0 else (1 if complete and closed else 2))),
            (1 if failed == 0 else (0 if complete or closed else 1)),
            (1 if closed else (2 if expired else (3 if frozen else (4 if allow else 0)))),
            (1 if expired and frozen else (2 if expired else (3 if allow else (4 if writer and identity else 5)))),
            (1 if frozen and allow and writer else 0),
            (1 if allow == 0 or writer else 0),
            (1 if writer else (2 if identity == 0 else (3 if unique == 0 else 0))),
            (0 if identity else (1 if unique else 2)),
            (1 if unique or visible else 0),
            (1 if closed and (expired == 0 or frozen) else 0),
            (1 if expired and frozen and allow else 0),
            (1 if frozen and allow else 0),
            (1 if allow and writer == 0 else 0),
            (1 if writer == 0 else (2 if identity == 0 or unique == 0 else (0 if visible == 0 else 3))),
            (1 if identity == 0 and unique else (2 if identity and visible else 0)),
            (1 if unique and visible and enabled and gradable else 0),
            (1 if visible and enabled else 0),
            (1 if enabled and gradable and rules and route else 0),
            (1 if gradable and (rules or route) else 0),
            (1 if rules and route and (frame == 0 or failed) else 0),
            (1 if route else (2 if frame == 0 else (1 if failed == 0 else (3 if complete else 0)))),
            (1 if frame and failed and complete else 0),
            (1 if failed == 0 or (complete and closed) else 0),
            (0 if complete or closed == 0 else (1 if expired else 2)),
            (0 if closed else (2 if expired else 1)),
            (1 if expired and frozen == 0 else 0),
            (0 if writer == 0 else (1 if frozen else (2 if allow else 0))),
            (0 if allow else (1 if writer and identity == 0 else 2)),
            (1 if writer and identity else 0),
            (1 if identity and (unique or visible) else 0),
            (1 if unique else (2 if visible == 0 else (3 if enabled and gradable else 4))),
            (1 if visible and enabled else 0),
            (1 if enabled and gradable else 0),
            (1 if gradable == 0 and rules == 0 else 0),
            (1 if closed == 0 or (expired == 0 and frozen and allow == 0) else 0),
            (1 if expired and frozen else (2 if allow else 0)),
            (0 if allow else (1 if frozen else 2)),
            (1 if allow and writer and identity and unique else 0),
            (1 if writer and identity else 0),
            (1 if identity or unique else 0),
            (1 if unique and visible and enabled else 0),
            (0 if closed == 0 or expired == 0 else (1 if frozen == 0 else 2)),
            (0 if allow == 0 else (1 if expired else (2 if frozen else 0))),
            (1 if frozen else (2 if allow else 0)),
            (0 if allow == 0 or writer else (1 if identity else (2 if unique else 0))),
            (0 if writer == 0 else (1 if identity and unique else 2)),
            (1 if identity and (unique == 0 or visible == 0) else 0),
            (1 if unique else (2 if visible else 0)),
            (0 if visible == 0 else (1 if enabled == 0 else (2 if gradable else 0))),
            (1 if closed and expired and frozen and allow else 0),
            (1 if expired and frozen and allow else 0),
            (1 if frozen and allow else 0),
            (1 if allow and writer and identity and unique else 0),
            (1 if writer and identity and unique and visible else 0),
            (1 if identity and unique and visible else 0),
            (1 if unique and visible and enabled and gradable else 0),
            (1 if visible and enabled and gradable else 0),
            (1 if enabled and gradable and rules and route else 0),
            (1 if gradable and rules and route and frame else 0),
            (1 if rules and route else 0),
            (1 if route and frame and failed else 0),
            (1 if frame and failed and complete else 0),
            (1 if failed and complete and closed and expired else 0),
            (1 if complete and closed and expired else 0),
            (1 if closed and expired else 0),
            (1 if expired and frozen else 0),
            (1 if frozen and allow else 0),
            (1 if allow and writer and identity else 0),
            (1 if writer and identity and unique and visible else 0),
            (1 if identity and unique and visible and enabled else 0),
            (1 if unique and visible and enabled and gradable else 0),
            (1 if visible and enabled and gradable and rules else 0),
            (1 if enabled and gradable else 0),
            (1 if gradable and rules and route and frame else 0),
            (1 if rules and route else 0),
            (1 if route and frame and failed else 0),
            (1 if frame and failed and complete else 0),
            (1 if failed and complete else 0),
            (1 if complete and closed else 0),
            (1 if closed and expired else 0),
            (1 if expired and frozen else 0),
            (1 if frozen and allow else 0),
            (1 if allow and writer else 0),
            (1 if writer and identity else (1 if writer == 0 and unique and visible else 0)),
            (1 if identity == 0 or unique or visible else 0),
            (1 if unique == 0 or visible or enabled == 0 else 0),
            (1 if visible else (2 if enabled else 0)),
            (2 if enabled else (5 if gradable else (1 if rules else (3 if route else 0)))),
            (1 if gradable else (2 if rules else (3 if route == 0 else (4 if frame == 0 else 0)))),
            (1 if rules else (2 if route and (frame or failed == 0) else 0)),
            (1 if route and frame == 0 else 0),
            (1 if closed and expired and frozen and allow else 0),
            (1 if expired and frozen and allow else 0),
            (1 if frozen and allow else 0),
            (1 if allow and writer and identity and unique else 0),
            (1 if writer and identity else 0),
            (1 if identity and unique and visible else 0),
            (1 if unique and visible else 0),
            (1 if visible and enabled else 0),
            (1 if enabled and gradable and rules else 0),
            (1 if gradable and rules else 0),
            (1 if rules and route else 0),
            (1 if route and frame else 0),
            (1 if frame and failed else 0),
            (1 if failed and complete else 0),
            (1 if complete and closed else 0),
            (1 if closed and expired else 0),
            (0 if expired else (1 if frozen else (2 if allow or writer == 0 else 3))),
            (1 if frozen else (2 if allow or writer == 0 else 3)),
            (1 if allow and (writer == 0 or identity) else 0),
            (1 if writer == 0 or identity else 0),
            (1 if identity else (2 if unique and visible else 3)),
            (1 if unique == 0 or visible else 0),
            (0 if visible == 0 else (1 if enabled == 0 else (2 if gradable else 3))),
            (0 if enabled == 0 else (4 if gradable and rules else (2 if gradable else (3 if rules else 1)))),
            (1 if gradable or rules or route else 0),
            (1 if rules or (route and frame) else 0),
            (1 if route else (2 if frame else 0)),
            (1 if frame or failed else 0),
            (0 if failed == 0 else (3 if complete == 0 else (2 if closed else 1))),
            (0 if complete == 0 else (1 if closed else 2)),
            (0 if closed == 0 else (1 if expired == 0 else (2 if frozen else 0)))]


def compare(rows, model, rust):
    if len(model) != len(rows) or len(rust) != len(rows):
        raise ValueError(f"Expected {len(rows)} rows, got model={len(model)} Rust={len(rust)}")
    for row, m, r in zip(rows, model, rust):
        expected = reference(*row)
        a = list(map(int, m.split()))
        data = json.loads(r)
        b = data[:-1] + data[-1]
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
