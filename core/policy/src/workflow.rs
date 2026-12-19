//! Shared command planning, observed evidence and session transport limits.
#[no_mangle]
pub extern "C" fn faber_cli_snapshot_v1(
    explicit: bool,
    latest: bool,
    current: bool,
    reference: bool,
) -> u8 {
    if explicit {
        1
    } else if latest && current {
        2
    } else if current && !reference {
        3
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_cli_target_v1(
    desktop: bool,
    device: bool,
    bundle: bool,
    url: bool,
    posture: bool,
    incomplete: bool,
) -> u8 {
    if desktop {
        if device && !bundle && !url && posture {
            2
        } else {
            0
        }
    } else if incomplete {
        1
    } else {
        3
    }
}
#[no_mangle]
pub extern "C" fn faber_media_grade_v1(
    sampled: bool,
    gradable: bool,
    verified: bool,
    preview: bool,
) -> bool {
    !sampled && gradable && verified && !preview
}
#[no_mangle]
pub extern "C" fn faber_url_proof_v1(digest: bool, matches: bool, full: bool, equal: bool) -> bool {
    if digest {
        matches
    } else {
        full && equal
    }
}
#[no_mangle]
pub extern "C" fn faber_media_frame_v1(
    generation: bool,
    owner: bool,
    complete: bool,
    width: bool,
    height: bool,
) -> bool {
    generation && owner && complete && width && height
}
#[no_mangle]
pub extern "C" fn faber_web_matrix_v1(observe: bool, run: bool, filtered: bool) -> u8 {
    match (observe, run, filtered) {
        (false, false, _) => 3,
        (true, false, false) => 1,
        (false, true, false) => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_preview_delay_v1(sampled: bool, failures: usize) -> f64 {
    if failures > 0 {
        0.25 * failures.min(20) as f64
    } else if sampled {
        1.
    } else {
        1. / 30.
    }
}
#[no_mangle]
pub extern "C" fn faber_preview_rate_v1(rate: i64) -> bool {
    (1..=240).contains(&rate)
}
#[no_mangle]
pub extern "C" fn faber_open_viewport_v1(count: usize, width: i64, height: i64) -> bool {
    count == 2 && (1..=65535).contains(&width) && (1..=65535).contains(&height)
}
/// # Safety
/// value points to a NUL-terminated protocol string.
#[no_mangle]
pub unsafe extern "C" fn faber_pin_option_v1(export: bool, value: *const std::ffi::c_char) -> u8 {
    if value.is_null() {
        return 0;
    }
    match (
        export,
        unsafe { std::ffi::CStr::from_ptr(value) }.to_bytes(),
    ) {
        (true, b"agent-brief") | (false, b"still-failing" | b"stillFailing") => 1,
        (true, b"json") | (false, b"cleared") => 2,
        (true, b"markdown") | (false, b"needs-a-look" | b"needsALook") => 3,
        _ => 0,
    }
}

/// Capability inventory never attests Workbench execution.
#[no_mangle]
pub extern "C" fn faber_inventory_status_v1(
    readable: bool,
    errors: bool,
    probed: bool,
    populated: bool,
    available: bool,
) -> u8 {
    if !readable {
        0
    } else if errors {
        1
    } else if !probed || !populated {
        2
    } else if !available {
        3
    } else {
        4
    }
}
#[no_mangle]
pub extern "C" fn faber_open_project_v1(explicit: bool, saved: bool) -> u8 {
    if explicit {
        1
    } else if saved {
        2
    } else {
        0
    }
}

/// A generic positive probe cannot establish readiness for a named desktop.
#[no_mangle]
pub extern "C" fn faber_probe_readiness_v1(
    present: bool,
    verified: bool,
    dated: bool,
    clean: bool,
    desktop: bool,
) -> u8 {
    match (present, verified, dated, clean, desktop) {
        (false, ..) => 0,
        (_, false, ..) => 1,
        (_, _, true, true, true) => 2,
        (_, _, true, true, false) => 1,
        _ => 0,
    }
}

#[no_mangle]
pub extern "C" fn faber_act_result_v1(
    identity: bool,
    sent: bool,
    stable: bool,
    failed: bool,
    verified: bool,
) -> u8 {
    if !identity || !sent || !stable || failed {
        0
    } else if verified {
        2
    } else {
        1
    }
}
#[no_mangle]
pub extern "C" fn faber_preview_ack_v1(
    sent: bool,
    unverified: bool,
    session: bool,
    epoch: bool,
) -> bool {
    sent && unverified && session && epoch
}
#[no_mangle]
pub extern "C" fn faber_desktop_audit_v1(
    named: bool,
    paths: bool,
    review: bool,
    blocked: bool,
) -> u8 {
    if !named {
        0
    } else if !paths {
        1
    } else if review && !blocked {
        3
    } else {
        2
    }
}
