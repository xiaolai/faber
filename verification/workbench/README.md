# Workbench model

Use the [verification host](../rattle/README.md) to check the three total
functions and fifteen postconditions.

```sh
out=$(mktemp -d)
bash verification/workbench/prove.sh "$RATTLE_SOURCE" "$out/model"
cargo build --manifest-path core/Cargo.toml --release --frozen -p faber-workbench
python3 verification/workbench/check.py --model "$out/model" --rust core/target/release/faber-workbench
```

The driver compares 30,240 combinations of [admission and posture inputs](../../core/workbench/README.md)
including partial disclosures, missing postures, duplicates and extreme counts.
The proof covers individual model functions. Application state, lookup, wire
encoding, rendering and Rust equivalence remain outside the proof.
