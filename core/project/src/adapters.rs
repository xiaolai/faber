//! Shared live platform adapter transitions.
#[no_mangle]
pub extern "C" fn faber_adapter_probe_status_v1(probe: bool, fast: bool, remote: bool) -> u8 {
    if !probe {
        0
    } else {
        2 - u8::from(fast && remote)
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_profile_status_v1(
    enabled: bool,
    ssh: bool,
    host: bool,
    probe: bool,
) -> u8 {
    if enabled && (!ssh || host) {
        1 + u8::from(probe)
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_profile_config_v1(
    declared: bool,
    ssh: bool,
    enabled: bool,
) -> bool {
    declared || (!ssh && enabled)
}
#[no_mangle]
pub extern "C" fn faber_adapter_session_match_v1(
    platform: bool,
    identity: bool,
    host: bool,
    device: bool,
) -> bool {
    platform && identity && host && device
}
#[no_mangle]
pub extern "C" fn faber_adapter_registration_v1(
    platform: bool,
    identity: bool,
    duplicate: bool,
) -> u8 {
    if platform && identity {
        2 - u8::from(duplicate)
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_stop_lane_v1(owned: bool, explicit: bool) -> u8 {
    match (owned, explicit) {
        (false, _) => 1,
        (_, true) => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_stop_result_v1(owner: bool, ok: bool, studio: bool) -> u8 {
    if owner {
        2 + 2 * u8::from(ok) - u8::from(studio)
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_stop_target_v1(
    shared: bool,
    identified: bool,
    permitted: bool,
) -> bool {
    !shared && identified && permitted
}
#[no_mangle]
pub extern "C" fn faber_adapter_manage_windows_v1(
    windows: bool,
    remote: bool,
    owner: bool,
) -> bool {
    windows && !remote && owner
}
#[no_mangle]
pub extern "C" fn faber_adapter_source_choice_v1(
    bound: bool,
    matches: bool,
    saved: bool,
    exists: bool,
) -> u8 {
    match (bound, matches, saved && exists) {
        (true, true, _) => 1,
        (true, false, _) => 0,
        (_, _, true) => 2,
        _ => 3,
    }
}
