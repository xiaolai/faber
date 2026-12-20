# Comparison and layer ordering

The [atlas](atlas.html) shows how Studio and the command clients share the
board. Operation codes 0 through 3 represent identity lookup, protected edits,
duplicate suppression and retention on clear. The first 1,024 rows cover every
operation byte with both flag values. Another 169 rows cover all pairs of
distances and remaining slots in the boundary corpus. The proof covers these
two decisions. Rust tests cover permutations, selection and gap conversion.
Swift tests cover image persistence and cross-client edits.

Reproduce with the pinned Linux proof checkout from the repository root.

```sh
set -eu
out=$(mktemp -d)
bash verification/prove-model.sh verification/comparison comparison 2 12 "$RATTLE_SOURCE" "$out/model"
python3 verification/comparison/oracle.py --binary "$out/model" > "$out/verified.json"
cmp "$out/verified.json" verification/comparison/vectors.json
python3 verification/comparison/check.py
```
