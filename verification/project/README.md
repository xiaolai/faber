# Project classification verification

Use the [pinned proof setup](../rattle/README.md). From the repository root run

```sh
out=$(mktemp -d)
bash verification/project/prove.sh "$RATTLE_SOURCE" "$out/model"
cargo build --manifest-path core/Cargo.toml --release --frozen -p faber-project
python3 verification/project/check.py --model "$out/model" --rust core/target/release/faber-project
```

The differential comparison enumerates all 196 combinations of [target inputs](../../core/project/README.md), crossed with 20 action inputs, yielding 3,920 cases. It compares the model and Rust decisions against a separate table. The model covers classification, defaults and action eligibility. Rust tests and linked protocol tests exercise YAML parsing and manifest references. These tests do not prove the parser. Swift decodes wire types. Rust validates desktop and toolkit pairs. The probe also compares route priority, recipe eligibility and era attention (including missing runtime evidence).

For the negative control change the web phone boundary in `kind` from `s > 1` to `s >= 1` in a temporary copy. On the pinned toolchain the desktop classification guarantee then failed theorem checking.
