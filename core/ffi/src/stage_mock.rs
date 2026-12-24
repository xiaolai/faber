//! Coarse-grained `#[repr(C)]` C-ABI entrypoint for the proved Rattle T2 `stage_mock` kernel (`#2973`).
//! Fail-closed: unknown `op` returns `u64::MAX`.

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct FaberStageMockInput {
    /// `0..=6`: schema_check, node_kind_check, variant_resolve, generation_fence,
    /// theme_locale_check, export_purity_guard, hotswap_gate.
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
pub extern "C" fn faber_stage_mock_eval_v1(input: FaberStageMockInput) -> u64 {
    use faber_stage_mock::*;
    match input.op {
        0 => stage_schema_check(
            input.a0, input.a1, input.a2, input.a3, input.a4, input.a5, input.a6, input.a7,
        ),
        1 => stage_node_kind_check(input.a0, input.a1, input.a2, input.a3),
        2 => stage_variant_resolve(input.a0, input.a1, input.a2, input.a3),
        3 => stage_generation_fence(input.a0, input.a1, input.a2, input.a3),
        4 => stage_theme_locale_check(input.a0, input.a1, input.a2, input.a3, input.a4),
        5 => stage_export_purity_guard(
            input.a0, input.a1, input.a2, input.a3, input.a4, input.a5,
        ),
        6 => stage_hotswap_gate(
            input.a0, input.a1, input.a2, input.a3, input.a4, input.a5,
        ),
        _ => u64::MAX,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn coarse_stage_mock_abi_dispatches_and_fails_closed() {
        assert_eq!(
            faber_stage_mock_eval_v1(FaberStageMockInput {
                op: 0,
                a0: 1,
                a1: 1,
                a2: 0,
                a3: 4,
                a4: 18,
                a5: 3,
                a6: 0,
                a7: 1,
            }),
            0
        );
        assert_eq!(
            faber_stage_mock_eval_v1(FaberStageMockInput {
                op: 5,
                a0: 1,
                a1: 0,
                a2: 1,
                a3: 1,
                a4: 0,
                a5: 0,
                ..Default::default()
            }),
            4
        );
        assert_eq!(
            faber_stage_mock_eval_v1(FaberStageMockInput {
                op: 99,
                ..Default::default()
            }),
            u64::MAX
        );
    }
}
