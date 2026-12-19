# Console assurance

Open the [interaction atlas](atlas.html) locally to inspect the loop map,
escalation matrix and counterexample storyboards.

The initial Rattle policy preceded the Rust implementation. The atlas, frozen
vectors and source mutations were added during a later assurance pass. No
claim of an earlier vector freeze is made.

## Vector contract

The frozen [vectors](vectors.json) were emitted by a verified Rattle Workbench
executable. To review a replacement, run the following on the proof host,
compare the candidate with the tracked file, and review its SHA-256 pin in
`assurance.py` independently. The full gate never rewrites the vector file.

```sh
python3 scripts/check-console-oracle.py "$out/model" > "$out/candidate.json"
diff -u verification/console/vectors.json "$out/candidate.json"
python3 verification/console/assurance.py "$out/model"
```

Each digit in `steps` is one decision in lexicographic order over the operation
byte, bound, frozen, frame match and token match. The last flag varies fastest.
`shapes` orders note byte length (0, 1, 4096, 4097 or the largest unsigned
64-bit value), inside, point and area flags. The input digest covers the exact
Rattle driver rows. Nine extra concrete cases use the abstract decision for
the corresponding geometry. They exercise the product floating-point ABI.

## Receipt

The [full gate](../README.md) reproduces the model outputs before compiling
the actual Rust source and 13 isolated single-change variants. It requires
zero baseline divergence and at least one output difference per variant.
Compiler errors, truncated output and process failures fail the run. Each
counterexample records the zero-based index in steps, shapes and concrete
geometry concatenated in that order. The receipt binds the source, vectors,
binaries, mutated sources, models and test harness by SHA-256. The source
hashes establish freshness independently of unrelated UI edits.

The checks are scoped to admission decisions. A host must still serialize
input, bind the guest correctly and retain the frozen image. The tests do
not prove socket delivery, rendering, memory use or durable writes.
