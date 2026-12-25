//! Canonical VM stop, pre-launch refusal, and start-failure rollback reducer.
//! Swift executes OS/SQLite side effects strictly according to these plans.

/// Outcome of `runtime.stop(session)`.
pub const STOP_OUTCOME_STOPPED: u8 = 0;
pub const STOP_OUTCOME_DETACHED: u8 = 1;
pub const STOP_OUTCOME_REMOTE_DETACHED: u8 = 2;
pub const STOP_OUTCOME_EXTERNAL_DETACHED: u8 = 3;
pub const STOP_OUTCOME_PHYSICAL_DETACHED: u8 = 4;

/// Status returned by `faber_resource_stop_plan_v1`.
pub const STOP_PLAN_OK: u8 = 0;
pub const STOP_PLAN_REJECT_UNVERIFIED_EXIT: u8 = 1;
pub const STOP_PLAN_REJECT_AMBIGUOUS_RESERVATION: u8 = 2;

/// Error domain tags for `faber_resource_prelaunch_refusal_v1`.
pub const ERR_DOMAIN_UNKNOWN: u8 = 0;
pub const ERR_DOMAIN_GOVERNOR_REFUSAL: u8 = 1;
pub const ERR_DOMAIN_WEB_BROWSER_IDENTITY: u8 = 2;
pub const ERR_DOMAIN_JSON_RPC: u8 = 3;
pub const ERR_DOMAIN_LIVE_RUNTIME: u8 = 4;

/// Rollback classification tags for `faber_resource_start_failure_v1`.
pub const ROLLBACK_NONE: u8 = 0;
pub const ROLLBACK_VERIFIED_GUEST: u8 = 1;
pub const ROLLBACK_VERIFIED_BROWSER: u8 = 2;

/// Action returned by `faber_resource_start_failure_v1`.
pub const START_FAILURE_CONFIRM_BROWSER_EXIT: u8 = 0;
pub const START_FAILURE_RELEASE_PRELAUNCH: u8 = 1;
pub const START_FAILURE_FAIL_LAUNCH: u8 = 2;

/// Action returned by `faber_resource_lima_reuse_v1`.
pub const LIMA_REUSE_REJECT_STATE: u8 = 0;
pub const LIMA_REUSE_RUNNING: u8 = 1;
pub const LIMA_REUSE_START_STOPPED: u8 = 2;
pub const LIMA_REUSE_MISSING_VM_TYPE: u8 = 3;
pub const LIMA_REUSE_REQUIRES_QEMU: u8 = 4;

#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FaberStopPlan {
    pub status: u8,
    pub release_host: bool,
    pub release_legacy_governor: bool,
    pub verified_dead: bool,
    pub detached: bool,
}

#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FaberStartFailurePlan {
    pub action: u8,
    pub confirmed_not_running: bool,
    pub release_host_if_idle: bool,
    pub prelaunch_refusal: bool,
}

/// Decides how `stopUnderOwnershipLock` settles reservations and formats the stop receipt.
#[no_mangle]
pub extern "C" fn faber_resource_stop_plan_v1(
    outcome: u8,
    platform_is_web: bool,
    has_covering_peer: bool,
    match_count: u64,
    record_is_local: bool,
) -> FaberStopPlan {
    let known_outcome = matches!(
        outcome,
        STOP_OUTCOME_STOPPED
            | STOP_OUTCOME_DETACHED
            | STOP_OUTCOME_REMOTE_DETACHED
            | STOP_OUTCOME_EXTERNAL_DETACHED
            | STOP_OUTCOME_PHYSICAL_DETACHED
    );
    if !known_outcome
        || (outcome == STOP_OUTCOME_DETACHED && !platform_is_web && !has_covering_peer)
    {
        return FaberStopPlan {
            status: STOP_PLAN_REJECT_UNVERIFIED_EXIT,
            release_host: false,
            release_legacy_governor: false,
            verified_dead: false,
            detached: true,
        };
    }
    if match_count > 1 {
        return FaberStopPlan {
            status: STOP_PLAN_REJECT_AMBIGUOUS_RESERVATION,
            release_host: false,
            release_legacy_governor: false,
            verified_dead: outcome == STOP_OUTCOME_STOPPED,
            detached: outcome != STOP_OUTCOME_STOPPED,
        };
    }
    let release_host = platform_is_web
        || outcome == STOP_OUTCOME_STOPPED
        || outcome == STOP_OUTCOME_PHYSICAL_DETACHED
        || ((outcome == STOP_OUTCOME_REMOTE_DETACHED || outcome == STOP_OUTCOME_EXTERNAL_DETACHED)
            && !record_is_local);
    FaberStopPlan {
        status: STOP_PLAN_OK,
        release_host,
        release_legacy_governor: match_count == 0 && release_host,
        verified_dead: outcome == STOP_OUTCOME_STOPPED,
        detached: outcome != STOP_OUTCOME_STOPPED,
    }
}

