//! Pure-memory tests exercising `SpscRing` and `review-shm` C-ABI entrypoints under `miri`
//! (zero filesystem / `mmap` dependency so full Miri isolation stays enabled).

use faber_review_core::universal::RingCommitAction;
use review_shm::ffi::{
    faber_shm_fbc2_decode_v1, faber_shm_fbc2_encode_v1, faber_shm_fbc2_validate_v1,
    faber_shm_ring_advance_seek_v1, faber_shm_ring_create_v1, faber_shm_ring_destroy_v1,
    faber_shm_ring_publish_frame_v1, faber_shm_ring_read_latest_v1, FaberShmFbc2Header,
    FaberShmSlotSnapshot, FABER_SHM_COMMIT_ABORT_STALE_EPOCH, FABER_SHM_COMMIT_SWAP_SPARE,
    FABER_SHM_ERR_BOUNDS, FABER_SHM_ERR_INVALID, FABER_SHM_ERR_NULL,
};
use review_shm::SpscRing;

#[test]
fn ffi_ring_and_fbc2_roundtrip_and_null_guards() {
    unsafe {
        assert_eq!(faber_shm_ring_advance_seek_v1(std::ptr::null_mut(), 1), 0);
        let mut out = FaberShmSlotSnapshot::default();
        assert_eq!(faber_shm_ring_read_latest_v1(std::ptr::null(), &mut out), FABER_SHM_ERR_NULL);

        let ring = faber_shm_ring_create_v1();
        assert!(!ring.is_null());
        assert_eq!(faber_shm_ring_read_latest_v1(ring, &mut out), 0);

        let sha = [0x42u8; 32];
        assert_eq!(faber_shm_ring_advance_seek_v1(ring, 3), 3);
        assert_eq!(faber_shm_ring_advance_seek_v1(ring, 1), 3);
        assert_eq!(
            faber_shm_ring_publish_frame_v1(
                ring,
                sha.as_ptr(),
                2,
                10,
                0,
                128,
                64,
                64,
                1,
                0,
                99,
                100,
                2_000,
                2,
            ),
            FABER_SHM_COMMIT_ABORT_STALE_EPOCH
        );
        assert_eq!(
            faber_shm_ring_publish_frame_v1(
                ring,
                sha.as_ptr(),
                3,
                11,
                0,
                256,
                64,
                64,
                1,
                0,
                100,
                100,
                2_000,
                3,
            ),
            FABER_SHM_COMMIT_SWAP_SPARE
        );
        assert_eq!(faber_shm_ring_read_latest_v1(ring, &mut out), 1);
        assert_eq!(out.artifact_sha256, sha);
        assert_eq!(out.view_epoch, 3);
        assert_eq!(out.payload_len, 256);

        faber_shm_ring_destroy_v1(ring);

        let mut encoded = [0u8; 64];
        assert_eq!(faber_shm_fbc2_encode_v1(std::ptr::null(), 3, 3, 256, 0, encoded.as_mut_ptr()), FABER_SHM_ERR_NULL);
        assert_eq!(faber_shm_fbc2_encode_v1(sha.as_ptr(), 3, 3, 256, 0, encoded.as_mut_ptr()), 0);
        let mut hdr = FaberShmFbc2Header::default();
        assert_eq!(faber_shm_fbc2_decode_v1(encoded.as_ptr(), 12, &mut hdr), FABER_SHM_ERR_INVALID);
        assert_eq!(faber_shm_fbc2_decode_v1(encoded.as_ptr(), 0, &mut hdr), FABER_SHM_ERR_INVALID);
        assert_eq!(faber_shm_fbc2_decode_v1(encoded.as_ptr(), isize::MAX as usize + 1, &mut hdr), FABER_SHM_ERR_BOUNDS);
        assert_eq!(faber_shm_fbc2_decode_v1(encoded.as_ptr(), usize::MAX, &mut hdr), FABER_SHM_ERR_BOUNDS);
        assert_eq!(faber_shm_fbc2_decode_v1(encoded.as_ptr(), encoded.len(), &mut hdr), 0);
        assert_eq!(faber_shm_fbc2_validate_v1(std::ptr::null(), sha.as_ptr(), 3), FABER_SHM_ERR_NULL);
        assert_eq!(faber_shm_fbc2_validate_v1(&hdr, sha.as_ptr(), 3), 3);
        assert_eq!(faber_shm_fbc2_validate_v1(&hdr, sha.as_ptr(), 4), 2);
    }
}

#[test]
fn spsc_ring_concurrent_miri_smoke() {
    use std::sync::atomic::{AtomicBool, Ordering};
    let mut ring = SpscRing::new();
    let done = AtomicBool::new(false);
    let (mut prod, mut cons) = ring.split();

    std::thread::scope(|s| {
        let p = s.spawn(|| {
            for epoch in 1..=16u64 {
                let ep = prod.advance_seek(epoch);
                prod.with_write_slot(|idx, slot| {
                    assert!(idx <= 2);
                    slot.artifact_sha256 = [epoch as u8; 32];
                    slot.seek_epoch = ep;
                    slot.fence_value = ep;
                    slot.payload_len = ep * 8;
                });
                assert_eq!(prod.try_commit(50, 2_000, ep), RingCommitAction::CommitSwapSpare);
            }
            done.store(true, Ordering::Release);
        });
        let c = s.spawn(|| {
            let mut prev = 0u64;
            while !done.load(Ordering::Acquire) {
                let (idx, slot) = cons.acquire_read();
                assert!(idx <= 2);
                if slot.view_epoch > 0 {
                    assert_eq!(slot.artifact_sha256, [slot.view_epoch as u8; 32]);
                    assert_eq!(slot.payload_len, slot.view_epoch * 8);
                    assert!(slot.view_epoch >= prev);
                    prev = slot.view_epoch;
                }
            }
        });
        p.join().unwrap();
        c.join().unwrap();
    });
}
