"""Exercise the full live frame, workflow and completeness matrix."""
import argparse
import hashlib
import itertools
import json
from pathlib import Path
import subprocess


def cases():
    counts = (0, 1, 2, 2**64 - 1)
    bit = range(2)
    return itertools.product(bit, counts, bit, bit, bit, counts, range(8))


def reference(a, b, c, d, e, f, g):
    transition = (1 if e else 2) if not g else (g + 1 if a and g <= 4 else 0)
    return [int(all((a, b, c, d, e))), int(b > 0 and b == f and not c and d), transition, int(all((a, c, d, e))),
            [28,28,44,48,28,28,48,24][g], int(bool(a and not (c and d) or e and b == 1)),
            int(bool(a and c and (d or e))), (250 * (b+1)**2 if a and b < 3 else 0),
            0 if not a else (1 if c != d else 2*e), 1 if not a else 2*int(b>1),
            int(bool(a and not c and not d and g in (1,4,6))), int(bool(a or c and d or e)),
            int(f >= b), 2 if g == 3 or g == 2 and a else int(g == 1 and a and not c),
            a*c, int(a and not c) + 2*int(not a and not d and e),
            int(g in (1,2,3,4,6)) + int(g==1 and a), 1 if a else 2*c,
            int(g in (1,5)), 2 if c else 1-a, a*(1+int(bool(c and b<3 and d))), max(b,f),
            0 if a else {7:7,4:5,1:13,5:9}.get(g,1), int(a or g==3),
            c if a else d, a*int(g in (1,2,3)),
            c if a else 2*d, 3-a-2*c, a+2*c+4*(1-a)*(1-d),
            2 if not a else 1 if not c else d*2, max(a,c*d),
            1 if a else 2 if c else 3*d, (1-a) if g==7 else 2*(1-c) if g==1 else 0,
            0 if a else 1+max(c,d), (1 if a else 3-c) if g==7 else 0, min(b,max(f-1,0)),
            a*(1+c*(1+d)), a*(1-c)*(1-d), a*c*d,
            0 if not a else (1+int(g==6 and d)) if c else 3 if e else 4 if g in (1,4,6) else 5,
            max(1-a,c), a*c*(1+d), a*max(1-c,d), 0 if a else 2-c*d, max(b,a,c),
            c*(1 if g==7 and not a else 2*d), a*max(1-c,d), max(1-a,c),
            0 if not (a or d) else 1 if c and b else 2,
            1 if not a else d if c else max(e,int(f==1)), a*(1+c*d), min(b,20),
            int(not a and 1<=g<=6 and (not c or g==4)), int(a and c and (not d or b>0 and e)),
            0 if not a else 255 if not c else [255,7,14,20,32,64,128,255][g], 2+c if a else 1+3*d,
            a*(1+2*c*d+4*c*e), c*(1+a+a*d), int(a or not c and not d or c and d and e), a*(2-c),
            a*(1+c*d*(1+e)), a*c*d*e, a*(1-c)*d,
            a*(2-c*d), a*(1-c*(1-d))*(1+e), max(a,(1-c)*d), a*c*d*e, a*c*(2-d), 1-a+2*a*c, a*(2+2*c-d), (1-a)*c*d, a*(1-c)*d, c if a else 3-d*e,
            c if a else (2 if d else 4-e), a*c, 2*a+c, 2-d if c else a*3, 1 if a else 2*c, 2-c if a else 2*d, max(a,c), 4 if e else 1 if a else 2 if c else 3*d,
            3 if c else d if a else 2*e, 1 if c and not d else a*(2+c), 1-a*c*(1-d), a*c*d*(1+e), a*c,
            4 if a else 3 if c else 2 if d else e, a*(1+c)*(1-d)*(1-e), max(a,c*d), a*c*d, a*(2-c), a*c*d*e, a*c*d*e, max(a,c)+2*d,
            [0,2,1,1,3,1,3,1][g],
            [0,7,2,3,6,1,5,4][g],
            [0,1,0,0,3,2,0,0][g],
            [0,1,2,2,1,1,2,3][g],
            [0,17,17,16,12,19,24,13][g],
            [0,1920,390,1024,390,841,673,0][g],
            [0,1080,844,1366,844,841,841,0][g],
            [0,0,1,0,1,3,2,0][g],
            [0,2,1,2,1,2,2,0][g],
            a*(1+c*20+min(15,b)),
            3 if a else 2 if c else d, (1-a)*max(c,d*e), a*(1-c)*d, 1 if a else 3-d if c else 4*e, 1 if a else c*(3-d), a*c*d, 0 if not d else 1 if a else 2 if c else 4-e, a*c*(1-d), a*c*d*e, a*c*d*e, max(a,c,d,e), 1 if a else 2*c*d*e, a*(1+c+2*d),
            a*(1-c+2*c*d), a*c*d*e, 2*a*c*d+(1-a)*(1-c)*e, a*c*d*e,
            [0,50,10,100,30,128,1,0][g],
            a*(c*d+(1-c)*e), a*(c+(1-c)*(1-d)*2), 1+2*a-c]


def compare(rows, model, rust):
    if len(model) != len(rows) or len(rust) != len(rows):
        raise ValueError(f"Expected {len(rows)} rows, got model={len(model)} Rust={len(rust)}")
    for row, m, r in zip(rows, model, rust):
        expected = reference(*row)
        a = list(map(int, m.split()))
        b = json.loads(r)
        if a != expected or b != expected or any(type(n) is not int for n in b):
            raise ValueError(json.dumps(dict(input=row, expected=expected, model=a, rust=b)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", required=True, type=Path)
    parser.add_argument("--rust", required=True, type=Path)
    opts = parser.parse_args()
    if opts.model.samefile(opts.rust):
        parser.error("Expected distinct executables")
    rows = list(cases())
    data = "".join(" ".join(map(str, row)) + "\n" for row in rows).encode()
    model = subprocess.check_output([opts.model.resolve()], input=data, timeout=120)
    rust = subprocess.check_output([opts.rust.resolve(), "--json"], input=data, timeout=120)
    compare(rows, model.splitlines(), rust.splitlines())
    print(json.dumps(dict(ok=True, cases=len(rows),
                          inputSha256=hashlib.sha256(data).hexdigest(),
                          modelSha256=hashlib.sha256(opts.model.read_bytes()).hexdigest(),
                          rustSha256=hashlib.sha256(opts.rust.read_bytes()).hexdigest())))


if __name__ == "__main__":
    main()
