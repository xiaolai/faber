//! Coarse-grained `#[repr(C)]` C-ABI entrypoint for the proved Rattle T2 `connection_matrix` kernel (`#3074`).
//! Fail-closed: unknown `op` returns `u64::MAX`.

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct FaberConnectionMatrixInput {
    /// `0..=6`: mode_allowed, subkind_check, probe_required, start_route,
    /// session_route, isolation_verdict, machine_kind_compatible.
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
pub extern "C" fn faber_connection_matrix_eval_v1(input: FaberConnectionMatrixInput) -> u64 {
    use faber_connection_matrix::*;
    match input.op {
        0 => cm_mode_allowed(input.a0, input.a1),
        1 => cm_subkind_check(input.a0, input.a1, input.a2, input.a3, input.a4),
        2 => cm_probe_required(
            input.a0, input.a1, input.a2, input.a3, input.a4, input.a5, input.a6,
        ),
        3 => cm_start_route(
            input.a0, input.a1, input.a2, input.a3, input.a4, input.a5, input.a6, input.a7,
        ),
        4 => cm_session_route(
            input.a0, input.a1, input.a2, input.a3, input.a4, input.a5, input.a6, input.a7,
        ),
        5 => cm_isolation_verdict(input.a0, input.a1, input.a2, input.a3, input.a4),
        6 => cm_machine_kind_compatible(input.a0, input.a1),
        _ => u64::MAX,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn coarse_connection_matrix_abi_dispatches_and_fails_closed() {
        assert_eq!(
            faber_connection_matrix_eval_v1(FaberConnectionMatrixInput {
                op: 0,
                a0: 2,
                a1: 2,
                ..Default::default()
            }),
            1
        );
        assert_eq!(
            faber_connection_matrix_eval_v1(FaberConnectionMatrixInput {
                op: 2,
                a0: 4,
                a1: 3,
                a2: 1,
                a3: 2,
                a4: 0,
                a5: 0,
                a6: 43,
                ..Default::default()
            }),
            1
        );
        assert_eq!(
            faber_connection_matrix_eval_v1(FaberConnectionMatrixInput {
                op: 99,
                ..Default::default()
            }),
            u64::MAX
        );
    }
}
