# Workbench model

Use the [verification host](../rattle/README.md) to check the twelve total
functions and fifty-two postconditions.

```sh
out=$(mktemp -d)
bash verification/workbench/prove.sh "$RATTLE_SOURCE" "$out/model"
cargo build --manifest-path core/Cargo.toml --release --frozen -p faber-workbench
python3 verification/workbench/check.py --model "$out/model" --rust core/target/release/faber-workbench
```

The driver compares 33,504 combinations of [admission and posture inputs](../../core/workbench/README.md)
including partial disclosures, missing postures, duplicates and extreme counts. An additional projection checks frame ordering, preview queue saturation, pin commits, browser board ownership scenario eligibility, inspection stages, stale target results, matrix mode and session binding against Rust and an independent Python implementation.
The proof covers individual model functions. Application state, lookup, wire
encoding, rendering and Rust equivalence remain outside the proof.
