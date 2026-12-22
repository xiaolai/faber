# Universal Human Artifact Reviewer — Counterexample Storyboards (Wave 1, `T2_FORMAL`)

All **12/12** negative-control mutations were executed against the pinned Rattle/AnTT theorem checker (`3237c1496bb7566637d2bacf51c67d8c984d4e56`, Bazel `9.3.1`) on `ssh:linux_avx2`. Every mutant exited `1` with unsolved proof goals.

> **Pre-Design Highlight:** `inv1_ambiguous_fail_open` reflects a real fail-open edge case (`ambiguous=2, same_digest=1, exact_match=1 -> EXACT (0)`) caught automatically by AnTT on the very first compilation of `src/main.rt` before freezing vectors.

## Storyboard 1 — `inv1_phantom_signoff` (`anchor_approval_valid`)
- **Injected Defect:** Dropped `approved_sha != current_sha` check in `anchor_approval_valid`.
- **Failure Without Proof:** An old approval on artifact rev A silently certifies edited rev B (phantom signoff).
- **AnTT Verdict:** `exit_code=1`, `caught_by_antt=True`
```text
error: `anchor_approval_valid` has goals that its tactic doesn't prove
goal returns-clause-unnamed-6, line 54 : ⟦result ≡ 1 → (approved_sha ≡ current_sha) × (approved_anchor ≡ current_anchor)⟧ where approved_sha = args.approved_sha, current_sha = args.current_sha, approved_anchor = args.approved_anchor, current_anchor = args.current_anchor, result = if-approved_sha-eq0.value
```

## Storyboard 2 — `inv1_relocated_auto_approve` (`anchor_remap_decision`)
- **Injected Defect:** Mutated `new_approval_signed == 0` branch from `1` to `2` in `anchor_remap_decision`.
- **Failure Without Proof:** Confirming a relocated pin position silently transfers binding approval without a new signature.
- **AnTT Verdict:** `exit_code=1`, `caught_by_antt=True`
```text
error: `anchor_remap_decision` has goals that its tactic doesn't prove
goal returns-clause-unnamed-4, line 72 : ⟦reanchor_state ≡ 1 → human_confirmed ≡ 1 → new_approval_signed ≡ 0 → result ≡ 1⟧ where reanchor_state = args.reanchor_state, human_confirmed = args.human_confirmed, new_approval_signed = args.new_approval_signed, result = if-reanchor_state-ne1.value
goal returns-clause-unnamed-6, line 72 : ⟦result ≡ 2 → (reanchor_state ≡ 1) × (human_confirmed ≡ 1) × (new_approval_signed ≡ 1)⟧ where reanchor_state = args.reanchor_state, human_confirmed = args.human_confirmed, new_approval_signed = args.new_approval_signed, result = if-reanchor_state-ne1.value
```

## Storyboard 3 — `inv2_silent_source_write` (`patch_op_route`)
- **Injected Defect:** Changed `if source_write_requested == 1 { 1 }` to `{ 0 }` in `patch_op_route`.
- **Failure Without Proof:** A blade requesting direct source write was allowed instead of hard-denied.
- **AnTT Verdict:** `exit_code=1`, `caught_by_antt=True`
```text
error: `patch_op_route` has goals that its tactic doesn't prove
goal returns-clause-unnamed-2, line 106 : ⟦source_write_requested ≡ 1 → result ≡ 1⟧ where source_write_requested = args.source_write_requested, result = if-source_write_requested-eq1.value
```

## Storyboard 4 — `inv2_stale_frame_accept` (`frame_header_accept`)
- **Injected Defect:** Changed `header_sha != expected_sha` rejection from `1` to `3` in `frame_header_accept`.
- **Failure Without Proof:** A stale frame rendered against an outdated artifact digest passed viewport acceptance.
- **AnTT Verdict:** `exit_code=1`, `caught_by_antt=True`
```text
error: `frame_header_accept` has goals that its tactic doesn't prove
goal returns-clause-unnamed-4, line 143 : ⟦(0 < header_sha) → (0 < expected_sha) → (header_sha < expected_sha ⊎ expected_sha < header_sha) → result ≡ 1⟧ where header_sha = args.header_sha, expected_sha = args.expected_sha, result = if-header_sha-eq0.value
goal returns-clause-unnamed-6, line 143 : ⟦result ≡ 3 → (0 < header_sha) × (header_sha ≡ expected_sha) × (frame_epoch ≡ view_epoch)⟧ where header_sha = args.header_sha, expected_sha = args.expected_sha, frame_epoch = args.frame_epoch, view_epoch = args.view_epoch, result = if-header_sha-eq0.value
```

