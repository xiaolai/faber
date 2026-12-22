//! Canonical SHA-256 CAS (`faberd` Decision #265) + 64 KiB-leaf `.b3t` BLAKE3 Merkle sidecar.
//!
//! Internal `.b3t` Merkle indexes accelerate partial-range verification without ever forking
//! canonical SHA-256 identity or derived-cache keys.

use faber_review_core::universal::{cas_publish_state, CasPublishState, DerivedCacheKey};
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::fs::{self, File, OpenOptions};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

pub const B3T_LEAF_BYTES: usize = 65_536;
pub const B3T_MAGIC: [u8; 4] = *b"B3T1";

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

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PublishResult {
    pub sha256: [u8; 32],
    pub state: CasPublishState,
    pub object_path: PathBuf,
    pub b3t_path: Option<PathBuf>,
    pub total_bytes: u64,
}

/// Content-addressed store with atomic staging, `fsync`, quarantine, and `.b3t` sidecars.
#[derive(Clone, Debug)]
pub struct CasStore {
    root: PathBuf,
}

impl CasStore {
    pub fn open(root: impl Into<PathBuf>) -> Result<Self, CasError> {
        let root = root.into();
        for sub in ["sha256", "b3t", "staging", "quarantine"] {
            fs::create_dir_all(root.join(sub))?;
        }
        Ok(Self { root })
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    pub fn object_path(&self, sha256: &[u8; 32]) -> PathBuf {
        let hex_id = hex::encode(sha256);
        self.root.join("sha256").join(&hex_id[..2]).join(hex_id)
    }

    pub fn b3t_path(&self, sha256: &[u8; 32]) -> PathBuf {
        let hex_id = hex::encode(sha256);
        self.root
            .join("b3t")
            .join(&hex_id[..2])
            .join(format!("{hex_id}.b3t"))
    }

    /// Stage -> `sync_all` (`fsync`) -> verify digest -> publish via Zone-1 `cas_publish_state`.
    pub fn publish_bytes(&self, bytes: &[u8], write_b3t: bool) -> Result<PublishResult, CasError> {
        let expected_sha = sha256_bytes(bytes);
        let target = self.object_path(&expected_sha);
        if let Some(parent) = target.parent() {
            fs::create_dir_all(parent)?;
        }

        let seq = TMP_COUNTER.fetch_add(1, Ordering::Relaxed);
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        let stage_path = self
            .root
            .join("staging")
            .join(format!("{}-{}-{seq}.tmp", std::process::id(), nanos));

        let mut file = OpenOptions::new()
            .create_new(true)
            .write(true)
            .read(true)
            .open(&stage_path)?;
        file.write_all(bytes)?;
        let fsync_ok = file.sync_all().is_ok();
        file.seek(SeekFrom::Start(0))?;
        let mut verify_buf = Vec::with_capacity(bytes.len());
        file.read_to_end(&mut verify_buf)?;
        drop(file);

        let actual_sha = sha256_bytes(&verify_buf);
        let digest_matches = actual_sha == expected_sha;

        let target_exists = target.exists();
        let existing_sha_matches = if target_exists {
            let existing = fs::read(&target)?;
            sha256_bytes(&existing) == expected_sha
        } else {
            false
        };

        let b3t_flag = u64::from(write_b3t);
        let decision = cas_publish_state(
            1,
            u64::from(fsync_ok),
            u64::from(digest_matches),
            u64::from(target_exists),
            u64::from(existing_sha_matches),
            b3t_flag,
        );

        let state = match decision {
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
            3 => {
                let _ = fs::remove_file(&stage_path);
                CasPublishState::DedupAlreadyImmutable
            }
            4 => {
                let q = self
                    .root
                    .join("quarantine")
                    .join(stage_path.file_name().unwrap());
                let _ = fs::rename(&stage_path, q);
                return Err(CasError::IdentityCollision);
            }
            _ => {
                // Seal staged file read-only before publishing so `SealedSlab::open_immutable`
                // verifies immutability and accidental in-process writes cannot truncate mapped slabs.
                let mut perms = fs::metadata(&stage_path)?.permissions();
                perms.set_readonly(true);
                fs::set_permissions(&stage_path, perms)?;

                // Hardlink publish preserves immutability; fallback only on Unsupported FS without overwriting.
                let pub_state = match fs::hard_link(&stage_path, &target) {
                    Ok(()) => {
                        let _ = fs::remove_file(&stage_path);
                        CasPublishState::PublishImmutable
                    }
                    Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {
                        let _ = fs::remove_file(&stage_path);
                        let existing = fs::read(&target)?;
                        if sha256_bytes(&existing) != expected_sha {
                            return Err(CasError::IdentityCollision);
                        }
                        CasPublishState::DedupAlreadyImmutable
                    }
                    Err(e) if e.kind() == std::io::ErrorKind::Unsupported => {
                        if target.exists() {
                            let _ = fs::remove_file(&stage_path);
                            let existing = fs::read(&target)?;
                            if sha256_bytes(&existing) != expected_sha {
                                return Err(CasError::IdentityCollision);
                            }
                            CasPublishState::DedupAlreadyImmutable
                        } else {
                            if let Err(re) = fs::rename(&stage_path, &target) {
                                let _ = fs::remove_file(&stage_path);
                                return Err(CasError::Io(re));
                            }
                            CasPublishState::PublishImmutable
                        }
                    }
                    Err(e) => {
                        let _ = fs::remove_file(&stage_path);
                        return Err(CasError::Io(e));
                    }
                };
                if let Some(parent) = target.parent() {
                    if let Ok(dir) = File::open(parent) {
                        let _ = dir.sync_all();
                    }
                }
                pub_state
            }
        };

        let b3t_path = if write_b3t {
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
            fs::rename(&tmp_b3t, &bp)?;
            if let Some(parent) = bp.parent() {
                if let Ok(dir) = File::open(parent) {
                    let _ = dir.sync_all();
                }
            }
            Some(bp)
        } else {
            None
        };

        Ok(PublishResult {
            sha256: expected_sha,
            state,
            object_path: target,
            b3t_path,
            total_bytes: bytes.len() as u64,
        })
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
