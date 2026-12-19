# Optical craft thresholds

Run on the same isolated Linux verification machine as the [Review model](../rattle/README.md).
From the repository root, use a dedicated output directory and the pinned upstream Rattle checkout.

```sh
out=$(mktemp -d)
bash verification/policy/prove.sh "$RATTLE_SOURCE" "$out/optical"
cargo build --manifest-path core/Cargo.toml --frozen --release -p faber-policy
python3 verification/policy/check.py --model "$out/optical" --rust core/target/release/faber-policy
```

The four total functions carry nine postconditions. The model compares the unsigned
bit patterns of nonnegative finite binary64 measurements. The thresholds in the
model encode 0.35, 0.60, 0.02 and 2.5. The model assumes order preservation for
these encodings. The executable Rust implementation compares floating point values
directly. The driver checks all 15,625 combinations of the threshold, both adjacent
values and both extremes for each input. Zero contrast represents absence.

The proof does not cover rasterization, the integer encoding of floating point values,
the output bit packing, the Rust code, the desktop plate check or rendering.