## Storyboard 5 — `inv1_ambiguous_fail_open` (`anchor_reanchor_state`)
- **Injected Defect:** Changed `if ambiguous != 0 { 2 }` to `if ambiguous == 1 { 2 }` in `anchor_reanchor_state`.
- **Failure Without Proof:** Non-boolean `ambiguous=2` bypassed the orphan guard and returned `EXACT (0)` — **real bug caught by AnTT during Stage 1 draft verification!**
- **AnTT Verdict:** `exit_code=1`, `caught_by_antt=True`
```text
error: `anchor_reanchor_state` has goals that its tactic doesn't prove
goal returns-clause-unnamed-2, line 32 : ⟦0 < ambiguous → result ≡ 2⟧ where ambiguous = args.ambiguous, result = if-ambiguous-eq1.value
goal returns-clause-unnamed-7, line 32 : ⟦result ≡ 0 → (same_digest ≡ 1) × (exact_match ≡ 1) × (ambiguous ≡ 0)⟧ where same_digest = args.same_digest, exact_match = args.exact_match, ambiguous = args.ambiguous, result = if-ambiguous-eq1.value
```

## Storyboard 6 — `inv3_ring_alias_tear` (`ring_commit_action`)
- **Injected Defect:** Dropped `producer_slot == consumer_slot` guard in `ring_commit_action`.
- **Failure Without Proof:** Producer writes into the slot currently scanned out by the consumer, causing torn frames.
- **AnTT Verdict:** `exit_code=1`, `caught_by_antt=True`
```text
error: `ring_commit_action` has goals that its tactic doesn't prove
goal returns-clause-unnamed-2, line 179 : ⟦producer_slot ≡ consumer_slot → result ≡ 0⟧ where producer_slot = args.producer_slot, consumer_slot = args.consumer_slot, result = if-producer_slot-gt2.value
goal returns-clause-unnamed-9, line 179 : ⟦result ≡ 4 → (producer_slot < consumer_slot ⊎ consumer_slot < producer_slot)⟧ where producer_slot = args.producer_slot, consumer_slot = args.consumer_slot, result = if-producer_slot-gt2.value
```

## Storyboard 7 — `inv3_fence_deadlock` (`ring_commit_action`)
- **Injected Defect:** Dropped `fence_elapsed_us >= fence_timeout_us` fallback in `ring_commit_action`.
- **Failure Without Proof:** A hung GPU fence stalls the frame loop indefinitely instead of falling back to last committed frame.
- **AnTT Verdict:** `exit_code=1`, `caught_by_antt=True`
```text
error: `ring_commit_action` has goals that its tactic doesn't prove
goal returns-clause-unnamed-12, line 179 : ⟦result ≡ 4 → (0 < fence_timeout_us) × (fence_elapsed_us < fence_timeout_us) × (frame_epoch ≡ live_epoch)⟧ where fence_elapsed_us = args.fence_elapsed_us, fence_timeout_us = args.fence_timeout_us, frame_epoch = args.frame_epoch, live_epoch = args.live_epoch, result = if-producer_slot-gt2.value
```

## Storyboard 8 — `inv3_unsealed_slab_sigbus` (`slab_bounds_safe`)
- **Injected Defect:** Dropped `grow_sealed != 1` guard in `slab_bounds_safe`.
- **Failure Without Proof:** An unsealed `mmap` slab allows concurrent size changes risking `SIGBUS` faults.
- **AnTT Verdict:** `exit_code=1`, `caught_by_antt=True`
```text
error: `slab_bounds_safe` has goals that its tactic doesn't prove
goal returns-clause-unnamed-3, line 236 : ⟦grow_sealed ≡ 0 → result ≡ 0⟧ where grow_sealed = args.grow_sealed, result = if-shrink_sealed-ne1.value
goal returns-clause-unnamed-4, line 236 : ⟦result ≡ 3 → (shrink_sealed ≡ 1) × (grow_sealed ≡ 1) × (0 < slab_size)⟧ where shrink_sealed = args.shrink_sealed, grow_sealed = args.grow_sealed, slab_size = args.slab_size, result = if-shrink_sealed-ne1.value
```

