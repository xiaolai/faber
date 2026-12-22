//! Zone 2 Runtime: BLAKE3 64 KiB-leaf `.b3t` Merkle CAS, 128-byte aligned SPSC ring,
//! immutable sealed `mmap` slab, and typed `SurfaceTransport`.

pub mod cas;
pub mod ffi;
pub mod ring;
pub mod slab;
pub mod transport;

pub use cas::{sha256_bytes, B3tMerkleTree, CasError, CasStore, DerivedCacheIndex, PublishResult, B3T_LEAF_BYTES};
pub use ring::{SpscConsumer, SpscProducer, SpscRing};
pub use slab::{SealedSlab, SlabError};
pub use transport::{
    LinuxMemfdDmaBufTransport, LoopbackRangeTransport, MacOsXpcSurfaceTransport, SurfaceHandle,
    SurfaceSpec, SurfaceTransport, TransportError, TransportKind, WindowsDxgiTransport,
};

#[cfg(test)]
mod tests {
    use super::*;
    use faber_review_core::universal::{CasPublishState, DerivedCacheKey, RingCommitAction};
    use std::path::PathBuf;

    fn temp_dir(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "faber-review-shm-{tag}-{}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn b3t_merkle_cas_publish_dedup_and_range_read() {
        let dir = temp_dir("cas");
        let cas = CasStore::open(&dir).unwrap();
        let data: Vec<u8> = (0..(B3T_LEAF_BYTES * 2 + 123)).map(|i| (i % 251) as u8).collect();

        let p1 = cas.publish_bytes(&data, true).unwrap();
        assert_eq!(p1.state, CasPublishState::PublishImmutable);
        let p2 = cas.publish_bytes(&data, false).unwrap();
        assert_eq!(p2.state, CasPublishState::DedupAlreadyImmutable);
        // Canonical SHA-256 identity never forks on `.b3t` presence.
        assert_eq!(p1.sha256, p2.sha256);

        let tree = cas.load_b3t(&p1.sha256).unwrap();
        assert_eq!(tree.leaves.len(), 3);
        assert!(tree.verify_leaf(0, &data[..B3T_LEAF_BYTES]));
        assert!(!tree.verify_leaf(0, &data[1..B3T_LEAF_BYTES + 1]));
        let rt_bytes = tree.to_bytes();
        assert_eq!(B3tMerkleTree::from_bytes(&rt_bytes).unwrap(), tree);

        let transport = LoopbackRangeTransport::new(cas.clone());
        let slice = transport.range_read(&p1.sha256, B3T_LEAF_BYTES as u64, 64).unwrap();
        assert_eq!(slice, &data[B3T_LEAF_BYTES..B3T_LEAF_BYTES + 64]);
        assert!(transport.range_read(&p1.sha256, u64::MAX, 1).is_err());

        let slab = SealedSlab::open_immutable(&p1.object_path).unwrap();
        assert!(slab.is_sealed());
        assert_eq!(slab.read_slice(0, 16).unwrap(), &data[..16]);
        assert!(slab.read_slice(data.len() as u64, 1).is_err());

        let mut cache = DerivedCacheIndex::new();
        let k = DerivedCacheKey {
            source_sha256: p1.sha256,
            transformer_version: 2,
            params_hash: [7; 32],
        };
        assert!(cache.insert(k, [9; 32]));
        assert_eq!(cache.lookup(&k, false), Some([9; 32]));
        assert_eq!(cache.lookup(&k, true), Some([9; 32]));
        let mut k_diff = k;
        k_diff.params_hash = [8; 32];
        assert_eq!(cache.lookup(&k_diff, false), None);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn spsc_ring_disjoint_fence_timeout_and_monotonic_seek() {
        let mut ring = SpscRing::new();
        assert_eq!(ring.advance_seek(4), 4);
        assert_eq!(ring.advance_seek(2), 4);

        let (_, slot) = ring.begin_write();
        slot.artifact_sha256 = [0x11; 32];
        slot.seek_epoch = 4;
        assert_eq!(
            ring.try_commit(100, 2_000, 3),
            RingCommitAction::AbortStaleEpoch
        );
        assert_eq!(
            ring.try_commit(2_000, 2_000, 4),
            RingCommitAction::FallbackLastCommittedTimeout
        );
        assert_eq!(
            ring.try_commit(1_500, 2_000, 4),
            RingCommitAction::CommitSwapSpare
        );
        let (p, c, s) = ring.slot_indices();
        assert!(p != c && p != s && c != s);

        let (_, read_slot) = ring.acquire_read();
        assert_eq!(read_slot.artifact_sha256, [0x11; 32]);
        assert_eq!(read_slot.view_epoch, 4);
    }

    #[test]
    fn typed_surface_transports_enforce_seals_and_luid() {
        let spec = SurfaceSpec {
            width: 1920,
            height: 1080,
            pixel_format: 1,
            expected_luid: 0xDEAD_BEEF,
            sha256: [5; 32],
        };
        assert!(MacOsXpcSurfaceTransport
            .validate_handle(
                &SurfaceHandle::MacOsIoSurface {
                    surface_id: 7,
                    shared_event_id: 1,
                    width: 1920,
                    height: 1080,
                },
                &spec,
            )
            .is_ok());
        assert!(LinuxMemfdDmaBufTransport
            .validate_handle(
                &SurfaceHandle::LinuxDmaBuf {
                    memfd_sealed: false,
                    drm_syncobj: 1,
                    stride: 1920,
                    width: 1920,
                    height: 1080,
                },
                &spec,
            )
            .is_err());
        assert!(WindowsDxgiTransport
            .validate_handle(
                &SurfaceHandle::WindowsDxgiNt {
                    adapter_luid: 0xBAD,
                    fence_handle: 1,
                    width: 1920,
                    height: 1080,
                },
                &spec,
            )
            .is_err());
    }

    #[test]
    fn sealed_slab_rejects_writable_file_and_b3t_rejects_spoofed_len() {
        let dir = temp_dir("slab-seal");
        let writable = dir.join("mutable.bin");
        std::fs::write(&writable, b"hello world").unwrap();
        assert!(matches!(
            SealedSlab::open_immutable(&writable),
            Err(SlabError::Unsealed)
        ));

        let tree = B3tMerkleTree::build(b"abc");
        let mut raw = tree.to_bytes();
        raw[8..16].copy_from_slice(&(9_999_999u64).to_le_bytes());
        assert!(matches!(
            B3tMerkleTree::from_bytes(&raw),
            Err(CasError::CorruptB3t)
        ));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn spsc_ring_concurrent_split_zero_torn_zero_spurious_topology_error() {
        use std::sync::atomic::{AtomicBool, Ordering};
        let mut ring = SpscRing::new();
        let done = AtomicBool::new(false);
        let (mut prod, mut cons) = ring.split();

        std::thread::scope(|s| {
            let p_handle = s.spawn(|| {
                for epoch in 1..=20_000u64 {
                    let ep = prod.advance_seek(epoch);
                    let (_, slot) = prod.begin_write();
                    slot.artifact_sha256 = [0xA5; 32];
                    slot.seek_epoch = ep;
                    slot.fence_value = ep;
                    slot.payload_len = ep;
                    let act = prod.try_commit(100, 2_000, ep);
                    assert_eq!(act, RingCommitAction::CommitSwapSpare, "epoch {ep}");
                }
                done.store(true, Ordering::Release);
            });

            let c_handle = s.spawn(|| {
                let mut prev_epoch = 0u64;
                let mut seen = 0u64;
                while !done.load(Ordering::Acquire) || seen == 0 {
                    let (idx, slot) = cons.acquire_read();
                    assert!(idx <= 2);
                    if slot.view_epoch > 0 {
                        assert_eq!(slot.artifact_sha256, [0xA5; 32]);
                        assert_eq!(slot.seek_epoch, slot.view_epoch);
                        assert_eq!(slot.fence_value, slot.view_epoch);
                        assert_eq!(slot.payload_len, slot.view_epoch);
                        assert!(slot.view_epoch >= prev_epoch);
                        prev_epoch = slot.view_epoch;
                        seen += 1;
                    }
                }
                assert!(seen > 0);
            });

            p_handle.join().unwrap();
            c_handle.join().unwrap();
        });

        let (p, c, sp) = ring.slot_indices();
        assert!(p != c && p != sp && c != sp);
    }
}
