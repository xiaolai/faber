//! Panic-safe C-ABI bindings over `review-shm` (`SpscRing`, `CasStore`, `.b3t` Merkle CAS, `Fbm2Slot`, `Fbc2FrameHeader`).
//!
//! Host Swift code owns all buffers and invokes these functions via `Sources/FaberShm/include/FaberShm.h`.

use crate::cas::{configured_max_bytes, B3tMerkleTree, CasStore, B3T_LEAF_BYTES};
use crate::ring::SpscRing;
use faber_review_core::universal::{CasPublishState, RingCommitAction};
use review_blade_abi::{Fbc2FrameHeader, Fbm2Slot, FrameAcceptStatus, FBC2_HEADER_BYTES};
use std::ffi::CStr;
use std::os::raw::c_char;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::slice;
use std::sync::Mutex;

/// C-ABI snapshot of a committed 128-byte `Fbm2Slot`.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct FaberShmSlotSnapshot {
    pub magic: [u8; 4],
    pub version: u16,
    pub slot_index: u8,
    pub state: u8,
    pub view_epoch: u64,
    pub seek_epoch: u64,
    pub fence_value: u64,
    pub artifact_sha256: [u8; 32],
    pub payload_offset: u64,
    pub payload_len: u64,
    pub width: u32,
    pub height: u32,
    pub pixel_format: u32,
    pub flags: u32,
    pub timestamp_ns: u64,
}

impl From<Fbm2Slot> for FaberShmSlotSnapshot {
    fn from(s: Fbm2Slot) -> Self {
        Self {
            magic: s.magic,
            version: s.version,
            slot_index: s.slot_index,
            state: s.state,
            view_epoch: s.view_epoch,
            seek_epoch: s.seek_epoch,
            fence_value: s.fence_value,
            artifact_sha256: s.artifact_sha256,
            payload_offset: s.payload_offset,
            payload_len: s.payload_len,
            width: s.width,
            height: s.height,
            pixel_format: s.pixel_format,
            flags: s.flags,
            timestamp_ns: s.timestamp_ns,
        }
    }
}

/// C-ABI representation of a 64-byte `FBC2` frame header.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct FaberShmFbc2Header {
    pub magic: [u8; 4],
    pub version: u16,
    pub flags: u16,
    pub view_epoch: u64,
    pub seek_epoch: u64,
    pub payload_len: u64,
    pub artifact_sha256: [u8; 32],
}

/// Thread-safe handle owning an SPSC triple-buffered `Fbm2Slot` ring.
pub struct FaberShmRing {
    inner: Mutex<SpscRing>,
}

/// Thread-safe handle owning a canonical SHA-256 + BLAKE3 `.b3t` Merkle `CasStore`.
pub struct FaberShmCas {
    store: CasStore,
}

// Ring commit status codes returned to C/Swift callers.
pub const FABER_SHM_ERR_NULL: i32 = -1;
pub const FABER_SHM_ERR_IO: i32 = -2;
pub const FABER_SHM_ERR_BOUNDS: i32 = -3;
pub const FABER_SHM_ERR_INVALID: i32 = -4;
pub const FABER_SHM_ERR_PANIC: i32 = -5;

pub const FABER_SHM_COMMIT_SWAP_SPARE: i32 = 0;
pub const FABER_SHM_COMMIT_ABORT_STALE_EPOCH: i32 = 1;
pub const FABER_SHM_COMMIT_FALLBACK_TIMEOUT: i32 = 2;
pub const FABER_SHM_COMMIT_INVALID_TOPOLOGY: i32 = 3;
pub const FABER_SHM_COMMIT_DENY_FUTURE_EPOCH: i32 = 4;

#[inline]
fn catch_ffi(f: impl FnOnce() -> i32) -> i32 {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or(FABER_SHM_ERR_PANIC)
}

#[no_mangle]
pub extern "C" fn faber_shm_b3t_leaf_bytes_v1() -> usize {
    B3T_LEAF_BYTES
}

