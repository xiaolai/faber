//! CAS immutability & derived-cache binding planner (`INV_CAS_IMMUTABILITY_AND_BINDING`).
//!
//! Canonical identity is SHA-256 (aligned with `faberd` Decision #265); internal
//! `.b3t` Merkle indexes never fork canonical identity or cache lookup results.

#[repr(u64)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CasPublishState {
    UnreachableUnstaged = 0,
    UnreachablePendingFsync = 1,
    QuarantineDigestMismatch = 2,
    DedupAlreadyImmutable = 3,
    RejectIdentityCollision = 4,
    PublishImmutable = 5,
}

/// Pure decision function (kind 10):
/// `b3t_present` is intentionally ignored so `.b3t` never forks canonical SHA-256 identity.
#[inline]
pub fn cas_publish_state(
    staged: u64,
    fsync_ok: u64,
    digest_matches: u64,
    target_exists: u64,
    existing_sha_matches: u64,
    _b3t_present: u64,
) -> u64 {
    if staged != 1 {
        0
    } else if fsync_ok != 1 {
        1
    } else if digest_matches != 1 {
        2
    } else if target_exists == 1 {
        if existing_sha_matches == 1 {
            3
        } else {
            4
        }
    } else if target_exists == 0 {
        5
    } else {
        4
    }
}

/// Pure decision function (kind 11):
/// Derived cache key strictly binds `(source_sha256, transformer_version, params_hash)`.
#[inline]
pub fn cas_cache_lookup(
    req_sha: u64,
    cached_sha: u64,
    req_ver: u64,
    cached_ver: u64,
    req_params: u64,
    cached_params: u64,
    _b3t_differs: u64,
) -> u64 {
    if req_sha == 0 {
        0
    } else if req_sha != cached_sha {
        0
    } else if req_ver == 0 {
        0
    } else if req_ver != cached_ver {
        0
    } else if req_params == 0 {
        0
    } else if req_params != cached_params {
        0
    } else {
        1
    }
}

/// Strict derived cache key: `(source_sha256, transformer_version, params_hash)`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct DerivedCacheKey {
    pub source_sha256: [u8; 32],
    pub transformer_version: u64,
    pub params_hash: [u8; 32],
}

impl DerivedCacheKey {
    pub fn matches(&self, cached: &Self, b3t_differs: bool) -> bool {
        let s_nz = self.source_sha256.iter().any(|&b| b != 0);
        let cs_nz = cached.source_sha256.iter().any(|&b| b != 0);
        let s_flag = u64::from(s_nz);
        let cs_flag = if !cs_nz {
            0
        } else if self.source_sha256 == cached.source_sha256 {
            s_flag
        } else {
            2
        };
        let p_nz = self.params_hash.iter().any(|&b| b != 0);
        let cp_nz = cached.params_hash.iter().any(|&b| b != 0);
        let p_flag = u64::from(p_nz);
        let cp_flag = if !cp_nz {
            0
        } else if self.params_hash == cached.params_hash {
            p_flag
        } else {
            2
        };
        cas_cache_lookup(
            s_flag,
            cs_flag,
            self.transformer_version,
            cached.transformer_version,
            p_flag,
            cp_flag,
            u64::from(b3t_differs),
        ) == 1
    }
}

/// Typed binding plan emitted before committing a staged CAS object.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct CasBindingPlan {
    pub sha256: [u8; 32],
    pub state: CasPublishState,
    pub b3t_sidecar_expected: bool,
}

impl CasBindingPlan {
    pub fn plan(
        sha256: [u8; 32],
        staged: bool,
        fsync_ok: bool,
        digest_matches: bool,
        target_exists: bool,
        existing_sha_matches: bool,
        b3t_present: bool,
    ) -> Self {
        let state = match cas_publish_state(
            u64::from(staged),
            u64::from(fsync_ok),
            u64::from(digest_matches),
            u64::from(target_exists),
            u64::from(existing_sha_matches),
            u64::from(b3t_present),
        ) {
            0 => CasPublishState::UnreachableUnstaged,
            1 => CasPublishState::UnreachablePendingFsync,
            2 => CasPublishState::QuarantineDigestMismatch,
            3 => CasPublishState::DedupAlreadyImmutable,
            4 => CasPublishState::RejectIdentityCollision,
            _ => CasPublishState::PublishImmutable,
        };
        Self {
            sha256,
            state,
            b3t_sidecar_expected: b3t_present,
        }
    }
}
