//! Decision codes for the design ledger and evidence-driven pin verification.
//! The host supplies facts from a consistent snapshot and owns all I/O.
pub mod design;
pub mod evidence_workflows;
pub mod matrix;
pub mod native_observation;
pub mod provisioning;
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

/// Cell 0 incomparable, 1 pass, 2 fail, 3 observed, 4 skipped.
/// Fail dominates conflicting verdict fields. Capture never counts as a pass.
#[no_mangle]
pub extern "C" fn faber_matrix_cell_v1(
    skip: bool,
    missing: bool,
    capture: bool,
    before: bool,
    after: bool,
    blocked: bool,
    fail: bool,
    pass: bool,
) -> u8 {
    match () {
        _ if skip => 4,
        _ if missing => 0,
        _ if capture && after => 3,
        _ if capture || blocked || !before || !after => 0,
        _ if fail => 2,
        _ => u8::from(pass),
    }
}

/// Summary uses the same codes except 4 means incomplete capture.
#[no_mangle]
pub extern "C" fn faber_matrix_summary_v1(
    any: bool,
    capture: bool,
    observed: bool,
    failed: bool,
    complete: bool,
) -> u8 {
    match (any, capture, observed, failed) {
        (false, ..) => 0,
        (_, true, true, _) => 3,
        (_, true, false, _) => 4,
        (_, _, _, true) => 2,
        _ => u8::from(complete),
    }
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