#[no_mangle]
pub extern "C" fn faber_shm_ring_create_v1() -> *mut FaberShmRing {
    catch_unwind(|| {
        Box::into_raw(Box::new(FaberShmRing {
            inner: Mutex::new(SpscRing::new()),
        }))
    })
    .unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// `ring` must be null or a pointer previously returned by `faber_shm_ring_create_v1`.
#[no_mangle]
pub unsafe extern "C" fn faber_shm_ring_destroy_v1(ring: *mut FaberShmRing) {
    if !ring.is_null() {
        let _ = catch_unwind(AssertUnwindSafe(|| {
            drop(Box::from_raw(ring));
        }));
    }
}

/// # Safety
/// `ring` must be a valid pointer returned by `faber_shm_ring_create_v1`.
#[no_mangle]
pub unsafe extern "C" fn faber_shm_ring_advance_seek_v1(
    ring: *mut FaberShmRing,
    incoming_epoch: u64,
) -> u64 {
    if ring.is_null() {
        return 0;
    }
    catch_unwind(AssertUnwindSafe(|| {
        let handle = &*ring;
        let guard = match handle.inner.lock() {
            Ok(g) => g,
            Err(_) => return 0,
        };
        guard.advance_seek(incoming_epoch)
    }))
    .unwrap_or(0)
}

/// # Safety
/// `ring` and `sha256` must be valid non-null pointers (`sha256` points to 32 bytes).
#[no_mangle]
pub unsafe extern "C" fn faber_shm_ring_publish_frame_v1(
    ring: *mut FaberShmRing,
    sha256: *const u8,
    seek_epoch: u64,
    fence_value: u64,
    payload_offset: u64,
    payload_len: u64,
    width: u32,
    height: u32,
    pixel_format: u32,
    flags: u32,
    timestamp_ns: u64,
    fence_elapsed_us: u64,
    fence_timeout_us: u64,
    frame_epoch: u64,
) -> i32 {
    if ring.is_null() || sha256.is_null() {
        return FABER_SHM_ERR_NULL;
    }
    catch_unwind(AssertUnwindSafe(|| {
        let mut digest = [0u8; 32];
        digest.copy_from_slice(slice::from_raw_parts(sha256, 32));
        let handle = &*ring;
        let mut guard = match handle.inner.lock() {
            Ok(g) => g,
            Err(_) => return FABER_SHM_ERR_INVALID,
        };
        let action = guard.with_write_slot(|_, slot| {
            slot.artifact_sha256 = digest;
            slot.seek_epoch = seek_epoch;
            slot.fence_value = fence_value;
            slot.payload_offset = payload_offset;
            slot.payload_len = payload_len;
            slot.width = width;
            slot.height = height;
            slot.pixel_format = pixel_format;
            slot.flags = flags;
            slot.timestamp_ns = timestamp_ns;
        });
        let _ = action;

        match guard.try_commit(fence_elapsed_us, fence_timeout_us, frame_epoch) {
            RingCommitAction::CommitSwapSpare => FABER_SHM_COMMIT_SWAP_SPARE,
            RingCommitAction::AbortStaleEpoch => FABER_SHM_COMMIT_ABORT_STALE_EPOCH,
            RingCommitAction::FallbackLastCommittedTimeout => FABER_SHM_COMMIT_FALLBACK_TIMEOUT,
            RingCommitAction::DenyInvalidTopology => FABER_SHM_COMMIT_INVALID_TOPOLOGY,
            RingCommitAction::DenyFutureEpoch => FABER_SHM_COMMIT_DENY_FUTURE_EPOCH,
        }
    }))
    .unwrap_or(FABER_SHM_ERR_PANIC)
}

/// Reads the latest committed `Fbm2Slot` snapshot.
/// Returns `1` if a frame with `view_epoch > 0` is present, `0` if empty, or negative error code.
///
/// # Safety
/// `ring` and `out_slot` must be valid non-null pointers.
#[no_mangle]
pub unsafe extern "C" fn faber_shm_ring_read_latest_v1(
    ring: *const FaberShmRing,
    out_slot: *mut FaberShmSlotSnapshot,
) -> i32 {
    if ring.is_null() || out_slot.is_null() {
        return FABER_SHM_ERR_NULL;
    }
    catch_unwind(AssertUnwindSafe(|| {
        let handle = &*ring;
        let mut guard = match handle.inner.lock() {
            Ok(g) => g,
            Err(_) => return FABER_SHM_ERR_INVALID,
        };
        let (_, slot) = guard.acquire_read();
        *out_slot = FaberShmSlotSnapshot::from(slot);
        if slot.view_epoch > 0 {
            1
        } else {
            0
        }
    }))
    .unwrap_or(FABER_SHM_ERR_PANIC)
}

/// # Safety
/// `root_path` must be a valid NUL-terminated UTF-8 path.
#[no_mangle]
pub unsafe extern "C" fn faber_shm_cas_open_v1(root_path: *const c_char) -> *mut FaberShmCas {
    if root_path.is_null() {
        return std::ptr::null_mut();
    }
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(path_str) = CStr::from_ptr(root_path).to_str() else {
            return std::ptr::null_mut();
        };
        let Ok(store) = CasStore::open(path_str) else {
            return std::ptr::null_mut();
        };
        Box::into_raw(Box::new(FaberShmCas { store }))
    }))
    .unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// `cas` must be null or a pointer previously returned by `faber_shm_cas_open_v1`.
