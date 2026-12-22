//! `ReviewAction` FSM and silent-mutation prevention (`INV_ZERO_SILENT_MUTATION`).
//!
//! `PatchRequest::default()` always sets `dry_run: true`, `source_write_requested: false`,
//! and `explicit_human_commit: false`.

#[repr(u64)]
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum ReviewOp {
    OpenWatch = 0,
    Inspect = 1,
    Render = 2,
    Comment = 3,
    ProposePatch = 4,
}

#[repr(u64)]
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum PatchRoute {
    AllowReadOnly = 0,
    DenySilentWrite = 1,
    DenyNoEditCap = 2,
    DenyStaleBase = 3,
    StageCasDryRun = 4,
    CommitNewCasCandidate = 5,
    DenyMissingConfirm = 6,
    DenyInvalidOp = 7,
}

/// Safe-by-default patch request (`dry_run: true`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PatchRequest {
    pub op: ReviewOp,
    pub blade_has_edit_cap: bool,
    pub source_write_requested: bool,
    pub dry_run: bool,
    pub base_sha256: [u8; 32],
    pub live_sha256: [u8; 32],
    pub explicit_human_commit: bool,
}

impl Default for PatchRequest {
    fn default() -> Self {
        Self {
            op: ReviewOp::ProposePatch,
            blade_has_edit_cap: false,
            source_write_requested: false,
            dry_run: true,
            base_sha256: [0; 32],
            live_sha256: [0; 32],
            explicit_human_commit: false,
        }
    }
}

/// Pure decision function (kind 3):
/// `0=ALLOW_READ_ONLY`, `1=DENY_SILENT_WRITE`, `2=DENY_NO_EDIT_CAP`,
/// `3=DENY_STALE_BASE`, `4=STAGE_CAS_DRY_RUN`, `5=COMMIT_NEW_CAS_CANDIDATE`,
/// `6=DENY_MISSING_CONFIRM`, `7=DENY_INVALID_OP`.
#[inline]
pub fn patch_op_route(
    op: u64,
    blade_has_edit_cap: u64,
    source_write_requested: u64,
    dry_run: u64,
    base_sha: u64,
    live_sha: u64,
    explicit_human_commit: u64,
) -> u64 {
    if source_write_requested == 1 {
        1
    } else if source_write_requested != 0 {
        1
    } else if op > 4 {
        7
    } else if op <= 3 {
        0
    } else if blade_has_edit_cap != 1 {
        2
    } else if base_sha == 0 {
        3
    } else if base_sha != live_sha {
        3
    } else if dry_run == 1 {
        4
    } else if dry_run != 0 {
        6
    } else if explicit_human_commit == 1 {
        5
    } else {
        6
    }
}

/// Pure decision function (kind 4):
/// Committed candidate must carry a distinct non-zero SHA-256 from base.
#[inline]
pub fn patch_candidate_distinct(base_sha: u64, candidate_sha: u64, committed: u64) -> u64 {
    if committed != 1 {
        0
    } else if base_sha == 0 {
        0
    } else if candidate_sha == 0 {
        0
    } else if base_sha == candidate_sha {
        0
    } else {
        1
    }
}

impl PatchRequest {
    pub fn route(&self) -> PatchRoute {
        let base_nz = self.base_sha256.iter().any(|&b| b != 0);
        let live_nz = self.live_sha256.iter().any(|&b| b != 0);
        let base_flag = u64::from(base_nz);
        let live_flag = if !live_nz {
            0
        } else if self.base_sha256 == self.live_sha256 {
            base_flag
        } else {
            2
        };
        match patch_op_route(
            self.op as u64,
            u64::from(self.blade_has_edit_cap),
            u64::from(self.source_write_requested),
            u64::from(self.dry_run),
            base_flag,
            live_flag,
            u64::from(self.explicit_human_commit),
        ) {
            0 => PatchRoute::AllowReadOnly,
            1 => PatchRoute::DenySilentWrite,
            2 => PatchRoute::DenyNoEditCap,
            3 => PatchRoute::DenyStaleBase,
            4 => PatchRoute::StageCasDryRun,
            5 => PatchRoute::CommitNewCasCandidate,
            6 => PatchRoute::DenyMissingConfirm,
            _ => PatchRoute::DenyInvalidOp,
        }
    }

    pub fn validate_candidate_digest(&self, candidate_sha256: &[u8; 32], committed: bool) -> bool {
        let base_nz = self.base_sha256.iter().any(|&b| b != 0);
        let cand_nz = candidate_sha256.iter().any(|&b| b != 0);
        let b_flag = u64::from(base_nz);
        let c_flag = if !cand_nz {
            0
        } else if &self.base_sha256 == candidate_sha256 {
            b_flag
        } else {
            2
        };
        patch_candidate_distinct(b_flag, c_flag, u64::from(committed)) == 1
    }
}