/// Returns `true` ONLY when `(error_domain, error_code)` provably represents a pre-launch
/// refusal before any VM, emulator, or WebDriver process could have been started.
#[no_mangle]
pub extern "C" fn faber_resource_prelaunch_refusal_v1(error_domain: u8, error_code: i32) -> bool {
    match error_domain {
        ERR_DOMAIN_GOVERNOR_REFUSAL => true,
        // WebBrowserIdentityError: 0=driverUnavailable, 1=permissionRequired, 2=nonLoopbackEndpoint
        ERR_DOMAIN_WEB_BROWSER_IDENTITY => matches!(error_code, 0..=2),
        // JSONRPCError: -32602 invalid params, -32601 method not found
        ERR_DOMAIN_JSON_RPC => error_code == -32602 || error_code == -32601,
        // LiveRuntimeError: 0..=8 are pre-launch refusals; 9+ (sessionNotFound, commandFailed, ioFailed) are uncertain
        ERR_DOMAIN_LIVE_RUNTIME => matches!(error_code, 0..=8),
        _ => false,
    }
}

/// Decides how `recordStartFailure` settles a failed launch without discharging warm VMs.
#[no_mangle]
pub extern "C" fn faber_resource_start_failure_v1(
    rollback_kind: u8,
    error_domain: u8,
    error_code: i32,
) -> FaberStartFailurePlan {
    let prelaunch_refusal = faber_resource_prelaunch_refusal_v1(error_domain, error_code);
    let verified_rollback = matches!(
        rollback_kind,
        ROLLBACK_VERIFIED_GUEST | ROLLBACK_VERIFIED_BROWSER
    );
    let confirmed_not_running =
        verified_rollback || (rollback_kind == ROLLBACK_NONE && prelaunch_refusal);
    let action = if rollback_kind == ROLLBACK_VERIFIED_BROWSER {
        START_FAILURE_CONFIRM_BROWSER_EXIT
    } else if rollback_kind == ROLLBACK_NONE && prelaunch_refusal {
        START_FAILURE_RELEASE_PRELAUNCH
    } else {
        START_FAILURE_FAIL_LAUNCH
    };
    FaberStartFailurePlan {
        action,
        confirmed_not_running,
        release_host_if_idle: confirmed_not_running,
        prelaunch_refusal,
    }
}

/// Decides whether an existing Lima guest may be reused, started, or rejected
/// from its observed state and backend metadata.
#[no_mangle]
pub extern "C" fn faber_resource_lima_reuse_v1(
    is_running: bool,
    is_stopped: bool,
    is_paused: bool,
    has_vm_type: bool,
    is_qemu: bool,
    requires_desktop_qemu: bool,
) -> u8 {
    if is_paused || (!is_running && !is_stopped) || (is_running && is_stopped) {
        return LIMA_REUSE_REJECT_STATE;
    }
    if is_running {
        if !requires_desktop_qemu && !has_vm_type {
            return LIMA_REUSE_MISSING_VM_TYPE;
        }
        return LIMA_REUSE_RUNNING;
    }
    if !has_vm_type {
        return LIMA_REUSE_MISSING_VM_TYPE;
    }
    if requires_desktop_qemu && !is_qemu {
        return LIMA_REUSE_REQUIRES_QEMU;
    }
    LIMA_REUSE_START_STOPPED
}

