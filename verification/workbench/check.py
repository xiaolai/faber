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
    data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    def run(*args):
        return subprocess.check_output(args, text=True, input=data, timeout=60).splitlines()
    actual, expected = run(rust, "--json"), run(model)
    if len(actual) != len(rows) or len(expected) != len(rows):
        raise ValueError("incomplete comparison")
    for row, got, want in zip(rows, actual, expected):
        admission, scope, broadcast = map(int, want.split())
        if json.loads(got) != dict(admission=admission, scope=scope, broadcast=broadcast):
            raise ValueError((row, want, got))
    print(json.dumps({"ok": True, "workbenchCases": len(rows)}))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", required=True)
    parser.add_argument("--rust", required=True)
    args = parser.parse_args()
    main(args.model, args.rust)