#[no_mangle]
pub unsafe extern "C" fn faber_shm_cas_close_v1(cas: *mut FaberShmCas) {
    if !cas.is_null() {
        let _ = catch_unwind(AssertUnwindSafe(|| {
            drop(Box::from_raw(cas));
        }));
    }
}

/// Publishes `bytes[0..len]` into the immutable SHA-256 CAS + `.b3t` BLAKE3 Merkle sidecar.
/// Writes the canonical 32-byte SHA-256 digest to `out_sha256` and sets `*out_dedup` (`1` if deduplicated).
/// Returns `0` on success, negative error code otherwise.
///
/// # Safety
/// `cas`, `out_sha256`, and `out_dedup` must be non-null; `bytes` must be valid for `len` bytes when `len > 0`.
#[no_mangle]
pub unsafe extern "C" fn faber_shm_cas_publish_frame_v1(
    cas: *const FaberShmCas,
    bytes: *const u8,
    len: usize,
    write_b3t: bool,
    out_sha256: *mut u8,
    out_dedup: *mut u8,
) -> i32 {
    faber_shm_cas_publish_frame_ext_v1(cas, bytes, len, write_b3t, true, out_sha256, out_dedup)
}

/// Extended CAS publish allowing callers to skip `fsync` + dir sync (`durable = false`)
/// for ephemeral `.sampledPreview` frames while preserving full durability for settled frames.
///
/// # Safety
/// `cas`, `out_sha256`, and `out_dedup` must be non-null; `bytes` must be valid for `len` bytes when `len > 0`.
#[no_mangle]
pub unsafe extern "C" fn faber_shm_cas_publish_frame_ext_v1(
    cas: *const FaberShmCas,
    bytes: *const u8,
    len: usize,
    write_b3t: bool,
    durable: bool,
    out_sha256: *mut u8,
    out_dedup: *mut u8,
) -> i32 {
    if cas.is_null() || out_sha256.is_null() || out_dedup.is_null() || (len > 0 && bytes.is_null())
    {
        return FABER_SHM_ERR_NULL;
    }
    if len > isize::MAX as usize / std::mem::size_of::<u8>() {
        return FABER_SHM_ERR_BOUNDS;
    }
    catch_unwind(AssertUnwindSafe(|| {
        let data = if len == 0 {
            &[]
        } else {
            slice::from_raw_parts(bytes, len)
        };
        let res = match (&*cas).store.publish_bytes_with_durability(data, write_b3t, durable) {
            Ok(r) => r,
            Err(_) => return FABER_SHM_ERR_IO,
        };
        slice::from_raw_parts_mut(out_sha256, 32).copy_from_slice(&res.sha256);
        *out_dedup = u8::from(res.state == CasPublishState::DedupAlreadyImmutable);
        0
    }))
    .unwrap_or(FABER_SHM_ERR_PANIC)
}

/// Returns the configured CAS byte cap (`FABER_REVIEW_SHM_MAX_BYTES`, default 512 MiB).
#[no_mangle]
pub extern "C" fn faber_shm_cas_default_max_bytes_v1() -> u64 {
    configured_max_bytes()
}

