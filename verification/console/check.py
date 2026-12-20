"""Replay frozen console vectors against production Rust and 15 live source mutants."""
import hashlib
import json
from pathlib import Path
import sys
import tempfile

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import assurance
import oracle


def check():
    oracle_receipt = oracle.verify_frozen()
    frozen = json.loads((HERE / "vectors.json").read_bytes())
    shapes = frozen["shapes"]
    indices = (14, 14, 13, 12, 12, 9, 9, 10, 10, 10, 10, 9, 9, 6, 21, 29, 9, 9, 8, 8, 9, 9, 8, 9)
    expected = [frozen["steps"], shapes, "".join(shapes[i] for i in indices)]
    source = assurance.SOURCE.read_bytes()
    mutants = {}
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        (folder / "replay.rs").write_bytes((HERE / "replay.rs").read_bytes())
        actual, binary = assurance.compile_and_run(folder, source)
        if actual != expected:
            raise ValueError("Unmodified Rust console diverges from frozen vectors")
        for name, (before, after) in assurance.MUTATIONS.items():
            if source.count(before.encode()) != 1:
                raise ValueError("Mutation must match exactly once: " + name)
            changed = source.replace(before.encode(), after.encode())
            observed, built = assurance.compile_and_run(folder, changed)
            if list(map(len, observed)) != [4096, 40, 24]:
                raise ValueError("Malformed mutant output: " + name)
            differences = [
                i for i, (a, b) in enumerate(zip("".join(expected), "".join(observed))) if a != b
            ]
            if not differences:
                raise ValueError("Surviving console mutation: " + name)
            mutants[name] = dict(
                sourceSha256=hashlib.sha256(changed).hexdigest(),
                binarySha256=built,
                firstDifference=differences[0],
                differences=len(differences),
            )
    receipt = dict(
        sourceSha256=hashlib.sha256(source).hexdigest(),
        vectorsSha256=oracle_receipt["vectorsSha256"],
        binarySha256=binary,
        cases=4160,
        divergences=0,
        rejected=mutants,
    )
    print(json.dumps(receipt, sort_keys=True))


if __name__ == "__main__":
    check()
