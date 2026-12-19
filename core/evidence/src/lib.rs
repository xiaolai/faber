//! Decision codes for the design ledger and evidence-driven pin verification.
//! The host supplies facts from a consistent snapshot and owns all I/O.
#[repr(u32)]
#[derive(Debug, PartialEq, Eq)]
pub enum Write {
    Granted,
    Expired,
    Frozen,
    Unauthorized,
    Stale,
}

#[repr(u32)]
#[derive(Debug, PartialEq, Eq)]
pub enum Replay {
    Current,
    Closed,
    Frozen,
    Expired,
    Superseded,
}

#[repr(u32)]
#[derive(Debug, PartialEq, Eq)]
pub enum Verdict {
    NeedsReview,
    StillFailing,
    Cleared,
}

#[no_mangle]
pub extern "C" fn faber_design_write_v1(
    closed: bool,
    expired: bool,
    frozen: bool,
    allow_frozen: bool,
    writer: bool,
    identity: bool,
) -> u32 {
    let status = if closed || expired {
        Write::Expired
    } else if frozen && !allow_frozen {
        Write::Frozen
    } else if !writer {
        Write::Unauthorized
    } else if !identity {
        Write::Stale
    } else {
        Write::Granted
    };
    status as u32
}

#[no_mangle]
pub extern "C" fn faber_design_replay_v1(
    closed: bool,
    expired: bool,
    frozen: bool,
    identity: bool,
) -> u32 {
    let status = if closed {
        Replay::Closed
    } else if frozen {
        Replay::Frozen
    } else if expired {
        Replay::Expired
    } else if !identity {
        Replay::Superseded
    } else {
        Replay::Current
    };
    status as u32
}

#[no_mangle]
pub extern "C" fn faber_pin_gate_v1(
    unique: bool,
    visible: bool,
    enabled: bool,
    gradable: bool,
    rules: bool,
    route: bool,
    frame: bool,
) -> bool {
    unique && visible && enabled && gradable && rules && route && frame
}

#[no_mangle]
pub extern "C" fn faber_pin_verdict_v1(eligible: bool, failed: bool, complete: bool) -> u32 {
    let status = if !eligible {
        Verdict::NeedsReview
    } else if failed {
        Verdict::StillFailing
    } else if complete {
        Verdict::Cleared
    } else {
        Verdict::NeedsReview
    };
    status as u32
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_current_owner_can_write() {
        for bits in 0..64 {
            let flag = |n: u32| bits & (1 << n) != 0;
            let result =
                faber_design_write_v1(flag(0), flag(1), flag(2), flag(3), flag(4), flag(5));
            assert_eq!(
                result == 0,
                !flag(0) && !flag(1) && (!flag(2) || flag(3)) && flag(4) && flag(5)
            );
        }
    }
    #[test]
    fn replay_reports_frozen_while_expired_writes_are_rejected() {
        assert_eq!(
            faber_design_replay_v1(false, true, true, true),
            Replay::Frozen as u32
        );
        assert_eq!(
            faber_design_write_v1(false, true, true, true, true, true),
            Write::Expired as u32
        );
        assert_eq!(
            faber_design_replay_v1(false, false, false, false),
            Replay::Superseded as u32
        );
    }
    #[test]
    fn only_complete_positive_evidence_can_clear() {
        for bits in 0..512 {
            let flag = |n: u32| bits & (1 << n) != 0;
            let gate = faber_pin_gate_v1(
                flag(0),
                flag(1),
                flag(2),
                flag(3),
                flag(4),
                flag(5),
                flag(6),
            );
            assert_eq!(gate, bits & 127 == 127);
            assert_eq!(
                faber_pin_verdict_v1(gate, flag(7), flag(8)) == Verdict::Cleared as u32,
                bits == 383
            );
        }
    }
}
