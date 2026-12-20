"""Independent Python oracle for optical warning thresholds."""
import argparse
import hashlib
import itertools
import json
import math
from pathlib import Path
import struct
import subprocess

HERE = Path(__file__).resolve().parent
LIMITS = (0.35, 0.60, 0.02, 0.02, 2.5, 2.5)


def bits(value: float) -> int:
    return struct.unpack(">Q", struct.pack(">d", value))[0]


def cases():
    axes = []
    for i, x in enumerate(LIMITS):
        pts = [math.nextafter(x, 0.0), x, math.nextafter(x, math.inf)]
        if i >= 4:
            pts.insert(0, 0.0)
        axes.append(pts)
    return list(itertools.product(*axes))


def reference_mask(row) -> int:
    coverage, survival, android, pwa, light, dark = row
    flags = (
        coverage < 0.35,
        survival < 0.60,
        android > 0.02,
        pwa > 0.02,
        0.0 < light < 2.5,
        0.0 < dark < 2.5,
    )
    return sum(int(flag) << i for i, flag in enumerate(flags))


def expected_masks():
    return [reference_mask(row) for row in cases()]


def check_binary(binary: str):
    rows = cases()
    stdin_data = "".join(" ".join(str(bits(v)) for v in row) + "\n" for row in rows)
    out = subprocess.check_output([binary], input=stdin_data, text=True, timeout=60).splitlines()
    if len(out) != len(rows):
        raise ValueError(f"Incomplete policy model output ({len(out)} != {len(rows)})")
    actual = []
    for line in out:
        parts = line.split()
        if len(parts) != 6 or not set(parts) <= {"0", "1"}:
            raise ValueError(f"Invalid policy model line: {line}")
        actual.append(sum(int(f) << i for i, f in enumerate(parts)))
    want = expected_masks()
    if actual != want:
        idx = next(i for i, (a, b) in enumerate(zip(actual, want)) if a != b)
        raise ValueError(f"Policy model diverged from oracle at case {idx}: {rows[idx]} model={actual[idx]} want={want[idx]}")
    return actual


def verify_frozen():
    raw = (HERE / "vectors.json").read_bytes()
    pin = (HERE / "vectors.json.sha256").read_text().split()[0]
    if hashlib.sha256(raw).hexdigest() != pin:
        raise ValueError("Policy vector checksum mismatch")
    frozen = json.loads(raw)
    want = expected_masks()
    if frozen != want:
        raise ValueError("Frozen policy vectors diverged from independent oracle")
    return dict(ok=True, vectorsSha256=pin, cases=len(want))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", help="Proved policy Rattle executable")
    parser.add_argument("--verify-vectors", action="store_true")
    args = parser.parse_args()
    if args.binary:
        print(json.dumps(check_binary(args.binary), separators=(",", ":")))
    else:
        print(json.dumps(verify_frozen()))
