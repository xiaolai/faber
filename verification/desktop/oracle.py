"""Independent allowlist. Emit an artifact only after checking every row."""
import argparse
import itertools
import json
import subprocess

def rows():
    return list(itertools.product(range(258), range(2), range(2), range(2)))

def replay(binary):
    data = ''.join('%d %d %d %d\n' % row for row in rows())
    result = subprocess.check_output([binary], text=True, input=data, timeout=30)
    return [int(x) for x in result.splitlines()]

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--binary', required=True)
    actual = replay(parser.parse_args().binary)
    expected = [0] * 2048
    expected[7], expected[15], expected[23], expected[31] = 1, 2, 3, 4
    # Two additional rows of eight inputs. Only authenticated guest
    # bindings without an application inspection target opt out.
    expected.extend([1,1,1,1,1,1,1,0, 1,1,1,1,1,1,0,0])
    if actual != expected:
        raise SystemExit('Desktop decisions diverged')
    print(json.dumps(actual, separators=(',', ':')))
