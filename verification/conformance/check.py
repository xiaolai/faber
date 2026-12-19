"""Check all Boolean combinations and representative desktop finding counts."""
import argparse
import itertools
import json
import subprocess


def main(model, rust):
    flag = range(2)
    maximum = (1 << 64) - 1
    rows = list(itertools.product(*([flag] * 11), (0, 1, 2, maximum)))
    data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    def run(*args):
        return subprocess.check_output(args, text=True, input=data, timeout=60).splitlines()
    actual, expected = run(rust, "--json"), run(model)
    if len(actual) != len(rows) or len(expected) != len(rows):
        raise ValueError("incomplete comparison")
    for row, got, want in zip(rows, actual, expected):
        blocking, audit, freshness, desktop, code = map(int, want.split())
        if json.loads(got) != dict(blocking=blocking, audit=audit, freshness=freshness, desktop=desktop, exit=code):
            raise ValueError((row, want, got))
    print(json.dumps({"ok": True, "conformanceCases": len(rows)}))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", required=True)
    parser.add_argument("--rust", required=True)
    args = parser.parse_args()
    main(args.model, args.rust)
