//! Decisions consumed by project setup, skill installation, cached diagnostics and VMs.
use std::ffi::{c_char, CStr};
/// 0 = valid edit, 1 = empty/invalid edit, 2 = requires a daemon.
#[no_mangle]
pub extern "C" fn faber_cmd_target_edit_v1(
    daemon: bool,
    theme: bool,
    restricted: bool,
    invalid: bool,
) -> u8 {
    if invalid || !(theme || restricted) {
        1
    } else if restricted && !daemon {
        2
    } else {
        0
    }
}

#[no_mangle]
pub extern "C" fn faber_cmd_target_inventory_v1(
    accepted: bool,
    decoded: bool,
    identified: bool,
) -> bool {
    accepted && decoded && identified
}

#[test]
fn local_edits_reject_mixed_changes_before_applying_any_theme() {
    assert_eq!(faber_cmd_target_edit_v1(false, true, true, false), 2);
    assert_eq!(faber_cmd_target_edit_v1(false, true, false, false), 0);
    assert_eq!(faber_cmd_target_edit_v1(true, false, false, false), 1);
    assert!(!faber_cmd_target_inventory_v1(false, true, true));
    assert!(!faber_cmd_target_inventory_v1(true, false, true));
    assert!(!faber_cmd_target_inventory_v1(true, true, false));
}

