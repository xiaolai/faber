//! Exhaustive `loom` concurrency model checks for `review_shm::SpscRing` (`P2b`).
//!
//! Run with:
//!   RUSTFLAGS="--cfg loom" cargo test --manifest-path runtime/Cargo.toml -p review-shm --test loom_ring --release

#![cfg(loom)]

use faber_review_core::universal::RingCommitAction;
use loom::thread;
use review_shm::{SpscConsumer, SpscProducer, SpscRing};

struct SendPtr<T>(*mut T);
unsafe impl<T> Send for SendPtr<T> {}

fn with_split_ring<F>(f: F)
where
    F: FnOnce(SendPtr<SpscProducer<'static>>, SendPtr<SpscConsumer<'static>>) -> (thread::JoinHandle<()>, thread::JoinHandle<()>),
{
    let raw_ring = Box::into_raw(Box::new(SpscRing::new()));
    // SAFETY: `raw_ring` stays valid until after both spawned threads are joined below.
    let (prod, cons) = unsafe { (*raw_ring).split() };
    let prod_box = Box::into_raw(Box::new(prod));
    let cons_box = Box::into_raw(Box::new(cons));

    let (p, c) = f(SendPtr(prod_box), SendPtr(cons_box));
    p.join().unwrap();
    c.join().unwrap();

    // SAFETY: Both threads joined; drop endpoints before freeing the ring.
    unsafe {
        drop(Box::from_raw(prod_box));
        drop(Box::from_raw(cons_box));
        let (p_idx, c_idx, s_idx) = (*raw_ring).slot_indices();
        assert!(p_idx != c_idx && p_idx != s_idx && c_idx != s_idx);
        drop(Box::from_raw(raw_ring));
    }
}

fn write_and_commit(
    prod: &mut SpscProducer<'_>,
    epoch: u64,
    timeout_us: u64,
    elapsed_us: u64,
    advance: bool,
) -> RingCommitAction {
    if advance {
        let _ = prod.advance_seek(epoch);
    }
    prod.with_write_slot(|idx, slot| {
        assert!(idx <= 2);
        slot.artifact_sha256 = [epoch as u8; 32];
        slot.seek_epoch = epoch;
        slot.fence_value = epoch;
        slot.payload_len = epoch.wrapping_mul(16);
    });
    prod.try_commit(elapsed_us, timeout_us, epoch)
}

fn assert_slot_consistent(idx: u8, slot: review_blade_abi::Fbm2Slot, prev_epoch: &mut u64) {
    assert!(idx <= 2);
    if slot.view_epoch > 0 {
        assert_eq!(slot.artifact_sha256, [slot.view_epoch as u8; 32]);
        assert_eq!(slot.seek_epoch, slot.view_epoch);
        assert_eq!(slot.fence_value, slot.view_epoch);
        assert_eq!(slot.payload_len, slot.view_epoch.wrapping_mul(16));
        assert!(slot.view_epoch >= *prev_epoch);
        *prev_epoch = slot.view_epoch;
    }
}

#[test]
fn loom_spsc_two_epoch_commit_zero_torn_monotonic() {
    loom::model(|| {
        with_split_ring(|p_ptr, c_ptr| {
            let p = thread::spawn(move || {
                let prod = unsafe { &mut *p_ptr.0 };
                assert_eq!(write_and_commit(prod, 1, 2_000, 100, true), RingCommitAction::CommitSwapSpare);
                assert_eq!(write_and_commit(prod, 2, 2_000, 150, true), RingCommitAction::CommitSwapSpare);
            });
            let c = thread::spawn(move || {
                let cons = unsafe { &mut *c_ptr.0 };
                let mut prev = 0u64;
                for _ in 0..2 {
                    let (idx, slot) = cons.acquire_read();
                    assert_slot_consistent(idx, slot, &mut prev);
                }
            });
            (p, c)
        });
    });
}

#[test]
fn loom_spsc_overwrite_dirty_spare_and_slot_recycle() {
    loom::model(|| {
        with_split_ring(|p_ptr, c_ptr| {
            let p = thread::spawn(move || {
                let prod = unsafe { &mut *p_ptr.0 };
                assert_eq!(write_and_commit(prod, 1, 2_000, 100, true), RingCommitAction::CommitSwapSpare);
                assert_eq!(write_and_commit(prod, 2, 2_000, 100, true), RingCommitAction::CommitSwapSpare);
                assert_eq!(write_and_commit(prod, 3, 2_000, 100, true), RingCommitAction::CommitSwapSpare);
            });
            let c = thread::spawn(move || {
                let cons = unsafe { &mut *c_ptr.0 };
                let mut prev = 0u64;
                let (idx, slot) = cons.acquire_read();
                assert_slot_consistent(idx, slot, &mut prev);
                let (idx2, slot2) = cons.acquire_read();
                assert_slot_consistent(idx2, slot2, &mut prev);
            });
            (p, c)
        });
    });
}

#[test]
fn loom_spsc_concurrent_seek_advance_stale_abort() {
    loom::model(|| {
        with_split_ring(|p_ptr, c_ptr| {
            let p = thread::spawn(move || {
                let prod = unsafe { &mut *p_ptr.0 };
                let live1 = prod.advance_seek(1);
                assert!(live1 >= 1);
                let a1 = write_and_commit(prod, 1, 2_000, 100, false);
                assert!(
                    a1 == RingCommitAction::CommitSwapSpare || a1 == RingCommitAction::AbortStaleEpoch,
                    "unexpected action {a1:?}"
                );
                let live2 = prod.advance_seek(2);
                assert_eq!(live2, 2);
                assert_eq!(write_and_commit(prod, 2, 2_000, 100, false), RingCommitAction::CommitSwapSpare);
            });
            let c = thread::spawn(move || {
                let cons = unsafe { &mut *c_ptr.0 };
                assert_eq!(cons.advance_seek(2), 2);
                let mut prev = 0u64;
                let (idx, slot) = cons.acquire_read();
                assert_slot_consistent(idx, slot, &mut prev);
            });
            (p, c)
        });
    });
}

#[test]
fn loom_spsc_timeout_fallback_preserves_committed_slot() {
    loom::model(|| {
        with_split_ring(|p_ptr, c_ptr| {
            let p = thread::spawn(move || {
                let prod = unsafe { &mut *p_ptr.0 };
                assert_eq!(write_and_commit(prod, 1, 2_000, 100, true), RingCommitAction::CommitSwapSpare);
                // Write epoch 2 but hit fence timeout -> must NOT publish partial/timed-out slot.
                assert_eq!(write_and_commit(prod, 2, 2_000, 2_000, false), RingCommitAction::FallbackLastCommittedTimeout);
            });
            let c = thread::spawn(move || {
                let cons = unsafe { &mut *c_ptr.0 };
                let mut prev = 0u64;
                let (idx, slot) = cons.acquire_read();
                assert!(slot.view_epoch <= 1, "timed-out epoch 2 leaked to consumer!");
                assert_slot_consistent(idx, slot, &mut prev);
            });
            (p, c)
        });
    });
}
