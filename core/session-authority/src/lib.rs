//! Pure zero-float implementation of Rattle T2-3 `session_lease_host_isolation` (`#2865`).
//!
//! Covers three cohesive sub-machines:
//! - A: Host isolation and non-sticky `allowHostWindow` authority reset
//! - B: Single-writer lease lifecycle, fencing epochs, overflow-safe resources, and wall projection
//! - C: Idempotent CAS publication verification and absorbing `SEALED` review state machine

/// Sub-machine A: `0` = Deny, `1` = Guest, `2` = Remote, `3` = Host.
/// `target_kind`: `0` = Guest, `1` = Remote, `2` = HostBound, `3` = GuestMissing.
#[allow(clippy::too_many_arguments)]
pub fn host_authority_decision(
    op_mutates: u64,
    target_kind: u64,
    session_meta_allow_host: u64,
    req_explicit_host_consent: u64,
    authority_permits: u64,
    current_gen: u64,
    req_gen: u64,
    revoked: u64,
) -> u64 {
    if revoked != 0 || current_gen == 0 || req_gen != current_gen {
        0
    } else if authority_permits != 1
        || op_mutates > 1
        || session_meta_allow_host > 1
        || req_explicit_host_consent > 1
    {
        0
    } else if target_kind == 0 {
        1
    } else if target_kind == 1 {
        2
    } else if target_kind == 2 {
        if req_explicit_host_consent == 1 {
            3
        } else {
            0
        }
    } else {
        0
    }
}

/// Non-sticky reset invariant: never carries over `prev_meta_allow_host`.
pub fn next_session_allow_host(_prev_meta_allow_host: u64, req_explicit_host_consent: u64) -> u64 {
    if req_explicit_host_consent == 1 {
        1
    } else {
        0
    }
}

/// Exact lease expiry boundary: expired iff `now_ts >= expires_at`.
pub fn lease_expired(now_ts: u64, expires_at: u64) -> u64 {
    if now_ts >= expires_at {
        1
    } else {
        0
    }
}

/// Sub-machine B: single-writer lease lifecycle transition.
/// `state`: `0` = Absent, `1` = Reserved, `2` = Starting, `3` = Ready, `4` = Stopping, `5` = Recovering.
/// `op`: `0` = Reserve, `1` = Start, `2` = MarkReady, `3` = Renew, `4` = Stop, `5` = FinishStop,
///       `6` = BeginRecover, `7` = CompleteRecover.
/// Returns `0..=5` state, `6` stale/wrong owner, `7` expired, `8` writer conflict,
/// `9` invalid transition, `10..=12` committed state with wall-projection warning.
#[allow(clippy::too_many_arguments)]
pub fn lease_transition(
    state: u64,
    op: u64,
    owner_matches: u64,
    gen_matches: u64,
    now_ts: u64,
    expires_at: u64,
    has_active_writer: u64,
    wall_proj_ok: u64,
) -> u64 {
    if state > 5 || op > 7 {
        9
    } else if op == 0 {
        if state != 0 {
            9
        } else if has_active_writer != 0 {
            8
        } else if wall_proj_ok == 1 {
            1
        } else {
            10
        }
    } else if op == 1 {
        if state != 1 {
            9
        } else if owner_matches != 1 || gen_matches != 1 {
            6
        } else if now_ts >= expires_at {
            7
        } else if wall_proj_ok == 1 {
            2
        } else {
            11
        }
    } else if op == 2 {
        if state != 2 {
            9
        } else if owner_matches != 1 || gen_matches != 1 {
            6
        } else if now_ts >= expires_at {
            7
        } else if wall_proj_ok == 1 {
            3
        } else {
            12
        }
    } else if op == 3 {
        if state == 0 || state > 3 {
            9
        } else if owner_matches != 1 || gen_matches != 1 {
            6
        } else if now_ts >= expires_at {
            7
        } else {
            state
        }
    } else if op == 4 {
        if state == 0 || state > 3 {
            9
        } else if owner_matches != 1 {
            6
        } else if gen_matches != 1 {
            6
        } else {
            4
        }
    } else if op == 5 {
        if state != 4 {
            9
        } else if owner_matches != 1 || gen_matches != 1 {
            6
        } else {
            0
        }
    } else if op == 6 {
        if state < 2 {
            9
        } else {
            5
        }
    } else if state != 5 {
        9
    } else if owner_matches != 1 || gen_matches != 1 {
        6
    } else {
        0
    }
}

/// Overflow-free resource reservation:
/// `0` = invalid state, `1` = insufficient capacity, `2` = reserve ok.
pub fn resource_reserve(capacity: u64, reserved: u64, allocated: u64, request: u64) -> u64 {
    if reserved > capacity {
        0
    } else if allocated > capacity {
        0
    } else if reserved > capacity - allocated {
        0
    } else if request == 0 {
        0
    } else if request > capacity - (reserved + allocated) {
        1
    } else {
        2
    }
}

