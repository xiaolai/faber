"""Replay immutable Rattle vectors against the production source and live mutants."""
import json
import re
from pathlib import Path
import subprocess
import sys
import tempfile
if __package__:
    from .vectors import HERE, FROZEN, digest, reproduce
else:
    from vectors import HERE, FROZEN, digest, reproduce

SOURCE = HERE.parents[1] / "core/workbench/src/console.rs"
VECTOR_SHA = "75c4d224ae59ca61047c1f736fd624beb3b7b44e6745c4b966b2b8244172793d"
MUTATIONS = {
    "detached": ("if !bound {", "if false {"),
    "inputThroughOverlay": ("(0, false)", "(0, _)"),
    "staleFreeze": ("(1, false) if frame_matches", "(1, false)"),
    "staleSave": ("frame_matches && token_matches", "frame_matches"),
    "lostEvidence": ("frame_matches && token_matches", "token_matches"),
    "foreignDismiss": ("(3, true) if token_matches", "(3, true)"),
    "wrongStatus": ("(4, true) => 6", "(4, true) => 5"),
    "unknownOperation": ("_ => 0,", "_ => 1,"),
    "emptyNote": ("1..=4096", "0..=4096"),
    "oversizedNote": ("1..=4096", "1..=4097"),
    "outside": ("inside && (point || area)", "(point || area)"),
    "oneDimensional": ("w > 0.0 && h > 0.0", "w > 0.0 || h > 0.0"),
    "negativeOrigin": ("start >= 0.", "start + length >= 0."),
    "roundedEdge": ("(length == 0. || start < 1.)", "true"),
    "uncheckedY": ("axis(x, w) && axis(y, h)", "axis(x, w)"),
}


def compile_and_run(folder, source):
    (folder / "console.rs").write_bytes(source)
    subprocess.run(["rustc", "--edition=2021", "-Awarnings", "replay.rs", "-o", "replay"],
                   cwd=folder, check=True, timeout=60)
    output = subprocess.check_output([folder / "replay"], timeout=10)
    return output.decode("ascii").splitlines(), digest((folder / "replay").read_bytes())


def compare(model):
    frozen = FROZEN.read_bytes()
    if digest(frozen) != VECTOR_SHA:
        raise ValueError("Unreviewed console vectors")
    vectors = json.loads(frozen)
    if reproduce(model) != vectors:
        raise ValueError("Console model diverges from frozen vectors")
    shapes = vectors["shapes"]
    # Concrete cases select the predicate bits and size rows independently.
    indices = (14,14,13,12,12,9,9,10,10,10,10,9,9,6,21,29,9,9,8,8,9,9,8,9)
    expected = [vectors["steps"], shapes, "".join(shapes[i] for i in indices)]
    source = SOURCE.read_bytes()
    replay_source = (HERE / "replay.rs").read_bytes()
    model_sha = digest(Path(model).read_bytes())
    mutants = {}
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        (folder / "replay.rs").write_bytes(replay_source)
        actual, binary = compile_and_run(folder, source)
        if actual != expected:
            raise ValueError("Unmodified Rust console diverges from frozen vectors")
        for name, (before, after) in MUTATIONS.items():
            if source.count(before.encode()) != 1:
                raise ValueError("Mutation must match exactly once: " + name)
            changed = source.replace(before.encode(), after.encode())
            observed, built = compile_and_run(folder, changed)
            if list(map(len, observed)) != [4096, 40, 24]:
                raise ValueError("Malformed mutant output: " + name)
            differences = [i for i, (a,b) in enumerate(zip("".join(expected), "".join(observed))) if a != b]
            if not differences:
                raise ValueError("Surviving console mutation: " + name)
            mutants[name] = dict(sourceSha256=digest(changed), binarySha256=built,
                                 firstDifference=differences[0], differences=len(differences))
    return dict(sourceSha256=digest(source), vectorsSha256=VECTOR_SHA, binarySha256=binary,
                replaySha256=digest(replay_source), modelSha256=model_sha,
                transitionCases=4096, regionCases=40, geometryCases=24, divergences=0, rejected=mutants)


def valid_sha(value):
    return isinstance(value, str) and re.fullmatch("[0-9a-f]{64}", value) is not None


def validate(receipt):
    if (not isinstance(receipt, dict)
            or not valid_sha(receipt.get("binarySha256"))
            or not valid_sha(receipt.get("replaySha256"))
            or not valid_sha(receipt.get("modelSha256"))
            or not isinstance(receipt.get("rejected"), dict)):
        raise ValueError("Invalid console digest or mutation set")
    source = SOURCE.read_bytes()
    replay_source = (HERE / "replay.rs").read_bytes()
    frozen = FROZEN.read_bytes()
    counts = dict(transitionCases=4096, regionCases=40, geometryCases=24, divergences=0)
    expected_keys = counts.keys() | {
        "sourceSha256", "vectorsSha256", "binarySha256", "replaySha256", "modelSha256", "rejected"
    }
    if (receipt.keys() != expected_keys
            or receipt["sourceSha256"] != digest(source)
            or receipt["replaySha256"] != digest(replay_source)
            or receipt["vectorsSha256"] != VECTOR_SHA or digest(frozen) != VECTOR_SHA
            or any(type(receipt[k]) is not int or receipt[k] != n for k, n in counts.items())
            or receipt["rejected"].keys() != MUTATIONS.keys()):
        raise ValueError("Incomplete console assurance receipt")
    for name, (before, after) in MUTATIONS.items():
        result = receipt["rejected"][name]
        if not isinstance(result, dict) or not valid_sha(result.get("binarySha256")):
            raise ValueError("Invalid mutant digest for " + name)
        first, count = result.get("firstDifference"), result.get("differences")
        if result.keys() != {"sourceSha256", "binarySha256", "firstDifference", "differences"} or source.count(before.encode()) != 1:
            raise ValueError("Invalid mutant record or source site: " + name)
        changed = source.replace(before.encode(), after.encode())
        if (result.get("sourceSha256") != digest(changed) or changed == source
                or type(first) is not int or type(count) is not int
                or first < 0 or count <= 0 or first + count > sum(counts.values())
                or result.get("binarySha256") == receipt.get("binarySha256")):
            raise ValueError("Missing console counterexample for " + name)


if __name__ == "__main__":
    print(json.dumps(compare(sys.argv[1]), sort_keys=True))
