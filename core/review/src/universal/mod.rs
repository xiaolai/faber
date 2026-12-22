//! Universal Human Artifact Reviewer kernel extensions (`review.v2`).
//!
//! Pure, zero-dependency, `#![forbid(unsafe_code)]` state machines covering:
//! - `ReviewPacket` & CoW epoch/snapshot reclamation (`packet`)
//! - `ReviewAction` FSM & `INV_ZERO_SILENT_MUTATION` (`action`)
//! - Triple-buffered SPSC ring & sealed slab bounds (`ring`, `INV_SHM_RING_NO_TEAR_NO_SIGBUS`)
//! - CAS immutability & derived cache binding (`cas`, `INV_CAS_IMMUTABILITY_AND_BINDING`)

pub mod action;
pub mod cas;
pub mod packet;
pub mod ring;

pub use action::{
    patch_candidate_distinct, patch_op_route, PatchRequest, PatchRoute, ReviewOp,
};
pub use cas::{
    cas_cache_lookup, cas_publish_state, CasBindingPlan, CasPublishState, DerivedCacheKey,
};
pub use packet::{
    ArtifactRef, CheckReceipt, CheckStatus, ConstraintRecord, CowEpochTable, DerivedArtifact,
    ReviewPacket,
};
pub use ring::{
    ring_commit_action, ring_swap_disjoint, seek_epoch_next, slab_bounds_safe, RingCommitAction,
    SlabAccessDecision, TripleBufferState,
};
