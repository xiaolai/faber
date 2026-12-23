//! Pure zero-float implementation of Rattle T2-1 `evidence_verdict_lattice` (`#2865`).
//!
//! Governs evidence admissibility, source-class guards, TTL freshness decay,
//! flat conservative verdict join, Kleene K3 conjunction, observer independence,
//! retry honesty, and stuttering-insensitive projected trace equivalence.

pub const SOURCE_REQUESTED_ECHO: u64 = 0;
pub const SOURCE_ACTION_ACK: u64 = 1;
pub const SOURCE_POSTURE_LOOKUP: u64 = 2;
pub const SOURCE_CAPTURE_ONLY: u64 = 3;
pub const SOURCE_ACCESSIBILITY_DOM: u64 = 4;
pub const SOURCE_APP_STATE_PROBE: u64 = 5;
pub const SOURCE_DURABLE_READBACK: u64 = 6;
pub const SOURCE_MEASURED_VISUAL: u64 = 7;

pub const ASSERTION_BEHAVIORAL_OUTCOME: u64 = 0;
pub const ASSERTION_PERSISTENCE_STATE: u64 = 1;
pub const ASSERTION_VISUAL_LAYOUT: u64 = 2;

pub const VERDICT_PASS: u64 = 0;
pub const VERDICT_FAIL: u64 = 1;
pub const VERDICT_INCONCLUSIVE: u64 = 2;
pub const VERDICT_FAIL_QUARANTINED: u64 = 3;

/// Evidence acceptance check (`0..=5`; `5` = accepted).
/// Rejects echo, ack, posture lookup, and capture-only sources for behavioral outcomes,
/// enforces `DurableReadback` for persistence, and requires `AccessibilityDOM` or
/// `MeasuredVisual` for visual layout assertions.
pub fn evidence_accept(
    identity_match: u64,
    seq_gt_fence: u64,
    payload_valid: u64,
    build_match: u64,
    source_class: u64,
    assertion_kind: u64,
) -> u64 {
    if identity_match != 1 {
        0
    } else if build_match != 1 {
        0
    } else if seq_gt_fence != 1 {
        1
    } else if payload_valid != 1 {
        2
    } else if source_class > 7 {
        3
    } else if assertion_kind > 2 {
        3
    } else if source_class <= 3 {
        4
    } else if assertion_kind == 1 {
        if source_class == 6 {
            5
        } else {
            4
        }
    } else if assertion_kind == 2 {
        if source_class == 4 || source_class == 7 {
            5
        } else {
            4
        }
    } else {
        5
    }
}

/// Freshness / TTL decay check:
/// `0` = invalid receipt, `1` = inconclusive clock, `2` = inconclusive expired, `3` = fresh valid.
pub fn evidence_freshness(
    receipt_valid: u64,
    now_ts: u64,
    expires_at: u64,
    clock_valid: u64,
) -> u64 {
    if receipt_valid != 1 {
        0
    } else if clock_valid != 1 {
        1
    } else if expires_at == 0 {
        2
    } else if now_ts >= expires_at {
        2
    } else {
        3
    }
}

/// Flat conservative join for conflicting observations on the same assertion.
/// `0` = Pass, `1` = Fail, `2` = Inconclusive (top element).
pub fn verdict_join(a: u64, b: u64) -> u64 {
    if a == 0 {
        if b == 0 {
            0
        } else {
            2
        }
    } else if a == 1 {
        if b == 1 {
            1
        } else {
            2
        }
    } else {
        2
    }
}

/// Kleene K3 conjunction across distinct mandatory assertions.
/// Fail dominates Inconclusive; Pass requires both Pass.
pub fn verdict_conj(a: u64, b: u64) -> u64 {
    if a > 2 || b > 2 {
        2
    } else if a == 1 || b == 1 {
        1
    } else if a == 2 || b == 2 {
        2
    } else {
        0
    }
}

/// Observer independence reconciliation.
/// Disagreement or any non-final status yields `Inconclusive` (`2`).
pub fn observer_reconcile(primary_status: u64, independent_status: u64) -> u64 {
    if primary_status > 6 || independent_status > 6 {
        2
    } else if primary_status == 0 {
        if independent_status == 0 {
            0
        } else {
            2
        }
    } else if primary_status == 1 {
        if independent_status == 1 {
            1
        } else {
            2
        }
    } else {
        2
    }
}

/// Retry summary verdict: `0` = Pass, `1` = Fail, `2` = Inconclusive, `3` = FailQuarantined.
/// Majority vote can never turn mixed Pass + Fail into Pass.
#[allow(clippy::too_many_arguments)]
pub fn retry_verdict(
    attempt_count: u64,
    mandatory_assertions: u64,
    has_pass: u64,
    has_fail: u64,
    has_inconclusive: u64,
    has_cancelled: u64,
    has_infra: u64,
    quarantine_signed: u64,
) -> u64 {
    if attempt_count == 0 {
        2
    } else if mandatory_assertions == 0 {
        2
    } else if has_pass > 1
        || has_fail > 1
        || has_inconclusive > 1
        || has_cancelled > 1
        || has_infra > 1
        || quarantine_signed > 1
    {
        2
    } else if has_cancelled == 1 || has_infra == 1 || has_inconclusive == 1 {
        2
    } else if has_pass == 1 {
        if has_fail == 1 {
            if quarantine_signed == 1 {
                3
            } else {
                2
            }
        } else {
            0
        }
    } else if has_fail == 1 {
        1
    } else {
        2
    }
}

