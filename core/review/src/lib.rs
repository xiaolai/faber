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