/// Pins `sha256` (32 bytes) so CAS GC will not evict its blob or `.b3t` sidecar.
///
/// # Safety
/// `cas` and `sha256` must be valid non-null pointers.
#[no_mangle]
pub unsafe extern "C" fn faber_shm_cas_pin_v1(
    cas: *const FaberShmCas,
    sha256: *const u8,
) -> i32 {
    if cas.is_null() || sha256.is_null() {
        return FABER_SHM_ERR_NULL;
    }
    catch_ffi(|| {
        let mut digest = [0u8; 32];
        digest.copy_from_slice(slice::from_raw_parts(sha256, 32));
        (&*cas).store.pin(&digest);
        0
    })
}

/// Releases one pin reference on `sha256` (32 bytes).
///
/// # Safety
/// `cas` and `sha256` must be valid non-null pointers.
#[no_mangle]
pub unsafe extern "C" fn faber_shm_cas_unpin_v1(
    cas: *const FaberShmCas,
    sha256: *const u8,
) -> i32 {
    if cas.is_null() || sha256.is_null() {
        return FABER_SHM_ERR_NULL;
    }
    catch_ffi(|| {
        let mut digest = [0u8; 32];
        digest.copy_from_slice(slice::from_raw_parts(sha256, 32));
        (&*cas).store.unpin(&digest);
        0
    })
}

/// Prunes oldest unpinned `sha256/*` blobs and matching `.b3t` sidecars down to `max_bytes`.
/// Writes reclaimed bytes to `out_reclaimed_bytes` when non-null. Returns `0` on success.
///
/// # Safety
/// `cas` must be non-null; `out_reclaimed_bytes` may be null or a valid writable pointer.
#[no_mangle]
pub unsafe extern "C" fn faber_shm_cas_prune_v1(
    cas: *const FaberShmCas,
    max_bytes: u64,
    out_reclaimed_bytes: *mut u64,
) -> i32 {
    faber_shm_cas_prune_protected_v1(cas, max_bytes, std::ptr::null(), 0, out_reclaimed_bytes)
}

/// Prunes oldest unpinned blobs while protecting both internal pins and `protected_count`
/// packed 32-byte SHA-256 digests (`protected_shas[0 .. protected_count * 32]`).
///
/// # Safety
/// `cas` must be non-null; if `protected_count > 0`, `protected_shas` must be valid for
/// `protected_count * 32` bytes; `out_reclaimed_bytes` may be null or writable.
#[no_mangle]
pub unsafe extern "C" fn faber_shm_cas_prune_protected_v1(
    cas: *const FaberShmCas,
    max_bytes: u64,
    protected_shas: *const u8,
    protected_count: usize,
    out_reclaimed_bytes: *mut u64,
) -> i32 {
    if cas.is_null() || (protected_count > 0 && protected_shas.is_null()) {
        return FABER_SHM_ERR_NULL;
    }
    let Some(byte_len) = protected_count.checked_mul(32) else {
        return FABER_SHM_ERR_BOUNDS;
    };
    if byte_len > isize::MAX as usize {
        return FABER_SHM_ERR_BOUNDS;
    }
    catch_ffi(|| {
        let mut protected = Vec::with_capacity(protected_count);
        if protected_count > 0 {
            let raw = slice::from_raw_parts(protected_shas, byte_len);
            for chunk in raw.chunks_exact(32) {
                let mut d = [0u8; 32];
                d.copy_from_slice(chunk);
                protected.push(d);
            }
        }
        let stats = match (&*cas).store.prune_with_protected(max_bytes, &protected) {
            Ok(s) => s,
            Err(_) => return FABER_SHM_ERR_IO,
        };
        if !out_reclaimed_bytes.is_null() {
            *out_reclaimed_bytes = stats.reclaimed_bytes;
        }
        0
    })
}

