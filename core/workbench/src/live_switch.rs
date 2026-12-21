//! Pure monotonic decision kernel for live Workbench project switching.
//! Modelled and proved in `verification/live_reload/`.

/// 0=IGNORE_STALE, 1=IGNORE_SELF_ACK, 2=REJECT_INVALID_MANIFEST, 3=DEFER_BUSY_REVIEW, 4=APPLY_SWITCH
#[no_mangle]
pub extern "C" fn faber_workbench_switch_v1(
    has_valid_manifest: bool,
    incoming_seq: u64,
    last_applied_seq: u64,
    is_self_origin: bool,
    can_replace_review: bool,
) -> u8 {
    if incoming_seq <= last_applied_seq {
        0
    } else if is_self_origin {
        1
    } else if !has_valid_manifest {
        2
    } else if !can_replace_review {
        3
    } else {
        4
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ordering_and_boundaries() {
        assert_eq!(faber_workbench_switch_v1(true, 0, 0, false, true), 0);
        assert_eq!(faber_workbench_switch_v1(true, 1, 2, false, true), 0);
        assert_eq!(faber_workbench_switch_v1(true, u64::MAX, u64::MAX, false, true), 0);
        assert_eq!(faber_workbench_switch_v1(false, 2, 1, true, false), 1);
        assert_eq!(faber_workbench_switch_v1(false, 2, 1, false, false), 2);
        assert_eq!(faber_workbench_switch_v1(true, 2, 1, false, false), 3);
        assert_eq!(faber_workbench_switch_v1(true, 2, 1, false, true), 4);
        assert_eq!(faber_workbench_switch_v1(true, u64::MAX, u64::MAX - 1, false, true), 4);
    }
}
