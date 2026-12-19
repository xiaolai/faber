# Project classification verification

Use the [pinned proof setup](../rattle/README.md). From the repository root run

```sh
out=$(mktemp -d)
bash verification/project/prove.sh "$RATTLE_SOURCE" "$out/model"
cargo build --manifest-path core/Cargo.toml --release --frozen -p faber-project
python3 verification/project/check.py --model "$out/model" --rust core/target/release/faber-project
```

The differential comparison enumerates all 196 combinations of [target inputs](../../core/project/README.md), including invalid posture pairs and irrelevant profile flags. It compares the model and Rust decisions against a separate table. The model covers classification and defaults. YAML parsing, flow traversal, explicit dimensions and Linux toolkit validation remain host responsibilities.

For the negative control change the web phone boundary in `kind` from `s > 1` to `s >= 1` in a temporary copy. On the pinned toolchain the desktop classification guarantee then failed theorem checking.
