//! A native executor supplies fresh identity and RPC facts after every await.
//! Each transition emits at most one effect. A rejected stop never emits start.

/// Stages 0 enter, 1 listed, 2 visiting subscriptions, 3 inspected, 4 finished.
/// Effects 0 finish, 1 list, 2 capabilities, 3 visit next, 4 inspect, 5 pins.
#[no_mangle]
pub extern "C" fn faber_sync_next_v1(stage: u8, live: bool, more: bool, ready: bool) -> u8 {
    if !live {
        return 0;
    }
    match stage {
        0 => 1,
        1 => 2,
        2 if more => 3,
        2 if ready => 4,
        2 | 3 => 5,
        _ => 0,
    }
}

/// Stages 0 started, 1 subscribed, 2 stopped, 3 provisioned, 4 probed.
/// Effects 0 discard, 1 attach, 2 inspect, 3 detach, 4 detach and start,
/// 5 reconcile, 6 probe, 7 ready online, 8 ready offline, 9 failure.
#[no_mangle]
pub extern "C" fn faber_lifecycle_v1(
    stage: u8,
    live: bool,
    valid: bool,
    ok: bool,
    restart: bool,
    bound: bool,
) -> u8 {
    if !live {
        return 0;
    }
    match stage {
        0 if valid && ok => 1,
        1 if valid && ok => 2,
        1 => 0,
        2 if !valid || !ok => 5,
        2 if restart => 4,
        2 => 3,
        3 if valid => 6,
        4 if valid && ok && bound => 7,
        4 if valid && ok => 8,
        0 | 3 | 4 => 9,
        _ => 0,
    }
}

/// 0 preserve, 1 incompatible, 2 unknown.
#[no_mangle]
pub extern "C" fn faber_runtime_failure_v1(
    incompatible: bool,
    unavailable: bool,
    desktop: bool,
    known: bool,
) -> u8 {
    if incompatible {
        1
    } else if unavailable && (desktop || !known) {
        2
    } else {
        0
    }
}

#[test]
fn rejected_or_obsolete_stop_cannot_restart() {
    assert_eq!(faber_lifecycle_v1(2, true, true, false, true, true), 5);
    assert_eq!(faber_lifecycle_v1(2, false, true, true, true, true), 0);
    assert_eq!(faber_lifecycle_v1(2, true, true, true, true, true), 4);
    for stage in 0..=u8::MAX {
        assert_eq!(faber_sync_next_v1(stage, false, true, true), 0);
        assert_eq!(faber_lifecycle_v1(stage, false, true, true, true, true), 0);
    }
}
