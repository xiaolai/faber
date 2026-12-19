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
    matrix = list(itertools.product(flag, repeat=6))
    data = "".join(" ".join(map(str, row)) + "\n" for row in matrix)
    actual = run(rust, "stack-matrix", "--json")
    data = "".join("stack " + line for line in data.splitlines(keepends=True))
    expected = run(model)
    widths = {
        "stackCases": 7, "receiptCases": 6, "gradingCases": 5, "ruleCases": 6,
        "catalogCases": 7, "registryCases": 9, "analyzerCases": 4,
        "guidelineCases": 5, "evidenceCases": 6, "controlCases": 5, "captureCases": 6,
        "projectAuditCases": 6, "staticAuditCases": 6,
    }
    groups = tuple(widths.items())
    if len(actual) != len(matrix)*len(groups) or len(expected) != len(actual):
        raise ValueError("incomplete stack comparison")
    for i, (got, want) in enumerate(zip(actual, expected)):
        row, group = divmod(i, len(groups))
        name, width = groups[group]
        values = list(map(int, want.split()))
        if len(values) != width or json.loads(got) != values:
            raise ValueError((name, matrix[row], want, got))
    counts = {key: len(matrix)*width for key, width in groups}
    print(json.dumps({"ok": True, "conformanceCases": len(rows), **counts}))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", required=True)
    parser.add_argument("--rust", required=True)
    args = parser.parse_args()
    main(args.model, args.rust)
