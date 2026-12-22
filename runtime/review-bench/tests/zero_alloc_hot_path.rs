//! Zero-allocation hot-path assertion gate.
//!
//! Uses a thread-local counting `GlobalAlloc` wrapping `std::alloc::System` so parallel
//! tests cannot skew counts. Asserts `alloc_count == 0 && alloc_bytes == 0` across
//! steady-state ring commit/consume, `view_epoch`/`seek_epoch` cancellation, anchor
//! hit-test, and `Fbm2Slot`/`Fbc2FrameHeader` validation.

use core::alloc::{GlobalAlloc, Layout};
use core::cell::Cell;
use std::alloc::System;

struct CountingAlloc;

thread_local! {
    static TRACKING: Cell<bool> = const { Cell::new(false) };
    static ALLOC_COUNT: Cell<usize> = const { Cell::new(0) };
    static ALLOC_BYTES: Cell<usize> = const { Cell::new(0) };
}

#[global_allocator]
static GLOBAL: CountingAlloc = CountingAlloc;

unsafe impl GlobalAlloc for CountingAlloc {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        TRACKING.with(|on| {
            if on.get() {
                ALLOC_COUNT.with(|c| c.set(c.get() + 1));
                ALLOC_BYTES.with(|b| b.set(b.get() + layout.size()));
            }
        });
        unsafe { System.alloc(layout) }
    }

    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        unsafe { System.dealloc(ptr, layout) }
    }

    unsafe fn realloc(&self, ptr: *mut u8, layout: Layout, new_size: usize) -> *mut u8 {
        TRACKING.with(|on| {
            if on.get() {
                ALLOC_COUNT.with(|c| c.set(c.get() + 1));
                ALLOC_BYTES.with(|b| b.set(b.get() + new_size));
            }
        });
        unsafe { System.realloc(ptr, layout, new_size) }
    }
}

fn measure_allocs<F: FnOnce()>(f: F) -> (usize, usize) {
    ALLOC_COUNT.with(|c| c.set(0));
    ALLOC_BYTES.with(|b| b.set(0));
    TRACKING.with(|on| on.set(true));
    f();
    TRACKING.with(|on| on.set(false));
    (
        ALLOC_COUNT.with(|c| c.get()),
        ALLOC_BYTES.with(|b| b.get()),
    )
}

#[test]
fn zero_alloc_hot_paths() {
    use faber_review_core::universal::{RingCommitAction, TripleBufferState};
    use review_anchor::{anchor_approval_valid, anchor_reanchor_state, AnchorLocator, RationalTime};
    use review_blade_abi::{frame_header_accept, Fbc2FrameHeader, FrameAcceptStatus};
    use review_shm::SpscRing;

    // Pre-warm all structures outside tracking window.
    let mut ring = SpscRing::new();
    let mut tb = TripleBufferState::new();
    let ui_anchor = AnchorLocator::parse_uri("ui:macos:main@0.1,0.2,0.5,0.5#@e1").unwrap();
    let video_anchor =
        AnchorLocator::parse_uri("video:v1:clip1:1000/1000..5000/1000@30000/1001").unwrap();
    let query_t = RationalTime::new(2500, 1000).unwrap();
    let hdr = Fbc2FrameHeader::new([3; 32], 1, 1, 1024, 0);
    let expected_sha = [3u8; 32];

    let (count, bytes) = measure_allocs(|| {
        for i in 1..=10_000u64 {
            let epoch = ring.advance_seek(i);
            let (_, slot) = ring.begin_write();
            slot.artifact_sha256 = expected_sha;
            slot.seek_epoch = epoch;
            let act = ring.try_commit(100, 2_000, epoch);
            assert_eq!(act, RingCommitAction::CommitSwapSpare);
            let (_, read_slot) = ring.acquire_read();
            assert!(read_slot.validate().is_ok());

            // State-machine seek cancel path
            let tb_epoch = tb.advance_seek(i);
            assert_eq!(
                tb.try_commit(100, 2_000, tb_epoch - 1),
                RingCommitAction::AbortStaleEpoch
            );
            assert_eq!(
                tb.try_commit(100, 2_000, tb_epoch),
                RingCommitAction::CommitSwapSpare
            );
            let _ = tb.consume_latest();

            // Zero-alloc anchor hit tests + re-anchor checks
            assert!(ui_anchor.hit_test_rect_ppm(250_000, 350_000));
            assert!(!ui_anchor.hit_test_rect_ppm(900_000, 900_000));
            assert!(video_anchor.hit_test_video_time(query_t));
            assert_eq!(anchor_reanchor_state(1, 1, 1, 0), 0);
            assert_eq!(anchor_approval_valid(1, 1, 7, 7, 0, 1), 1);

            // Frame header echo verification
            assert_eq!(
                hdr.accept_for(&expected_sha, 1),
                FrameAcceptStatus::AcceptFrame
            );
            assert_eq!(frame_header_accept(3, 3, i, i), 3);
        }
    });

    assert_eq!(
        (count, bytes),
        (0, 0),
        "Hot paths allocated {count} blocks / {bytes} bytes!"
    );
}
