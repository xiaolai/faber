//! Canonical SHA-256 CAS (`faberd` Decision #265) + 64 KiB-leaf `.b3t` BLAKE3 Merkle sidecar.
//!
//! Internal `.b3t` Merkle indexes accelerate partial-range verification without ever forking
//! canonical SHA-256 identity or derived-cache keys.

use faber_review_core::universal::{cas_publish_state, CasPublishState, DerivedCacheKey};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::fs::{self, File, OpenOptions};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

pub const B3T_LEAF_BYTES: usize = 65_536;
pub const B3T_MAGIC: [u8; 4] = *b"B3T1";
pub const DEFAULT_MAX_BYTES: u64 = 512 * 1024 * 1024;
pub const MAX_BYTES_ENV: &str = "FABER_REVIEW_SHM_MAX_BYTES";
/// Grace period before orphan `.b3t` sidecars without a canonical blob are eligible for GC,
/// preventing races with concurrent publishes.
pub const ORPHAN_B3T_GRACE: Duration = Duration::from_secs(60);

/// Returns the configured `review-shm` CAS byte cap (`FABER_REVIEW_SHM_MAX_BYTES`),
/// defaulting to 512 MiB when unset or invalid.
pub fn configured_max_bytes() -> u64 {
    std::env::var(MAX_BYTES_ENV)
        .ok()
        .and_then(|raw| raw.trim().parse::<u64>().ok())
        .unwrap_or(DEFAULT_MAX_BYTES)
}

static TMP_COUNTER: AtomicU64 = AtomicU64::new(0);

#[derive(Debug)]
pub enum CasError {
    Io(std::io::Error),
    DigestMismatch,
    IdentityCollision,
    PendingFsync,
    Unstaged,
    NotFound,
    OutOfBounds,
    CorruptB3t,
}

impl From<std::io::Error> for CasError {
    fn from(value: std::io::Error) -> Self {
        Self::Io(value)
    }
}

/// 64 KiB-leaf BLAKE3 Merkle sidecar (`.b3t`).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct B3tMerkleTree {
    pub leaf_size: u32,
    pub total_bytes: u64,
    pub root: [u8; 32],
    pub leaves: Vec<[u8; 32]>,
}

impl B3tMerkleTree {
    pub fn build(bytes: &[u8]) -> Self {
        let mut leaves = Vec::new();
        if bytes.is_empty() {
            leaves.push(*blake3::hash(&[]).as_bytes());
        } else {
            for chunk in bytes.chunks(B3T_LEAF_BYTES) {
                leaves.push(*blake3::hash(chunk).as_bytes());
            }
        }
        let root = merkle_root(&leaves);
        Self {
            leaf_size: B3T_LEAF_BYTES as u32,
            total_bytes: bytes.len() as u64,
            root,
            leaves,
        }
    }

    pub fn verify_leaf(&self, leaf_index: usize, chunk: &[u8]) -> bool {
        let Some(expected) = self.leaves.get(leaf_index) else {
            return false;
        };
        let actual = blake3::hash(chunk);
        actual.as_bytes() == expected
    }

    pub fn to_bytes(&self) -> Vec<u8> {
        let mut out = Vec::with_capacity(52 + self.leaves.len() * 32);
        out.extend_from_slice(&B3T_MAGIC);
        out.extend_from_slice(&self.leaf_size.to_le_bytes());
        out.extend_from_slice(&self.total_bytes.to_le_bytes());
        out.extend_from_slice(&(self.leaves.len() as u32).to_le_bytes());
        out.extend_from_slice(&self.root);
        for leaf in &self.leaves {
            out.extend_from_slice(leaf);
        }
        out
    }

