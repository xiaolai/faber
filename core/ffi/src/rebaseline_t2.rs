//! Coarse-grained `#[repr(C)]` C-ABI entrypoints for the 4 proved Rattle T2 kernels (`#2865` / `#2880`).
//! Exposes 4 cohesive evaluators (fail-closed `u64::MAX` on unknown `op`) instead of 32 scalar wrappers.

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct FaberT2EvidenceInput {
    /// `0..=7`: accept, freshness, join, conj, observer_reconcile, retry_verdict, retry_allow, trace_equiv.
    pub op: u8,
    pub a0: u64,
    pub a1: u64,
    pub a2: u64,
    pub a3: u64,
    pub a4: u64,
    pub a5: u64,
    pub a6: u64,
    pub a7: u64,
}

#[no_mangle]
pub extern "C" fn faber_t2_evidence_eval_v1(input: FaberT2EvidenceInput) -> u64 {
    use faber_evidence_lattice::*;
    match input.op {
        0 => evidence_accept(input.a0, input.a1, input.a2, input.a3, input.a4, input.a5),
        1 => evidence_freshness(input.a0, input.a1, input.a2, input.a3),
        2 => verdict_join(input.a0, input.a1),
        3 => verdict_conj(input.a0, input.a1),
        4 => observer_reconcile(input.a0, input.a1),
        5 => retry_verdict(
            input.a0, input.a1, input.a2, input.a3, input.a4, input.a5, input.a6, input.a7,
        ),
        6 => retry_allow(input.a0, input.a1, input.a2, input.a3, input.a4),
        7 => trace_equiv_check(input.a0, input.a1, input.a2, input.a3, input.a4, input.a5),
        _ => u64::MAX,
    }
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct FaberT2CoverageInput {
    /// `0..=7`: classify_cell, partition_valid, strict_parity_pass, release_admissible,
    /// degradation_ratchet, xpl003_ledger_check, cell_delta_route, directional_parity_check.
    pub op: u8,
    pub a0: u64,
    pub a1: u64,
    pub a2: u64,
    pub a3: u64,
    pub a4: u64,
    pub a5: u64,
    pub a6: u64,
    pub a7: u64,
}

#[no_mangle]
pub extern "C" fn faber_t2_coverage_eval_v1(input: FaberT2CoverageInput) -> u64 {
    use faber_behavior_parity::*;
    match input.op {
        0 => classify_cell(
            input.a0, input.a1, input.a2, input.a3, input.a4, input.a5, input.a6, input.a7,
        ),
        1 => partition_valid(input.a0, input.a1, input.a2, input.a3, input.a4, input.a5),
        2 => strict_parity_pass(input.a0, input.a1, input.a2, input.a3, input.a4, input.a5),
        3 => release_admissible(
            input.a0, input.a1, input.a2, input.a3, input.a4, input.a5, input.a6,
        ),
        4 => degradation_ratchet(input.a0, input.a1, input.a2),
        5 => xpl003_ledger_check(
            input.a0, input.a1, input.a2, input.a3, input.a4, input.a5, input.a6,
        ),
        6 => cell_delta_route(input.a0, input.a1, input.a2),
        7 => directional_parity_check(input.a0, input.a1),
        _ => u64::MAX,
    }
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct FaberT2AuthorityInput {
    /// `0..=8`: host_authority_decision, next_session_allow_host, lease_expired, lease_transition,
    /// resource_reserve, wall_proj_commit_state, cas_idempotency_gate, cas_commit_verify,
    /// review_seal_transition.
    pub op: u8,
    pub a0: u64,
    pub a1: u64,
    pub a2: u64,
    pub a3: u64,
    pub a4: u64,
    pub a5: u64,
    pub a6: u64,
    pub a7: u64,
}

#[no_mangle]
pub extern "C" fn faber_t2_authority_eval_v1(input: FaberT2AuthorityInput) -> u64 {
    use faber_session_authority::*;
    match input.op {
        0 => host_authority_decision(
            input.a0, input.a1, input.a2, input.a3, input.a4, input.a5, input.a6, input.a7,
        ),
        1 => next_session_allow_host(input.a0, input.a1),
        2 => lease_expired(input.a0, input.a1),
        3 => lease_transition(
            input.a0, input.a1, input.a2, input.a3, input.a4, input.a5, input.a6, input.a7,
        ),
        4 => resource_reserve(input.a0, input.a1, input.a2, input.a3),
        5 => wall_proj_commit_state(input.a0, input.a1, input.a2),
        6 => cas_idempotency_gate(input.a0, input.a1, input.a2, input.a3, input.a4, input.a5),
        7 => cas_commit_verify(input.a0, input.a1, input.a2, input.a3, input.a4),
        8 => review_seal_transition(input.a0, input.a1, input.a2, input.a3, input.a4, input.a5),
        _ => u64::MAX,
    }
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct FaberT2AdmissionInput {
    /// `0..=6`: extension_bundle_trust, extension_sandbox_allow, extension_invoke_allow,
    /// worker_pool_evict, request_terminal_transition, host_response_commit, sandbox_monotonic.
    pub op: u8,
    pub a0: u64,
    pub a1: u64,
    pub a2: u64,
    pub a3: u64,
    pub a4: u64,
    pub a5: u64,
    pub a6: u64,
    pub a7: u64,
}

#[no_mangle]
pub extern "C" fn faber_t2_admission_eval_v1(input: FaberT2AdmissionInput) -> u64 {
    use faber_plugin_trust::*;
    match input.op {
        0 => extension_bundle_trust(
            input.a0, input.a1, input.a2, input.a3, input.a4, input.a5, input.a6, input.a7,
        ),
        1 => extension_sandbox_allow(
            input.a0, input.a1, input.a2, input.a3, input.a4, input.a5, input.a6, input.a7,
        ),
        2 => extension_invoke_allow(input.a0, input.a1, input.a2, input.a3, input.a4, input.a5),
        3 => worker_pool_evict(input.a0, input.a1, input.a2, input.a3),
        4 => request_terminal_transition(input.a0, input.a1, input.a2, input.a3, input.a4),
        5 => host_response_commit(input.a0),
        6 => sandbox_monotonic(input.a0, input.a1),
        _ => u64::MAX,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn coarse_t2_abi_dispatches_and_fails_closed() {
        // T2-1: PostureLookup rejected for behavioral outcome; invalid op fails closed.
        assert_eq!(
            faber_t2_evidence_eval_v1(FaberT2EvidenceInput {
                op: 0,
                a0: 1,
                a1: 1,
                a2: 1,
                a3: 1,
                a4: 2,
                a5: 0,
                ..Default::default()
            }),
            4
        );
        assert_eq!(
            faber_t2_evidence_eval_v1(FaberT2EvidenceInput {
                op: 99,
                ..Default::default()
            }),
            u64::MAX
        );

        // T2-2: Missing XPL-003 key fails closed.
        assert_eq!(
            faber_t2_coverage_eval_v1(FaberT2CoverageInput {
                op: 5,
                a0: 1,
                a1: 0,
                a2: 2,
                a3: 2,
                a4: 1,
                ..Default::default()
            }),
            0
        );
        assert_eq!(
            faber_t2_coverage_eval_v1(FaberT2CoverageInput {
                op: 99,
                ..Default::default()
            }),
            u64::MAX
        );

        // T2-3: Sticky allowHostWindow meta cannot grant Host without explicit request consent.
        assert_eq!(
            faber_t2_authority_eval_v1(FaberT2AuthorityInput {
                op: 0,
                a0: 1,
                a1: 2,
                a2: 1,
                a3: 0,
                a4: 1,
                a5: 1,
                a6: 1,
                a7: 0,
            }),
            0
        );
        assert_eq!(
            faber_t2_authority_eval_v1(FaberT2AuthorityInput {
                op: 99,
                ..Default::default()
            }),
            u64::MAX
        );

        // T2-4: Explicit selection of digest-mismatched blade denied before spawn.
        assert_eq!(
            faber_t2_admission_eval_v1(FaberT2AdmissionInput {
                op: 0,
                a0: 1,
                a1: 1,
                a2: 0,
                a3: 0,
                a4: 1,
                a5: 1,
                a6: 1,
                a7: 2,
            }),
            2
        );
        assert_eq!(
            faber_t2_admission_eval_v1(FaberT2AdmissionInput {
                op: 99,
                ..Default::default()
            }),
            u64::MAX
        );
    }
}
