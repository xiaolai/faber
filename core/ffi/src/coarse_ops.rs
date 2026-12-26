//! Coarse-grained `#[repr(C)]` FFI operations replacing high-churn scalar micro-wrappers
//! across optical craft policy and parity comparison/workflow boundaries.
use faber_parity::observations::{
    faber_parity_available_v1, faber_parity_budget_v1, faber_parity_control_v1,
    faber_parity_css_v1, faber_parity_difference_v1, faber_parity_dimension_v1,
    faber_parity_frame_source_v1, faber_parity_group_v1, faber_parity_hit_v1,
    faber_parity_lane_v1, faber_parity_lifecycle_v1, faber_parity_limit_v1,
    faber_parity_mark_v1, faber_parity_peer_v1, faber_parity_resize_v1,
    faber_parity_sample_v1, Box2D, Surface,
};
use faber_parity::request::{
    faber_parity_address_v1, faber_parity_bounds_v1, faber_parity_field_v1,
    faber_parity_locale_v1, faber_parity_navigation_v1, faber_parity_note_v1,
    faber_parity_position_v1, faber_parity_theme_v1, faber_parity_viewport_v1,
};
use faber_parity::{
    faber_parity_board_v1, faber_parity_capacity_v1, faber_parity_cell_v1,
    faber_parity_column_v1, faber_parity_effect_v1, faber_parity_fence_v1,
    faber_parity_frame_v1, faber_parity_geometry_v1, faber_parity_hint_v1,
    faber_parity_intent_v1, faber_parity_publish_v1, faber_parity_refresh_v1,
    faber_parity_route_v1, faber_parity_scroll_v1, faber_parity_session_v1,
    faber_parity_style_v1, faber_parity_web_v1, Board, Session,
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

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct FaberParityEvalInput {
    pub op: u8,
    pub a0: u8,
    pub a1: u8,
    pub a2: u8,
    pub b0: bool,
    pub b1: bool,
    pub b2: bool,
    pub b3: bool,
    pub b4: bool,
    pub b5: bool,
    pub u0: u64,
    pub u1: u64,
    pub i0: i64,
    pub i1: i64,
    pub i2: i64,
    pub i3: i64,
    pub i4: i64,
    pub i5: i64,
    pub size0: usize,
    pub size1: usize,
    pub size2: usize,
    pub f0: f64,
    pub f1: f64,
    pub f2: f64,
    pub ptr0: *const u8,
    pub ptr1: *const usize,
    pub boxes: *const Box2D,
}

impl Default for FaberParityEvalInput {
    fn default() -> Self {
        Self {
            op: u8::MAX,
            a0: 0,
            a1: 0,
            a2: 0,
            b0: false,
            b1: false,
            b2: false,
            b3: false,
            b4: false,
            b5: false,
            u0: 0,
            u1: 0,
            i0: 0,
            i1: 0,
            i2: 0,
            i3: 0,
            i4: 0,
            i5: 0,
            size0: 0,
            size1: 0,
            size2: 0,
            f0: 0.0,
            f1: 0.0,
            f2: 0.0,
            ptr0: std::ptr::null(),
            ptr1: std::ptr::null(),
            boxes: std::ptr::null(),
        }
    }
}

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct FaberParityEvalResult {
    pub code: u32,
    pub a0: u8,
    pub flag: bool,
    pub b0: bool,
    pub b1: bool,
    pub b2: bool,
    pub b3: bool,
    pub u0: u64,
    pub i0: i64,
    pub i1: i64,
    pub i2: i64,
    pub i3: i64,
    pub size0: usize,
    pub cstr: *const std::ffi::c_char,
}

impl Default for FaberParityEvalResult {
    fn default() -> Self {
        Self {
            code: 0,
            a0: 0,
            flag: false,
            b0: false,
            b1: false,
            b2: false,
            b3: false,
            u0: 0,
            i0: 0,
            i1: 0,
            i2: 0,
            i3: 0,
            size0: 0,
            cstr: std::ptr::null(),
        }
    }
}

/// Coarse-grained entrypoint consolidating the remaining 31 `core/parity` pure-threshold
/// and state-machine functions behind a single C-ABI symbol inside `core/ffi`.
/// Unknown `op` fails closed with `code == u32::MAX` and `flag == false`.
///
/// # Safety
/// For pointer-bearing ops (`15` locale, `23` hit, `24` control, `25` css), non-null pointers
/// must reference initialized buffers valid for the duration of the call.
#[no_mangle]
pub unsafe extern "C" fn faber_parity_eval_v1(
    input: FaberParityEvalInput,
) -> FaberParityEvalResult {
    let mut out = FaberParityEvalResult::default();
    match input.op {
        0 => {
            out.flag = faber_parity_frame_v1(input.b0, input.b1, input.b2, input.b3, input.b4);
        }
        1 => {
            out.code = faber_parity_capacity_v1(input.u0, input.b0, input.b1, input.b2, input.b3)
                as u32;
        }
        2 => {
            out.code = faber_parity_route_v1(input.a0, input.b0, input.b1, input.b2) as u32;
        }
        3 => {
            out.code = faber_parity_publish_v1(input.b0, input.b1, input.b2, input.b3) as u32;
        }
        4 => {
            out.code = faber_parity_intent_v1(
                input.a0, input.b0, input.b1, input.b2, input.b3, input.b4,
            ) as u32;
        }
        5 => {
            out.flag = faber_parity_fence_v1(input.b0, input.b1, input.b2, input.b3);
        }
        6 => {
            let next = faber_parity_session_v1(
                Session {
                    generation: input.u0,
                    working: input.b0,
                    polling: input.b1,
                    capturing: input.b2,
                    owned: input.b3,
                },
                input.a0,
                input.u1,
            );
            out.u0 = next.generation;
            out.b0 = next.working;
            out.b1 = next.polling;
            out.b2 = next.capturing;
            out.b3 = next.owned;
        }
        7 => {
            let next = faber_parity_board_v1(
                Board {
                    started: input.a0,
                    closing: input.b0,
                    busy: input.b1,
                },
                input.a1,
                input.a2,
            );
            out.a0 = next.started;
            out.b0 = next.closing;
            out.b1 = next.busy;
        }
        8 => {
            out.code = faber_parity_effect_v1(
                input.a0, input.b0, input.b1, input.b2, input.b3, input.b4,
            ) as u32;
        }
        9 => {
            out.code = faber_parity_field_v1(input.a0, input.a1) as u32;
        }
        10 => {
            out.code = faber_parity_navigation_v1(input.b0, input.b1, input.b2, input.b3) as u32;
        }
        11 => {
            out.flag = faber_parity_address_v1(
                input.size0, input.b0, input.b1, input.b2, input.b3, input.b4,
            );
        }
        12 => {
            let vp = faber_parity_bounds_v1();
            out.i0 = vp.min_width;
            out.i1 = vp.max_width;
            out.i2 = vp.min_height;
            out.i3 = vp.max_height;
        }
        13 => {
            out.flag = faber_parity_viewport_v1(input.b0, input.b1, input.i0, input.i1);
        }
        14 => {
            out.cstr = faber_parity_theme_v1(input.size0);
        }
        15 => {
            out.flag = faber_parity_locale_v1(input.ptr0, input.size0);
        }
        16 => {
            out.flag = faber_parity_note_v1(input.size0, input.b0, input.b1);
        }
        17 => {
            out.flag = faber_parity_position_v1(input.f0, input.f1, input.f2);
        }
        18 => {
            out.flag = faber_parity_available_v1(
                input.size0, input.size1, input.size2, input.b0, input.b1,
            );
        }
        19 => {
            out.code = faber_parity_mark_v1(
                input.b0, input.b1, input.b2, input.b3, input.b4, input.size0,
            ) as u32;
        }
        20 => {
            out.code = faber_parity_peer_v1(input.b0, input.b1, input.b2, input.size0) as u32;
        }
        21 => {
            out.flag = faber_parity_budget_v1(input.size0, input.size1);
        }
        22 => {
            out.flag = faber_parity_sample_v1(Surface {
                width: input.i0,
                height: input.i1,
                expected_width: input.i2,
                expected_height: input.i3,
                png_width: input.i4,
                png_height: input.i5,
                scroll: input.f0,
                version: input.b0,
                address: input.b1,
                budget: input.b2,
                verify: input.b3,
            });
        }
        23 => {
            out.size0 = faber_parity_hit_v1(
                input.boxes, input.size0, input.f0, input.f1, input.i0, input.i1,
            );
        }
        24 => {
            out.flag = faber_parity_control_v1(input.ptr0, input.size0);
        }
        25 => {
            out.flag = faber_parity_css_v1(input.ptr0, input.size0, input.ptr1, input.size1);
        }
        26 => {
            out.code = faber_parity_lane_v1(input.a0) as u32;
        }
        27 => {
            out.code = faber_parity_lifecycle_v1(input.b0, input.b1) as u32;
        }
        28 => {
            out.flag = faber_parity_resize_v1(input.b0, input.b1, input.b2);
        }
        29 => {
            out.code = faber_parity_frame_source_v1(
                input.b0, input.b1, input.b2, input.b3, input.b4,
            ) as u32;
        }
        30 => {
            out.size0 = faber_parity_dimension_v1(input.b0, input.size0);
        }
        _ => {
            out.code = u32::MAX;
        }
    }
    out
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
        let bounds = unsafe {
            faber_parity_eval_v1(FaberParityEvalInput {
                op: 12,
                ..Default::default()
            })
        };
        assert_eq!((bounds.i0, bounds.i1, bounds.i2, bounds.i3), (320, 2560, 240, 2160));
        let unknown = unsafe { faber_parity_eval_v1(FaberParityEvalInput::default()) };
        assert_eq!(unknown.code, u32::MAX);
        assert!(!unknown.flag);
    }
}
