use faber_review_core::{
    Action::*, Agent, Holder, Lease, Receipt, Rejection::*, Replay, Token, LEASE_MILLIS,
};

fn agent(id: u64) -> Agent {
    Agent::new(id).unwrap()
}
fn claim() -> Lease {
    Lease::default().apply(10, Claim(agent(1))).unwrap().lease
}

#[test]
fn exact_expiry_allows_takeover_but_never_an_old_token() {
    let first = claim();
    let token = first.active(10).unwrap();
    assert_eq!(token.generation, 1);
    let expiry = 90_010;
    for id in [1, 2] {
        assert_eq!(first.apply(expiry - 1, Claim(agent(id))), Err(Busy));
        let next = first.apply(expiry, Claim(agent(id))).unwrap().lease;
        assert_eq!(next.generation, 2);
        assert_eq!(next.active(expiry).unwrap().agent, agent(id));
        for action in [Renew(token), Release(token), Deliver(token), Reply(token)] {
            assert_eq!(first.apply(expiry, action), Err(Stale));
            assert_eq!(next.apply(expiry, action), Err(Stale));
        }
    }
}

#[test]
fn release_preserves_fencing_counter_and_renew_restarts_clock() {
    let first = claim();
    let token = first.active(11).unwrap();
    let renewed = first.apply(20, Renew(token)).unwrap().lease;
    assert_eq!(renewed.active(90_019), Some(token));
    assert_eq!(renewed.active(90_020), None);
    let free = renewed.apply(90_019, Release(token)).unwrap().lease;
    assert_eq!(
        free,
        Lease {
            holder: None,
            generation: 1
        }
    );
    assert_eq!(free.apply(90_019, Release(token)), Err(Stale));
    let next = free.apply(90_019, Claim(token.agent)).unwrap().lease;
    assert_eq!(next.generation, 2);
}

#[test]
fn event_reports_are_distinct_from_observation() {
    let lease = claim();
    let token = lease.active(10).unwrap();
    for action in [Reply(token), Deliver(token)] {
        let decision = lease.apply(10, action).unwrap();
        assert!(!decision.observed);
        assert_eq!(decision.lease, lease);
    }
    for state in [lease, Lease::default()] {
        assert_eq!(
            state.apply(
                20,
                Observe {
                    digest_matches: false
                }
            ),
            Err(DigestMismatch)
        );
        let observed = state
            .apply(
                20,
                Observe {
                    digest_matches: true,
                },
            )
            .unwrap();
        assert!(observed.observed);
        assert_eq!(observed.lease, state);
    }
}

#[test]
fn arithmetic_boundaries_never_wrap() {
    let last = u64::MAX - LEASE_MILLIS;
    let first = Lease::default().apply(last, Claim(agent(1))).unwrap().lease;
    let token = first.active(last).unwrap();
    assert_eq!(first.holder.unwrap().expires_at, u64::MAX);
    assert_eq!(first.apply(last + 1, Renew(token)), Err(Overflow));
    assert_eq!(first.apply(u64::MAX, Claim(agent(2))), Err(Overflow));
    let exhausted = Lease {
        holder: None,
        generation: u64::MAX,
    };
    assert_eq!(exhausted.apply(0, Claim(agent(1))), Err(Overflow));
}

#[test]
fn exhaustive_small_domain_lease_authorization() {
    for owner in 0..=3 {
        for generation in 1..=4 {
            let lease = Lease {
                holder: Agent::new(owner).map(|agent| Holder {
                    agent,
                    expires_at: 20,
                }),
                generation,
            };
            for now in [0, 19, 20, 21, u64::MAX] {
                for id in 1..=4 {
                    for expected in 0..=5 {
                        let token = Token {
                            agent: agent(id),
                            generation: expected,
                        };
                        for action in [Renew(token), Release(token), Deliver(token), Reply(token)] {
                            let accepted = lease.apply(now, action).is_ok();
                            assert_eq!(accepted, now < 20 && id == owner && expected == generation);
                        }
                    }
                }
            }
        }
    }
}

#[test]
fn replay_is_read_only_and_reports_staleness() {
    let first = claim();
    let receipt = Receipt {
        fingerprint: [1; 32],
        cursor: 1,
        token: first.active(10),
    };
    assert_eq!(receipt.replay([2; 32], first, 11, 1), Replay::Conflict);
    assert_eq!(
        receipt.replay([1; 32], first, 11, 2),
        Replay::ReturnSaved { current: true }
    );
    assert_eq!(
        receipt.replay([1; 32], first, 90_010, 1),
        Replay::ReturnSaved { current: false }
    );
    let next = first.apply(90_010, Claim(agent(1))).unwrap().lease;
    assert_eq!(
        receipt.replay([1; 32], next, 90_010, 1),
        Replay::ReturnSaved { current: false }
    );
    let cursor_bound = Receipt {
        token: None,
        ..receipt
    };
    for cursor in [1, 2] {
        assert_eq!(
            cursor_bound.replay([1; 32], next, 90_010, cursor),
            Replay::ReturnSaved {
                current: cursor == 1
            }
        );
    }
}
