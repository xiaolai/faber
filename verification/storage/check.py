"""Compare transaction steps, capacity overflow and pagination boundaries."""
import argparse
import itertools
import json
import subprocess

parser = argparse.ArgumentParser()
parser.add_argument("--model", required=True)
parser.add_argument("--rust", required=True)
args = parser.parse_args()
limit = 2**31
maximum = 2**64 - 1
amounts = [0, 1, limit-1, limit, limit+1, maximum]
rows = list(itertools.product([0,1,2,3,4,5,maximum], [0,1,2], amounts, amounts, [0,99,100,101,maximum]))
rows = [row + (0,) * 8 for row in rows]
rows.extend((0,) * 5 + flags for flags in itertools.product(range(2), repeat=8))
rows.extend((0,1,0,0,0) + flags for flags in itertools.product(range(2), repeat=8))
# Exercise every observation mismatch alongside a stale capture revision.
rows.extend((2,1,1,1,1) + flags for flags in itertools.product(range(2), repeat=8))
bounds = [0,1,2**63-2,2**63-1,2**63,maximum]
rows.extend((step,1,now,expiry,captured,1,0,1,0,0,0,1,1)
            for step,now,expiry,captured in itertools.product(range(6,10),bounds,bounds,[0,5000,5001,5002,maximum]))
data = "".join(" ".join(map(str,row))+"\n" for row in rows)
def run(command):
    return subprocess.check_output([command], text=True, input=data, timeout=30).splitlines()

for row, model, rust in zip(rows, run(args.model), run(args.rust), strict=True):
    if list(map(int, model.split())) != json.loads(rust):
        raise ValueError((row, model, rust))
print(json.dumps({"ok":True, "storageCases":len(rows)}))
