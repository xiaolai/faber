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
#[no_mangle]
pub extern "C" fn faber_adapter_connected_device_v1(
    specified: bool,
    present: bool,
    emulator: bool,
    physical: bool,
) -> u8 {
    if specified {
        present as u8
    } else if emulator {
        2
    } else if physical {
        3
    } else {
        4
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_device_inventory_v1(success: bool, header: bool) -> bool {
    success && header
}
#[no_mangle]
pub extern "C" fn faber_adapter_simulator_rank_v1(family: bool, booted: bool) -> u8 {
    2 * family as u8 + booted as u8
}
#[no_mangle]
pub extern "C" fn faber_adapter_simulator_start_v1(
    specified: bool,
    known: bool,
    ready: bool,
) -> u8 {
    if known {
        2 - ready as u8
    } else {
        3 * specified as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_mac_target_v1(remote: bool, permitted: bool) -> u8 {
    if remote {
        1
    } else {
        2 * permitted as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_guest_start_v1(
    provisioned: bool,
    running: bool,
    allow_create: bool,
) -> u8 {
    if provisioned {
        2 - running as u8
    } else {
        2 * allow_create as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_guest_ack_v1(success: bool, already: bool) -> bool {
    success || already
}
#[no_mangle]
pub extern "C" fn faber_adapter_preview_engine_v1(
    blank: bool,
    chromium: bool,
    webkit: bool,
    branded: bool,
) -> u8 {
    if branded {
        4
    } else if blank {
        1
    } else if chromium {
        2
    } else {
        3 * webkit as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_mobile_start_v1(
    specified: bool,
    managed: bool,
    present: bool,
    emulator: bool,
) -> u8 {
    if managed {
        3
    } else if specified {
        present as u8
    } else {
        2 * emulator as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_boot_capability_v1(
    tool: bool,
    emulator: bool,
    headless: bool,
) -> u8 {
    if emulator && !headless {
        1
    } else if !tool {
        0
    } else {
        2 + emulator as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_guest_identity_v1(
    emulator: bool,
    bound: bool,
    matches: bool,
) -> bool {
    !emulator || !bound || matches
}
#[no_mangle]
pub extern "C" fn faber_adapter_daemon_stop_v1(
    local: bool,
    persistent: bool,
    stored: bool,
    alive: bool,
) -> u8 {
    if local && persistent && stored {
        1 + alive as u8
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_daemon_confirm_v1(ack: bool, retired: bool) -> bool {
    ack && retired
}
