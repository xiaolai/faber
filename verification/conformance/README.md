# Conformance reference model

Run on the [verification host](../rattle/README.md) with the pinned toolchain.

```sh
out=$(mktemp -d)
bash verification/conformance/prove.sh "$RATTLE_SOURCE" "$out/model"
cargo build --manifest-path core/Cargo.toml --frozen --release -p faber-conformance
python3 verification/conformance/check.py --model "$out/model" --rust core/target/release/faber-conformance
```

Five total functions and nineteen postconditions cover the blocking predicate,
skipped receipt precedence, tool availability, desktop evidence and strict
exit codes. The comparison tests all eleven Boolean input combinations with
four representative finding counts including zero and the largest unsigned
64-bit count. The proof covers the model functions alone. It assumes the host
provides the correct evidence and does not establish Rust equivalence.
