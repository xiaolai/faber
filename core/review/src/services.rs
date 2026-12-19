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
