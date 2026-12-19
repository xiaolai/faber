"""Check capability combinations and both sides of the inline column limit."""
import argparse
import itertools
import json
import subprocess


def main(model, rust):
    flag = range(2)
    maximum = (1 << 64) - 1
    rows = list(itertools.product((0, 2, 3, 4, maximum), flag, flag, flag,
                                  range(3), (0, 1, 5, 6, 7, maximum), range(1, 7), range(7)))
    rows = [row + (0, 0, 0) for row in rows]
    rows += [(n, d, s, x, 1, 1, 1, 1, a, b, c)
             for n, d, s, x, a, b, c in itertools.product((0, 1, 2, 127, 128, maximum), *([flag] * 6))]
    data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    def run(*args):
        return subprocess.check_output(args, text=True, input=data, timeout=60).splitlines()
    actual, expected = run(rust, "--json"), run(model)
    if len(actual) != len(rows) or len(expected) != len(rows):
        raise ValueError("incomplete comparison")
    for row, got, want in zip(rows, actual, expected):
        admission, scope, broadcast, *policy = map(int, want.split())
        n, d, s, x, minimum, old, seq, generation, a, b, c = row
        valid = int(not d and minimum <= generation and (generation, n) > (old, seq))
        expected_policy = [valid, (2 if x else 1 if n < 128 else 3) if s else 0,
                           int(not d and not s and x and a and b), (3 if c and not x else 2) if a else b,
                           1 if not d or ((s or a) and not x) else 2 if a and b else 3 if a and not c else 0]
        if policy != expected_policy:
            raise ValueError((row, policy, expected_policy))
        if json.loads(got) != dict(admission=admission, scope=scope, broadcast=broadcast, policy=policy):
            raise ValueError((row, want, got))
    print(json.dumps({"ok": True, "workbenchCases": len(rows)}))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", required=True)
    parser.add_argument("--rust", required=True)
    args = parser.parse_args()
    main(args.model, args.rust)
