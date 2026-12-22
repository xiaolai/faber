//! Pure decisions for one authorized review issue. The caller serializes
//! transitions and commits the event, lease and operation receipt atomically.
//! Times are nonnegative milliseconds on the same trusted clock.
#![forbid(unsafe_code)]
pub mod history;
pub mod storage;

use std::num::NonZeroU64;

pub type Agent = NonZeroU64;
pub const LEASE_MILLIS: u64 = 90_000;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Holder {
    pub agent: Agent,
    pub expires_at: u64,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Lease {
    pub holder: Option<Holder>,
    /// Last granted generation, retained across expiry and release.
    pub generation: u64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Token {
    pub agent: Agent,
    pub generation: u64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Action {
    Claim(Agent),
    Renew(Token),
    Release(Token),
    Deliver(Token),
    Reply(Token),
    /// The file adapter supplies the result after reading the actual bytes.
    Observe {
        digest_matches: bool,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Rejection {
    Busy,
    Stale,
    Overflow,
    DigestMismatch,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Accepted {
    pub lease: Lease,
    /// A successful observation does not imply that a new revision was created.
    pub observed: bool,
}

impl Lease {
    pub fn active(self, now: u64) -> Option<Token> {
        self.holder.filter(|h| h.expires_at > now).map(|h| Token {
            agent: h.agent,
            generation: self.generation,
        })
    }

    /// Validates a fresh request. A rejection leaves the original lease intact.
    pub fn apply(self, now: u64, action: Action) -> Result<Accepted, Rejection> {
        let mut lease = self;
        let grant = |agent| {
            now.checked_add(LEASE_MILLIS)
                .map(|expires_at| Holder { agent, expires_at })
                .ok_or(Rejection::Overflow)
        };
        match action {
            Action::Claim(agent) => {
                if self.active(now).is_some() {
                    return Err(Rejection::Busy);
                }
                lease.generation = self.generation.checked_add(1).ok_or(Rejection::Overflow)?;
                lease.holder = Some(grant(agent)?);
            }
            Action::Renew(token)
            | Action::Release(token)
            | Action::Deliver(token)
            | Action::Reply(token) => {
                if self.active(now) != Some(token) {
                    return Err(Rejection::Stale);
                }
                match action {
                    Action::Renew(_) => lease.holder = Some(grant(token.agent)?),
                    Action::Release(_) => lease.holder = None,
                    // A delivery report alone never changes the observed head.
                    _ => {}
                }
            }
            Action::Observe {
                digest_matches: false,
            } => return Err(Rejection::DigestMismatch),
            Action::Observe {
                digest_matches: true,
            } => {}
        }
        Ok(Accepted {
            lease,
            observed: matches!(action, Action::Observe { .. }),
        })
    }
}

/// Metadata from an immutable receipt found by operation ID in the authorized
/// profile. Fingerprint must cover the entire request, including payloads.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Receipt {
    pub fingerprint: [u8; 32],
    pub cursor: u64,
    /// Issued token for claim, renew, reply and deliver. None for release and observe.
    pub token: Option<Token>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Replay {
    Conflict,
    ReturnSaved { current: bool },
}

impl Receipt {
    /// Never execute a second transition when the operation ID was found.
    pub fn replay(self, fingerprint: [u8; 32], lease: Lease, now: u64, cursor: u64) -> Replay {
        if fingerprint != self.fingerprint {
            return Replay::Conflict;
        }
        let current = match self.token {
            Some(token) => lease.active(now) == Some(token),
            None => self.cursor == cursor,
        };
        Replay::ReturnSaved { current }
    }
}
pub mod contract;
pub mod actions;
pub mod services;
pub mod universal;

#[cfg(test)]
mod universal_tests {
    use super::universal::*;

    #[test]
    fn patch_default_is_dry_run_and_denies_silent_writes() {
        let mut req = PatchRequest::default();
        assert!(req.dry_run);
        assert!(!req.source_write_requested);
        assert!(!req.explicit_human_commit);
        req.blade_has_edit_cap = true;
        req.base_sha256 = [1; 32];
        req.live_sha256 = [1; 32];
        assert_eq!(req.route(), PatchRoute::StageCasDryRun);
        req.source_write_requested = true;
        assert_eq!(req.route(), PatchRoute::DenySilentWrite);
        req.source_write_requested = false;
        req.dry_run = false;
        assert_eq!(req.route(), PatchRoute::DenyMissingConfirm);
        req.explicit_human_commit = true;
        assert_eq!(req.route(), PatchRoute::CommitNewCasCandidate);
        assert!(!req.validate_candidate_digest(&[1; 32], true));
        assert!(req.validate_candidate_digest(&[2; 32], true));
    }

    #[test]
    fn cow_epoch_reclaims_only_unpinned_superseded_epochs() {
        let mut table = CowEpochTable::new(1);
        assert!(table.publish_epoch(2));
        assert!(table.publish_epoch(3));
        assert!(table.pin(2));
        let mut reclaimed = [0u64; 8];
        assert_eq!(table.reclaim_into(&mut reclaimed), 0);
        assert!(table.unpin(2));
        assert_eq!(table.reclaim_into(&mut reclaimed), 1);
        assert_eq!(reclaimed[0], 2);
        assert!(!table.publish_epoch(2));
    }

    #[test]
    fn triple_buffer_and_cas_gates() {
        let mut ring = TripleBufferState::new();
        assert_eq!(ring.advance_seek(5), 5);
        assert_eq!(ring.advance_seek(3), 5);
        assert_eq!(
            ring.try_commit(100, 2_000, 4),
            RingCommitAction::AbortStaleEpoch
        );
        assert_eq!(
            ring.try_commit(2_000, 2_000, 5),
            RingCommitAction::FallbackLastCommittedTimeout
        );
        assert_eq!(
            ring.try_commit(1_999, 2_000, 5),
            RingCommitAction::CommitSwapSpare
        );
        assert!(ring.is_disjoint());
        assert_eq!(
            TripleBufferState::check_slab_read(true, true, 4096, u64::MAX, 1),
            SlabAccessDecision::DenyOutOfBounds
        );
        let plan = CasBindingPlan::plan([9; 32], true, false, true, false, false, true);
        assert_eq!(plan.state, CasPublishState::UnreachablePendingFsync);
        assert_eq!(
            CheckStatus::aggregate(&[CheckStatus::Pass, CheckStatus::Skipped]),
            CheckStatus::Skipped
        );
    }
}
