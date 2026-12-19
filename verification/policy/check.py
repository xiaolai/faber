"""Compare the optical warning mask over boundary and omitted-background samples."""
import itertools
import json
import math
import struct
import subprocess
import argparse


def run(args, data):
    return subprocess.check_output(args, input=data, text=True, timeout=60).splitlines()


def bits(value):
    return struct.unpack(">Q", struct.pack(">d", value))[0]


def main(model, rust):
    limits = (0.35, 0.60, 0.02, 0.02, 2.5, 2.5)
    cases = list(itertools.product(*[
        (0.0, math.nextafter(x, 0), x, math.nextafter(x, math.inf), 1.0 if i < 4 else 21.0)
        for i, x in enumerate(limits)
    ]))
    reference = run([model], "".join(" ".join(str(bits(x)) for x in row) + "\n" for row in cases))
    actual = run([rust, "--json"], "".join(" ".join(map(str, row)) + "\n" for row in cases))
    if len(reference) != len(cases) or len(actual) != len(cases):
        raise ValueError("incomplete comparison")
    for row, want, got in zip(cases, reference, actual):
        flags = want.split()
        if len(flags) != 6 or not set(flags) <= {"0", "1"}:
            raise ValueError(want)
        if json.loads(got) != {"warnings": sum(int(f) << i for i, f in enumerate(flags))}:
            raise ValueError((row, flags, got))
    print(json.dumps({"ok": True, "opticalCases": len(cases)}))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", required=True)
    parser.add_argument("--rust", required=True)
    args = parser.parse_args()
    main(args.model, args.rust)
