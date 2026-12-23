//! Pure zero-float implementation of Rattle T2-2 `capability_coverage_algebra` (`#2865`).
//!
//! Enforces total disjoint coverage partition (`R = P ⊔ F ⊔ G ⊔ D ⊔ U`), non-empty
//! denominators, unexpired waivers, distinct strict vs exception-bearing release gates,
//! degradation ratchet, `XPL-003` real-ledger replacement, and directional parity symmetry.

pub const COMMITMENT_REQUIRED: u64 = 0;
pub const COMMITMENT_OPTIONAL: u64 = 1;
pub const COMMITMENT_EXCLUDED: u64 = 2;

pub const DECLARED_NATIVE: u64 = 0;
pub const DECLARED_EQUIVALENT: u64 = 1;
pub const DECLARED_DEGRADED: u64 = 2;
pub const DECLARED_ABSENT: u64 = 3;
pub const DECLARED_UNKNOWN: u64 = 4;

pub const OBSERVED_PASSED: u64 = 0;
pub const OBSERVED_FAILED: u64 = 1;
pub const OBSERVED_EVIDENCE_GAP: u64 = 2;
pub const OBSERVED_BLOCKED: u64 = 3;
pub const OBSERVED_STALE: u64 = 4;
pub const OBSERVED_MISSING: u64 = 5;

pub const BUCKET_P: u64 = 0;
pub const BUCKET_F: u64 = 1;
pub const BUCKET_G: u64 = 2;
pub const BUCKET_D: u64 = 3;
pub const BUCKET_U: u64 = 4;
pub const BUCKET_EXCLUDED_OUT_OF_R: u64 = 5;
pub const BUCKET_OPTIONAL_OUT_OF_R: u64 = 6;

/// Classify a capability cell without collapsing `(Commitment, Declared, Observed)`.
#[allow(clippy::too_many_arguments)]
pub fn classify_cell(
    commitment: u64,
    declared: u64,
    observed: u64,
    waiver_valid: u64,
    now_ts: u64,
    waiver_expires_at: u64,
    decl_ver: u64,
    ev_decl_ver: u64,
) -> u64 {
    if commitment == 2 {
        5
    } else if commitment == 1 {
        6
    } else if commitment != 0 {
        2
    } else if declared > 4 {
        2
    } else if observed > 5 {
        2
    } else if declared == 4 {
        2
    } else if declared == 3 {
        if observed == 1 {
            1
        } else if observed == 0 || observed == 3 {
            2
        } else {
            4
        }
    } else if declared == 2 {
        if waiver_valid == 1 {
            if waiver_expires_at == 0 {
                2
            } else if now_ts < waiver_expires_at {
                3
            } else {
                2
            }
        } else {
            2
        }
    } else if decl_ver == 0 || ev_decl_ver == 0 || decl_ver != ev_decl_ver {
        2
    } else if observed == 0 {
        0
    } else if observed == 1 {
        1
    } else {
        2
    }
}

/// Overflow-free check that `R` is non-empty and partitioned exactly: `P + F + G + D + U == R`.
pub fn partition_valid(
    r_count: u64,
    p_count: u64,
    f_count: u64,
    g_count: u64,
    d_count: u64,
    u_count: u64,
) -> u64 {
    if r_count == 0 {
        0
    } else if p_count > r_count {
        0
    } else {
        let r1 = r_count - p_count;
        if f_count > r1 {
            0
        } else {
            let r2 = r1 - f_count;
            if g_count > r2 {
                0
            } else {
                let r3 = r2 - g_count;
                if d_count > r3 {
                    0
                } else {
                    let r4 = r3 - d_count;
                    if u_count == r4 {
                        1
                    } else {
                        0
                    }
                }
            }
        }
    }
}

/// Strict parity pass: requires non-empty `R` and every single cell in `P`.
pub fn strict_parity_pass(
    r_count: u64,
    p_count: u64,
    f_count: u64,
    g_count: u64,
    d_count: u64,
    u_count: u64,
) -> u64 {
    if r_count == 0 {
        0
    } else if p_count != r_count {
        0
    } else if f_count != 0 {
        0
    } else if g_count != 0 {
        0
    } else if d_count != 0 {
        0
    } else if u_count != 0 {
        0
    } else {
        1
    }
}