/// Reads a bounded byte range `[offset, offset + len)` from the immutable CAS object identified by `sha256`.
/// Returns `0` on success, negative error code otherwise.
///
/// # Safety
/// `cas` and `sha256` must be non-null; `out_buf` must be valid for `len` bytes when `len > 0`.
#[no_mangle]
pub unsafe extern "C" fn faber_shm_cas_read_range_v1(
    cas: *const FaberShmCas,
    sha256: *const u8,
    offset: u64,
    len: u64,
    out_buf: *mut u8,
) -> i32 {
    if cas.is_null() || sha256.is_null() || (len > 0 && out_buf.is_null()) {
        return FABER_SHM_ERR_NULL;
    }
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(len_usize) = usize::try_from(len) else {
            return FABER_SHM_ERR_BOUNDS;
        };
        if len_usize > isize::MAX as usize / std::mem::size_of::<u8>() {
            return FABER_SHM_ERR_BOUNDS;
        }
        let mut digest = [0u8; 32];
        digest.copy_from_slice(slice::from_raw_parts(sha256, 32));
        let data = match (&*cas).store.read_range(&digest, offset, len) {
            Ok(d) => d,
            Err(_) => return FABER_SHM_ERR_BOUNDS,
        };
        if data.len() != len_usize {
            return FABER_SHM_ERR_IO;
        }
        if len_usize > 0 {
            slice::from_raw_parts_mut(out_buf, len_usize).copy_from_slice(&data);
        }
        0
    }))
    .unwrap_or(FABER_SHM_ERR_PANIC)
}

/// Verifies a single 64 KiB (or tail) chunk against the object's `.b3t` BLAKE3 Merkle tree.
/// Returns `1` if valid, `0` if tampered or out-of-range, negative error code on invalid pointers.
///
/// # Safety
/// `cas` and `sha256` must be non-null; `leaf_bytes` must be valid for `leaf_len` bytes when `leaf_len > 0`.
#[no_mangle]
pub unsafe extern "C" fn faber_shm_cas_verify_leaf_v1(
    cas: *const FaberShmCas,
    sha256: *const u8,
    leaf_index: u64,
    leaf_bytes: *const u8,
    leaf_len: usize,
) -> i32 {
    if cas.is_null() || sha256.is_null() || (leaf_len > 0 && leaf_bytes.is_null()) {
        return FABER_SHM_ERR_NULL;
    }
    if leaf_len > isize::MAX as usize / std::mem::size_of::<u8>() {
        return FABER_SHM_ERR_BOUNDS;
    }
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(idx) = usize::try_from(leaf_index) else {
            return 0;
        };
        let mut digest = [0u8; 32];
        digest.copy_from_slice(slice::from_raw_parts(sha256, 32));
        let tree: B3tMerkleTree = match (&*cas).store.load_b3t(&digest) {
            Ok(t) => t,
            Err(_) => return 0,
        };
        let data = if leaf_len == 0 {
            &[]
        } else {
            slice::from_raw_parts(leaf_bytes, leaf_len)
        };
        i32::from(tree.verify_leaf(idx, data))
    }))
    .unwrap_or(FABER_SHM_ERR_PANIC)
}

/// Encodes a 64-byte `FBC2` frame header into `out_bytes[0..64]`.
/// Returns `0` on success, negative error code otherwise.
///
/// # Safety
/// `sha256` (32 bytes) and `out_bytes` (64 bytes) must be non-null.
#[no_mangle]
pub unsafe extern "C" fn faber_shm_fbc2_encode_v1(
    sha256: *const u8,
    view_epoch: u64,
    seek_epoch: u64,
    payload_len: u64,
    flags: u16,
    out_bytes: *mut u8,
) -> i32 {
    if sha256.is_null() || out_bytes.is_null() {
        return FABER_SHM_ERR_NULL;
    }
    catch_ffi(|| {
        let mut digest = [0u8; 32];
        digest.copy_from_slice(slice::from_raw_parts(sha256, 32));
        let header = Fbc2FrameHeader::new(digest, view_epoch, seek_epoch, payload_len, flags);
        slice::from_raw_parts_mut(out_bytes, FBC2_HEADER_BYTES).copy_from_slice(&header.to_bytes());
        0
    })
}