    pub fn from_bytes(bytes: &[u8]) -> Result<Self, CasError> {
        if bytes.len() < 52 || &bytes[0..4] != &B3T_MAGIC {
            return Err(CasError::CorruptB3t);
        }
        let leaf_size = u32::from_le_bytes(bytes[4..8].try_into().unwrap());
        let total_bytes = u64::from_le_bytes(bytes[8..16].try_into().unwrap());
        let leaf_count = u32::from_le_bytes(bytes[16..20].try_into().unwrap()) as usize;
        if leaf_size == 0 || leaf_count == 0 {
            return Err(CasError::CorruptB3t);
        }
        let expected_leaves = if total_bytes == 0 {
            1u64
        } else {
            total_bytes.div_ceil(leaf_size as u64)
        };
        if leaf_count as u64 != expected_leaves {
            return Err(CasError::CorruptB3t);
        }
        let expected_len = 52usize
            .checked_add(leaf_count.checked_mul(32).ok_or(CasError::CorruptB3t)?)
            .ok_or(CasError::CorruptB3t)?;
        if bytes.len() != expected_len {
            return Err(CasError::CorruptB3t);
        }
        let mut root = [0u8; 32];
        root.copy_from_slice(&bytes[20..52]);
        let mut leaves = Vec::with_capacity(leaf_count);
        for i in 0..leaf_count {
            let start = 52 + i * 32;
            let mut leaf = [0u8; 32];
            leaf.copy_from_slice(&bytes[start..start + 32]);
            leaves.push(leaf);
        }
        if merkle_root(&leaves) != root {
            return Err(CasError::CorruptB3t);
        }
        Ok(Self {
            leaf_size,
            total_bytes,
            root,
            leaves,
        })
    }
}

fn merkle_root(leaves: &[[u8; 32]]) -> [u8; 32] {
    let mut level = leaves.to_vec();
    if level.is_empty() {
        return *blake3::hash(&[]).as_bytes();
    }
    while level.len() > 1 {
        let mut next = Vec::with_capacity(level.len().div_ceil(2));
        for pair in level.chunks(2) {
            let mut hasher = blake3::Hasher::new();
            hasher.update(&pair[0]);
            if pair.len() == 2 {
                hasher.update(&pair[1]);
            } else {
                hasher.update(&pair[0]);
            }
            next.push(*hasher.finalize().as_bytes());
        }
        level = next;
    }
    level[0]
}

pub fn sha256_bytes(bytes: &[u8]) -> [u8; 32] {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    hasher.finalize().into()
}

fn remove_readonly_file(path: &Path) -> std::io::Result<()> {
    match fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(err) if err.kind() == std::io::ErrorKind::PermissionDenied => {
            if let Ok(meta) = fs::metadata(path) {
                let mut perms = meta.permissions();
                perms.set_readonly(false);
                let _ = fs::set_permissions(path, perms);
            }
            fs::remove_file(path)
        }
        Err(err) => Err(err),
    }
}

fn sync_file_and_parent(path: &Path) -> Result<(), CasError> {
    let file = File::open(path)?;
    file.sync_all()?;
    if let Some(parent) = path.parent() {
        let dir = File::open(parent)?;
        dir.sync_all()?;
    }
    Ok(())
}

#[cfg(unix)]
fn touch_file_now(path: &Path) {
    use std::ffi::CString;
    use std::os::unix::ffi::OsStrExt;
    if let Ok(c_path) = CString::new(path.as_os_str().as_bytes()) {
        // Null timespec pointer sets both atime and mtime to current time for owner,
        // even when the CAS object is sealed read-only (0o444).
        unsafe {
            let _ = libc::utimensat(libc::AT_FDCWD, c_path.as_ptr(), std::ptr::null(), 0);
        }
    }
}

