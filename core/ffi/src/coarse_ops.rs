//! Coarse-grained `#[repr(C)]` FFI operations replacing high-churn scalar micro-wrappers
//! across optical craft policy and parity comparison/workflow boundaries.
use faber_parity::observations::{
    faber_parity_difference_v1, faber_parity_group_v1, faber_parity_limit_v1,
};
use faber_parity::{
    faber_parity_cell_v1, faber_parity_column_v1, faber_parity_geometry_v1, faber_parity_hint_v1,
    faber_parity_refresh_v1, faber_parity_scroll_v1, faber_parity_style_v1, faber_parity_web_v1,
};
use faber_policy::optical_rules::{faber_optical_limit_v1, faber_optical_warnings_v1};

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct FaberOpticalEvalInput {
    pub coverage: f64,
    pub survival: f64,
    pub android: f64,
    pub pwa: f64,
    pub light: f64,
    pub dark: f64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct FaberOpticalEvalResult {
    pub min_ink_coverage_16px: f64,
    pub min_stroke_survival_18px: f64,
    pub max_safe_zone_overflow_ratio: f64,
    pub min_contrast_ratio: f64,
    pub warnings: u8,
}

/// Evaluates optical craft thresholds and warning mask in a single coarse FFI call.
#[no_mangle]
pub extern "C" fn faber_optical_eval_v2(input: FaberOpticalEvalInput) -> FaberOpticalEvalResult {
    FaberOpticalEvalResult {
        min_ink_coverage_16px: faber_optical_limit_v1(0),
        min_stroke_survival_18px: faber_optical_limit_v1(1),
        max_safe_zone_overflow_ratio: faber_optical_limit_v1(2),
        min_contrast_ratio: faber_optical_limit_v1(3),
        warnings: faber_optical_warnings_v1(
            input.coverage,
            input.survival,
            input.android,
            input.pwa,
            input.light,
            input.dark,
        ),
    }
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct FaberParityCompareInput {
    /// 0=hint, 1=group, 2=difference, 3=geometry, 4=style, 5=scroll, 6=limits
    pub op: u8,
    pub b0: bool,
    pub b1: bool,
    pub b2: bool,
    pub b3: bool,
    pub b4: bool,
    pub b5: bool,
    pub count: usize,
    pub value: f64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct FaberParityCompareResult {
    pub code: u32,
    pub flag: bool,
    pub limit_elements: usize,
    pub limit_history_hints: usize,
    pub limit_compare_hints: usize,
}

/// Coarse-grained parity comparison evaluator consolidating 7 scalar micro-FFI calls.
#[no_mangle]
pub extern "C" fn faber_parity_compare_v2(
    input: FaberParityCompareInput,
) -> FaberParityCompareResult {
    let mut out = FaberParityCompareResult::default();
    match input.op {
        0 => {
            out.code = faber_parity_hint_v1(
                input.b0, input.b1, input.b2, input.b3, input.b4, input.b5,
            );
        }
        1 => {
            out.code = faber_parity_group_v1(
                input.b0,
                input.b1,
                input.b2,
                input.b3,
                input.count,
                input.b4,
            ) as u32;
        }
        2 => {
            out.flag = faber_parity_difference_v1(input.b0, input.b1);
        }
        3 => {
            out.flag = faber_parity_geometry_v1(input.value);
        }
        4 => {
            out.flag = faber_parity_style_v1(input.value);
        }
        5 => {
            out.flag = faber_parity_scroll_v1(input.value);
        }
        6 => {
            out.limit_elements = faber_parity_limit_v1(0);
            out.limit_history_hints = faber_parity_limit_v1(1);
            out.limit_compare_hints = faber_parity_limit_v1(2);
        }
        _ => {}
    }
    out
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct FaberParityWorkflowInput {
    /// 0=web, 1=cell, 2=column, 3=refresh
    pub op: u8,
    pub action: u8,
    pub stage: u8,
    pub b0: bool,
    pub b1: bool,
    pub b2: bool,
    pub b3: bool,
    pub b4: bool,
    pub b5: bool,
}

/// Coarse-grained parity workflow evaluator consolidating 4 scalar micro-FFI calls.
#[no_mangle]
pub extern "C" fn faber_parity_workflow_v2(input: FaberParityWorkflowInput) -> u8 {
    match input.op {
        0 => faber_parity_web_v1(
            input.action,
            input.b0,
            input.b1,
            input.b2,
            input.stage,
            input.b3,
        ),
        1 => faber_parity_cell_v1(input.b0, input.b1, input.b2),
        2 => faber_parity_column_v1(
            input.action,
            input.b0,
            input.b1,
            input.b2,
            input.b3,
            input.b4,
            input.b5,
        ),
        3 => faber_parity_refresh_v1(
            input.b0, input.b1, input.b2, input.b3, input.b4, input.b5,
        ),
        _ => u8::MAX,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn optical_eval_returns_limits_and_warnings() {
        let res = faber_optical_eval_v2(FaberOpticalEvalInput {
            coverage: 0.35,
            survival: 0.60,
            android: 0.02,
            pwa: 0.02,
            light: 2.5,
            dark: 1.5,
        });
        assert_eq!(res.min_ink_coverage_16px, 0.35);
        assert_eq!(res.min_stroke_survival_18px, 0.60);
        assert_eq!(res.max_safe_zone_overflow_ratio, 0.02);
        assert_eq!(res.min_contrast_ratio, 2.5);
        assert_eq!(res.warnings, 32);
    }

    #[test]
    fn parity_compare_and_workflow_ops_match_core_rules() {
        let limits = faber_parity_compare_v2(FaberParityCompareInput {
            op: 6,
            ..Default::default()
        });
        assert_eq!(limits.limit_elements, faber_parity_limit_v1(0));
        assert_eq!(limits.limit_history_hints, faber_parity_limit_v1(1));
        assert_eq!(limits.limit_compare_hints, faber_parity_limit_v1(2));
        assert!(
            faber_parity_compare_v2(FaberParityCompareInput {
                op: 3,
                value: 2.1,
                ..Default::default()
            })
            .flag
        );
        assert!(
            faber_parity_compare_v2(FaberParityCompareInput {
                op: 5,
                value: 0.005,
                ..Default::default()
            })
            .flag
        );
        assert_eq!(
            faber_parity_workflow_v2(FaberParityWorkflowInput {
                op: 1,
                b0: true,
                b1: true,
                b2: false,
                ..Default::default()
            }),
            2
        );
    }
}