## Storyboard 9 — `inv4_publish_before_fsync` (`cas_publish_state`)
- **Injected Defect:** Changed `fsync_ok != 1` rejection from `1` to `5` in `cas_publish_state`.
- **Failure Without Proof:** Unflushed staging bytes become reachable at the immutable CAS path before durability.
- **AnTT Verdict:** `exit_code=1`, `caught_by_antt=True`
```text
error: `cas_publish_state` has goals that its tactic doesn't prove
goal returns-clause-unnamed-3, line 265 : ⟦staged ≡ 1 → fsync_ok ≡ 0 → result ≡ 1⟧ where staged = args.staged, fsync_ok = args.fsync_ok, result = if-staged-ne1.value
goal returns-clause-unnamed-7, line 265 : ⟦result ≡ 5 → (staged ≡ 1) × (fsync_ok ≡ 1) × (digest_matches ≡ 1) × (target_exists ≡ 0)⟧ where staged = args.staged, fsync_ok = args.fsync_ok, digest_matches = args.digest_matches, target_exists = args.target_exists, result = if-staged-ne1.value
```

## Storyboard 10 — `inv4_cache_ignores_params` (`cas_cache_lookup`)
- **Injected Defect:** Dropped `req_params != cached_params` check in `cas_cache_lookup`.
- **Failure Without Proof:** Derived cache serves stale transformed artifacts generated with different parameters.
- **AnTT Verdict:** `exit_code=1`, `caught_by_antt=True`
```text
error: `cas_cache_lookup` has goals that its tactic doesn't prove
goal returns-clause-unnamed-6, line 286 : ⟦result ≡ 1 → (0 < req_params) × (req_params ≡ cached_params)⟧ where req_params = args.req_params, cached_params = args.cached_params, result = if-req_sha-eq0.value
```

## Storyboard 11 — `inv5_polyglot_allowed` (`magic_classify`)
- **Injected Defect:** Changed `polyglot_flag != 0` rejection from `1` to `2` in `magic_classify`.
- **Failure Without Proof:** A polyglot file passes magic classification and enters rendering despite dual-format risk.
- **AnTT Verdict:** `exit_code=1`, `caught_by_antt=True`
```text
error: `magic_classify` has goals that its tactic doesn't prove
goal returns-clause-unnamed-3, line 305 : ⟦magic_known ≡ 1 → polyglot_flag ≡ 1 → result ≡ 1⟧ where magic_known = args.magic_known, polyglot_flag = args.polyglot_flag, result = if-magic_known-ne1.value
goal returns-clause-unnamed-5, line 305 : ⟦result ≡ 2 → (magic_known ≡ 1) × (polyglot_flag ≡ 0)⟧ where magic_known = args.magic_known, polyglot_flag = args.polyglot_flag, result = if-magic_known-ne1.value
```

## Storyboard 12 — `inv5_sandbox_fail_open` (`capability_gate`)
- **Injected Defect:** Changed `sandbox_ok != 1` rejection from `3` to `5` in `capability_gate`.
- **Failure Without Proof:** Failed sandbox initialization still allows untrusted dynamic content to render.
- **AnTT Verdict:** `exit_code=1`, `caught_by_antt=True`
```text
error: `capability_gate` has goals that its tactic doesn't prove
goal returns-clause-unnamed-7, line 328 : ⟦result ≡ 5 → (required_tier ≤ granted_tier) × (sandbox_ok ≡ 1)⟧ where required_tier = args.required_tier, granted_tier = args.granted_tier, sandbox_ok = args.sandbox_ok, result = if-magic_class-ne2.value
goal returns-clause-unnamed-8, line 328 : ⟦required_tier ≡ 2 → result ≡ 5 → producer_trust_pin ≡ 1⟧ where required_tier = args.required_tier, producer_trust_pin = args.producer_trust_pin, result = if-magic_class-ne2.value
```
