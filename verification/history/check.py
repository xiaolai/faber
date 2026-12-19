"""Compare every observation flag combination, including stale and stopped heads."""
import argparse
import itertools
import json
import subprocess

parser = argparse.ArgumentParser()
parser.add_argument("--model", required=True)
parser.add_argument("--rust", required=True)
args = parser.parse_args()
rows = list(itertools.product(*([range(2)] * 6), range(21), range(18)))
data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
def run(*cmd):
    result = subprocess.check_output(cmd, text=True, input=data, timeout=30).splitlines()
    if len(result) != len(rows):
        raise ValueError("incomplete history comparison")
    return result

for row, reference, result in zip(rows, run(args.model), run(args.rust, "--json")):
    conflict, added, event, install, reload, *records = map(int, reference.split())
    expected = [1, 0, 0] if conflict else [0, added, event]
    expected.extend([install, reload, *records])
    if expected != json.loads(result):
        raise ValueError((row, expected, result))
print(json.dumps({"ok": True, "historyCases": len(rows)}))