/// Returns `true` when a detach receipt may release the lease and host charge
/// (physical handset detach or remote runner detach). Local simulator/emulator/VM
/// detaches without a covering peer must retain their charge.
#[no_mangle]
pub extern "C" fn faber_resource_detach_refund_v1(
    is_detach: bool,
    is_physical: bool,
    is_remote: bool,
) -> bool {
    !is_detach || is_physical || is_remote
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stop_plan_rejects_unverified_detached_non_web_without_peer() {
        let plan = faber_resource_stop_plan_v1(STOP_OUTCOME_DETACHED, false, false, 1, true);
        assert_eq!(plan.status, STOP_PLAN_REJECT_UNVERIFIED_EXIT);
        assert!(!plan.release_host);
        assert!(!plan.verified_dead);
        assert!(plan.detached);
    }

    #[test]
    fn stop_plan_allows_detached_with_covering_peer_and_retains_local_host() {
        let plan = faber_resource_stop_plan_v1(STOP_OUTCOME_DETACHED, false, true, 1, true);
        assert_eq!(plan.status, STOP_PLAN_OK);
        assert!(!plan.release_host);
        assert!(!plan.release_legacy_governor);
        assert!(!plan.verified_dead);
        assert!(plan.detached);
    }

    #[test]
    fn stop_plan_releases_host_for_web_stopped_or_remote_detached() {
        let web = faber_resource_stop_plan_v1(STOP_OUTCOME_DETACHED, true, false, 1, true);
        assert_eq!(web.status, STOP_PLAN_OK);
        assert!(web.release_host);

        let stopped = faber_resource_stop_plan_v1(STOP_OUTCOME_STOPPED, false, false, 1, true);
        assert_eq!(stopped.status, STOP_PLAN_OK);
        assert!(stopped.release_host);
        assert!(stopped.verified_dead);
        assert!(!stopped.detached);

        let remote =
            faber_resource_stop_plan_v1(STOP_OUTCOME_REMOTE_DETACHED, false, false, 1, false);
        assert_eq!(remote.status, STOP_PLAN_OK);
        assert!(remote.release_host);

        let local_remote_detached =
            faber_resource_stop_plan_v1(STOP_OUTCOME_REMOTE_DETACHED, false, false, 1, true);
        assert_eq!(local_remote_detached.status, STOP_PLAN_OK);
        assert!(!local_remote_detached.release_host);

        let external =
            faber_resource_stop_plan_v1(STOP_OUTCOME_EXTERNAL_DETACHED, false, false, 1, false);
        assert_eq!(external.status, STOP_PLAN_OK);
        assert!(external.release_host);
        assert!(!external.verified_dead);
        assert!(external.detached);

        let local_external =
            faber_resource_stop_plan_v1(STOP_OUTCOME_EXTERNAL_DETACHED, false, false, 1, true);
        assert_eq!(local_external.status, STOP_PLAN_OK);
        assert!(!local_external.release_host);
        assert!(!local_external.release_legacy_governor);

        // match_count == 0 MUST NOT release legacy governor reservation while local guest is detached.
        let legacy_local_ext =
            faber_resource_stop_plan_v1(STOP_OUTCOME_EXTERNAL_DETACHED, false, false, 0, true);
        assert_eq!(legacy_local_ext.status, STOP_PLAN_OK);
        assert!(!legacy_local_ext.release_host);
        assert!(!legacy_local_ext.release_legacy_governor);

        let legacy_local_rem =
            faber_resource_stop_plan_v1(STOP_OUTCOME_REMOTE_DETACHED, false, false, 0, true);
        assert_eq!(legacy_local_rem.status, STOP_PLAN_OK);
        assert!(!legacy_local_rem.release_host);
        assert!(!legacy_local_rem.release_legacy_governor);

        let legacy_peer_detached =
            faber_resource_stop_plan_v1(STOP_OUTCOME_DETACHED, false, true, 0, true);
        assert_eq!(legacy_peer_detached.status, STOP_PLAN_OK);
        assert!(!legacy_peer_detached.release_host);
        assert!(!legacy_peer_detached.release_legacy_governor);

        // Confirmed non-local remote/external detach and web detach may release legacy governor.
        let legacy_remote =
            faber_resource_stop_plan_v1(STOP_OUTCOME_REMOTE_DETACHED, false, false, 0, false);
        assert_eq!(legacy_remote.status, STOP_PLAN_OK);
        assert!(legacy_remote.release_host);
        assert!(legacy_remote.release_legacy_governor);

        let legacy_web =
            faber_resource_stop_plan_v1(STOP_OUTCOME_DETACHED, true, false, 0, true);
        assert_eq!(legacy_web.status, STOP_PLAN_OK);
        assert!(legacy_web.release_host);
        assert!(legacy_web.release_legacy_governor);

        let physical =
            faber_resource_stop_plan_v1(STOP_OUTCOME_PHYSICAL_DETACHED, false, false, 1, true);
        assert_eq!(physical.status, STOP_PLAN_OK);
        assert!(physical.release_host);
        assert!(!physical.release_legacy_governor);
        assert!(!physical.verified_dead);
        assert!(physical.detached);

        let legacy_physical =
            faber_resource_stop_plan_v1(STOP_OUTCOME_PHYSICAL_DETACHED, false, false, 0, true);
        assert_eq!(legacy_physical.status, STOP_PLAN_OK);
        assert!(legacy_physical.release_host);
        assert!(legacy_physical.release_legacy_governor);
        assert!(!legacy_physical.verified_dead);
        assert!(legacy_physical.detached);

        let ambig_physical =
            faber_resource_stop_plan_v1(STOP_OUTCOME_PHYSICAL_DETACHED, false, false, 2, true);
        assert_eq!(ambig_physical.status, STOP_PLAN_REJECT_AMBIGUOUS_RESERVATION);
        assert!(!ambig_physical.release_host);
        assert!(!ambig_physical.release_legacy_governor);
        assert!(!ambig_physical.verified_dead);
        assert!(ambig_physical.detached);

        let unknown = faber_resource_stop_plan_v1(5, true, true, 1, false);
        assert_eq!(unknown.status, STOP_PLAN_REJECT_UNVERIFIED_EXIT);
        assert!(!unknown.release_host);
        assert!(!unknown.verified_dead);
        assert!(unknown.detached);
    }

    #[test]
    fn stop_plan_rejects_ambiguous_and_handles_legacy_zero_matches() {
        let ambig = faber_resource_stop_plan_v1(STOP_OUTCOME_STOPPED, false, false, 2, true);
        assert_eq!(ambig.status, STOP_PLAN_REJECT_AMBIGUOUS_RESERVATION);

        let legacy = faber_resource_stop_plan_v1(STOP_OUTCOME_STOPPED, false, false, 0, true);
        assert_eq!(legacy.status, STOP_PLAN_OK);
        assert!(legacy.release_legacy_governor);
    }

    #[test]
    fn prelaunch_refusal_matrix() {
        assert!(faber_resource_prelaunch_refusal_v1(ERR_DOMAIN_GOVERNOR_REFUSAL, 0));
        assert!(faber_resource_prelaunch_refusal_v1(ERR_DOMAIN_WEB_BROWSER_IDENTITY, 0));
        assert!(faber_resource_prelaunch_refusal_v1(ERR_DOMAIN_WEB_BROWSER_IDENTITY, 2));
        assert!(!faber_resource_prelaunch_refusal_v1(ERR_DOMAIN_WEB_BROWSER_IDENTITY, 3));
        assert!(faber_resource_prelaunch_refusal_v1(ERR_DOMAIN_JSON_RPC, -32602));
        assert!(faber_resource_prelaunch_refusal_v1(ERR_DOMAIN_JSON_RPC, -32601));
        assert!(!faber_resource_prelaunch_refusal_v1(ERR_DOMAIN_JSON_RPC, -32000));
        assert!(faber_resource_prelaunch_refusal_v1(ERR_DOMAIN_LIVE_RUNTIME, 0));
        assert!(faber_resource_prelaunch_refusal_v1(ERR_DOMAIN_LIVE_RUNTIME, 8));
        assert!(!faber_resource_prelaunch_refusal_v1(ERR_DOMAIN_LIVE_RUNTIME, 9));
        assert!(!faber_resource_prelaunch_refusal_v1(ERR_DOMAIN_UNKNOWN, 0));
    }

    #[test]
    fn start_failure_plans_preserve_warm_vm_on_browser_rollback_and_prelaunch() {
        let browser =
            faber_resource_start_failure_v1(ROLLBACK_VERIFIED_BROWSER, ERR_DOMAIN_LIVE_RUNTIME, 10);
        assert_eq!(browser.action, START_FAILURE_CONFIRM_BROWSER_EXIT);
        assert!(browser.confirmed_not_running);

        let prelaunch =
            faber_resource_start_failure_v1(ROLLBACK_NONE, ERR_DOMAIN_GOVERNOR_REFUSAL, 0);
        assert_eq!(prelaunch.action, START_FAILURE_RELEASE_PRELAUNCH);
        assert!(prelaunch.prelaunch_refusal);
        assert!(prelaunch.confirmed_not_running);

        let guest_rb =
            faber_resource_start_failure_v1(ROLLBACK_VERIFIED_GUEST, ERR_DOMAIN_LIVE_RUNTIME, 10);
        assert_eq!(guest_rb.action, START_FAILURE_FAIL_LAUNCH);
        assert!(guest_rb.confirmed_not_running);
        assert!(guest_rb.release_host_if_idle);

        let uncertain =
            faber_resource_start_failure_v1(ROLLBACK_NONE, ERR_DOMAIN_LIVE_RUNTIME, 10);
        assert_eq!(uncertain.action, START_FAILURE_FAIL_LAUNCH);
        assert!(!uncertain.confirmed_not_running);
        assert!(!uncertain.release_host_if_idle);

        let unknown_rb = faber_resource_start_failure_v1(3, ERR_DOMAIN_LIVE_RUNTIME, 10);
        assert_eq!(unknown_rb.action, START_FAILURE_FAIL_LAUNCH);
        assert!(!unknown_rb.confirmed_not_running);
        assert!(!unknown_rb.release_host_if_idle);

        let unknown_rb_prelaunch =
            faber_resource_start_failure_v1(99, ERR_DOMAIN_GOVERNOR_REFUSAL, 0);
        assert_eq!(unknown_rb_prelaunch.action, START_FAILURE_FAIL_LAUNCH);
        assert!(!unknown_rb_prelaunch.confirmed_not_running);
        assert!(!unknown_rb_prelaunch.release_host_if_idle);
    }

    #[test]
    fn lima_reuse_enforces_state_and_qemu_backend_eligibility() {
        // Running states
        assert_eq!(
            faber_resource_lima_reuse_v1(true, false, false, true, true, true),
            LIMA_REUSE_RUNNING
        );
        assert_eq!(
            faber_resource_lima_reuse_v1(true, false, false, true, false, false),
            LIMA_REUSE_RUNNING
        );
        assert_eq!(
            faber_resource_lima_reuse_v1(true, false, false, false, false, false),
            LIMA_REUSE_MISSING_VM_TYPE
        );
        assert_eq!(
            faber_resource_lima_reuse_v1(true, false, false, false, false, true),
            LIMA_REUSE_RUNNING
        );
        // Stopped states
        assert_eq!(
            faber_resource_lima_reuse_v1(false, true, false, true, true, true),
            LIMA_REUSE_START_STOPPED
        );
        assert_eq!(
            faber_resource_lima_reuse_v1(false, true, false, true, false, false),
            LIMA_REUSE_START_STOPPED
        );
        assert_eq!(
            faber_resource_lima_reuse_v1(false, true, false, false, false, true),
            LIMA_REUSE_MISSING_VM_TYPE
        );
        assert_eq!(
            faber_resource_lima_reuse_v1(false, true, false, false, false, false),
            LIMA_REUSE_MISSING_VM_TYPE
        );
        assert_eq!(
            faber_resource_lima_reuse_v1(false, true, false, true, false, true),
            LIMA_REUSE_REQUIRES_QEMU
        );
        // Paused, unknown, and conflicting states fail closed
        assert_eq!(
            faber_resource_lima_reuse_v1(false, false, true, true, true, true),
            LIMA_REUSE_REJECT_STATE
        );
        assert_eq!(
            faber_resource_lima_reuse_v1(false, false, false, true, true, true),
            LIMA_REUSE_REJECT_STATE
        );
        assert_eq!(
            faber_resource_lima_reuse_v1(true, true, false, true, true, true),
            LIMA_REUSE_REJECT_STATE
        );
        assert_eq!(
            faber_resource_lima_reuse_v1(true, false, true, true, true, true),
            LIMA_REUSE_REJECT_STATE
        );
    }

    #[test]
    fn detach_refund_allows_only_physical_or_remote_detaches() {
        assert!(faber_resource_detach_refund_v1(false, false, false));
        assert!(faber_resource_detach_refund_v1(false, true, false));
        assert!(faber_resource_detach_refund_v1(false, false, true));
        assert!(faber_resource_detach_refund_v1(false, true, true));
        assert!(!faber_resource_detach_refund_v1(true, false, false));
        assert!(faber_resource_detach_refund_v1(true, true, false));
        assert!(faber_resource_detach_refund_v1(true, false, true));
        assert!(faber_resource_detach_refund_v1(true, true, true));
    }
}
