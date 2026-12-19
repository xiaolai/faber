import argparse
import itertools
import json
import subprocess

parser = argparse.ArgumentParser()
parser.add_argument("--model", required=True)
parser.add_argument("--rust", required=True)
args = parser.parse_args()
rows = [(*row, op) for row in itertools.product(range(2), repeat=6) for op in range(7)]
payload = "".join(" ".join(map(str, row)) + "\n" for row in rows)
def query(*cmd):
    lines = subprocess.check_output(cmd, input=payload, text=True, timeout=20).splitlines()
    if len(lines) != len(rows):
        raise ValueError("Incomplete decision matrix")
    return lines

for row, expected, actual in zip(rows, query(args.model), query(args.rust, "--json")):
    result = json.loads(actual)
    if result != list(map(int, expected.split())) or any(type(v) is not int for v in result):
        raise ValueError((row, expected, result))
print(json.dumps(dict(ok=True, cases=len(rows))))
