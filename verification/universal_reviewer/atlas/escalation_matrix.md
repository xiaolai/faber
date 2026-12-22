# Universal Human Artifact Reviewer — Escalation Matrix (Wave 1, `T2_FORMAL`)

Computed directly from **2698** frozen oracle-verified Rattle/AnTT vectors (`vectors.json` SHA-256: `965c7c2da2b3b0a24a5e058f88000ac3a087d08ba0cef46052ecad62cbdce222`), backed by **14 `#[total]` functions**, **107 `ensures` postconditions**, **0 proof escapes**, and **12/12 AnTT negative controls caught** (`ssh:linux_avx2`, Rattle `3237c1496bb7566637d2bacf51c67d8c984d4e56`, Bazel `9.3.1`).

## Priority-Ordered Fail-Closed Guard Matrix

| Invariant | Function(s) | Hard Block / Reject Trigger | Safe Proceed Condition |
|---|---|---|---|
| **1. `INV_ANCHOR_NO_PHANTOM_SIGNOFF`** | `anchor_reanchor_state`, `anchor_approval_valid`, `anchor_remap_decision` | `ambiguous != 0` → `ORPHANED`; `approved_sha != current_sha` or `approved_anchor != current_anchor` or `reanchor_state != EXACT` or `human_actor != 1` → `INVALID`; `ORPHANED` or unconfirmed remap → `REJECT` | Signoff binds strictly to `(artifact_sha256, anchor_id)` in `EXACT` state. Relocated candidates carry comment-only until a fresh human signoff is signed. |
| **2. `INV_ZERO_SILENT_MUTATION`** | `patch_op_route`, `patch_candidate_distinct`, `frame_header_accept` | `source_write_requested != 0` → `DENY_SILENT_WRITE`; missing edit cap / stale `base_sha` / missing human confirm / identical `candidate_sha == base_sha` / stale `header_sha` or `frame_epoch != view_epoch` → Reject | `dry_run=1` stages CAS preview; `dry_run=0` + `explicit_human_commit=1` creates a new distinct CAS candidate only. Frame headers echo matching `(artifact_sha256, view_epoch)`. |
| **3. `INV_SHM_RING_NO_TEAR_NO_SIGBUS`** | `ring_commit_action`, `ring_swap_disjoint`, `seek_epoch_next`, `slab_bounds_safe` | Alias or OOB slot index (`> 2`) → `DENY_INVALID_TOPOLOGY`; `frame_epoch < live_epoch` → `ABORT_STALE_EPOCH`; `fence_elapsed_us >= fence_timeout_us` or `timeout==0` → `FALLBACK_LAST_COMMITTED_TIMEOUT`; missing `F_SEAL_SHRINK`/`F_SEAL_GROW` or empty slab or overflow-free OOB slice → Deny | Distinct `{0,1,2}` slots swap `producer ↔ spare` atomically while `consumer` reads undisturbed; `seek_epoch` advances monotonically (`max(cur, inc)`); sealed non-empty slab reads stay strictly in bounds. |
| **4. `INV_CAS_IMMUTABILITY_AND_BINDING`** | `cas_publish_state`, `cas_cache_lookup` | `staged != 1`, `fsync_ok != 1`, `digest_matches != 1`, existing SHA mismatch (collision), or zero/mismatched `(source_sha, ver, params)` → Unreachable / Quarantine / Reject / Miss | Immutable publish strictly after `staged=1 ∧ fsync_ok=1 ∧ digest_matches=1`. Canonical identity is `SHA256` (`.b3t` presence/difference has zero effect on publish or cache keys). |
| **5. `INV_CAPABILITY_FAIL_CLOSED`** | `magic_classify`, `capability_gate` | Unknown magic or `polyglot_flag != 0` (even if extension matches!) → `DENY`; invalid tier (`>2`), `granted < required`, `sandbox_ok != 1`, or `T2` without `producer_trust_pin == 1` → `DENY_RENDER` | Magic-byte classified, `required_tier <= granted_tier <= 2`, sandbox initialized cleanly, and explicit SHA-256 producer trust pin present for `T2`. |

## Frozen Vector Distributions (All 14 Pure Functions)

### Kind `0` — `anchor_reanchor_state` (20 cases)

| Output Code | Count | Share |
|---|---:|---:|
| `0` (`EXACT`) | 2 | 10.0% |
| `1` (`RELOCATED_CANDIDATE`) | 2 | 10.0% |
| `2` (`ORPHANED`) | 16 | 80.0% |

### Kind `1` — `anchor_approval_valid` (210 cases)

| Output Code | Count | Share |
|---|---:|---:|
| `0` (`INVALID`) | 206 | 98.1% |
| `1` (`VALID_EXACT_HUMAN`) | 4 | 1.9% |

### Kind `2` — `anchor_remap_decision` (36 cases)

| Output Code | Count | Share |
|---|---:|---:|
| `0` (`REJECT`) | 34 | 94.4% |
| `1` (`REMAP_COMMENT_ONLY`) | 1 | 2.8% |
| `2` (`REMAP_WITH_FRESH_SIGNOFF`) | 1 | 2.8% |

