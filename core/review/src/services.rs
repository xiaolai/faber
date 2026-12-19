//! Durable job and review workflows. All controls fail closed for unknown inputs.
pub fn route(name: &str, automatic: bool) -> u32 {
    if automatic && name != "observe" {
        return 0;
    }
    match name {
        "describe" | "status" | "list" | "get" | "events" | "evidence" | "context" | "export" => 1,
        "open" | "observe" => 2,
        "mark" | "release" | "follow" => 3,
        "unfollow" | "stop" | "revokeAccess" => 4,
        "claim" | "renew" | "reply" | "deliver" => 5,
        _ => 0,
    }
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Dispatch {
    Keep,
    Cancel,
    Expired,
    Lease,
    Frozen,
    Corrupt,
    Unauthorized,
    Stale,
    Run,
}
impl Dispatch {
    pub fn effect(self) -> Option<&'static str> {
        Some(match self {
            Self::Expired => "deadline_expired",
            Self::Lease => "expired_lease",
            Self::Frozen => "session_frozen",
            Self::Corrupt => "corrupt_accepted_snapshot",
            Self::Unauthorized => "unauthorized",
            Self::Stale => "stale_base",
            _ => return None,
        })
    }
}
pub struct Gate {
    pub queued: bool,
    pub cancel: bool,
    pub deadline: bool,
    pub lease: bool,
    pub frozen: bool,
    pub valid: bool,
    pub writer: bool,
    pub current: bool,
}
impl Gate {
    pub fn dispatch(&self) -> Dispatch {
        use Dispatch::*;
        match () {
            _ if !self.queued => Keep,
            _ if self.cancel => Cancel,
            _ if !self.deadline => Expired,
            _ if !self.lease => Lease,
            _ if self.frozen => Frozen,
            _ if !self.valid => Corrupt,
            _ if !self.writer => Unauthorized,
            _ if !self.current => Stale,
            _ => Run,
        }
    }
}
pub fn terminal(state: &str) -> bool {
    matches!(
        state,
        "succeeded" | "failed" | "cancelled_before_dispatch" | "cancelled" | "outcome_unknown"
    )
}
pub fn cancel(state: &str) -> Option<&'static str> {
    match state {
        "queued" => Some("cancelled_before_dispatch"),
        "running" | "cancelling" | "reconciling" => Some("cancelling"),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn terminal_and_unknown_states_are_not_cancellable() {
        for state in [
            "succeeded",
            "failed",
            "outcome_unknown",
            "cancelled",
            "cancelled_before_dispatch",
            "other",
        ] {
            assert!(cancel(state).is_none())
        }
        assert_eq!(cancel("queued"), Some("cancelled_before_dispatch"));
        assert_eq!(cancel("running"), Some("cancelling"));
        assert_eq!(route("release", false), 3);
        assert_eq!(route("open", true), 0);
        assert_eq!(route("observe", true), 2);
    }
}

/// Zero denotes an invalid interval or overflow of a SQLite INTEGER.
pub fn advance(base: u64, delta: u64) -> u64 {
    base.checked_add(delta)
        .filter(|&n| delta != 0 && n <= i64::MAX as u64)
        .unwrap_or(0)
}

pub fn schedule(accepted: bool, replayed: bool, job: bool) -> bool {
    accepted && !replayed && job
}

pub fn outcome(state: u64) -> u32 {
    match state {
        5 => 1,
        8.. => 5,
        _ => 0,
    }
}
pub fn job_exit(state: &str) -> u32 {
    let states = [
        "queued",
        "running",
        "cancelling",
        "reconciling",
        "succeeded",
        "failed",
        "cancelled_before_dispatch",
        "cancelled",
        "outcome_unknown",
    ];
    outcome(
        states
            .iter()
            .position(|&s| s == state)
            .unwrap_or(states.len()) as u64,
    )
}

pub fn provenance(project: bool, session: bool, now: u64, expiry: u64, captured: u64) -> u32 {
    if !project || !session {
        1
    } else if expiry <= now || captured.saturating_sub(now) > 5000 {
        2
    } else {
        0
    }
}

pub fn invariant(invalid: bool, duplicate: bool, orphan: bool, link: bool) -> bool {
    !(invalid || duplicate || orphan || link)
}

#[test]
fn design_boundaries() {
    assert_eq!(advance(i64::MAX as u64, 1), 0);
    assert_eq!(advance(0, 0), 0);
    assert_eq!(advance(2, 3), 5);
    assert!(!schedule(true, true, true));
    assert!(schedule(true, false, true));
    assert_eq!(job_exit("outcome_unknown"), 5);
    assert_eq!(job_exit("unknown"), 5);
    assert_eq!(job_exit("failed"), 1);
    assert_eq!(job_exit("cancelled"), 0);
    assert_eq!(provenance(true, true, 1, 2, 5001), 0);
    assert_eq!(provenance(true, true, 1, 2, 5002), 2);
    assert_eq!(provenance(true, false, 1, 2, 5001), 1);
    assert!(!invariant(false, false, false, true));
}

