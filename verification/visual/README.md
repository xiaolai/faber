# Masked pixel and coverage decisions

On the [isolated proof host](../rattle/README.md), set `RATTLE_SOURCE` to the pinned upstream language directory and run these commands from the Faber root.

```sh
out=$(mktemp -d)
bash verification/visual/prove.sh "$RATTLE_SOURCE" "$out/visual-model"
cargo build --manifest-path core/Cargo.toml --release --frozen -p faber-visual
python3 verification/visual/check.py --model "$out/visual-model" --rust core/target/release/faber-visual
```

Each row supplies six unsigned integers in order. They are the maximum channel difference, tolerance, mask flag, measured pixel count, positive total pixel count and sparse-coverage override. The first two must fit in one byte. Both flags must be zero or one. The measured count cannot exceed the total.

The first result is unchanged (0), changed (1) or masked (2). The second is accepted (0), no measured pixels (1) or insufficient coverage (2). Zero measured pixels always fails, including with the override. The model avoids multiplication overflow by accepting coverage above the largest count that can be multiplied by ten in a 64-bit register. The contracts express the comparison over mathematical integers.

The comparison enumerates all byte pairs and both mask states, then checks threshold neighbors, the empty sample and full coverage across small sizes and the top of the unsigned range. A mismatch reports a replayable input row. The remaining eight outputs reuse those inputs for descending grayscale samples, combined acceptance, grid column limits, pairing status, nonempty component admission half-open interval membership, name alignment and relative label selection. The checks cover those decisions. The decoder, buffer indexing, floating point calculations, text normalization and image rendering remain outside the model.

For a negative control in a temporary copy, replace the strict greater-than comparison in `classify` with greater-than-or-equal. Run that copy of `prove.sh` with a new output path. On the pinned toolchain this mutation failed the equality boundary contract for `classify`.
