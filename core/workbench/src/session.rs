//! Session effects for one snapshot. No effect authorizes a retry of an
//! uncertain action. Host state is sampled again after each await.

/// 0 keep, 1 detach, 2 bind, 3 bind desktop, 4 bind and invalidate scene.
#[no_mangle]
pub extern "C" fn faber_session_step_v1(
    listed: bool,
    busy: bool,
    same: bool,
    current: u64,
    incoming: u64,
    desktop: bool,
) -> u8 {
    if !listed {
        return u8::from(!busy);
    }
    if same && current > incoming {
        0
    } else if !desktop {
        2
    } else if incoming > if same { current } else { 0 } {
        4
    } else {
        3
    }
}

/// 0 keep, 1 media error, 2 asleep, 3 sampled, 4 live.
#[no_mangle]
pub extern "C" fn faber_session_status_v1(
    media_error: bool,
    refresh_error: bool,
    preserve: bool,
    prior_error: bool,
    asleep: bool,
    sampled: bool,
    extra: bool,
) -> u8 {
    if media_error {
        1
    } else if refresh_error || preserve && prior_error {
        0
    } else if asleep {
        2
    } else if sampled || extra {
        3
    } else {
        4
    }
}

#[no_mangle]
pub extern "C" fn faber_session_capability_v1(desktop: bool, prior: bool, verified: bool) -> bool {
    !(desktop && (prior || verified))
}

/// bit 0 prevent pin placement, bit 1 synchronize external frame.
#[no_mangle]
pub extern "C" fn faber_session_preview_v1(
    desktop: bool,
    bound: bool,
    applied: bool,
    failed: bool,
    applying: bool,
    frame: u64,
    epoch: u64,
) -> u8 {
    if !desktop || !bound {
        return 0;
    }
    u8::from(!applied || failed || frame != 0 && frame != epoch)
        | (u8::from(!applying && frame > epoch) << 1)
}

#[no_mangle]
pub extern "C" fn faber_session_subscribe_v1(bound: bool, sleeping: bool, stopping: bool) -> bool {
    bound && !sleeping && !stopping
}

/// 0 discard, 1 inspect, 2 publish and grade, 3 audit, 4 finish, 5 report.
#[no_mangle]
pub extern "C" fn faber_session_inspect_v1(
    stage: u8,
    current: bool,
    matching: bool,
    failed: bool,
) -> u8 {
    if !current || !matching || stage > 3 {
        0
    } else if failed {
        5
    } else {
        stage + 1
    }
}

/// 0 discard, 1 missing, 2 failed, 3 resubscribe, 4 inspect.
#[no_mangle]
pub extern "C" fn faber_session_result_v1(
    current: bool,
    received: bool,
    failed: bool,
    media_error: bool,
    epoch: u64,
    incoming: u64,
) -> u8 {
    if !current || incoming < epoch {
        0
    } else if !received {
        1
    } else if failed {
        2
    } else if media_error {
        3
    } else {
        4
    }
}

/// 0 unavailable, 1 sandbox, 2 capture only, 3 formal.
#[no_mangle]
pub extern "C" fn faber_session_matrix_v1(
    sandbox: bool,
    attached: bool,
    current: bool,
    capture: u8,
    formal: bool,
) -> u8 {
    if sandbox {
        1
    } else if !attached || !current {
        0
    } else if capture == 2 || capture == 0 && formal {
        3
    } else {
        2
    }
}

#[no_mangle]
pub extern "C" fn faber_session_pin_merge_v1(project: bool, pending: bool) -> bool {
    project && !pending
}

#[no_mangle]
pub extern "C" fn faber_session_route_v1(declared: bool, alias_match: bool) -> u8 {
    if declared {
        1
    } else if alias_match {
        2
    } else {
        0
    }
}

/// bit 0 mark issues, bit 1 refresh without replay.
#[no_mangle]
pub extern "C" fn faber_session_failure_v1(remote: bool, uncertain: bool) -> u8 {
    u8::from(!remote || uncertain) | (u8::from(remote || uncertain) << 1)
}

/// An era shift is relevant only for an observed, failing comparison.
#[no_mangle]
pub extern "C" fn faber_session_scene_v1(populated: bool, elevated: bool, shifting: bool) -> bool {
    populated && !elevated && shifting
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn delayed_replies() {
        assert_eq!(faber_session_step_v1(true, false, true, 9, 8, true), 0);
        assert_eq!(faber_session_step_v1(true, false, false, 9, 8, true), 4);
        assert_eq!(faber_session_result_v1(true, true, false, false, 9, 8), 0);
        assert_eq!(faber_session_result_v1(true, true, false, true, 9, 10), 3);
        assert_eq!(
            faber_session_preview_v1(true, true, true, false, false, 9, 8),
            3
        );
        assert_eq!(faber_session_inspect_v1(2, false, true, false), 0);
        assert_eq!(faber_session_inspect_v1(3, true, true, true), 5);
    }
    #[test]
    fn receipt_classification() {
        assert_eq!(faber_session_matrix_v1(false, true, false, 2, true), 0);
        assert_eq!(faber_session_matrix_v1(false, true, true, 1, true), 2);
        assert_eq!(faber_session_matrix_v1(false, true, true, 0, true), 3);
        assert_eq!(faber_session_matrix_v1(false, true, true, 0, false), 2);
        assert_eq!(
            faber_session_status_v1(true, false, false, false, false, true, false),
            1
        );
        assert_eq!(faber_session_failure_v1(false, true), 3);
    }
}
