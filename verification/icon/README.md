# Icon decision model

Run the common verification workflow or use the pinned verification host directly.

```sh
out=$(mktemp -d)
bash verification/icon/prove.sh "$RATTLE_SOURCE" "$out/model"
cargo build --manifest-path core/Cargo.toml --release --frozen -p faber-icon
python3 verification/icon/check.py --model "$out/model" --rust core/target/release/faber-icon
```

132 functions and 609 postconditions cover source selection, asset eligibility, reconstructed layer defaults, project validation, layer admission, shadow and mask choices, audit sampling, document transitions, initialization, CLI strength, metadata edits, direction and mask diagnostics, safe components, XML root admission, edits, generation changes, async imports, SVG command arity, visibility, paint and depth, Apple catalog ordering, import kind, perimeter and tray merge, discovery slots and ranking, gradient validation, name reservation, square assets, rotation in millidegrees, cutout source selection, flood and texture thresholds, mask safe zones in permille, Dock reuse, appearance visibility, ICO dimensions and counts, tray and appearance variants, material pass counts, grain thresholds, missing metadata, canvas bounds, platform
plate resolution, layer positioning, selection after deletion, publication
eligibility, repository rescan triggers, stale preview rejection, document-scoped undo, installation and rollback choices, application ID character filtering, export authorization, fixture launch status, timing thresholds, isolation, generation freshness, spacing, manifest header and binding validation, duplicate target rejection, startup recovery, fixture option precedence, starter field order, asset routing, autosave isolation, artwork fallback preview jobs, export continuation and receipt, channel bounds layer metadata 17 rendition size families, Apple bundle classification, recovery, render freshness, compiler selection Web manifest variants, paired snapshot rollback, Studio target order, render scheduling project discovery fallback and optical placement and alpha classifications, canvas admission and tray mask decisions. Token parsing and string-to-tag conversion are tested separately. The Rust tests independently enumerate every
selection and destination for up to nine layers, checking that the resulting order is
the expected stable permutation. The model assumes the host supplies accurate ranks.
File safety, Unicode trimming, effect execution, layer rendering and Rust equivalence remain outside the proof.
