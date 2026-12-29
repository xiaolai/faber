//! Zone 2 Runtime: BLAKE3 64 KiB-leaf `.b3t` Merkle CAS, 128-byte aligned SPSC ring,
//! immutable sealed `mmap` slab, and typed `SurfaceTransport`.

pub mod cas;
pub mod ffi;
pub mod ring;
pub mod slab;
pub mod transport;

pub use cas::{
    configured_max_bytes, sha256_bytes, B3tMerkleTree, CasError, CasStore, DerivedCacheIndex,
    PruneStats, PublishResult, B3T_LEAF_BYTES, DEFAULT_MAX_BYTES, MAX_BYTES_ENV,
};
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
    fn cas_lru_gc_ephemeral_publish_and_fast_dedup() {
        let dir = temp_dir("lru-gc");
        let cas = CasStore::open(&dir).unwrap();

        // Ephemeral preview publish writes immutable blob without `.b3t` sidecar.
        let prev_bytes = vec![0x11u8; 4096];
        let eph = cas.publish_bytes_ephemeral(&prev_bytes).unwrap();
        assert_eq!(eph.state, CasPublishState::PublishImmutable);
        assert!(eph.b3t_path.is_none());
        assert!(!cas.b3t_path(&eph.sha256).exists());
        assert!(SealedSlab::open_immutable(&eph.object_path).is_ok());

        // Fast dedup returns existing object without recreating it; requesting write_b3t backfills `.b3t`.
        let promoted = cas.publish_bytes(&prev_bytes, true).unwrap();
        assert_eq!(promoted.state, CasPublishState::DedupAlreadyImmutable);
        assert!(cas.b3t_path(&eph.sha256).exists());

        // Publish 3 distinct blobs (with `.b3t`) where oldest unpinned blob gets pruned first.
        let b1 = vec![0x21u8; 8192];
        let b2 = vec![0x22u8; 8192];
        let b3 = vec![0x23u8; 8192];
        let p1 = cas.publish_bytes(&b1, true).unwrap();
        std::thread::sleep(std::time::Duration::from_millis(20));
        let p2 = cas.publish_bytes(&b2, true).unwrap();
        std::thread::sleep(std::time::Duration::from_millis(20));
        let p3 = cas.publish_bytes(&b3, true).unwrap();

        // Pin `eph` so even though it is oldest, GC retains it and evicts p1 + p2 + their `.b3t`.
        cas.pin(&eph.sha256);
        let max_bytes = (prev_bytes.len() + b3.len() + 2048) as u64;
        let stats = cas.prune(max_bytes).unwrap();
        assert!(stats.removed_blobs >= 2);
        assert!(stats.removed_b3t >= 2);
        assert!(stats.remaining_bytes <= max_bytes);
        assert!(cas.object_path(&eph.sha256).exists(), "pinned blob must survive");
        assert!(!cas.object_path(&p1.sha256).exists(), "oldest unpinned blob must be evicted");
        assert!(!cas.b3t_path(&p1.sha256).exists(), "matching .b3t must be evicted");
        assert!(!cas.object_path(&p2.sha256).exists(), "second oldest unpinned blob must be evicted");
        assert!(cas.object_path(&p3.sha256).exists(), "newest blob must survive");

        // Verify FABER_REVIEW_SHM_MAX_BYTES parsing, fresh vs aged orphan `.b3t` cleanup,
        // and caller-supplied protected digests.
        let fresh_orphan = cas.b3t_path(&[0xDD; 32]);
        std::fs::create_dir_all(fresh_orphan.parent().unwrap()).unwrap();
        std::fs::write(&fresh_orphan, b"fresh-orphan").unwrap();
        let aged_orphan = cas.b3t_path(&[0xEE; 32]);
        std::fs::create_dir_all(aged_orphan.parent().unwrap()).unwrap();
        std::fs::write(&aged_orphan, b"aged-orphan").unwrap();
        #[cfg(unix)]
        {
            use std::ffi::CString;
            use std::os::unix::ffi::OsStrExt;
            let c_path = CString::new(aged_orphan.as_os_str().as_bytes()).unwrap();
            let old_ts = libc::timespec {
                tv_sec: std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .unwrap()
                    .as_secs() as libc::time_t
                    - 120,
                tv_nsec: 0,
            };
            let times = [old_ts, old_ts];
            unsafe {
                assert_eq!(libc::utimensat(libc::AT_FDCWD, c_path.as_ptr(), times.as_ptr(), 0), 0);
            }
        }
        // Protect p3 via explicit protected list even with cap 0.
        let stats_prot = cas.prune_with_protected(0, &[p3.sha256]).unwrap();
        assert!(cas.object_path(&p3.sha256).exists(), "protected digest must survive");
        assert!(fresh_orphan.exists(), "fresh orphan .b3t within grace window must survive");
        assert!(!aged_orphan.exists(), "aged orphan .b3t past grace window must be removed");
        assert!(stats_prot.removed_b3t >= 1);

        std::env::set_var(MAX_BYTES_ENV, "0");
        assert_eq!(configured_max_bytes(), 0);
        cas.unpin(&eph.sha256);
        let stats2 = cas.prune_configured().unwrap();
        std::env::remove_var(MAX_BYTES_ENV);
        assert_eq!(configured_max_bytes(), DEFAULT_MAX_BYTES);
        assert_eq!(stats2.remaining_bytes, 0);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn cas_verifies_existing_sha_replaces_corrupt_and_refreshes_lru_on_dedup() {
        let dir = temp_dir("sha-lru-promote");
        let cas = CasStore::open(&dir).unwrap();

        // 1. Corrupt same-length existing blob is quarantined and replaced atomically, never deduped.
        let good = vec![0x42u8; 4096];
        let good_sha = sha256_bytes(&good);
        let target = cas.object_path(&good_sha);
        std::fs::create_dir_all(target.parent().unwrap()).unwrap();
        let bad = vec![0x99u8; 4096];
        std::fs::write(&target, &bad).unwrap();
        let repaired = cas.publish_bytes(&good, true).unwrap();
        assert_eq!(repaired.state, CasPublishState::PublishImmutable);
        assert_eq!(std::fs::read(&target).unwrap(), good);
        let quarantined: Vec<_> = std::fs::read_dir(dir.join("quarantine"))
            .unwrap()
            .flatten()
            .collect();
        assert_eq!(quarantined.len(), 1);
        assert!(cas.b3t_path(&good_sha).exists());

        // 2. Ephemeral -> durable promotion verifies, fsyncs blob + parent dir, and writes `.b3t`.
        let eph_bytes = vec![0x55u8; 4096];
        let eph = cas.publish_bytes_ephemeral(&eph_bytes).unwrap();
        assert_eq!(eph.state, CasPublishState::PublishImmutable);
        assert!(!cas.b3t_path(&eph.sha256).exists());
        let dur_no_b3t = cas.publish_bytes_with_durability(&eph_bytes, false, true).unwrap();
        assert_eq!(dur_no_b3t.state, CasPublishState::DedupAlreadyImmutable);
        assert!(!cas.b3t_path(&eph.sha256).exists());
        let dur_b3t = cas.publish_bytes_with_durability(&eph_bytes, true, true).unwrap();
        assert_eq!(dur_b3t.state, CasPublishState::DedupAlreadyImmutable);
        assert!(cas.b3t_path(&eph.sha256).exists());

        // 3. LRU reuse order: A -> B -> A(dedup) must evict B and keep A.
        let lru_dir = temp_dir("lru-reuse");
        let lru_cas = CasStore::open(&lru_dir).unwrap();
        let a_bytes = vec![0xA1u8; 4096];
        let b_bytes = vec![0xB2u8; 4096];
        let pa = lru_cas.publish_bytes(&a_bytes, false).unwrap();
        std::thread::sleep(std::time::Duration::from_millis(30));
        let pb = lru_cas.publish_bytes(&b_bytes, false).unwrap();
        std::thread::sleep(std::time::Duration::from_millis(30));
        let pa_refresh = lru_cas.publish_bytes(&a_bytes, false).unwrap();
        assert_eq!(pa_refresh.state, CasPublishState::DedupAlreadyImmutable);

        let stats = lru_cas.prune(4096).unwrap();
        assert_eq!(stats.removed_blobs, 1);
        assert!(lru_cas.object_path(&pa.sha256).exists(), "refreshed A must survive");
        assert!(!lru_cas.object_path(&pb.sha256).exists(), "stale B must be evicted");

        let _ = std::fs::remove_dir_all(&dir);
        let _ = std::fs::remove_dir_all(&lru_dir);
    }

    #[test]
    fn cas_concurrent_pin_vs_prune_and_republish_vs_orphan_b3t() {
        let dir = temp_dir("concurrent-gc");
        let cas = CasStore::open(&dir).unwrap();
        let data = vec![0x7Au8; 4096];
        let sha = sha256_bytes(&data);

        // Seed an aged orphan `.b3t` sidecar matching `data` while another thread continuously
        // republishes and pins `data` and a GC thread runs prune(0) concurrently.
        let orphan_bp = cas.b3t_path(&sha);
        std::fs::create_dir_all(orphan_bp.parent().unwrap()).unwrap();
        std::fs::write(&orphan_bp, B3tMerkleTree::build(&data).to_bytes()).unwrap();
        #[cfg(unix)]
        {
            use std::ffi::CString;
            use std::os::unix::ffi::OsStrExt;
            let c_path = CString::new(orphan_bp.as_os_str().as_bytes()).unwrap();
            let old_ts = libc::timespec {
                tv_sec: std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .unwrap()
                    .as_secs() as libc::time_t
                    - 120,
                tv_nsec: 0,
            };
            let times = [old_ts, old_ts];
            unsafe {
                assert_eq!(libc::utimensat(libc::AT_FDCWD, c_path.as_ptr(), times.as_ptr(), 0), 0);
            }
        }

        // First pin + publish must preserve both the canonical blob and its reused `.b3t` sidecar.
        cas.pin(&sha);
        let res = cas.publish_bytes(&data, true).unwrap();
        assert_eq!(res.sha256, sha);
        assert!(cas.object_path(&sha).exists());
        assert!(cas.b3t_path(&sha).exists());

        let cas_pub = cas.clone();
        let cas_gc = cas.clone();
        let data_pub = data.clone();
        std::thread::scope(|s| {
            let pub_h = s.spawn(move || {
                for _ in 0..80 {
                    cas_pub.pin(&sha);
                    let r = cas_pub.publish_bytes(&data_pub, true).unwrap();
                    assert!(cas_pub.object_path(&r.sha256).exists(), "pinned blob vanished under GC");
                    assert!(cas_pub.b3t_path(&r.sha256).exists(), "reused .b3t vanished under GC");
                    cas_pub.unpin(&sha);
                }
            });
            let gc_h = s.spawn(move || {
                for _ in 0..80 {
                    let _ = cas_gc.prune(0);
                }
            });
            pub_h.join().unwrap();
            gc_h.join().unwrap();
        });

        // Outer pin is still held, so blob and `.b3t` must remain intact.
        assert!(cas.object_path(&sha).exists());
        assert!(cas.b3t_path(&sha).exists());
        cas.unpin(&sha);
        let final_stats = cas.prune(0).unwrap();
        assert_eq!(final_stats.remaining_bytes, 0);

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