/// Wall JSON projection failure never rolls back a committed DB session transition.
/// `0` = uncommitted absent, `1` = committed projected, `2` = committed wall warn.
pub fn wall_proj_commit_state(db_committed: u64, db_next_state: u64, wall_proj_ok: u64) -> u64 {
    if db_committed != 1 {
        0
    } else if db_next_state == 0 {
        0
    } else if wall_proj_ok == 1 {
        1
    } else {
        2
    }
}

/// Sub-machine C: idempotent CAS gate.
/// `prev_state`: `0` = Unseen, `1` = Prepared, `2` = EffectPending, `3` = Committed,
///               `4` = Failed, `5` = Indeterminate.
/// Returns `0` proceed, `1` replay receipt, `2` idempotency conflict, `3` dry-run noop,
/// `4` stale base rev, `5` in-flight/indeterminate, `6` invalid state.
pub fn cas_idempotency_gate(
    key_seen: u64,
    prev_state: u64,
    input_digest_matches: u64,
    dry_run: u64,
    base_rev: u64,
    current_rev: u64,
) -> u64 {
    if prev_state > 5 || key_seen > 1 || input_digest_matches > 1 || dry_run > 1 {
        6
    } else if dry_run == 1 {
        3
    } else if key_seen == 1 {
        if input_digest_matches == 0 {
            2
        } else if prev_state == 3 {
            1
        } else if prev_state == 2 || prev_state == 5 {
            5
        } else if base_rev == 0 || base_rev != current_rev {
            4
        } else {
            0
        }
    } else if base_rev == 0 || base_rev != current_rev {
        4
    } else {
        0
    }
}

/// CAS commit verification:
/// `0` = fail preserve prior, `1` = indeterminate non-atomic, `2` = commit ok.
pub fn cas_commit_verify(
    candidate_exists: u64,
    stored_digest: u64,
    computed_digest: u64,
    receipt_digest: u64,
    external_atomic: u64,
) -> u64 {
    if candidate_exists != 1 {
        0
    } else if stored_digest == 0 || computed_digest == 0 || receipt_digest == 0 {
        0
    } else if stored_digest != computed_digest {
        0
    } else if receipt_digest != stored_digest {
        0
    } else if external_atomic != 1 {
        1
    } else {
        2
    }
}

/// Review state machine: `cur_state` `0` = Draft, `1` = InReview, `2` = Sealed.
/// `event`: `0` = OpenReview, `1` = AddFinding, `2` = PassSeal, `3` = Block.
/// Returns `0..=2` state, `3` sealed absorbing, `4` unresolved blocking,
/// `5` non-monotonic finding ID, `6` invalid.
pub fn review_seal_transition(
    cur_state: u64,
    event: u64,
    blocking_unresolved: u64,
    blocking_waived_unauth: u64,
    next_finding_id: u64,
    last_finding_id: u64,
) -> u64 {
    if cur_state > 2 || event > 3 {
        6
    } else if cur_state == 2 {
        3
    } else if event == 0 {
        if cur_state == 0 {
            1
        } else {
            6
        }
    } else if event == 1 {
        if cur_state != 1 {
            6
        } else if next_finding_id <= last_finding_id {
            5
        } else {
            1
        }
    } else if event == 2 {
        if cur_state != 1 {
            6
        } else if blocking_unresolved != 0 {
            4
        } else if blocking_waived_unauth != 0 {
            4
        } else {
            2
        }
    } else if cur_state == 1 {
        1
    } else {
        6
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decisive_counterexamples_hold() {
        // Sticky allowHostWindow metadata never escalates without explicit request consent.
        assert_eq!(host_authority_decision(1, 2, 1, 0, 1, 1, 1, 0), 0);
        assert_eq!(next_session_allow_host(1, 0), 0);
        // GuestMissing never elevates to Host.
        assert_eq!(host_authority_decision(0, 3, 1, 1, 1, 1, 1, 0), 0);
        // Missing CAS bytes or mismatched receipt digest cannot commit.
        assert_eq!(cas_commit_verify(0, 1, 1, 1, 1), 0);
        assert_eq!(cas_commit_verify(1, 2, 1, 2, 1), 0);
        // Stale generation stop rejected.
        assert_eq!(lease_transition(3, 4, 1, 0, 5, 10, 1, 1), 6);
        // Wall projection failure preserves committed session with warning.
        assert_eq!(wall_proj_commit_state(1, 3, 0), 2);
        // Sealed review strictly absorbing.
        assert_eq!(review_seal_transition(2, 0, 0, 0, 2, 1), 3);
        // Overflow safety on u64::MAX.
        assert_eq!(resource_reserve(u64::MAX, u64::MAX - 1, 2, 1), 0);
        assert_eq!(resource_reserve(u64::MAX, u64::MAX - 2, 1, 1), 2);
        assert_eq!(resource_reserve(u64::MAX, u64::MAX - 2, 1, 2), 1);
    }
}
