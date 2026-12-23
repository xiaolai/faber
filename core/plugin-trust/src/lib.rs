//! Pure zero-float implementation of Rattle T2-4 `extension_admission_abi` (`#2865`).
//!
//! Unifies `auto_match` and `explicit_select` behind one fail-closed admission gate,
//! Merkle digest pinning, magic/ABI compatibility checks, TOCTOU warm-worker eviction,
//! sandbox lattice monotonicity, and absorbing single terminal request outcomes.

/// Unified bundle trust gate (`entry_mode`: `0` = auto_match, `1` = explicit_select).
/// Returns `0` invalid mode, `1` ambiguous binding, `2` digest mismatch, `3` revoked,
/// `4` bad magic, `5` ABI incompatible, `6` trusted identity validated.
#[allow(clippy::too_many_arguments)]
pub fn extension_bundle_trust(
    entry_mode: u64,
    single_binding: u64,
    merkle_match: u64,
    revoked: u64,
    magic_ok: u64,
    abi_ver: u64,
    min_abi: u64,
    max_abi: u64,
) -> u64 {
    if entry_mode > 1 {
        0
    } else if single_binding != 1 {
        1
    } else if merkle_match != 1 {
        2
    } else if revoked != 0 {
        3
    } else if magic_ok != 1 {
        4
    } else if min_abi == 0 || max_abi == 0 || min_abi > max_abi || abi_ver < min_abi {
        5
    } else if abi_ver > max_abi {
        5
    } else {
        6
    }
}

/// Capability subset and isolation gate:
/// `0` untrusted, `1` invalid cap, `2` cap escalation, `3` isolation fail, `4` authorized isolated.
#[allow(clippy::too_many_arguments)]
pub fn extension_sandbox_allow(
    trust_state: u64,
    req_read: u64,
    req_write: u64,
    req_net: u64,
    grant_read: u64,
    grant_write: u64,
    grant_net: u64,
    isolation_ok: u64,
) -> u64 {
    if trust_state != 6 {
        0
    } else if req_read > 1
        || req_write > 1
        || req_net > 1
        || grant_read > 1
        || grant_write > 1
        || grant_net > 1
    {
        1
    } else if req_read > grant_read {
        2
    } else if req_write > grant_write {
        2
    } else if req_net > grant_net {
        2
    } else if isolation_ok != 1 {
        3
    } else {
        4
    }
}

/// Invocation budget, read-only enforcement, and bounded in-flight guard:
/// `0` not isolated, `1` read-only mutation, `2` in-flight full, `3` budget denied, `4` allow invoke.
pub fn extension_invoke_allow(
    sandbox_state: u64,
    op_is_mutating: u64,
    grant_write: u64,
    in_flight: u64,
    max_in_flight: u64,
    budget_ok: u64,
) -> u64 {
    if sandbox_state != 4 {
        0
    } else if op_is_mutating > 1 || grant_write > 1 {
        1
    } else if op_is_mutating == 1 && grant_write != 1 {
        1
    } else if max_in_flight == 0 || in_flight >= max_in_flight {
        2
    } else if budget_ok != 1 {
        3
    } else {
        4
    }
}

/// Immediate TOCTOU worker eviction: `0` no worker, `1` evict and deny, `2` reuse ok.
pub fn worker_pool_evict(
    warm_worker_present: u64,
    bundle_digest_match: u64,
    revoked: u64,
    abi_compatible: u64,
) -> u64 {
    if warm_worker_present != 1 {
        0
    } else if bundle_digest_match != 1 {
        1
    } else if revoked != 0 {
        1
    } else if abi_compatible != 1 {
        1
    } else {
        2
    }
}

/// Absorbing single terminal outcome:
/// `cur_state`: `0` InFlight, `1` Response, `2` Error, `3` Timeout, `4` Crash, `5` RejectedResponse.
/// `event`: `0` ResponseEvent, `1` ErrorEvent, `2` TimeoutEvent, `3` CrashEvent.
pub fn request_terminal_transition(
    cur_state: u64,
    event: u64,
    req_id_matches: u64,
    schema_valid: u64,
    size_ok: u64,
) -> u64 {
    if cur_state > 5 {
        5
    } else if cur_state != 0 {
        cur_state
    } else if event == 1 {
        2
    } else if event == 2 {
        3
    } else if event == 3 {
        4
    } else if event > 3 {
        5
    } else if req_id_matches != 1 || schema_valid != 1 || size_ok != 1 {
        5
    } else {
        1
    }
}

/// Only validated `Response` (`1`) may authorize downstream CAS commit or receipt mint.
pub fn host_response_commit(req_state: u64) -> u64 {
    if req_state == 1 {
        1
    } else {
        0
    }
}

/// Sandbox lattice monotonicity (`T0 = 0 < T1 = 1 < T2 = 2`).
pub fn sandbox_monotonic(parent_tier: u64, child_tier: u64) -> u64 {
    if parent_tier > 2 {
        0
    } else if child_tier > parent_tier {
        0
    } else {
        1
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decisive_counterexamples_hold() {
        // Explicit selection of digest-mismatched blade denied before spawn.
        assert_eq!(extension_bundle_trust(1, 1, 0, 0, 1, 1, 1, 2), 2);
        // Unknown ABI version and bad magic fail closed.
        assert_eq!(extension_bundle_trust(0, 1, 1, 0, 1, 3, 1, 2), 5);
        assert_eq!(extension_bundle_trust(1, 1, 1, 0, 0, 1, 1, 2), 4);
        // Auto-match and explicit-select share identical verdict.
        assert_eq!(
            extension_bundle_trust(0, 1, 1, 0, 1, 2, 1, 2),
            extension_bundle_trust(1, 1, 1, 0, 1, 2, 1, 2)
        );
        // Warm worker revoked triggers immediate eviction.
        assert_eq!(worker_pool_evict(1, 1, 1, 1), 1);
        // Late response after Timeout stays Timeout.
        assert_eq!(request_terminal_transition(3, 0, 1, 1, 1), 3);
        // Rejected response never commits CAS.
        assert_eq!(host_response_commit(5), 0);
        assert_eq!(host_response_commit(1), 1);
        // Child privilege escalation denied.
        assert_eq!(sandbox_monotonic(1, 2), 0);
        assert_eq!(sandbox_monotonic(2, 1), 1);
    }
}
