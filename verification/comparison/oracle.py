"""Independent operation table and bounded movement oracle."""
import argparse
import itertools
import json
import subprocess

def samples():
    yield from itertools.product(range(256), range(2), range(2))
    domain = (*range(10), 2**63 - 1, 2**63, 2**64 - 1)
    yield from itertools.product([256], domain, domain)

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--binary', required=True)
    rows = list(samples())
    data = ''.join('%d %d %d\n' % row for row in rows)
    result = subprocess.check_output([parser.parse_args().binary], input=data, text=True, timeout=30)
    allowed = {2, 3, 6, 8, 9, 13, 14, 15}
    expected = [min(a, b) if op == 256 else int(i in allowed) for i,(op,a,b) in enumerate(rows)]
    if list(map(int, result.splitlines())) != expected:
        raise SystemExit('Comparison policy diverged')
    print(json.dumps(expected, separators=(',', ':')))