/// Release-with-exceptions gate, strictly distinct from `strict_parity_pass`.
pub fn release_admissible(
    r_count: u64,
    p_count: u64,
    f_count: u64,
    g_count: u64,
    d_count: u64,
    u_count: u64,
    all_d_valid_unexpired: u64,
) -> u64 {
    if r_count == 0 {
        0
    } else if f_count != 0 || g_count != 0 || u_count != 0 {
        0
    } else if p_count > r_count {
        0
    } else if d_count != r_count - p_count {
        0
    } else if d_count > 0 {
        if all_d_valid_unexpired == 1 {
            1
        } else {
            0
        }
    } else {
        1
    }
}

/// Degradation ratchet: growing `|D|` requires an explicit approved ratchet token.
pub fn degradation_ratchet(prev_d: u64, next_d: u64, ratchet_approved_token: u64) -> u64 {
    if next_d <= prev_d {
        1
    } else if ratchet_approved_token == 1 {
        1
    } else {
        0
    }
}

/// `XPL-003` real-ledger replacement: fails closed on missing ledger/key, empty `R`,
/// target mismatch, duplicate observation, or declaration version drift.
pub fn xpl003_ledger_check(
    ledger_present: u64,
    key_present: u64,
    r_count: u64,
    p_count: u64,
    target_match: u64,
    is_duplicate_obs: u64,
    decl_changed: u64,
) -> u64 {
    if ledger_present != 1 {
        0
    } else if key_present != 1 {
        0
    } else if r_count == 0 {
        0
    } else if p_count != r_count {
        0
    } else if target_match != 1 {
        0
    } else if is_duplicate_obs != 0 {
        0
    } else if decl_changed != 0 {
        0
    } else {
        1
    }
}

/// Denominator integrity gate: duplicate or undeclared target observations never mutate `|P|` or `|R|`.
/// `0` = ignore duplicate, `1` = reject undeclared target, `2..=6` = count `{P,F,G,D,U}`, `7` = invalid bucket.
pub fn cell_delta_route(bucket: u64, duplicate_cell: u64, target_in_r: u64) -> u64 {
    if duplicate_cell != 0 {
        0
    } else if target_in_r != 1 {
        1
    } else if bucket > 4 {
        7
    } else {
        bucket + 2
    }
}

/// Directional parity symmetry: `A -> B` never passes without `B -> A`.
pub fn directional_parity_check(fwd_pass: u64, rev_pass: u64) -> u64 {
    if fwd_pass != 1 {
        0
    } else if rev_pass != 1 {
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
        // Empty universe never reports strict pass.
        assert_eq!(strict_parity_pass(0, 0, 0, 0, 0, 0), 0);
        // Missing key fails closed in XPL-003 replacement.
        assert_eq!(xpl003_ledger_check(1, 0, 2, 2, 1, 0, 0), 0);
        // Duplicate observation ignored rather than double-counted in |P|.
        assert_eq!(cell_delta_route(BUCKET_P, 1, 1), 0);
        // Expired degraded waiver decays to EvidenceGap (G).
        assert_eq!(
            classify_cell(COMMITMENT_REQUIRED, DECLARED_DEGRADED, OBSERVED_PASSED, 1, 10, 10, 1, 1),
            BUCKET_G
        );
        // (Required, Native, Blocked) remains G, never U or Excluded.
        assert_eq!(
            classify_cell(COMMITMENT_REQUIRED, DECLARED_NATIVE, OBSERVED_BLOCKED, 0, 5, 10, 1, 1),
            BUCKET_G
        );
        // Ratchet blocks silent |D| growth.
        assert_eq!(degradation_ratchet(2, 3, 0), 0);
        assert_eq!(degradation_ratchet(2, 3, 1), 1);
        // Overflow safety on u64::MAX.
        assert_eq!(partition_valid(u64::MAX, u64::MAX, 1, 0, 0, 0), 0);
        assert_eq!(partition_valid(u64::MAX, u64::MAX - 1, 1, 0, 0, 0), 1);
        // Strict vs release admissibility separation.
        assert_eq!(strict_parity_pass(3, 2, 0, 0, 1, 0), 0);
        assert_eq!(release_admissible(3, 2, 0, 0, 1, 0, 1), 1);
        assert_eq!(release_admissible(3, 2, 0, 0, 1, 0, 0), 0);
        // Directional symmetry.
        assert_eq!(directional_parity_check(1, 0), 0);
        assert_eq!(directional_parity_check(0, 1), 0);
        assert_eq!(directional_parity_check(1, 1), 1);
    }
}
