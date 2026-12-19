# Workbench model

Use the [verification host](../rattle/README.md) to check the 110 total
functions and 461 postconditions.

```sh
out=$(mktemp -d)
bash verification/workbench/prove.sh "$RATTLE_SOURCE" "$out/model"
bash verification/workbench/negative.sh "$RATTLE_SOURCE"
cargo build --manifest-path core/Cargo.toml --release --frozen -p faber-workbench
python3 verification/workbench/check.py --model "$out/model" --rust core/target/release/faber-workbench
```

The driver compares 35,680 combinations of [admission and posture inputs](../../core/workbench/README.md)
including partial disclosures, missing postures, duplicates and extreme counts. An additional projection checks frame ordering, preview queue saturation, pin commits, browser board ownership, scenario eligibility, inspection stages, stale target results, matrix mode, session binding, synchronization order, lifecycle effects and failure classification against Rust and an independent Python implementation.
The proof covers individual model functions. Application state, lookup, wire
encoding, rendering and Rust equivalence remain outside the proof.

The five pin decisions cover containment on both axes, area tie breaks,
sibling membership, measured findings and the three-candidate cap. The
counterexample script must reject accepting a muted finding. Rust tests
cover the floating-point geometry and stable insertion order separately.

Console inputs use the current session binding and displayed frame. A freeze
holds one immutable frame. Annotation requires the matching token and retained
frame. Dismissal requires the matching token even if the pixels are lost.
The model covers the decision to send, freeze, save, thaw or report status,
and the shape and note policy. The negative control reverses token equality.
The host supplies equality and binding facts and serializes commands.
Floating-point containment, storage and rendering are outside this proof.
