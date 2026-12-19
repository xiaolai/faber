# Icon decisions

Run `cargo run --frozen --manifest-path core/Cargo.toml -p faber-icon -- --json` with one row per decision.

```text
schema name_present targets canvas platform style count selected destination before moving rank
```

All values are unsigned integers. The host normalizes negative dimensions and schema versions to zero.
Name presence is a flag after trimming whitespace. Targets is a count. Bits 0 through 3 of
`issues` mean invalid schema, missing name, missing target and invalid canvas respectively.
Platforms 1 through 6 are Apple, Android, Windows, Linux, HarmonyOS and Web. Styles 0, 1 and 2
request default, transparent and plated rendering. The `plate` flag reports the decision.

For a foreground stack of count layers, destination is a gap in the original list, including
the end. Selected is the total number being moved. Before counts selected layers below the
destination index. Moving is 1 for a selected layer or 0 for a retained layer. Rank is the
zero-based index within that partition. The returned `position` is the new index, or count
if inputs conflict. The host applies the permutation only after validating all positions.
