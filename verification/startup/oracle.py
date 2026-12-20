"""Independent truth table. Emit vectors only after running the proved binary."""
import argparse
import itertools
import json
import subprocess

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--binary', required=True)
    rows = ''.join('%d %d %d\n' % bits for bits in itertools.product(range(2), repeat=3))
    output = subprocess.check_output([parser.parse_args().binary], input=rows, text=True, timeout=30)
    expected = [[0,0], [0,0], [0,0], [0,0], [3,0], [3,1], [1,0], [2,0]]
    for row, owner in zip(expected, [0, 3, 2, 2, 1, 1, 1, 1], strict=True):
        row.append(owner)
    if [list(map(int, row.split())) for row in output.splitlines()] != expected:
        raise SystemExit('Startup decisions diverged')
    print(json.dumps(expected))
