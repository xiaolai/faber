//! Direct real-target dispatch into Zone-1 crates (`review-anchor`, `review-blade-abi`, `faber-review-core`).
//!
//! Zero mocks: every decision calls the exact production kernel function.

use faber_review_core::universal::{
    cas_cache_lookup, cas_publish_state, patch_candidate_distinct, patch_op_route,
    ring_commit_action, ring_swap_disjoint, seek_epoch_next, slab_bounds_safe,
};
use review_anchor::{anchor_approval_valid, anchor_reanchor_state, anchor_remap_decision};
use review_blade_abi::{capability_gate, frame_header_accept, magic_classify};

/// Dispatch one pre-parsed vector line (`[kind, args...]`) directly into Zone-1 crates.
pub fn dispatch_row(fields: &[u64]) -> Result<(u64, u64), String> {
    let Some((&kind, args)) = fields.split_first() else {
        return Err("empty row".to_string());
    };
    let val = match (kind, args) {
        (0, [a, b, c, d]) => anchor_reanchor_state(*a, *b, *c, *d),
        (1, [a, b, c, d, e, f]) => anchor_approval_valid(*a, *b, *c, *d, *e, *f),
        (2, [a, b, c]) => anchor_remap_decision(*a, *b, *c),
        (3, [a, b, c, d, e, f, g]) => patch_op_route(*a, *b, *c, *d, *e, *f, *g),
        (4, [a, b, c]) => patch_candidate_distinct(*a, *b, *c),
        (5, [a, b, c, d]) => frame_header_accept(*a, *b, *c, *d),
        (6, [a, b, c, d, e, f, g]) => ring_commit_action(*a, *b, *c, *d, *e, *f, *g),
        (7, [a, b, c, d]) => ring_swap_disjoint(*a, *b, *c, *d),
        (8, [a, b]) => seek_epoch_next(*a, *b),
        (9, [a, b, c, d, e]) => slab_bounds_safe(*a, *b, *c, *d, *e),
        (10, [a, b, c, d, e, f]) => cas_publish_state(*a, *b, *c, *d, *e, *f),
        (11, [a, b, c, d, e, f, g]) => cas_cache_lookup(*a, *b, *c, *d, *e, *f, *g),
        (12, [a, b, c]) => magic_classify(*a, *b, *c),
        (13, [a, b, c, d, e]) => capability_gate(*a, *b, *c, *d, *e),
        _ => return Err(format!("invalid kind/arity: kind={kind} argc={}", args.len())),
    };
    Ok((kind, val))
}

