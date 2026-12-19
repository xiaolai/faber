//! Translating a locked host inventory into charge and lifecycle effects.
#[no_mangle]
pub extern "C" fn faber_host_activity_v1(running: bool, paused: bool) -> u8 {
    if running {
        2
    } else {
        u8::from(paused)
    }
}
#[no_mangle]
pub extern "C" fn faber_host_reclaim_v1(
    excluded: bool,
    suspended: bool,
    background: bool,
    growth: bool,
) -> u8 {
    if excluded {
        0
    } else if suspended {
        if growth {
            3
        } else {
            0
        }
    } else if background {
        1
    } else {
        2
    }
}
#[no_mangle]
pub extern "C" fn faber_host_resume_v1(found: bool, running: bool, suspended: bool) -> u8 {
    if !found || running {
        0
    } else if suspended {
        2
    } else {
        1
    }
}
#[no_mangle]
pub extern "C" fn faber_host_victim_v1(
    pressure: bool,
    clock: bool,
    background: bool,
    suspended: bool,
) -> bool {
    pressure && clock && background && !suspended
}
#[no_mangle]
pub extern "C" fn faber_host_slot_limit_v1(value: i64) -> usize {
    value.clamp(1, 2) as usize
}
#[no_mangle]
pub extern "C" fn faber_host_charge_v1(used: u64, value: u64, suspended: bool) -> u64 {
    if suspended {
        used
    } else {
        used.saturating_add(value)
    }
}
