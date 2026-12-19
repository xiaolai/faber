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
