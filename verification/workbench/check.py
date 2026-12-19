"""Check capability combinations and both sides of the inline column limit."""
import argparse
import itertools
import json
import subprocess


def main(model, rust):
    flag = range(2)
    maximum = (1 << 64) - 1
    rows = list(itertools.product((0, 2, 3, 4, maximum), flag, flag, flag,
                                  range(3), (0, 1, 5, 6, 7, maximum), range(1, 7), range(7)))
    rows = [row + (0, 0, 0) for row in rows]
    rows += [(n, d, s, x, 1, 1, 1, 1, a, b, c)
             for n, d, s, x, a, b, c in itertools.product((0, 1, 2, 127, 128, maximum), *([flag] * 6))]
    rows += [(n, d, s, x, platform, 1, 1, stage, a, b, c)
             for n, d, s, x, a, b, c, platform, stage in itertools.product((0, 1, 2), *([flag] * 6), range(3), range(7))]
    rows += [(n, d, s, x, 0, 0, 1, 0, a, b, c)
             for n, d, s, x, a, b, c in itertools.product(range(8), *([flag] * 6))]
    rows += [(n, d, s, x, 2, 0, 1, 1, a, b, c)
             for n, d, s, x, a, b, c in itertools.product(range(1, 9), *([flag] * 6))]
    data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    def run(*args):
        return subprocess.check_output(args, text=True, input=data, timeout=60).splitlines()
    actual, expected = run(rust, "--json"), run(model)
    if len(actual) != len(rows) or len(expected) != len(rows):
        raise ValueError("incomplete comparison")
    for row, got, want in zip(rows, actual, expected):
        admission, scope, broadcast, *policy = map(int, want.split())
        n, d, s, x, minimum, old, seq, generation, a, b, c = row
        valid = int(not d and minimum <= generation and (generation, n) > (old, seq))
        expected_policy = [valid, (2 if x else 1 if n < 128 else 3) if s else 0,
                           int(not d and not s and x and a and b), (3 if c and not x else 2) if a else b,
                           1 if not d or ((s or a) and not x) else 2 if a and b else 3 if a and not c else 0]
        inspect = (5 if x else generation + 1) if d and s and generation < 4 else 0
        result = (1 if not b else 2 if c else 3 if d else 4) if a and old <= n else 0
        formal = minimum == 2 or (minimum == 0 and x)
        matrix = 1 if a else 0 if not b or not c else 3 if formal else 2
        binding = 0 if x and old > n else 2 if not a else 4 if n > (old if x else 0) else 3
        expected_policy.extend([inspect, result, matrix, binding if d else 1 - s])
        sync = (1, 2, 3 if s else 4 if x else 5, 5, 0, 0, 0)
        lifecycle = (1 if s and x else 9, 2 if s and x else 0,
                     3 + a if s and x else 5, 6 if s else 9,
                     8 - b if s and x else 9, 0, 0)
        expected_policy.extend([sync[generation] if d else 0, lifecycle[generation] if d else 0,
                                1 if a else 2 if b and (c or not d) else 0])
        expected_policy.extend([a*b*(1-c), x*(1-c) if d else s, (1-d)*max(a,b), a*s*x*(1-c), min(n,3)])
        expected_policy.extend([a*b*c*s, a*(1+b*c*s), a*(1+b),
                                {2:0, 3:1, 6:2, 7:3}.get(n,4), int(n>1 and a),
                                int(a or b and n in (1,2)), 1 if a else 2*b,
                                0 if a else 1 if b or c else 2,
                                a*b*(1+c), (1-a)*(1+b), 2*a+b])
        expected_policy.extend([0 if a else 1 if b else 2*c*(1-s),
                                0 if not a else 2 if b*c*s*x else 1 if n < 128 else 3,
                                a*b*c*s, a*(1-b), a*max(b,1-c)*(1+s),
                                b if a else s if c else x])
        expected_policy.extend([b if a else s*(1+c), a*b*(2*s if c else 1), max(a,b)])
        expected_policy.extend([int(generation != 3 and not (generation == 2 and a)), max(a,b,c)])
        expected_policy.extend([a*(31 + 32*b), int(n>0), 1 if a else 2 if b else 3*c])
        expected_policy.extend([1 if a else 2 if b else 3*c, 3 if a*c else 1+a*b, a*b*c*s*(1+x)])
        expected_policy.extend([0 if a else 5 if b else min(4,n), a*b, 31+a*32+a*b*64])
        expected_policy.extend([a*{1:1,2:2,3:3,6:4}.get(n,0), a*b*(2-c), 1 if a else 2*b, a*(1-b)])
        expected_policy.extend([0 if a or b else 3 if c else 1+max(s,x),
                                a*b*(1-c)*(1+s*(2-x)), a*(1 if b else 2*c), (1-a)*(1+max(b,c))])
        expected_policy.extend([a*(1-b), a*b*c*s*x, a*b*c*(1+s)])
        expected_policy.extend([0 if a != b else 1+2*s*(1-c) if a else 1+s*x,
                                a*b*(1+c*(1+2*s+x)), a*max(1-b,c)])
        expected_policy.extend([4 if a else min(3,n),
                                0 if a!=b else 1 if not a else {2:1,3:2,6:3,7:4}.get(n,5),
                                int(n==6), (1-a)*b*c])
        expected_policy.extend([(1-a)*(2 if c else b), 1+2*max(a,b),
                                a*b*(1+c*(2-s)), 3 if c else 2 if a else b])
        driver = 0 if n>5 else 1 if n==5 else 5*a if n else 2 if a else 3+b
        expected_policy.extend([a*b*c*(1+s), a*b*(1-c)*(1-s)*(1+x), driver,
                                a*b*c*{0:1,1:1,2:2,3:3*s,4:4}.get(n,0), a*b*c,
                                1-a+2*(1-b)+4*c*(1-s), 1200*(1-a)*b,
                                {0:1440,1:768,2:390,3:1280}.get(n,0), {0:900,1:1024,2:844,3:720}.get(n,0)])
        expected_policy.extend([1 if a else 2 if b else 3 if c else 4*s,
                                a*(1+(1-b)*c),a*(1-b)*(1+c),a*(1+b*c*s)])
        expected_policy.extend([
            a*(1+b*c*s),
            1 if a else 2*b*c,
            2 if a*b else 1 if c else 2*b,
            1 if not a else b*(2-c),
            a*b*c*(1+s*(1-x)),
            1 if a else 2*b,
            1 if not a else 2*(1-b),
            1 if a else 2 if not b else 3 if not c else 4*(1-s),
            1 if not a else 2 if not b else 3 if not c else 4*(1-s),
            1 if a*b else 2*c*s,
            3-a-2*b,
            0 if a else 4-b if s else 5 if b*c else 2-x,
            1 if a else 2*max(b,c)])
        expected_policy.extend([
            a*b*c*s,
            a*b*c*s*x,
            a*(1 if b else 2*c),
            a*(1+b*(2-c)),
            a*b*c*s,
            int(n>=2),
            1 if a else 2*int(n<maximum),
            a*b*c*s*x,
            int((not a or b) and (not c or s))])
        console = {(0, 0): c, (1, 0): 2*c, (2, 1): 3*c*s, (3, 1): 4*s,
                   (4, 0): 5, (4, 1): 6}
        expected_policy.extend([a*console.get((n, b), 0), int(a and (b or c) and 1 <= n <= 4096)])
        if policy != expected_policy:
            raise ValueError((row, policy, expected_policy))
        if json.loads(got) != dict(admission=admission, scope=scope, broadcast=broadcast, policy=policy):
            raise ValueError((row, want, got))
    print(json.dumps({"ok": True, "workbenchCases": len(rows)}))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", required=True)
    parser.add_argument("--rust", required=True)
    args = parser.parse_args()
    main(args.model, args.rust)
