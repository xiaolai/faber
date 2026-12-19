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
                yield (*flags, kind, bits, *([0] * 22))
    for values in itertools.product(range(6),range(2),range(2),range(2),range(3),range(2)):
        yield (0,) * 8 + values + (0,) * 16
    for values in itertools.product(range(2), repeat=3):
        yield (0,) * 14 + values + (0,) * 13
    for values in itertools.product(range(6), *([range(2)] * 6)):
        yield (0,) * 17 + values + (0,) * 6
    for values in itertools.product(range(2), repeat=6):
        yield (0,) * 24 + values


    # Cross the two event banks with all five independent facts.
    for event in range(12):
        for facts in itertools.product(range(2), repeat=5):
            yield (1,) + (0,) * 16 + (event % 6,) + facts + (event // 6,) + (1,) * 6


def reference(history, prior, clipped, missing, control, same, kind, bits, op, known, busy, bound, stage, failed, selected, admitted, viewport, action, exists, closing, other, problem, started, resize, archived, working, pending, attached, live, pinned):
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
    web = 10
    if stage == 0:
        plans = [3,3,6,7,4,8 if bound else 2]
        web = 1 if busy else plans[op] if known or op < 2 else 0
    elif stage == 1 and op < 2 and not failed:
        web = [5,4][op]
    elif stage == 2 and op in (1,4):
        web = (9 if op == 1 else 10) if failed else 5
    cell = 0 if not selected else 2 + viewport if admitted else 1
    reuse = not problem if closing else other or (problem and (action == 3 or (action == 4 and not started)))
    dispatch = 3 if resize and action == 1 else 0
    if exists and problem and action in (1,2):
        dispatch = 2
    if exists and reuse:
        dispatch = 1
    refresh = 0 if archived or working or pending or not attached else 1 + int(live and not pinned)
    capacity = (2 if other else 1 if problem else 3) if closing else 4 if action >= (1 if exists else 3) else 0
    route = 0 if other else 1 if action == 0 else (2 if action == 1 else 3 if action == 2 else 5) if not exists else 4 if closing and action > 2 else 6
    publish = closing if exists else 2 if other else 3 if problem else 4
    intent = 0
    if action == 3 and started and other:
        intent = 4
    elif not other:
        if action == 4:
            intent = 0 if problem else 3
        elif action == 0:
            intent = 3 if not exists or closing else 2
        elif not closing:
            if action == 1 and not problem:
                intent = 3 if exists else 1
            elif action == 2:
                intent = 2 if exists else 1
            elif exists and (action == 5 or (action == 3 and started)):
                intent = 2
    a,b,c,d,e = exists,closing,other,problem,started
    effect = (
        a and b, a and b and not (c or d), a and b,
        0 if d or not a else 1 if b and not c else 2,
        not a and b and c and d and not e,
        1 if a and c and (d or not b) else (2 if e else 3) if d else 0,
        a and (b or c), a or b, a and b and c, a and (not b or c),
        (1 if b else 2) if a else 0, a and b and not c,
    )[action + 6*resize]
    return [hint, int(metric), web, cell, dispatch, refresh, int(all([history, prior, clipped, missing, control])), capacity, route, publish, intent, int(all([exists, closing, other, problem])), int(effect)]


def compare(rows, model, rust):
    if len(model) != len(rows) or len(rust) != len(rows):
        raise ValueError(f"Expected {len(rows)} rows, got model={len(model)} Rust={len(rust)}")
    for row, m, r in zip(rows, model, rust):
        expected = reference(*row[:30])
        cmd, key = row[30:]
        required = {2: {1,7}, 3: {0}, 4: {0}, 5: {0}, 6: {0,13}, 7: {0},
                    8: {0,2,3}, 9: {0,2,3,4,5,6,7}, 10: {0}, 11: {0}}
        optional = {2: {8,9,10,11,12}, 4: {1,2,9,10,11,12}, 5: {2}, 6: {2}}
        field = 2 if key in required.get(cmd, ()) else int(key in optional.get(cmd, ()))
        nav, url, column, changes = row[:4]
        navigation = 1 if nav and not (url or changes) else 2 if nav and column and changes else 0
        expected.extend([field, navigation, int(all(row[:6]))])
        a,b,c,d,e,f = row[:6]
        available = a and b and c and not (d or e)
        mark = (1 if b else 2) if a else 3 if not (c and d and e) else 0 if f else 4
        peer = 1 if a else 2 if b and c and d else 0
        expected.extend([int(available), mark, peer, int(all(row[:6]))])
        group = 0 if not a or b else 1 if not c or not d else 2 if e or not f else 3
        expected.extend([group, int(a and (not b or c))])
        lane = {2:0,8:0,10:0,11:1,3:2,9:3}.get(cmd,4)
        source = (1 if e else 2) if a and b and c and d else 0
        expected.extend([lane, 1 if a else 0 if b else 2, int(not a and (b or c)), int(not a and b), source])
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
    rows = [(*row, 0, 0) for row in cases()]
    rows.extend((0,) * 30 + (op, key) for op in range(13) for key in range(15))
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
