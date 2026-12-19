//! Journal admission is durable before dispatch. No pending or damaged
//! journal entry can authorize another attempt.
pub fn faber_journal_matches_v1(
    session: bool,
    identifier: bool,
    snapshot: bool,
    epoch: bool,
    sent: bool,
    effect: bool,
    settle: bool,
) -> bool {
    session && identifier && snapshot && epoch && sent && effect && settle
}

pub struct JournalFacts {
    pub saved: bool,
    pub request: bool,
    pub unsent: bool,
    pub unverified: bool,
    pub payload: bool,
    pub valid: bool,
    pub snapshot: bool,
    pub epoch: bool,
}
pub fn replay(facts: JournalFacts) -> u8 {
    let JournalFacts {
        saved,
        request,
        unsent,
        unverified,
        payload,
        valid,
        snapshot,
        epoch,
    } = facts;
    if !saved {
        return if snapshot && epoch { 0 } else { 2 };
    }
    if !request {
        3
    } else if unsent && unverified && !payload {
        2
    } else if payload && valid {
        1
    } else {
        3
    }
}

pub fn faber_journal_ack_v1(stale: bool, matched: bool, typing: bool) -> u8 {
    if stale {
        1
    } else if !matched {
        0
    } else if typing {
        2
    } else {
        3
    }
}
#[test]
fn committed_intent_never_retries() {
    for bits in 0..128 {
        let [same, unsent, unverified, payload, valid, snapshot, epoch] =
            [0, 1, 2, 3, 4, 5, 6].map(|k| bits & (1 << k) != 0);
        let choice = replay(JournalFacts {
            saved: true,
            request: same,
            unsent,
            unverified,
            payload,
            valid,
            snapshot,
            epoch,
        });
        assert_ne!(choice, 0);
        assert_eq!(choice == 1, same && valid && payload);
        assert_eq!(choice == 2, same && !payload && unsent && unverified);
    }
}

pub fn start(target: bool, empty: bool, unverified: bool, manifest: bool) -> u8 {
    if !target || empty {
        0
    } else {
        1 + u8::from(!unverified) + 2 * u8::from(manifest)
    }
}

pub fn cached(present: bool, decoded: bool, platform: bool, pending: bool) -> u8 {
    if !present {
        0
    } else if decoded && platform {
        1
    } else if pending {
        2
    } else {
        0
    }
}

pub fn fresh(
    now: u64,
    expiry: u64,
    session: bool,
    platform: bool,
    epoch: bool,
    reference: bool,
) -> bool {
    now < expiry && session && platform && epoch && reference
}
