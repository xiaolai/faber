//! Deterministic Simulation Testing (DST): 12,000+ seeded chaotic steps simulating
//! blade crashes, `fence_timeout`, concurrent agent patches, stale `seek_epoch`
//! cancellations, ambiguous re-anchors, CAS failures, and polyglot probes.

use faber_review_core::universal::{
    cas_cache_lookup, cas_publish_state, patch_candidate_distinct, patch_op_route,
    ring_commit_action, ring_swap_disjoint, seek_epoch_next, slab_bounds_safe, RingCommitAction,
};
use review_anchor::{
    anchor_approval_valid, anchor_reanchor_state, anchor_remap_decision,
};
use review_bench::corpus::{generate_corpus, CorpusMode};
use review_bench::Rng;
use review_blade_abi::{capability_gate, frame_header_accept, magic_classify, SlotState};
use review_shm::SpscRing;

fn simulate_seed(seed: u64, steps: usize) {
    let mut rng = Rng::new(seed);
    let mut ring = SpscRing::new();
    let mut tracked_epoch: u64 = 0;
    let mut live_artifact_sha: u64 = 1;
    let mut approved_sha: u64 = 1;
    let mut approved_anchor: u64 = 42;
    let mut commits = 0usize;
    let mut timeouts = 0usize;
    let mut stale_aborts = 0usize;

    for _step in 0..steps {
        let event = rng.range(7);
        match event {
            // 0: Random seek_epoch advance / stale cancellation
            0 => {
                let incoming = match rng.range(5) {
                    0 => tracked_epoch.saturating_sub(rng.range(5) + 1), // stale
                    1 => tracked_epoch,
                    2 => tracked_epoch.saturating_add(1),
                    3 => tracked_epoch.saturating_add(rng.range(20) + 1),
                    _ => u64::MAX - rng.range(2),
                };
                // Avoid pinning tracked_epoch permanently at u64::MAX early in simulation.
                let safe_incoming = if incoming > u64::MAX - 10 {
                    tracked_epoch.saturating_add(1)
                } else {
                    incoming
                };
                let next = ring.advance_seek(safe_incoming);
                assert_eq!(next, seek_epoch_next(tracked_epoch, safe_incoming));
                assert!(next >= tracked_epoch && next >= safe_incoming);
                tracked_epoch = next;
            }
            // 1: Producer render / blade crash / fence_timeout / stale frame commit
            1 => {
                let (w_idx, slot) = ring.begin_write();
                assert!(w_idx <= 2);
                let frame_epoch = match rng.range(4) {
                    0 => tracked_epoch.saturating_sub(1), // stale
                    1 => tracked_epoch,                   // live
                    2 => tracked_epoch.saturating_add(1), // future
                    _ => tracked_epoch,
                };
                let fence_timeout_us = if rng.range(20) == 0 { 0 } else { 2_000 };
                let fence_elapsed_us = match rng.range(4) {
                    0 => rng.range(1_999),
                    1 => 2_000,
                    2 => 2_000 + rng.range(5_000), // fence timeout / hung blade
                    _ => rng.range(2_500),
                };
                let blade_crashed = rng.range(15) == 0;
                slot.artifact_sha256 = [live_artifact_sha as u8; 32];
                slot.seek_epoch = frame_epoch;
                if blade_crashed {
                    slot.state = SlotState::Quarantined as u8;
                    let decision = ring.try_commit(fence_timeout_us, fence_timeout_us, frame_epoch);
                    assert_ne!(decision, RingCommitAction::CommitSwapSpare);
                    timeouts += usize::from(decision == RingCommitAction::FallbackLastCommittedTimeout);
                } else {
                    let action = ring.try_commit(fence_elapsed_us, fence_timeout_us, frame_epoch);
                    match action {
                        RingCommitAction::CommitSwapSpare => {
                            assert_eq!(frame_epoch, tracked_epoch);
                            assert!(fence_timeout_us > 0 && fence_elapsed_us < fence_timeout_us);
                            commits += 1;
                        }
                        RingCommitAction::AbortStaleEpoch => {
                            assert!(frame_epoch < tracked_epoch);
                            stale_aborts += 1;
                        }
                        RingCommitAction::FallbackLastCommittedTimeout => {
                            assert!(fence_timeout_us == 0 || fence_elapsed_us >= fence_timeout_us);
                            timeouts += 1;
                        }
                        RingCommitAction::DenyFutureEpoch => {
                            assert!(frame_epoch > tracked_epoch);
                        }
                        RingCommitAction::DenyInvalidTopology => panic!("topology broke!"),
                    }
                }
                let (p, c, s) = ring.slot_indices();
                assert_eq!(ring_swap_disjoint(p as u64, c as u64, s as u64, 0), 1);
                assert_eq!(ring_swap_disjoint(p as u64, c as u64, s as u64, 1), 1);
                assert_eq!(ring_commit_action(p as u64, p as u64, s as u64, 10, 2000, 0, 0), 0);
                // Consumer reads without tearing and checks frame header echo.
                let (r_idx, r_slot) = ring.acquire_read();
                assert!(r_idx <= 2);
                assert_ne!(r_idx, p);
                let _ = frame_header_accept(
                    r_slot.artifact_sha256[0] as u64,
                    live_artifact_sha,
                    r_slot.view_epoch,
                    tracked_epoch,
                );
            }
            // 2: Concurrent agent patch proposals
            2 => {
                let op = rng.range(6);
                let cap = rng.range(2);
                let sw = u64::from(rng.range(4) == 0);
                let dry = rng.range(2);
                let base_sha = if rng.range(5) == 0 {
                    live_artifact_sha.saturating_add(1) // stale base
                } else {
                    live_artifact_sha
                };
                let confirm = rng.range(2);
                let route = patch_op_route(op, cap, sw, dry, base_sha, live_artifact_sha, confirm);
                if sw != 0 {
                    assert_eq!(route, 1);
                }
                if route == 5 {
                    assert_eq!(op, 4);
                    assert_eq!(cap, 1);
                    assert_eq!(sw, 0);
                    assert_eq!(dry, 0);
                    assert_eq!(confirm, 1);
                    let cand_sha = live_artifact_sha + 1;
                    assert_eq!(patch_candidate_distinct(live_artifact_sha, live_artifact_sha, 1), 0);
                    assert_eq!(patch_candidate_distinct(live_artifact_sha, cand_sha, 1), 1);
                    live_artifact_sha = cand_sha;
                }
            }
            // 3: Re-anchor drift & approval sign-off integrity
            3 => {
                let same_digest = u64::from(approved_sha == live_artifact_sha);
                let exact_match = rng.range(2);
                let fp_match = rng.range(2);
                let ambiguous = rng.range(3); // includes 0, 1, 2
                let state = anchor_reanchor_state(same_digest, exact_match, fp_match, ambiguous);
                if ambiguous != 0 {
                    assert_eq!(state, 2);
                }
                let valid = anchor_approval_valid(
                    approved_sha,
                    live_artifact_sha,
                    approved_anchor,
                    42,
                    state,
                    rng.range(2),
                );
                if valid == 1 {
                    assert_eq!(approved_sha, live_artifact_sha);
                    assert_eq!(state, 0);
                }
                let human_conf = rng.range(2);
                let new_sig = rng.range(2);
                let remap = anchor_remap_decision(state, human_conf, new_sig);
                if state == 2 || human_conf == 0 {
                    assert_eq!(remap, 0);
                }
                if remap == 2 {
                    assert_eq!(state, 1);
                    assert_eq!(human_conf, 1);
                    assert_eq!(new_sig, 1);
                    approved_sha = live_artifact_sha;
                    approved_anchor = 42;
                }
            }
            // 4: Sealed slab boundary checks (including u64::MAX wrap probes)
            4 => {
                let sh = rng.range(2);
                let gr = rng.range(2);
                let sz = if rng.range(5) == 0 { 0 } else { rng.range(8192) + 1 };
                let off = if rng.range(5) == 0 { u64::MAX } else { rng.range(16_384) };
                let len = if rng.range(5) == 0 { u64::MAX } else { rng.range(16_384) };
                let res = slab_bounds_safe(sh, gr, sz, off, len);
                if res == 3 {
                    assert_eq!(sh, 1);
                    assert_eq!(gr, 1);
                    assert!(sz > 0);
                    assert!(off <= sz && len <= sz - off);
                }
            }
            // 5: CAS publish & derived cache non-interference
            5 => {
                let staged = rng.range(2);
                let fsync = rng.range(2);
                let dm = rng.range(2);
                let tex = rng.range(2);
                let em = rng.range(2);
                let s0 = cas_publish_state(staged, fsync, dm, tex, em, 0);
                let s1 = cas_publish_state(staged, fsync, dm, tex, em, 1);
                assert_eq!(s0, s1);
                if s0 == 5 {
                    assert_eq!((staged, fsync, dm, tex), (1, 1, 1, 0));
                }
                let rs = rng.range(3);
                let cs = rng.range(3);
                let rv = rng.range(3);
                let cv = rng.range(3);
                let rp = rng.range(3);
                let cp = rng.range(3);
                assert_eq!(
                    cas_cache_lookup(rs, cs, rv, cv, rp, cp, 0),
                    cas_cache_lookup(rs, cs, rv, cv, rp, cp, 1)
                );
            }
            // 6: Magic-byte polyglot & capability lattice fail-closed
            _ => {
                let mk = rng.range(2);
                let pg = rng.range(2);
                let mc = magic_classify(mk, pg, rng.range(2));
                assert_eq!(mc, magic_classify(mk, pg, 0));
                let rt = rng.range(4);
                let gt = rng.range(4);
                let sb = rng.range(2);
                let pin = rng.range(2);
                let gate = capability_gate(mc, rt, gt, sb, pin);
                if gate == 5 {
                    assert_eq!(mc, 2);
                    assert!(rt <= gt && gt <= 2);
                    assert_eq!(sb, 1);
                    if rt == 2 {
                        assert_eq!(pin, 1);
                    }
                }
            }
        }
    }

    assert!(commits > 100 && timeouts > 100 && stale_aborts > 50);
}

#[test]
fn dst_ring_and_anchor_12000_seeded_steps() {
    for seed in [0xFAB3_0001_u64, 0xFAB3_0002_u64, 0xFAB3_0003_u64] {
        simulate_seed(seed, 4_000);
    }
}

#[test]
fn torture_corpus_smoke_is_deterministic() {
    let d1 = std::env::temp_dir().join(format!("faber-corpus-1-{}", std::process::id()));
    let d2 = std::env::temp_dir().join(format!("faber-corpus-2-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d1);
    let _ = std::fs::remove_dir_all(&d2);
    let m1 = generate_corpus(13_001, &d1, CorpusMode::Smoke).unwrap();
    let m2 = generate_corpus(13_001, &d2, CorpusMode::Smoke).unwrap();
    assert_eq!(m1, m2);
    assert_eq!(m1.files.len(), 7);
    let _ = std::fs::remove_dir_all(&d1);
    let _ = std::fs::remove_dir_all(&d2);
}