/// Decodes a 64-byte `FBC2` frame header from `bytes[0..len]` into `*out_header`.
/// Returns `0` on success, negative error code on invalid magic/version/length.
///
/// # Safety
/// `bytes` (`len` bytes) and `out_header` must be non-null.
#[no_mangle]
pub unsafe extern "C" fn faber_shm_fbc2_decode_v1(
    bytes: *const u8,
    len: usize,
    out_header: *mut FaberShmFbc2Header,
) -> i32 {
    if bytes.is_null() || out_header.is_null() {
        return FABER_SHM_ERR_NULL;
    }
    if len > isize::MAX as usize / std::mem::size_of::<u8>() {
        return FABER_SHM_ERR_BOUNDS;
    }
    catch_ffi(|| {
        let raw = if len == 0 {
            &[]
        } else {
            slice::from_raw_parts(bytes, len)
        };
        let Ok(header) = Fbc2FrameHeader::from_bytes(raw) else {
            return FABER_SHM_ERR_INVALID;
        };
        *out_header = FaberShmFbc2Header {
            magic: header.magic,
            version: header.version,
            flags: header.flags,
            view_epoch: header.view_epoch,
            seek_epoch: header.seek_epoch,
            payload_len: header.payload_len,
            artifact_sha256: header.artifact_sha256,
        };
        0
    })
}

/// Evaluates `Fbc2FrameHeader::accept_for`.
/// Returns `0` (reject zero SHA), `1` (reject stale revision), `2` (reject stale epoch), `3` (accept).
///
/// # Safety
/// `header` and `expected_sha256` (32 bytes) must be non-null.
#[no_mangle]
pub unsafe extern "C" fn faber_shm_fbc2_validate_v1(
    header: *const FaberShmFbc2Header,
    expected_sha256: *const u8,
    live_view_epoch: u64,
) -> i32 {
    if header.is_null() || expected_sha256.is_null() {
        return FABER_SHM_ERR_NULL;
    }
    catch_ffi(|| {
        let h = &*header;
        let mut expected = [0u8; 32];
        expected.copy_from_slice(slice::from_raw_parts(expected_sha256, 32));
        let rust_h = Fbc2FrameHeader {
            magic: h.magic,
            version: h.version,
            flags: h.flags,
            view_epoch: h.view_epoch,
            seek_epoch: h.seek_epoch,
            payload_len: h.payload_len,
            artifact_sha256: h.artifact_sha256,
        };
        match rust_h.accept_for(&expected, live_view_epoch) {
            FrameAcceptStatus::RejectZeroSha => 0,
            FrameAcceptStatus::RejectStaleRevision => 1,
            FrameAcceptStatus::RejectStaleEpoch => 2,
            FrameAcceptStatus::AcceptFrame => 3,
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CString;
    use std::sync::atomic::{AtomicUsize, Ordering};

    #[test]
    fn catch_ffi_converts_panic_to_error_code() {
        assert_eq!(catch_ffi(|| 0), 0);
        assert_eq!(catch_ffi(|| panic!("simulated panic")), FABER_SHM_ERR_PANIC);
    }

    #[test]
    fn cas_ffi_rejects_oversized_lengths_before_slicing() {
        static NEXT: AtomicUsize = AtomicUsize::new(0);
        let dir = std::env::temp_dir().join(format!(
            "faber-shm-ffi-bounds-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = std::fs::remove_dir_all(&dir);
        let path = CString::new(dir.to_str().unwrap()).unwrap();
        let cas = unsafe { faber_shm_cas_open_v1(path.as_ptr()) };
        assert!(!cas.is_null());

        let sha = [0x11u8; 32];
        let byte = [0u8; 1];
        let mut out_sha = [0u8; 32];
        let mut out_dedup = 0u8;
        let mut out_buf = [0u8; 1];
        let over = isize::MAX as usize + 1;

        unsafe {
            assert_eq!(
                faber_shm_cas_publish_frame_v1(
                    cas,
                    byte.as_ptr(),
                    over,
                    false,
                    out_sha.as_mut_ptr(),
                    &mut out_dedup,
                ),
                FABER_SHM_ERR_BOUNDS
            );
            assert_eq!(
                faber_shm_cas_read_range_v1(
                    cas,
                    sha.as_ptr(),
                    0,
                    over as u64,
                    out_buf.as_mut_ptr(),
                ),
                FABER_SHM_ERR_BOUNDS
            );
            assert_eq!(
                faber_shm_cas_verify_leaf_v1(cas, sha.as_ptr(), 0, byte.as_ptr(), over),
                FABER_SHM_ERR_BOUNDS
            );
            faber_shm_cas_close_v1(cas);
        }
        let _ = std::fs::remove_dir_all(&dir);
    }
}