#[cfg(not(unix))]
fn touch_file_now(path: &Path) {
    if let Ok(f) = File::open(path) {
        let _ = f.set_modified(SystemTime::now());
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PublishResult {
    pub sha256: [u8; 32],
    pub state: CasPublishState,
    pub object_path: PathBuf,
    pub b3t_path: Option<PathBuf>,
    pub total_bytes: u64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PruneStats {
    pub removed_blobs: usize,
    pub removed_b3t: usize,
    pub reclaimed_bytes: u64,
    pub remaining_bytes: u64,
}

/// Content-addressed store with atomic staging, optional `fsync`, quarantine, `.b3t` sidecars,
/// and size-bounded LRU pruning.
#[derive(Clone, Debug)]
pub struct CasStore {
    root: PathBuf,
    pins: Arc<Mutex<HashMap<[u8; 32], usize>>>,
}

impl CasStore {
    pub fn open(root: impl Into<PathBuf>) -> Result<Self, CasError> {
        let root = root.into();
        for sub in ["sha256", "b3t", "staging", "quarantine"] {
            fs::create_dir_all(root.join(sub))?;
        }
        Ok(Self {
            root,
            pins: Arc::new(Mutex::new(HashMap::new())),
        })
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    /// Pins a digest so `prune()` will never evict its blob or matching `.b3t` sidecar.
    pub fn pin(&self, sha256: &[u8; 32]) {
        if let Ok(mut guard) = self.pins.lock() {
            *guard.entry(*sha256).or_insert(0) += 1;
        }
    }

    /// Decrements the pin count for `sha256`.
    pub fn unpin(&self, sha256: &[u8; 32]) {
        if let Ok(mut guard) = self.pins.lock() {
            if let Some(count) = guard.get_mut(sha256) {
                if *count <= 1 {
                    guard.remove(sha256);
                } else {
                    *count -= 1;
                }
            }
        }
    }

    pub fn object_path(&self, sha256: &[u8; 32]) -> PathBuf {
        let hex_id = hex::encode(sha256);
        self.object_path_for_hex(&hex_id)
    }

    fn object_path_for_hex(&self, hex_id: &str) -> PathBuf {
        self.root.join("sha256").join(&hex_id[..2]).join(hex_id)
    }

    fn quarantine_corrupt_target(
        &self,
        target: &Path,
        hex_id: &str,
        nanos: u128,
        seq: u64,
    ) -> Result<(), CasError> {
        let q = self
            .root
            .join("quarantine")
            .join(format!("{hex_id}-corrupt-{}-{nanos}-{seq}", std::process::id()));
        if fs::rename(target, &q).is_err() {
            let _ = remove_readonly_file(target);
        }
        Ok(())
    }

    fn verify_and_promote_existing(
        &self,
        target: &Path,
        expected_sha: &[u8; 32],
        bytes: &[u8],
        write_b3t: bool,
        durable: bool,
        seq: u64,
        nanos: u128,
    ) -> Result<Option<PublishResult>, CasError> {
        let existing = match fs::read(target) {
            Ok(data) => data,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(CasError::Io(e)),
        };
        if sha256_bytes(&existing) != *expected_sha {
            let hex_id = hex::encode(expected_sha);
            self.quarantine_corrupt_target(target, &hex_id, nanos, seq)?;
            return Ok(None);
        }
        // Valid dedup hit: refresh LRU recency and promote durability (`fsync` blob + parent dir)
        // when promoted from ephemeral preview storage.
        touch_file_now(target);
        if durable {
            sync_file_and_parent(target)?;
        }
        let b3t_path = if write_b3t {
            let bp = self.b3t_path(expected_sha);
            if bp.exists() {
                if durable {
                    sync_file_and_parent(&bp)?;
                }
                Some(bp)
            } else {
                Some(self.write_b3t_sidecar(expected_sha, bytes, seq, nanos)?)
            }
        } else {
            None
        };
        Ok(Some(PublishResult {
            sha256: *expected_sha,
            state: CasPublishState::DedupAlreadyImmutable,
            object_path: target.to_path_buf(),
            b3t_path,
            total_bytes: bytes.len() as u64,
        }))
    }

    pub fn b3t_path(&self, sha256: &[u8; 32]) -> PathBuf {
        let hex_id = hex::encode(sha256);
        self.root
            .join("b3t")
            .join(&hex_id[..2])
            .join(format!("{hex_id}.b3t"))
    }

    fn write_b3t_sidecar(
        &self,
        sha256: &[u8; 32],
        bytes: &[u8],
        seq: u64,
        nanos: u128,
    ) -> Result<PathBuf, CasError> {
        let bp = self.b3t_path(sha256);
        if let Some(parent) = bp.parent() {
            fs::create_dir_all(parent)?;
        }
        let tree = B3tMerkleTree::build(bytes);
        let encoded = tree.to_bytes();
        let tmp_b3t = self
            .root
            .join("staging")
            .join(format!("{}-{}-{seq}.b3t.tmp", std::process::id(), nanos));
        let mut bf = File::create(&tmp_b3t)?;
        bf.write_all(&encoded)?;
        bf.sync_all()?;
        drop(bf);
        let mut bperms = fs::metadata(&tmp_b3t)?.permissions();
        bperms.set_readonly(true);
        fs::set_permissions(&tmp_b3t, bperms)?;
        fs::rename(&tmp_b3t, &bp)?;
        if let Some(parent) = bp.parent() {
            if let Ok(dir) = File::open(parent) {
                let _ = dir.sync_all();
            }
        }
        Ok(bp)
    }

    /// Durable publish preserving existing behavior (`durable = true`).
    pub fn publish_bytes(&self, bytes: &[u8], write_b3t: bool) -> Result<PublishResult, CasError> {
        self.publish_bytes_with_durability(bytes, write_b3t, true)
    }

    /// Ephemeral preview publish skipping `file.sync_all()`, parent dir `fsync`, and `.b3t`.
    pub fn publish_bytes_ephemeral(&self, bytes: &[u8]) -> Result<PublishResult, CasError> {
        self.publish_bytes_with_durability(bytes, false, false)
    }

    /// Stage -> optional `sync_all` (`fsync`) -> publish via Zone-1 `cas_publish_state`.
    /// Checks `target.exists()` and computes SHA-256 in memory before staging to eliminate
    /// redundant temp files and full-file disk re-reads on every publish.
    pub fn publish_bytes_with_durability(
        &self,
        bytes: &[u8],
        write_b3t: bool,
        durable: bool,
    ) -> Result<PublishResult, CasError> {
        let expected_sha = sha256_bytes(bytes);
        let target = self.object_path(&expected_sha);
        let seq = TMP_COUNTER.fetch_add(1, Ordering::Relaxed);
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0);

        // Fast dedup path guarded by the store lock so concurrent `prune` cannot delete
        // the blob or a reused `.b3t` sidecar between verification and return.
        if target.exists() {
            let _guard = self.pins.lock().unwrap_or_else(|p| p.into_inner());
            if let Some(promoted) = self.verify_and_promote_existing(
                &target,
                &expected_sha,
                bytes,
                write_b3t,
                durable,
                seq,
                nanos,
            )? {
                return Ok(promoted);
            }
        }

        if let Some(parent) = target.parent() {
            fs::create_dir_all(parent)?;
        }

        let stage_path = self
            .root
            .join("staging")
            .join(format!("{}-{}-{seq}.tmp", std::process::id(), nanos));

        let mut file = OpenOptions::new()
            .create_new(true)
            .write(true)
            .open(&stage_path)?;
        if let Err(err) = file.write_all(bytes) {
            drop(file);
            let _ = fs::remove_file(&stage_path);
            return Err(CasError::Io(err));
        }
        let fsync_ok = if durable {
            file.sync_all().is_ok()
        } else {
            true
        };
        drop(file);

        // Digest was computed in memory over the exact buffer passed to `write_all`.
        let digest_matches = true;
        let b3t_flag = u64::from(write_b3t);
        let decision = cas_publish_state(1, u64::from(fsync_ok), u64::from(digest_matches), 0, 0, b3t_flag);
        match decision {
            0 => {
                let _ = fs::remove_file(&stage_path);
                return Err(CasError::Unstaged);
            }
            1 => {
                let _ = fs::remove_file(&stage_path);
                return Err(CasError::PendingFsync);
            }
            2 => {
                let q = self
                    .root
                    .join("quarantine")
                    .join(stage_path.file_name().unwrap());
                let _ = fs::rename(&stage_path, q);
                return Err(CasError::DigestMismatch);
            }
            4 => {
                let q = self
                    .root
                    .join("quarantine")
                    .join(stage_path.file_name().unwrap());
                let _ = fs::rename(&stage_path, q);
                return Err(CasError::IdentityCollision);
            }
            _ => {}
        }

        // Stage optional `.b3t` outside the store lock, then acquire the lock strictly for
        // the commit / collision-verify / rename critical section.
        let staged_b3t: Option<(PathBuf, PathBuf)> = if write_b3t {
            let bp = self.b3t_path(&expected_sha);
            if let Some(parent) = bp.parent() {
                fs::create_dir_all(parent)?;
            }
            let tree = B3tMerkleTree::build(bytes);
            let encoded = tree.to_bytes();
            let tmp_b3t = self
                .root
                .join("staging")
                .join(format!("{}-{}-{seq}.b3t.tmp", std::process::id(), nanos));
            let mut bf = File::create(&tmp_b3t)?;
            bf.write_all(&encoded)?;
            bf.sync_all()?;
            drop(bf);
            let mut bperms = fs::metadata(&tmp_b3t)?.permissions();
            bperms.set_readonly(true);
            fs::set_permissions(&tmp_b3t, bperms)?;
            Some((tmp_b3t, bp))
        } else {
            None
        };

        let commit_b3t = |staged: Option<(PathBuf, PathBuf)>| -> Result<Option<PathBuf>, CasError> {
            match staged {
                Some((tmp_b3t, bp)) => {
                    if bp.exists() {
                        let _ = fs::remove_file(&tmp_b3t);
                        if durable {
                            sync_file_and_parent(&bp)?;
                        }
                        Ok(Some(bp))
                    } else {
                        if let Err(err) = fs::rename(&tmp_b3t, &bp) {
                            let _ = fs::remove_file(&tmp_b3t);
                            return Err(CasError::Io(err));
                        }
                        if durable {
                            if let Some(parent) = bp.parent() {
                                let dir = File::open(parent)?;
                                dir.sync_all()?;
                            }
                        }
                        Ok(Some(bp))
                    }
                }
                None => Ok(None),
            }
        };

        let state = {
            let _guard = self.pins.lock().unwrap_or_else(|p| p.into_inner());
            if target.exists() {
                let existing = match fs::read(&target) {
                    Ok(data) => Some(data),
                    Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
                    Err(e) => {
                        let _ = fs::remove_file(&stage_path);
                        if let Some((tmp_b3t, _)) = &staged_b3t {
                            let _ = fs::remove_file(tmp_b3t);
                        }
                        return Err(CasError::Io(e));
                    }
                };
                if let Some(existing_bytes) = existing {
                    if sha256_bytes(&existing_bytes) == expected_sha {
                        let _ = fs::remove_file(&stage_path);
                        touch_file_now(&target);
                        if durable {
                            if let Err(err) = sync_file_and_parent(&target) {
                                if let Some((tmp_b3t, _)) = &staged_b3t {
                                    let _ = fs::remove_file(tmp_b3t);
                                }
                                return Err(err);
                            }
                        }
                        let b3t_path = commit_b3t(staged_b3t)?;
                        return Ok(PublishResult {
                            sha256: expected_sha,
                            state: CasPublishState::DedupAlreadyImmutable,
                            object_path: target,
                            b3t_path,
                            total_bytes: bytes.len() as u64,
                        });
                    }
                    let hex_id = hex::encode(expected_sha);
                    self.quarantine_corrupt_target(&target, &hex_id, nanos, seq)?;
                }
            }

            // Seal staged file read-only before publishing so `SealedSlab::open_immutable`
            // verifies immutability and accidental in-process writes cannot truncate mapped slabs.
            let mut perms = fs::metadata(&stage_path)?.permissions();
            perms.set_readonly(true);
            fs::set_permissions(&stage_path, perms)?;

            // Hardlink publish preserves immutability; verify SHA-256 on collision and
            // quarantine/replace corrupted bytes atomically.
            let pub_state = match fs::hard_link(&stage_path, &target) {
                Ok(()) => {
                    let _ = fs::remove_file(&stage_path);
                    CasPublishState::PublishImmutable
                }
                Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {
                    let existing = fs::read(&target)?;
                    if sha256_bytes(&existing) == expected_sha {
                        let _ = fs::remove_file(&stage_path);
                        touch_file_now(&target);
                        if durable {
                            sync_file_and_parent(&target)?;
                        }
                        CasPublishState::DedupAlreadyImmutable
                    } else {
                        let hex_id = hex::encode(expected_sha);
                        self.quarantine_corrupt_target(&target, &hex_id, nanos, seq)?;
                        if let Err(re) = fs::rename(&stage_path, &target) {
                            let _ = fs::remove_file(&stage_path);
                            if let Some((tmp_b3t, _)) = &staged_b3t {
                                let _ = fs::remove_file(tmp_b3t);
                            }
                            return Err(CasError::Io(re));
                        }
                        CasPublishState::PublishImmutable
                    }
                }
                Err(e) if e.kind() == std::io::ErrorKind::Unsupported => {
                    if target.exists() {
                        let existing = fs::read(&target)?;
                        if sha256_bytes(&existing) == expected_sha {
                            let _ = fs::remove_file(&stage_path);
                            touch_file_now(&target);
                            if durable {
                                sync_file_and_parent(&target)?;
                            }
                            CasPublishState::DedupAlreadyImmutable
                        } else {
                            let hex_id = hex::encode(expected_sha);
                            self.quarantine_corrupt_target(&target, &hex_id, nanos, seq)?;
                            if let Err(re) = fs::rename(&stage_path, &target) {
                                let _ = fs::remove_file(&stage_path);
                                if let Some((tmp_b3t, _)) = &staged_b3t {
                                    let _ = fs::remove_file(tmp_b3t);
                                }
                                return Err(CasError::Io(re));
                            }
                            CasPublishState::PublishImmutable
                        }
                    } else {
                        if let Err(re) = fs::rename(&stage_path, &target) {
                            let _ = fs::remove_file(&stage_path);
                            if let Some((tmp_b3t, _)) = &staged_b3t {
                                let _ = fs::remove_file(tmp_b3t);
                            }
                            return Err(CasError::Io(re));
                        }
                        CasPublishState::PublishImmutable
                    }
                }
                Err(e) => {
                    let _ = fs::remove_file(&stage_path);
                    if let Some((tmp_b3t, _)) = &staged_b3t {
                        let _ = fs::remove_file(tmp_b3t);
                    }
                    return Err(CasError::Io(e));
                }
            };
            if durable {
                if let Some(parent) = target.parent() {
                    let dir = File::open(parent)?;
                    dir.sync_all()?;
                }
            }
            let b3t_path = commit_b3t(staged_b3t)?;
            return Ok(PublishResult {
                sha256: expected_sha,
                state: pub_state,
                object_path: target,
                b3t_path,
                total_bytes: bytes.len() as u64,
            });
        };
        #[allow(unreachable_code)]
        {
            let _ = state;
            unreachable!()
        }
    }

    /// Prunes oldest unpinned `sha256/*` blobs (plus matching `b3t/*.b3t` sidecars and aged
    /// orphan `.b3t` files) until total on-disk CAS bytes are at or below `max_bytes`.
    pub fn prune(&self, max_bytes: u64) -> Result<PruneStats, CasError> {
        self.prune_with_protected(max_bytes, &[])
    }

    /// Prunes oldest unpinned blobs while protecting both internal `pin()` entries and
    /// caller-supplied active stream digests (`protected`).
    pub fn prune_with_protected(
        &self,
        max_bytes: u64,
        protected: &[[u8; 32]],
    ) -> Result<PruneStats, CasError> {
        let mut pinned_hex: HashSet<String> = self
            .pins
            .lock()
            .map(|guard| guard.keys().map(hex::encode).collect())
            .unwrap_or_default();
        for digest in protected {
            pinned_hex.insert(hex::encode(digest));
        }

        struct BlobEntry {
            hex_id: String,
            blob_path: PathBuf,
            b3t_path: Option<PathBuf>,
            blob_bytes: u64,
            b3t_bytes: u64,
            lru_time: SystemTime,
            pinned: bool,
        }

        let mut blobs: Vec<BlobEntry> = Vec::new();
        let mut live_hexes: HashSet<String> = HashSet::new();
        let sha_root = self.root.join("sha256");
        if sha_root.is_dir() {
            for shard in fs::read_dir(&sha_root)?.flatten() {
                if !shard.file_type().is_ok_and(|t| t.is_dir()) {
                    continue;
                }
                for entry in fs::read_dir(shard.path())?.flatten() {
                    let Ok(ft) = entry.file_type() else {
                        continue;
                    };
                    if !ft.is_file() {
                        continue;
                    }
                    let Ok(meta) = entry.metadata() else {
                        continue;
                    };
                    let hex_id = entry.file_name().to_string_lossy().into_owned();
                    let modified = meta.modified().unwrap_or(UNIX_EPOCH);
                    let accessed = meta.accessed().unwrap_or(modified);
                    let lru_time = if accessed > modified { accessed } else { modified };
                    let b3t_candidate = if hex_id.len() >= 2 {
                        self.root
                            .join("b3t")
                            .join(&hex_id[..2])
                            .join(format!("{hex_id}.b3t"))
                    } else {
                        continue;
                    };
                    let (b3t_path, b3t_bytes) = match fs::metadata(&b3t_candidate) {
                        Ok(bm) if bm.is_file() => (Some(b3t_candidate), bm.len()),
                        _ => (None, 0),
                    };
                    let pinned = pinned_hex.contains(&hex_id);
                    live_hexes.insert(hex_id.clone());
                    blobs.push(BlobEntry {
                        hex_id,
                        blob_path: entry.path(),
                        b3t_path,
                        blob_bytes: meta.len(),
                        b3t_bytes,
                        lru_time,
                        pinned,
                    });
                }
            }
        }

        let mut removed_blobs = 0usize;
        let mut removed_b3t = 0usize;
        let mut reclaimed_bytes = 0u64;

        // Clean up aged orphan `.b3t` sidecars whose canonical blob is still absent on disk
        // after a grace window, holding the store lock across the final pin/existence re-check
        // and unlink so concurrent publishes can never lose a reused sidecar.
        let protected_set: HashSet<String> = protected.iter().map(hex::encode).collect();
        let now = SystemTime::now();
        let b3t_root = self.root.join("b3t");
        if b3t_root.is_dir() {
            for shard in fs::read_dir(&b3t_root)?.flatten() {
                if !shard.file_type().is_ok_and(|t| t.is_dir()) {
                    continue;
                }
                for entry in fs::read_dir(shard.path())?.flatten() {
                    let Ok(ft) = entry.file_type() else {
                        continue;
                    };
                    if !ft.is_file() {
                        continue;
                    }
                    let fname = entry.file_name().to_string_lossy().into_owned();
                    let Some(hex_id) = fname.strip_suffix(".b3t") else {
                        continue;
                    };
                    if hex_id.len() < 2 || live_hexes.contains(hex_id) || pinned_hex.contains(hex_id) {
                        continue;
                    }
                    let Ok(meta) = entry.metadata() else {
                        continue;
                    };
                    let modified = meta.modified().unwrap_or(now);
                    let age = now.duration_since(modified).unwrap_or(Duration::ZERO);
                    if age < ORPHAN_B3T_GRACE {
                        continue;
                    }
                    let size = meta.len();
                    let Ok(digest_vec) = hex::decode(hex_id) else {
                        continue;
                    };
                    let Ok(digest_arr): Result<[u8; 32], _> = digest_vec.try_into() else {
                        continue;
                    };
                    let removed = {
                        let pins_guard = self.pins.lock().unwrap_or_else(|p| p.into_inner());
                        if pins_guard.contains_key(&digest_arr)
                            || protected_set.contains(hex_id)
                            || self.object_path_for_hex(hex_id).exists()
                        {
                            false
                        } else {
                            remove_readonly_file(&entry.path()).is_ok()
                        }
                    };
                    if removed {
                        removed_b3t += 1;
                        reclaimed_bytes = reclaimed_bytes.saturating_add(size);
                    }
                }
            }
        }

        let mut total_bytes: u64 = blobs
            .iter()
            .fold(0u64, |acc, b| acc.saturating_add(b.blob_bytes).saturating_add(b.b3t_bytes));

        if total_bytes > max_bytes {
            // Evict oldest unpinned entries first; deterministic tie-break on hex digest.
            blobs.sort_by(|a, b| a.lru_time.cmp(&b.lru_time).then_with(|| a.hex_id.cmp(&b.hex_id)));
            for entry in &blobs {
                if total_bytes <= max_bytes {
                    break;
                }
                if entry.pinned {
                    continue;
                }
                let Ok(digest_vec) = hex::decode(&entry.hex_id) else {
                    continue;
                };
                let Ok(digest_arr): Result<[u8; 32], _> = digest_vec.try_into() else {
                    continue;
                };
                let (blob_removed, b3t_removed) = {
                    let pins_guard = self.pins.lock().unwrap_or_else(|p| p.into_inner());
                    if pins_guard.contains_key(&digest_arr) || protected_set.contains(&entry.hex_id) {
                        (false, false)
                    } else {
                        let b_ok = remove_readonly_file(&entry.blob_path).is_ok();
                        let s_ok = entry
                            .b3t_path
                            .as_ref()
                            .is_some_and(|bp| remove_readonly_file(bp).is_ok());
                        (b_ok, s_ok)
                    }
                };
                if blob_removed {
                    removed_blobs += 1;
                    reclaimed_bytes = reclaimed_bytes.saturating_add(entry.blob_bytes);
                    total_bytes = total_bytes.saturating_sub(entry.blob_bytes);
                }
                if b3t_removed {
                    removed_b3t += 1;
                    reclaimed_bytes = reclaimed_bytes.saturating_add(entry.b3t_bytes);
                    total_bytes = total_bytes.saturating_sub(entry.b3t_bytes);
                }
            }
        }

        Ok(PruneStats {
            removed_blobs,
            removed_b3t,
            reclaimed_bytes,
            remaining_bytes: total_bytes,
        })
    }

    /// Prunes against `FABER_REVIEW_SHM_MAX_BYTES` (default `512 MiB`).
    pub fn prune_configured(&self) -> Result<PruneStats, CasError> {
        self.prune(configured_max_bytes())
    }

    pub fn load_b3t(&self, sha256: &[u8; 32]) -> Result<B3tMerkleTree, CasError> {
        let bp = self.b3t_path(sha256);
        if !bp.exists() {
            return Err(CasError::NotFound);
        }
        B3tMerkleTree::from_bytes(&fs::read(bp)?)
    }

    /// Bounded read using Zone-1 `slab_bounds_safe` guard (no overflow wrap).
    pub fn read_range(
        &self,
        sha256: &[u8; 32],
        offset: u64,
        length: u64,
    ) -> Result<Vec<u8>, CasError> {
        let path = self.object_path(sha256);
        if !path.exists() {
            return Err(CasError::NotFound);
        }
        let mut file = File::open(path)?;
        let size = file.metadata()?.len();
        if faber_review_core::universal::slab_bounds_safe(1, 1, size, offset, length) != 3 {
            return Err(CasError::OutOfBounds);
        }
        file.seek(SeekFrom::Start(offset))?;
        let mut buf = vec![0u8; length as usize];
        file.read_exact(&mut buf)?;
        Ok(buf)
    }
}

/// Strict derived-cache index binding `(source_sha256, transformer_version, params_hash)`.
#[derive(Clone, Debug, Default)]
pub struct DerivedCacheIndex {
    entries: HashMap<DerivedCacheKey, [u8; 32]>,
}

impl DerivedCacheIndex {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn insert(&mut self, key: DerivedCacheKey, derived_sha256: [u8; 32]) -> bool {
        if key.transformer_version == 0
            || !key.source_sha256.iter().any(|&b| b != 0)
            || !key.params_hash.iter().any(|&b| b != 0)
        {
            return false;
        }
        self.entries.insert(key, derived_sha256);
        true
    }

    pub fn lookup(&self, key: &DerivedCacheKey, b3t_differs: bool) -> Option<[u8; 32]> {
        let (cached_key, val) = self.entries.get_key_value(key)?;
        if key.matches(cached_key, b3t_differs) {
            Some(*val)
        } else {
            None
        }
    }
}