#[no_mangle]
pub extern "C" fn faber_cmd_init_v1(exists: bool, force: bool) -> bool {
    !exists || force
}
#[no_mangle]
pub extern "C" fn faber_cmd_selection_v1(provided: bool, folder: bool) -> u8 {
    if provided {
        1
    } else {
        2 * u8::from(folder)
    }
}
fn app_id(name: &str) -> String {
    let slug: String = name
        .to_lowercase()
        .chars()
        .map(|c| if c == ' ' { '-' } else { c })
        .filter(|c| c.is_ascii_alphanumeric() || *c == '-')
        .collect();
    format!(
        "com.example.{}",
        if slug.is_empty() { "app" } else { &slug }
    )
}
/// # Safety
/// Name is a NUL terminated UTF-8 string. Output spans capacity writable bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_cmd_identifier_v1(
    name: *const c_char,
    output: *mut u8,
    capacity: usize,
) -> usize {
    if name.is_null() || output.is_null() {
        return 0;
    }
    let result = app_id(unsafe { CStr::from_ptr(name) }.to_str().unwrap_or_default());
    if result.len() > capacity {
        return 0;
    }
    unsafe { std::ptr::copy_nonoverlapping(result.as_ptr(), output, result.len()) };
    result.len()
}
#[no_mangle]
pub extern "C" fn faber_cmd_tray_v1(
    selected: bool,
    apple: bool,
    windows: bool,
    linux: bool,
) -> bool {
    !selected || apple || windows || linux
}
#[no_mangle]
pub extern "C" fn faber_cmd_skill_v1(exists: bool, same: bool, force: bool) -> u8 {
    if !exists {
        1
    } else if same {
        2
    } else if force {
        3
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_cmd_parent_v1(link: bool, directory: bool, target: bool) -> u8 {
    if link {
        if target {
            1
        } else {
            2
        }
    } else {
        directory.into()
    }
}
#[no_mangle]
pub extern "C" fn faber_cmd_file_v1(link: bool, directory: bool, regular: bool) -> u8 {
    if link {
        1
    } else if directory {
        2
    } else if regular {
        0
    } else {
        3
    }
}
/// # Safety
/// Target must be NUL terminated. The returned string is borrowed.
#[no_mangle]
pub unsafe extern "C" fn faber_cmd_skill_path_v1(target: *const c_char) -> *const c_char {
    if target.is_null() {
        return std::ptr::null();
    }
    let path = match unsafe { CStr::from_ptr(target) }.to_bytes() {
        b"agy" => c".gemini/antigravity/skills/faber/SKILL.md",
        b"codex" => c".codex/skills/faber/SKILL.md",
        b"claude" => c".claude/skills/faber/SKILL.md",
        b"cursor" => c".cursor/skills/faber/SKILL.md",
        b"custom" => c"faber/SKILL.md",
        _ => return std::ptr::null(),
    };
    path.as_ptr()
}
#[no_mangle]
pub extern "C" fn faber_cmd_vm_v1(start: bool, setup: bool, resolve: bool) -> bool {
    start || setup && !resolve
}
#[no_mangle]
pub extern "C" fn faber_cmd_iso_v1(
    windows: bool,
    supplied: bool,
    skip: bool,
    resolve: bool,
) -> bool {
    windows && !(supplied || skip || resolve)
}
#[no_mangle]
pub extern "C" fn faber_cmd_ram_v1(managed: bool, linux: bool) -> u8 {
    if managed {
        0
    } else if linux {
        4
    } else {
        8
    }
}
#[no_mangle]
pub extern "C" fn faber_cmd_drift_v1(present: bool, same: bool) -> bool {
    present && !same
}
#[no_mangle]
pub extern "C" fn faber_cmd_status_v1(
    listed: bool,
    active: bool,
    clean: bool,
    current: bool,
    healthy: bool,
) -> bool {
    listed && active && clean && current && healthy
}
#[no_mangle]
pub extern "C" fn faber_cmd_session_v1(exact: bool, duplicate: bool, matched: bool) -> u8 {
    if exact {
        1
    } else if duplicate {
        2
    } else if matched {
        3
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_cmd_cached_v1(available: bool, verified: bool, unknown: bool) -> u8 {
    if !available || unknown {
        3
    } else {
        u8::from(!verified)
    }
}
#[test]
fn preflight_must_precede_overwrite_and_reservation() {
    assert_eq!(app_id("My Cool App!"), "com.example.my-cool-app");
    assert_eq!(app_id("项目"), "com.example.app");
    assert_eq!(faber_cmd_parent_v1(true, false, false), 2);
    assert_eq!(faber_cmd_file_v1(true, false, false), 1);
    assert_eq!(faber_cmd_skill_v1(true, false, false), 0);
    assert!(!faber_cmd_vm_v1(false, true, true));
    assert!(faber_cmd_vm_v1(true, false, false));
    assert_eq!(faber_cmd_cached_v1(true, true, true), 3);
}

#[no_mangle]
pub extern "C" fn faber_cmd_record_v1(
    unknown: bool,
    dated: bool,
    verified: bool,
    quarantined: bool,
) -> u8 {
    faber_cmd_cached_v1(dated, verified && !quarantined, unknown)
}
#[no_mangle]
pub extern "C" fn faber_cmd_mobile_options_v1(
    hardware: bool,
    checkpoint: bool,
    nofetch: bool,
    image: bool,
) -> bool {
    !(hardware || checkpoint || nofetch && !image)
}
#[no_mangle]
pub extern "C" fn faber_cmd_checkpoint_v1(checkpoint: bool, linux: bool) -> bool {
    !checkpoint || linux
}
#[no_mangle]
pub extern "C" fn faber_cmd_destination_v1(targets: bool, directory: bool) -> u8 {
    if targets && directory {
        0
    } else {
        1 + u8::from(directory)
    }
}
#[no_mangle]
pub extern "C" fn faber_cmd_starter_v1(obsidian: bool, emerald: bool) -> bool {
    obsidian || emerald
}
#[no_mangle]
pub extern "C" fn faber_cmd_listing_v1(success: bool, decoded: bool) -> bool {
    success && decoded
}

/// Process success describes the CLI invocation. Explicit failure evidence
/// remains authoritative on the MCP envelope, including legacy exit-zero skips.
#[no_mangle]
pub extern "C" fn faber_cmd_mcp_error_v1(
    failed: bool,
    rejected: bool,
    outcome: bool,
    embedded: bool,
) -> bool {
    failed || rejected || outcome || embedded
}
/// # Safety
/// The label must be a readable NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn faber_cmd_rejected_v1(label: *const c_char) -> bool {
    if label.is_null() {
        return true;
    }
    let Ok(label) = unsafe { CStr::from_ptr(label) }.to_str() else {
        return true;
    };
    matches!(
        label.trim().to_ascii_uppercase().as_str(),
        "FAIL"
            | "FAILED"
            | "ERROR"
            | "INFRA_ERROR"
            | "SKIPPED"
            | "UNAVAILABLE"
            | "UNSUPPORTED_ENV"
            | "REVIEW_REQUIRED"
            | "INCOMPATIBLE"
            | "OUTCOME_UNKNOWN"
    )
}
/// 0 means a populated readable inventory, never proof of an end-to-end run.
#[no_mangle]
pub extern "C" fn faber_cmd_inventory_v1(
    listed: bool,
    active: bool,
    clean: bool,
    current: bool,
    healthy: bool,
    recent: bool,
) -> u8 {
    if faber_cmd_status_v1(listed, active, clean, current, healthy) && !recent {
        0
    } else if !listed || !healthy {
        3
    } else if !clean || !current || recent {
        1
    } else {
        3
    }
}
#[no_mangle]
pub extern "C" fn faber_cmd_inventory_exit_v1(listed: bool, reachable: bool) -> u8 {
    if listed && reachable {
        0
    } else {
        3
    }
}
#[no_mangle]
pub extern "C" fn faber_cmd_health_v1(pid: bool, accepted: bool, version: bool) -> bool {
    pid && accepted && version
}
#[test]
fn inventory_transport_never_certifies_a_skipped_tool() {
    assert_eq!(faber_cmd_inventory_exit_v1(true, true), 0);
    assert_eq!(
        faber_cmd_inventory_v1(true, false, true, true, true, false),
        3
    );
    assert_eq!(
        faber_cmd_inventory_v1(true, true, true, true, true, true),
        1
    );
    assert!(faber_cmd_mcp_error_v1(false, true, false, false));
    assert!(unsafe { faber_cmd_rejected_v1(c" skipped ".as_ptr()) });
    assert!(!unsafe { faber_cmd_rejected_v1(c"INVENTORY".as_ptr()) });
}

/// session.list includes paused, suspended and unverified guests.
#[no_mangle]
pub extern "C" fn faber_cmd_session_state_v1(
    running: bool,
    paused: bool,
    refresh: bool,
    identity: bool,
) -> u8 {
    if !identity || refresh {
        2
    } else if running {
        1
    } else if paused {
        0
    } else {
        2
    }
}
#[no_mangle]
pub extern "C" fn faber_cmd_diagnostics_v1(clean: bool, valid: bool, recent: bool) -> bool {
    clean && valid && !recent
}