/// 0 no workload, 1 resolve the unique running target, 2 use the existing binding.
pub fn workload(project: bool, session: bool, opening: bool, target: bool, matching: bool) -> u32 {
    if !project {
        return 0;
    }
    if session && !opening {
        if target && !matching {
            return 0;
        }
        return 2;
    }
    u32::from(target)
}

/// A missing binding permits offline evidence. A broken one must never silently downgrade.
pub fn binding(present: bool, running: bool, manifest: bool) -> u32 {
    if !present {
        0
    } else if running && manifest {
        1
    } else {
        2
    }
}

#[derive(Clone, Copy)]
pub struct CaptureGate {
    pub ready: bool,
    pub replayed: bool,
    pub current: bool,
    pub target: bool,
    pub matching: bool,
    pub bound: bool,
    pub cold: bool,
    pub receipt: bool,
}
pub fn capture_ready(ready: bool, replayed: bool) -> bool {
    ready && !replayed
}

impl CaptureGate {
    /// 0 skip, 1 inspect, 2 stale revision, 3 wrong target, 4 invalid live evidence.
    pub fn decide(self) -> u32 {
        if !capture_ready(self.ready, self.replayed) {
            return 0;
        }
        if !self.current {
            return 2;
        }
        if self.target && !self.matching {
            return 3;
        }
        if !self.bound {
            return 0;
        }
        if self.cold || self.receipt {
            return 4;
        }
        1
    }
}

#[test]
fn capture_cannot_cross_targets_or_claim_cold_evidence() {
    assert_eq!(workload(true, true, true, true, false), 1);
    assert_eq!(workload(true, true, false, true, false), 0);
    assert_eq!(workload(true, true, false, false, false), 2);
    assert_eq!(binding(true, false, true), 2);
    assert_eq!(binding(true, true, false), 2);
    let gate = CaptureGate {
        ready: true,
        replayed: false,
        current: true,
        target: true,
        matching: true,
        bound: true,
        cold: false,
        receipt: false,
    };
    assert_eq!(gate.decide(), 1);
    assert_eq!(
        CaptureGate {
            replayed: true,
            ..gate
        }
        .decide(),
        0
    );
    assert_eq!(
        CaptureGate {
            current: false,
            ..gate
        }
        .decide(),
        2
    );
    assert_eq!(
        CaptureGate {
            matching: false,
            ..gate
        }
        .decide(),
        3
    );
    assert_eq!(CaptureGate { cold: true, ..gate }.decide(), 4);
    assert_eq!(
        CaptureGate {
            receipt: true,
            ..gate
        }
        .decide(),
        4
    );
}

/// A frame must belong to the selected observation and still be fresh.
pub fn live(bound: bool, reference: bool, fresh: bool) -> bool {
    bound && reference && fresh
}

/// All identities come from a single ledger transaction.
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct ObservationFacts {
    pub tree: bool,
    pub gradable: bool,
    pub session: bool,
    pub epoch: bool,
    pub snapshot: bool,
    pub revision: bool,
    pub platform: bool,
    pub frame: bool,
}

impl ObservationFacts {
    pub fn accepts(self) -> bool {
        self.tree
            && self.gradable
            && self.session
            && self.epoch
            && self.snapshot
            && self.revision
            && self.platform
            && self.frame
    }
}

/// 0 verified, 1 digest mismatch, 2 invalid image, 3 requested digest mismatch.
pub fn readback(digest: bool, decoded: bool, requested: bool, matching: bool) -> u32 {
    match (digest, decoded, requested, matching) {
        (false, _, _, _) => 1,
        (_, false, _, _) => 2,
        (_, _, true, false) => 3,
        _ => 0,
    }
}

pub fn same_lease(epoch: bool, generation: bool) -> bool {
    epoch && generation
}

pub fn expired(closed: bool, elapsed: bool) -> bool {
    closed || elapsed
}

#[test]
fn evidence_checks_every_fact_and_readback_error_precedence() {
    let valid = ObservationFacts {
        tree: true,
        gradable: true,
        session: true,
        epoch: true,
        snapshot: true,
        revision: true,
        platform: true,
        frame: true,
    };
    assert!(valid.accepts());
    assert!(!ObservationFacts {
        revision: false,
        ..valid
    }
    .accepts());
    assert!(!ObservationFacts {
        platform: false,
        ..valid
    }
    .accepts());
    assert!(!live(true, true, false));
    assert_eq!(readback(false, false, true, false), 1);
    assert_eq!(readback(true, false, true, false), 2);
    assert_eq!(readback(true, true, true, false), 3);
    assert_eq!(readback(true, true, false, false), 0);
    assert!(!same_lease(true, false));
    assert!(expired(true, false));
}
