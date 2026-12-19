#!/usr/bin/env python3
"""Compare two independent implementations of the single-issue lease transition."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile

MAX = (1 << 64) - 1
REGRESSIONS = Path(__file__).with_name("regressions.json")


def read_traces(path):
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, list) or not data:
        raise ValueError("expected at least one replay trace")
    for trace in data:
        rows = trace["rows"]
        if not rows:
            raise ValueError("empty trace")
        for row in rows:
            validate(row["input"], 8)
            validate(row["expected"], 5)
    return data


def validate(fields, width):
    if not isinstance(fields, list) or len(fields) != width or not all(
        type(n) is int and 0 <= n <= MAX for n in fields
    ):
        raise ValueError(f"expected {width} unsigned 64-bit integers")


def actions(state):
    owner, generation, expiry = state
    for now in (0, 89_999, 90_000, 90_001):
        for agent in (1, 2):
            yield [1, now, agent, 0, 0]
            for op in (2, 3, 4, 6):
                for expected in sorted({generation, max(0, generation - 1), generation + 1}):
                    yield [op, now, agent, expected, 0]
        for match in (0, 1):
            yield [5, now, 0, 0, match]


def boundary_cases():
    # Keep integer extremes separate from the small-state search.
    for now in (MAX - 90_000, MAX - 89_999, MAX):
        yield [0, 0, 0, 1, now, 1, 0, 0]
        yield [1, 1, MAX, 2, now, 1, 1, 0]
    for generation in (MAX - 1, MAX):
        yield [0, generation, 0, 1, 0, 2, 0, 0]


def run_binary(command, inputs):
    payload = "".join(" ".join(map(str, row)) + "\n" for row in inputs)
    proc = subprocess.run(command, input=payload, text=True, stdout=subprocess.PIPE,
                          check=True, timeout=60)
    lines = proc.stdout.splitlines()
    if len(lines) != len(inputs):
        raise ValueError(f"{command[0]} returned {len(lines)} rows for {len(inputs)} inputs")
    result = []
    for line in lines:
        fields = [int(token) for token in line.split()]
        validate(fields, 5)
        accepted, owner, generation, expiry, observed = fields
        if (accepted not in (0, 1) or observed not in (0, 1)
                or (owner == 0) != (expiry == 0)):
            raise ValueError(f"invalid result from {command[0]}")
        result.append(fields)
    return result


class Comparison:
    def __init__(self, model, rust, failure):
        self.model, self.rust, self.failure = model, rust, failure
        self.count = 0
        self.digest = hashlib.sha256()

    def compare(self, cases):
        inputs = [row for _, row, _ in cases]
        reference = run_binary(self.model, inputs)
        candidate = run_binary(self.rust, inputs)
        for (prefix, row, expected), model, rust in zip(cases, reference, candidate):
            step = {"input": row, "expected": model if expected is None else expected}
            if model != rust or model != step["expected"]:
                step.update(model=model, rust=rust)
                with tempfile.NamedTemporaryFile(
                    dir=self.failure, prefix="counterexample-", suffix=".json",
                    mode="w", delete=False
                ) as out:
                    json.dump([{"rows": prefix + [step]}], out, indent=2)
                    out.write("\n")
                raise ValueError(f"transition mismatch, replay with --replay {out.name}")
            self.digest.update(json.dumps(step, sort_keys=True).encode())
            self.count += 1
        return reference

    def replay(self, traces):
        cases = []
        for trace in traces:
            prefix = []
            for step in trace["rows"]:
                if prefix and step["input"][:3] != prefix[-1]["expected"][1:4]:
                    raise ValueError("disconnected trace")
                cases.append((prefix, step["input"], step["expected"]))
                prefix = prefix + [step]
        self.compare(cases)

    def explore(self, depth):
        frontier = {(0, 0, 0): []}
        visited = set(frontier)
        for _ in range(depth):
            if not frontier:
                break
            cases = [(prefix, list(state) + act, None)
                     for state, prefix in frontier.items() for act in actions(state)]
            frontier = {}
            for (prefix, row, _), result in zip(cases, self.compare(cases)):
                state = tuple(result[1:4])
                if state not in visited:
                    visited.add(state)
                    frontier[state] = prefix + [{"input": row, "expected": result}]
        return len(visited)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", required=True, type=Path)
    parser.add_argument("--rust", required=True, type=Path)
    parser.add_argument("--replay", type=Path)
    parser.add_argument("--counterexamples", default=Path.cwd(), type=Path)
    parser.add_argument("--depth", type=int, default=4, choices=range(1, 9))
    args = parser.parse_args()
    model, rust = args.model.resolve(strict=True), args.rust.resolve(strict=True)
    if model.samefile(rust):
        raise ValueError("the two executables must be distinct")
    args.counterexamples.mkdir(exist_ok=True, parents=True)
    check = Comparison([model], [rust, "--plain"], args.counterexamples)
    check.replay(read_traces(args.replay or REGRESSIONS))
    states = 0
    if not args.replay:
        check.compare([([], row, None) for row in boundary_cases()])
        states = check.explore(args.depth)
    print(json.dumps({"ok": True, "transitions": check.count,
                      "searchStates": states, "traceSha256": check.digest.hexdigest()}))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as exc:
        print(json.dumps({"ok": False, "error": str(exc)}), file=sys.stderr)
        sys.exit(1)