/// Retry eligibility: `0` = deny retry, `1` = allow retry.
/// Non-idempotent steps never auto-retry after ambiguous acknowledgement.
pub fn retry_allow(
    is_idempotent: u64,
    prev_ack_ambiguous: u64,
    attempt_num: u64,
    max_attempts: u64,
    cancelled: u64,
) -> u64 {
    if cancelled != 0 || max_attempts == 0 || attempt_num >= max_attempts {
        0
    } else if is_idempotent > 1 || prev_ack_ambiguous > 1 {
        0
    } else if is_idempotent == 0 {
        if prev_ack_ambiguous == 1 {
            0
        } else {
            1
        }
    } else {
        1
    }
}

/// Projected single-step trace equivalence:
/// `0` = not equiv, `1` = equiv, `2` = deny invalid flag, `3` = deny required ignored.
/// Required events can never enter the ignorable stutter set.
pub fn trace_equiv_check(
    ev_a: u64,
    ev_b: u64,
    req_a: u64,
    req_b: u64,
    ignorable_a: u64,
    ignorable_b: u64,
) -> u64 {
    if req_a > 1 || req_b > 1 || ignorable_a > 1 || ignorable_b > 1 {
        2
    } else if req_a == 1 {
        if ignorable_a == 1 {
            3
        } else if req_b == 1 {
            if ignorable_b == 1 {
                3
            } else if ev_a == 0 || ev_b == 0 {
                2
            } else if ev_a == ev_b {
                1
            } else {
                0
            }
        } else if ev_a == 0 {
            2
        } else {
            let pb = if ignorable_b == 1 { 0 } else { ev_b };
            if ev_a == pb {
                1
            } else {
                0
            }
        }
    } else if req_b == 1 {
        if ignorable_b == 1 {
            3
        } else if ev_b == 0 {
            2
        } else {
            let pa = if ignorable_a == 1 { 0 } else { ev_a };
            if pa == ev_b {
                1
            } else {
                0
            }
        }
    } else {
        let pa = if ignorable_a == 1 { 0 } else { ev_a };
        let pb = if ignorable_b == 1 { 0 } else { ev_b };
        if pa == pb {
            1
        } else {
            0
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decisive_counterexamples_hold() {
        // Fake two-pane posture lookup rejected.
        assert_eq!(
            evidence_accept(1, 1, 1, 1, SOURCE_POSTURE_LOOKUP, ASSERTION_BEHAVIORAL_OUTCOME),
            4
        );
        // CaptureOnly cannot satisfy persistence.
        assert_eq!(
            evidence_accept(1, 1, 1, 1, SOURCE_CAPTURE_ONLY, ASSERTION_PERSISTENCE_STATE),
            4
        );
        // Cross-build reuse rejected even with DurableReadback.
        assert_eq!(
            evidence_accept(1, 1, 1, 0, SOURCE_DURABLE_READBACK, ASSERTION_PERSISTENCE_STATE),
            0
        );
        // Retry majority vote [Fail, Pass, Pass] yields Inconclusive without quarantine.
        assert_eq!(retry_verdict(3, 1, 1, 1, 0, 0, 0, 0), VERDICT_INCONCLUSIVE);
        assert_eq!(retry_verdict(3, 1, 1, 1, 0, 0, 0, 1), VERDICT_FAIL_QUARANTINED);
        // Zero mandatory assertions never pass.
        assert_eq!(retry_verdict(1, 0, 1, 0, 0, 0, 0, 0), VERDICT_INCONCLUSIVE);
        // Required event cannot be ignored.
        assert_eq!(trace_equiv_check(1, 2, 1, 1, 1, 0), 3);
        // TTL exact boundary.
        assert_eq!(evidence_freshness(1, 9, 10, 1), 3);
        assert_eq!(evidence_freshness(1, 10, 10, 1), 2);
        // Non-idempotent retry blocked after ambiguous ack.
        assert_eq!(retry_allow(0, 1, 0, 3, 0), 0);
        assert_eq!(retry_allow(1, 1, 0, 3, 0), 1);
    }

    #[test]
    fn lattice_algebra_laws_hold() {
        for a in 0..=2 {
            assert_eq!(verdict_join(a, a), a);
            assert_eq!(verdict_conj(a, a), a);
            for b in 0..=2 {
                assert_eq!(verdict_join(a, b), verdict_join(b, a));
                assert_eq!(verdict_conj(a, b), verdict_conj(b, a));
                for c in 0..=2 {
                    assert_eq!(
                        verdict_join(verdict_join(a, b), c),
                        verdict_join(a, verdict_join(b, c))
                    );
                    assert_eq!(
                        verdict_conj(verdict_conj(a, b), c),
                        verdict_conj(a, verdict_conj(b, c))
                    );
                }
            }
        }
    }
}
