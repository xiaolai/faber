//! 3-state re-anchor FSM (`INV_ANCHOR_NO_PHANTOM_SIGNOFF`).
//!
//! Human approvals bind strictly to `(artifact_sha256, anchor_id)` in `EXACT`
//! state. Any ambiguity (`ambiguous != 0`) forces `ORPHANED` so approvals can
//! never silently transfer across revisions or ambiguous matches.

use crate::uri::CompositeAnchor;

#[repr(u64)]
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum ReanchorState {
    Exact = 0,
    RelocatedCandidate = 1,
    Orphaned = 2,
}

#[repr(u64)]
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum RemapDecision {
    Reject = 0,
    RemapCommentOnly = 1,
    RemapWithFreshSignoff = 2,
}

/// Pure decision function (kind 0):
/// `0 = EXACT`, `1 = RELOCATED_CANDIDATE`, `2 = ORPHANED`.
#[inline]
pub fn anchor_reanchor_state(
    same_digest: u64,
    exact_match: u64,
    content_fp_match: u64,
    ambiguous: u64,
) -> u64 {
    if ambiguous != 0 {
        2
    } else if same_digest == 1 {
        if exact_match == 1 {
            0
        } else {
            2
        }
    } else if same_digest == 0 {
        if content_fp_match == 1 {
            1
        } else {
            2
        }
    } else {
        2
    }
}

/// Pure decision function (kind 1):
/// Approval is valid only for non-zero matching `(sha, anchor)` in `EXACT` state by a human actor.
#[inline]
pub fn anchor_approval_valid(
    approved_sha: u64,
    current_sha: u64,
    approved_anchor: u64,
    current_anchor: u64,
    reanchor_state: u64,
    human_actor: u64,
) -> u64 {
    if approved_sha == 0 {
        0
    } else if approved_sha != current_sha {
        0
    } else if approved_anchor == 0 {
        0
    } else if approved_anchor != current_anchor {
        0
    } else if reanchor_state != 0 {
        0
    } else if human_actor != 1 {
        0
    } else {
        1
    }
}

/// Pure decision function (kind 2):
/// `0 = REJECT`, `1 = REMAP_COMMENT_ONLY`, `2 = REMAP_WITH_FRESH_SIGNOFF`.
#[inline]
pub fn anchor_remap_decision(
    reanchor_state: u64,
    human_confirmed: u64,
    new_approval_signed: u64,
) -> u64 {
    if reanchor_state != 1 {
        0
    } else if human_confirmed != 1 {
        0
    } else if new_approval_signed == 1 {
        2
    } else if new_approval_signed == 0 {
        1
    } else {
        0
    }
}

/// Re-anchor a composite content-bound anchor against a candidate artifact's anchors.
/// Zero silent transfer: multiple matching candidates always return `Orphaned`.
pub fn reanchor_composite(
    base: &CompositeAnchor,
    candidate_sha256: &[u8; 32],
    candidates: &[&CompositeAnchor],
) -> (ReanchorState, Option<usize>) {
    let same_digest = u64::from(&base.artifact_sha256 == candidate_sha256);
    if same_digest == 1 {
        let exact_hits: Vec<usize> = candidates
            .iter()
            .enumerate()
            .filter(|(_, c)| {
                c.domain == base.domain
                    && c.structural_path == base.structural_path
                    && c.exact_span_or_id == base.exact_span_or_id
                    && c.content_fp == base.content_fp
            })
            .map(|(i, _)| i)
            .collect();
        let exact_match = u64::from(exact_hits.len() == 1);
        let ambiguous = u64::from(exact_hits.len() > 1);
        let state = anchor_reanchor_state(1, exact_match, 0, ambiguous);
        return match state {
            0 => (ReanchorState::Exact, Some(exact_hits[0])),
            _ => (ReanchorState::Orphaned, None),
        };
    }

    // Different digest: can only ever become RELOCATED_CANDIDATE if unambiguous content match.
    let fp_hits: Vec<usize> = candidates
        .iter()
        .enumerate()
        .filter(|(_, c)| {
            c.domain == base.domain
                && c.content_fp == base.content_fp
                && c.prefix_fp == base.prefix_fp
                && c.suffix_fp == base.suffix_fp
        })
        .map(|(i, _)| i)
        .collect();
    let content_fp_match = u64::from(fp_hits.len() == 1);
    let ambiguous = u64::from(fp_hits.len() > 1);
    let state = anchor_reanchor_state(0, 0, content_fp_match, ambiguous);
    match state {
        1 => (ReanchorState::RelocatedCandidate, Some(fp_hits[0])),
        _ => (ReanchorState::Orphaned, None),
    }
}

/// Strictly bound approval record.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ApprovalBinding {
    pub artifact_sha256: [u8; 32],
    pub anchor_id: u64,
    pub human_actor: bool,
}

impl ApprovalBinding {
    pub fn is_valid_for(
        &self,
        current_sha256: &[u8; 32],
        current_anchor_id: u64,
        state: ReanchorState,
    ) -> bool {
        let non_zero_sha = self.artifact_sha256.iter().any(|&b| b != 0);
        let cur_non_zero = current_sha256.iter().any(|&b| b != 0);
        let approved_sha_flag = u64::from(non_zero_sha);
        let current_sha_flag = if !cur_non_zero {
            0
        } else if &self.artifact_sha256 == current_sha256 {
            approved_sha_flag
        } else {
            2
        };
        anchor_approval_valid(
            approved_sha_flag,
            current_sha_flag,
            self.anchor_id,
            current_anchor_id,
            state as u64,
            u64::from(self.human_actor),
        ) == 1
    }
}