### Kind `3` — `patch_op_route` (451 cases)

| Output Code | Count | Share |
|---|---:|---:|
| `0` (`ALLOW_READ_ONLY`) | 128 | 28.4% |
| `1` (`DENY_SILENT_WRITE`) | 225 | 49.9% |
| `2` (`DENY_NO_EDIT_CAP`) | 17 | 3.8% |
| `3` (`DENY_STALE_BASE`) | 8 | 1.8% |
| `4` (`STAGE_CAS_DRY_RUN`) | 4 | 0.9% |
| `5` (`COMMIT_NEW_CAS_CANDIDATE`) | 2 | 0.4% |
| `6` (`DENY_MISSING_CONFIRM`) | 3 | 0.7% |
| `7` (`DENY_INVALID_OP`) | 64 | 14.2% |

### Kind `4` — `patch_candidate_distinct` (75 cases)

| Output Code | Count | Share |
|---|---:|---:|
| `0` (`REJECT`) | 63 | 84.0% |
| `1` (`VALID_NEW_CANDIDATE`) | 12 | 16.0% |

### Kind `5` — `frame_header_accept` (256 cases)

| Output Code | Count | Share |
|---|---:|---:|
| `0` (`REJECT_ZERO_SHA`) | 112 | 43.8% |
| `1` (`REJECT_STALE_REVISION`) | 96 | 37.5% |
| `2` (`REJECT_STALE_EPOCH`) | 36 | 14.1% |
| `3` (`ACCEPT_FRAME`) | 12 | 4.7% |

### Kind `6` — `ring_commit_action` (324 cases)

| Output Code | Count | Share |
|---|---:|---:|
| `0` (`DENY_INVALID_TOPOLOGY`) | 216 | 66.7% |
| `1` (`ABORT_STALE_EPOCH`) | 36 | 11.1% |
| `2` (`FALLBACK_LAST_COMMITTED_TIMEOUT`) | 48 | 14.8% |
| `3` (`DENY_FUTURE_EPOCH`) | 6 | 1.9% |
| `4` (`COMMIT_SWAP_SPARE`) | 18 | 5.6% |

### Kind `7` — `ring_swap_disjoint` (128 cases)

| Output Code | Count | Share |
|---|---:|---:|
| `0` (`DENY_ALIAS_OR_OOB`) | 116 | 90.6% |
| `1` (`DISJOINT_PRESERVED`) | 12 | 9.4% |

### Kind `8` — `seek_epoch_next` (36 cases)

Monotonic non-wrapping epoch selector (`max(current_epoch, incoming_epoch)`) across `{0, 1, 2, 99, U64_MAX-1, U64_MAX}` pairs (all 36 cases satisfy `current_epoch <= result` and `incoming_epoch <= result`).

### Kind `9` — `slab_bounds_safe` (702 cases)

| Output Code | Count | Share |
|---|---:|---:|
| `0` (`DENY_UNSEALED_SLAB`) | 527 | 75.1% |
| `1` (`DENY_EMPTY_SLAB`) | 35 | 5.0% |
| `2` (`DENY_OUT_OF_BOUNDS`) | 93 | 13.2% |
| `3` (`ALLOW_MMAP_READ`) | 47 | 6.7% |

### Kind `10` — `cas_publish_state` (66 cases)

| Output Code | Count | Share |
|---|---:|---:|
| `0` (`UNREACHABLE_UNSTAGED`) | 32 | 48.5% |
| `1` (`UNREACHABLE_PENDING_FSYNC`) | 16 | 24.2% |
| `2` (`QUARANTINE_DIGEST_MISMATCH`) | 8 | 12.1% |
| `3` (`DEDUP_ALREADY_IMMUTABLE`) | 2 | 3.0% |
| `4` (`REJECT_IDENTITY_COLLISION`) | 4 | 6.1% |
| `5` (`PUBLISH_IMMUTABLE`) | 4 | 6.1% |

### Kind `11` — `cas_cache_lookup` (128 cases)

| Output Code | Count | Share |
|---|---:|---:|
| `0` (`CACHE_MISS`) | 112 | 87.5% |
| `1` (`CACHE_HIT`) | 16 | 12.5% |

### Kind `12` — `magic_classify` (10 cases)

| Output Code | Count | Share |
|---|---:|---:|
| `0` (`DENY_UNKNOWN`) | 5 | 50.0% |
| `1` (`DENY_POLYGLOT`) | 3 | 30.0% |
| `2` (`CLASSIFIED_MAGIC_ONLY`) | 2 | 20.0% |

### Kind `13` — `capability_gate` (256 cases)

| Output Code | Count | Share |
|---|---:|---:|
| `0` (`DENY_MAGIC_REJECTED`) | 192 | 75.0% |
| `1` (`DENY_INVALID_TIER`) | 28 | 10.9% |
| `2` (`DENY_TIER_INSUFFICIENT`) | 12 | 4.7% |
| `3` (`DENY_SANDBOX_FAILURE`) | 12 | 4.7% |
| `4` (`DENY_UNTRUSTED_T2`) | 1 | 0.4% |
| `5` (`ALLOW_RENDER`) | 11 | 4.3% |
