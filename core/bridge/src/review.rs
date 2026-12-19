use faber_review_core::{Action, Agent, Holder, Lease, Receipt, Rejection, Replay, Token};

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct FaberReviewLease {
    pub owner: u64,
    pub generation: u64,
    pub expires_ms: u64,
}

impl From<FaberReviewLease> for Lease {
    fn from(value: FaberReviewLease) -> Self {
        Lease {
            generation: value.generation,
            holder: Agent::new(value.owner).map(|agent| Holder {
                agent,
                expires_at: value.expires_ms,
            }),
        }
    }
}

#[repr(C)]
pub struct FaberReviewDecision {
    pub lease: FaberReviewLease,
    pub status: u32,
    pub observed: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct FaberReviewFingerprint {
    pub a: u64,
    pub b: u64,
    pub c: u64,
    pub d: u64,
}

impl FaberReviewFingerprint {
    fn bytes(self) -> [u8; 32] {
        let mut result = [0; 32];
        for (chunk, value) in result
            .as_chunks_mut::<8>()
            .0
            .iter_mut()
            .zip([self.a, self.b, self.c, self.d])
        {
            chunk.copy_from_slice(&value.to_be_bytes());
        }
        result
    }
}

#[no_mangle]
pub extern "C" fn faber_review_active_v1(lease: FaberReviewLease, now_ms: u64) -> u32 {
    Lease::from(lease).active(now_ms).is_some().into()
}

#[no_mangle]
pub extern "C" fn faber_review_apply_v1(
    lease: FaberReviewLease,
    now_ms: u64,
    op: u32,
    agent: u64,
    expected_generation: u64,
    matches: u32,
) -> FaberReviewDecision {
    let reject = |status| FaberReviewDecision {
        lease,
        status,
        observed: 0,
    };
    let action = if op == 5 && matches <= 1 {
        Action::Observe {
            digest_matches: matches == 1,
        }
    } else {
        let Some(agent) = Agent::new(agent) else {
            return reject(5);
        };
        let token = Token {
            agent,
            generation: expected_generation,
        };
        match op {
            1 => Action::Claim(agent),
            2 => Action::Renew(token),
            3 => Action::Release(token),
            4 => Action::Deliver(token),
            6 => Action::Reply(token),
            _ => return reject(5),
        }
    };
    match Lease::from(lease).apply(now_ms, action) {
        Ok(result) => {
            let holder = result.lease.holder;
            FaberReviewDecision {
                lease: FaberReviewLease {
                    owner: holder.map_or(0, |h| h.agent.get()),
                    generation: result.lease.generation,
                    expires_ms: holder.map_or(0, |h| h.expires_at),
                },
                status: 0,
                observed: result.observed.into(),
            }
        }
        Err(Rejection::Busy) => reject(1),
        Err(Rejection::Stale) => reject(2),
        Err(Rejection::Overflow) => reject(3),
        Err(Rejection::DigestMismatch) => reject(4),
    }
}

#[no_mangle]
pub extern "C" fn faber_review_replay_v1(
    lease: FaberReviewLease,
    now_ms: u64,
    token_agent: u64,
    token_generation: u64,
    saved_cursor: u64,
    cursor: u64,
    saved_digest: FaberReviewFingerprint,
    digest: FaberReviewFingerprint,
) -> u32 {
    let saved = Receipt {
        token: Agent::new(token_agent).map(|agent| Token {
            agent,
            generation: token_generation,
        }),
        cursor: saved_cursor,
        fingerprint: saved_digest.bytes(),
    };
    match saved.replay(digest.bytes(), lease.into(), now_ms, cursor) {
        Replay::Conflict => 0,
        Replay::ReturnSaved { current: false } => 1,
        Replay::ReturnSaved { current: true } => 2,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn expiration_replay_and_fingerprint() {
        let grant = faber_review_apply_v1(Default::default(), 1, 1, 7, 0, 0);
        assert_eq!(grant.status, 0);
        let digest = FaberReviewFingerprint::default();
        let replay = |now, fingerprint| {
            faber_review_replay_v1(grant.lease, now, 7, 1, 10, 11, digest, fingerprint)
        };
        assert_eq!(replay(90_000, digest), 2);
        assert_eq!(replay(90_001, digest), 1);
        assert_eq!(replay(90_000, FaberReviewFingerprint { d: 1, ..digest }), 0);
        assert_eq!(faber_review_active_v1(grant.lease, 90_001), 0);
        assert_eq!(
            faber_review_apply_v1(grant.lease, 90_001, 4, 7, 1, 0).status,
            2
        );
    }

    #[test]
    fn unsupported_values_fail_closed() {
        for (op, agent, matches) in [(7, 1, 0), (1, 0, 0), (5, 0, 2)] {
            assert_eq!(
                faber_review_apply_v1(Default::default(), 0, op, agent, 0, matches).status,
                5
            );
        }
        assert_eq!(
            faber_review_apply_v1(Default::default(), u64::MAX, 1, 1, 0, 0).status,
            3
        );
    }
}
