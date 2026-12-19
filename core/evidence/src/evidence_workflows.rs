//! Selection, integrity and recovery decisions for design, review and updates.
#[no_mangle]
pub extern "C" fn faber_flow_design_record_v1(
    decoded: bool,
    digest: bool,
    operation: bool,
    session: bool,
) -> bool {
    decoded && digest && operation && session
}
#[no_mangle]
pub extern "C" fn faber_flow_design_frame_v1(bytes: bool, size: bool, positive: bool) -> bool {
    bytes && size && positive
}
#[no_mangle]
pub extern "C" fn faber_flow_design_scope_v1(project: bool, session: bool) -> bool {
    project && session
}
#[no_mangle]
pub extern "C" fn faber_flow_review_path_v1(
    absolute: bool,
    clean: bool,
    flat: bool,
    png: bool,
) -> bool {
    absolute && clean && flat && png
}
#[no_mangle]
pub extern "C" fn faber_flow_review_lease_v1(issue: bool, lease: bool) -> bool {
    issue && lease
}
#[no_mangle]
pub extern "C" fn faber_flow_review_match_v1(operation: bool, output: bool, cursor: bool) -> bool {
    operation && output && cursor
}
#[no_mangle]
pub extern "C" fn faber_flow_update_hash_v1(supplied: bool, equal: bool) -> bool {
    supplied && equal
}
#[no_mangle]
pub extern "C" fn faber_flow_update_length_v1(positive: bool, same: bool) -> bool {
    positive && same
}
#[no_mangle]
pub extern "C" fn faber_flow_update_target_v1(app: bool, exists: bool, directory: bool) -> bool {
    app && exists && directory
}
#[no_mangle]
pub extern "C" fn faber_flow_update_candidate_v1(present: bool, newer: bool) -> bool {
    present && newer
}
#[no_mangle]
pub extern "C" fn faber_flow_update_validator_v1(parsed: bool, supplied: bool) -> bool {
    parsed && supplied
}
#[no_mangle]
pub extern "C" fn faber_flow_update_response_v1(present: bool, success: bool) -> bool {
    present && success
}
#[no_mangle]
pub extern "C" fn faber_flow_update_helper_v1(required: bool, missing: bool) -> bool {
    required && missing
}
#[no_mangle]
pub extern "C" fn faber_flow_update_cleanup_v1(available: bool, pending: bool) -> bool {
    available && pending
}
#[no_mangle]
pub extern "C" fn faber_flow_update_team_v1(valid: bool, trimmed: bool) -> bool {
    valid && trimmed
}
#[no_mangle]
pub extern "C" fn faber_flow_swap_agent_v1(stopped: bool, plist: bool) -> bool {
    stopped && plist
}
#[no_mangle]
pub extern "C" fn faber_flow_design_replay_v1(
    missing: bool,
    conflict: bool,
    unknown: bool,
    valid: bool,
) -> u8 {
    if missing {
        0
    } else if conflict {
        1
    } else if unknown || !valid {
        2
    } else {
        3
    }
}
#[no_mangle]
pub extern "C" fn faber_flow_design_result_v1(job: bool, unknown: bool, valid: bool) -> u8 {
    if job {
        1
    } else if unknown || !valid {
        2
    } else {
        3
    }
}
#[no_mangle]
pub extern "C" fn faber_flow_design_count_v1(positive: bool, counter: bool, safe: bool) -> bool {
    positive && (!counter || safe)
}
#[no_mangle]
pub extern "C" fn faber_flow_review_root_v1(required: bool, allowed: bool) -> bool {
    !required || allowed
}
#[no_mangle]
pub extern "C" fn faber_flow_review_capture_v1(automatic: bool, open: bool, path: bool) -> u8 {
    if automatic {
        1
    } else if open && path {
        2
    } else {
        3
    }
}
#[no_mangle]
pub extern "C" fn faber_flow_review_follow_v1(automatic: bool, following: bool) -> bool {
    !automatic || following
}
#[no_mangle]
pub extern "C" fn faber_flow_review_source_v1(new: bool, authorized: bool, exists: bool) -> u8 {
    if !new {
        0
    } else if !authorized {
        1
    } else if exists {
        2
    } else {
        3
    }
}
#[no_mangle]
pub extern "C" fn faber_flow_review_emit_v1(output: bool, issue: bool, revision: bool) -> u8 {
    if !output {
        0
    } else {
        1 + u8::from(issue) + 2 * u8::from(revision)
    }
}
#[no_mangle]
pub extern "C" fn faber_flow_update_archive_check_v1(
    key: bool,
    signature: bool,
    length: bool,
) -> bool {
    key || signature || length
}
#[no_mangle]
pub extern "C" fn faber_flow_update_url_v1(secure: bool, allowed: bool, http: bool) -> bool {
    secure || (allowed && http)
}
#[no_mangle]
pub extern "C" fn faber_flow_update_retry_v1(success: bool, remaining: bool) -> u8 {
    if success {
        1
    } else if remaining {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_flow_swap_cleanup_v1(committed: bool, rollback: bool) -> bool {
    committed || rollback
}
#[no_mangle]
pub extern "C" fn faber_flow_swap_target_v1(swapped: bool, backup: bool, present: bool) -> u8 {
    if !swapped {
        0
    } else if !backup {
        3
    } else if present {
        2
    } else {
        1
    }
}
#[no_mangle]
pub extern "C" fn faber_flow_swap_plist_v1(modified: bool, backup: bool) -> u8 {
    if !modified {
        0
    } else if backup {
        1
    } else {
        2
    }
}
#[no_mangle]
pub extern "C" fn faber_flow_swap_assets_v1(source: bool, exists: bool, owned: bool) -> u8 {
    if !source {
        0
    } else if !exists {
        1
    } else if owned {
        2
    } else {
        0
    }
}