/// Run the 5 end-to-end distinguishing traces directly against Zone-1 production functions.
pub fn run_distinguishing_traces() -> Result<Vec<&'static str>, String> {
    let expect = |cond: bool, msg: &str| {
        if cond {
            Ok(())
        } else {
            Err(msg.to_string())
        }
    };

    // T1: INV_ANCHOR_NO_PHANTOM_SIGNOFF
    let s_exact = anchor_reanchor_state(1, 1, 1, 0);
    expect(s_exact == 0, "T1 exact")?;
    expect(anchor_approval_valid(100, 100, 7, 7, s_exact, 1) == 1, "T1 approve exact")?;
    let s_reloc = anchor_reanchor_state(0, 1, 1, 0);
    expect(s_reloc == 1, "T1 reloc")?;
    expect(anchor_approval_valid(100, 200, 7, 7, s_reloc, 1) == 0, "T1 block transfer")?;
    expect(anchor_remap_decision(s_reloc, 1, 0) == 1, "T1 comment only")?;
    expect(anchor_remap_decision(s_reloc, 1, 1) == 2, "T1 fresh signoff")?;
    let s_ambig = anchor_reanchor_state(0, 0, 1, 2);
    expect(s_ambig == 2, "T1 ambiguous=2 orphaned")?;
    expect(anchor_remap_decision(s_ambig, 1, 1) == 0, "T1 orphaned cannot signoff")?;

    // T2: INV_ZERO_SILENT_MUTATION
    expect(patch_op_route(0, 0, 1, 1, 10, 10, 0) == 1, "T2 open no write")?;
    expect(patch_op_route(4, 1, 1, 0, 10, 10, 1) == 1, "T2 patch no source write")?;
    expect(patch_op_route(4, 1, 0, 1, 10, 10, 0) == 4, "T2 dry run")?;
    expect(patch_op_route(4, 1, 0, 0, 10, 10, 0) == 6, "T2 missing confirm")?;
    expect(patch_op_route(4, 1, 0, 0, 10, 10, 1) == 5, "T2 commit cas")?;
    expect(patch_candidate_distinct(10, 10, 1) == 0, "T2 distinct sha")?;
    expect(patch_candidate_distinct(10, 11, 1) == 1, "T2 distinct ok")?;
    expect(frame_header_accept(10, 11, 5, 5) == 1, "T2 stale rev")?;
    expect(frame_header_accept(11, 11, 4, 5) == 2, "T2 stale epoch")?;
    expect(frame_header_accept(11, 11, 5, 5) == 3, "T2 frame ok")?;

    // T3: INV_SHM_RING_NO_TEAR_NO_SIGBUS
    expect(ring_commit_action(0, 0, 1, 100, 2000, 3, 3) == 0, "T3 alias deny")?;
    expect(ring_commit_action(0, 1, 2, 2000, 2000, 3, 3) == 2, "T3 timeout fallback")?;
    expect(ring_commit_action(0, 1, 2, 1999, 2000, 3, 3) == 4, "T3 swap ok")?;
    expect(ring_swap_disjoint(0, 1, 2, 1) == 1, "T3 disjoint")?;
    expect(seek_epoch_next(5, 3) == 5, "T3 stale seek")?;
    expect(seek_epoch_next(5, 8) == 8, "T3 forward seek")?;
    expect(slab_bounds_safe(1, 0, 4096, 0, 64) == 0, "T3 unsealed grow")?;
    expect(slab_bounds_safe(1, 1, 4096, u64::MAX, 1) == 2, "T3 wrap deny")?;
    expect(slab_bounds_safe(1, 1, 4096, 4032, 64) == 3, "T3 exact fit")?;

    // T4: INV_CAS_IMMUTABILITY_AND_BINDING
    expect(cas_publish_state(1, 0, 1, 0, 0, 1) == 1, "T4 unfsynced deny")?;
    expect(cas_publish_state(1, 1, 0, 0, 0, 1) == 2, "T4 digest mismatch")?;
    expect(cas_publish_state(1, 1, 1, 1, 0, 0) == 4, "T4 collision")?;
    expect(cas_publish_state(1, 1, 1, 0, 0, 0) == 5 && cas_publish_state(1, 1, 1, 0, 0, 1) == 5, "T4 b3t non-interference")?;
    expect(cas_cache_lookup(9, 9, 2, 2, 7, 7, 0) == 1 && cas_cache_lookup(9, 9, 2, 2, 7, 7, 1) == 1, "T4 cache b3t")?;
    expect(cas_cache_lookup(9, 9, 2, 2, 7, 8, 0) == 0, "T4 params miss")?;

    // T5: INV_CAPABILITY_FAIL_CLOSED
    expect(magic_classify(0, 0, 1) == 0, "T5 unknown magic ignores ext")?;
    expect(magic_classify(1, 1, 1) == 1, "T5 polyglot deny")?;
    let mc = magic_classify(1, 0, 0);
    expect(mc == 2, "T5 magic wins")?;
    expect(capability_gate(mc, 1, 0, 1, 0) == 2, "T5 tier insufficient")?;
    expect(capability_gate(mc, 1, 1, 0, 1) == 3, "T5 sandbox fail")?;
    expect(capability_gate(mc, 2, 2, 1, 0) == 4, "T5 untrusted T2")?;
    expect(capability_gate(mc, 2, 2, 1, 1) == 5, "T5 allow T2 pinned")?;

    Ok(vec![
        "T1_ANCHOR_NO_PHANTOM_SIGNOFF",
        "T2_ZERO_SILENT_MUTATION",
        "T3_SHM_RING_NO_TEAR_NO_SIGBUS",
        "T4_CAS_IMMUTABILITY_AND_BINDING",
        "T5_CAPABILITY_FAIL_CLOSED",
    ])
}
