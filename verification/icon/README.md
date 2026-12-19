# Icon decision model

Run the common verification workflow or use the pinned verification host directly.

```sh
out=$(mktemp -d)
bash verification/icon/prove.sh "$RATTLE_SOURCE" "$out/model"
cargo build --manifest-path core/Cargo.toml --release --frozen -p faber-icon
python3 verification/icon/check.py --model "$out/model" --rust core/target/release/faber-icon
```

Eight functions and thirty-nine postconditions cover missing metadata, canvas bounds, platform
plate resolution, layer positioning, selection after deletion publication
eligibility, repository rescan triggers and stale preview rejection. The Rust tests independently enumerate every
selection and destination for up to nine layers, checking that the resulting order is
the expected stable permutation. The model assumes the host supplies accurate ranks.
File safety, Unicode trimming, effect execution, layer rendering and Rust equivalence remain outside the proof.
