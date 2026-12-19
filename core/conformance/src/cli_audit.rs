//! CLI adapter decisions shared by project pinning, HIG, gate and audit.
#[no_mangle]
pub extern "C" fn faber_cli_pin_v1(
    release: bool,
    digest: bool,
    valid: bool,
    write: bool,
    bundled: bool,
) -> u8 {
    if !release && !digest {
        u8::from(write)
    } else if !release || !digest || !valid {
        2
    } else {
        3 + u8::from(write && bundled)
    }
}
#[no_mangle]
pub extern "C" fn faber_cli_baseline_v1(
    provenance: bool,
    key: bool,
    tier: bool,
    same: bool,
    visual: bool,
    message: bool,
) -> bool {
    !provenance && key && (!tier || same) && (!visual || message)
}
#[no_mangle]
pub extern "C" fn faber_cli_aggregate_v1(
    fail: bool,
    infra: bool,
    review: bool,
    skip: bool,
    pass: bool,
) -> u8 {
    if fail {
        1
    } else if infra {
        2
    } else if review {
        3
    } else if skip || !pass {
        4
    } else {
        0
    }
}
pub fn audit_exit(fail: bool, infra: bool, review: bool, skip: bool, strict: bool) -> u8 {
    if fail || infra || review {
        1
    } else if skip && strict {
        3
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_cli_audit_exit_v1(result: u8, count: usize) -> i32 {
    // A single-target unsupported run historically returns SKIPPED and exits 0.
    if result > 4 {
        return 3;
    }
    audit_exit(
        result == 1,
        result == 2,
        result == 3,
        result == 4,
        count != 1,
    )
    .into()
}
#[no_mangle]
pub extern "C" fn faber_cli_block_v1(
    measured: bool,
    muted: bool,
    error: bool,
    warning: bool,
    strict: bool,
) -> bool {
    measured && !muted && (error || warning && strict)
}
pub fn hig_exit(error: bool, fail: bool, skip: bool) -> u8 {
    if error {
        2
    } else if fail {
        1
    } else if skip {
        3
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_cli_hig_exit_v1(error: bool, fail: bool, skip: bool, first: i32) -> i32 {
    match hig_exit(error, fail, skip) {
        2 if first > 1 && first != 3 => first,
        other => other.into(),
    }
}
#[no_mangle]
pub extern "C" fn faber_cli_shared_v1(ios: bool, mac: bool, remaining: bool) -> bool {
    ios && (!mac || remaining)
}
#[no_mangle]
pub extern "C" fn faber_cli_gate_v1(skipped: bool, blocking: bool, mandatory: bool) -> u8 {
    crate::faber_audit_result_v1(skipped.into(), (blocking || mandatory).into())
}
#[no_mangle]
pub extern "C" fn faber_cli_tier_v1(failed: bool, mismatch: bool, skipped: bool) -> u8 {
    crate::audit_workflow::tier_status(failed, mismatch, skipped)
}
pub fn refresh(valid: bool, lower: bool, upper: bool) -> bool {
    valid && lower && upper
}
#[no_mangle]
pub extern "C" fn faber_cli_hig_limit_v1(value: i64, allow_zero: bool) -> bool {
    refresh(true, value >= i64::from(!allow_zero), value <= 500)
}
#[no_mangle]
pub extern "C" fn faber_cli_hig_page_v1(total: usize, offset: usize, limit: usize) -> usize {
    total.saturating_sub(offset).min(limit)
}
#[test]
fn non_pass_cannot_mask_missing_evidence() {
    assert_eq!(faber_cli_aggregate_v1(false, false, false, true, true), 4);
    assert_eq!(faber_cli_audit_exit_v1(4, 1), 0);
    assert_eq!(faber_cli_audit_exit_v1(4, 2), 3);
    assert_eq!(faber_cli_audit_exit_v1(3, 1), 1);
    assert_eq!(faber_cli_gate_v1(false, false, true), 1);
    assert_eq!(faber_cli_hig_page_v1(10, usize::MAX, 500), 0);
    assert!(!faber_cli_hig_limit_v1(0, false));
    assert!(faber_cli_hig_limit_v1(0, true));
}
