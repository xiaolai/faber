# Universal Human Artifact Reviewer — Stage 1 Formal Model (`T2_FORMAL`)

Verification-only Rattle/AnTT reference model for Faber Universal Human Artifact Reviewer Wave 1 (`#2755`). Strictly excluded from `core/` product builds (`scripts/check-review-core.sh`).

## Scope & Proved Invariants

All **14 `#[total]` pure functions** and **107 AnTT `ensures` clauses** cover the five consensus invariants:

1. **`INV_ANCHOR_NO_PHANTOM_SIGNOFF`** — `anchor_reanchor_state` (kind `0`), `anchor_approval_valid` (kind `1`), `anchor_remap_decision` (kind `2`).
2. **`INV_ZERO_SILENT_MUTATION`** — `patch_op_route` (kind `3`), `patch_candidate_distinct` (kind `4`), `frame_header_accept` (kind `5`).
3. **`INV_SHM_RING_NO_TEAR_NO_SIGBUS`** — `ring_commit_action` (kind `6`), `ring_swap_disjoint` (kind `7`), `seek_epoch_next` (kind `8`), `slab_bounds_safe` (kind `9`).
4. **`INV_CAS_IMMUTABILITY_AND_BINDING`** — `cas_publish_state` (kind `10`), `cas_cache_lookup` (kind `11`).
5. **`INV_CAPABILITY_FAIL_CLOSED`** — `magic_classify` (kind `12`), `capability_gate` (kind `13`).

## Verified Receipt (Stage 1 — `PREDESIGN_FROZEN`)

- **Proof Runner:** `ssh:linux_avx2` (`x86_64`), Rattle `3237c1496bb7566637d2bacf51c67d8c984d4e56`, Bazel `9.3.1`
- **Model Binary SHA-256:** `ab46336805ecb827ae67f3837cd393d69d4dd4bce3bc76f6dc1cea95f6f6f5ea`
- **Proof Escapes:** `0`
- **AnTT Negative Controls:** `12/12` caught (`negative.sh`)
- **Independent Python Oracle (`oracle.py`):** `2,698/2,698` cases + `5/5` distinguishing traces matched proved binary BEFORE freeze (`INV_ORACLE_BEFORE_FREEZE`)
- **Frozen Vectors (`vectors.json`) SHA-256:** `965c7c2da2b3b0a24a5e058f88000ac3a087d08ba0cef46052ecad62cbdce222`
- **Pre-Design Catch:** Initial draft checked `ambiguous == 1` instead of `ambiguous != 0` in `anchor_reanchor_state`; AnTT rejected it with concrete witness `ambiguous=2, same_digest=1, exact_match=1 -> 0` before vector freeze.

## Visual Atlas

- [Loop Map](atlas/loop_map.html)
- [Escalation Matrix](atlas/escalation_matrix.md)
- [Counterexample Storyboards](atlas/storyboards.md)

## Reproduction

```sh
set -eu
out=$(mktemp -d)
bash verification/universal_reviewer/prove.sh "$RATTLE_SOURCE" "$out/model"
python3 verification/universal_reviewer/oracle.py --binary "$out/model" > "$out/verified.json"
cmp "$out/verified.json" verification/universal_reviewer/vectors.json
bash verification/universal_reviewer/negative.sh "$RATTLE_SOURCE"
python3 verification/universal_reviewer/oracle.py --verify-frozen
```

## Honest Limitations

These proofs cover pure total decision functions on pre-parsed `u64` inputs. They do **not** prove Rust/Swift implementation equivalence, SQLite crash durability, `fsync` hardware honesty, kernel Seatbelt/seccomp/AppContainer enforcement, GPU fence driver timing, or media codec memory safety. Stage 2 (`START_IMPL`) must implement Zone-1 Rust crates strictly against `vectors.json` and pass Stage 3 real-target differential replay + 100% live source-mutant kill.
