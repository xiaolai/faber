//! Apple bundle classification, shared editor transitions and native rendering choices.

pub fn background_group(single: bool, plain: bool, named: bool, multiple: bool) -> bool {
    single && plain && (named || multiple)
}
#[no_mangle]
pub extern "C" fn faber_icon_bg_group_v1(
    count: usize,
    total: usize,
    position: bool,
    glass: bool,
    specular: bool,
    opacity: f64,
    named: bool,
) -> bool {
    background_group(
        count == 1,
        !position && !glass && !specular && opacity >= 0.999,
        named,
        total > 1,
    )
}
pub fn asset_name(clean: bool, separator: bool, dot: bool, control: bool) -> bool {
    clean && !(separator || dot || control)
}
/// # Safety
/// Text must be readable for n bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_filename_v1(text: *const u8, n: usize, control: bool) -> bool {
    if text.is_null() || n == 0 || n > isize::MAX as usize {
        return false;
    }
    let Ok(value) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(text, n) }) else {
        return false;
    };
    asset_name(
        value == value.trim(),
        value.contains(['/', '\\']),
        value.starts_with('.') || value.contains(".."),
        control || value.chars().any(char::is_control),
    )
}
pub fn geometry(scale: bool, pair: bool, finite: bool) -> u8 {
    match (scale, pair, finite) {
        (false, ..) => 1,
        (true, true, true) => 0,
        _ => 2,
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_geometry_v1(scale: f64, count: usize, x: f64, y: f64) -> u8 {
    geometry(
        (0.0..=1.5).contains(&scale),
        count == 2,
        x.is_finite() && y.is_finite(),
    )
}
#[no_mangle]
pub extern "C" fn faber_icon_restore_action_v1(success: bool, present: bool) -> u8 {
    match (success, present) {
        (false, _) => 1,
        (true, true) => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_render_current_v1(
    cancelled: bool,
    generation: bool,
    appearance: bool,
) -> bool {
    !cancelled && generation && appearance
}
pub fn color_source(kind: u8) -> u8 {
    match kind {
        1..=3 => kind,
        _ => 4,
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_color_v1(
    kind: u8,
    preset: u8,
    index: usize,
    solid: f64,
    gradient: f64,
) -> f64 {
    let palette = [
        [0.96078, 0.95686, 0.93333, 1.],
        [0.93725, 0.94902, 0.96863, 1.],
        [0.06667, 0.07451, 0.09412, 1.],
        [0.02353, 0.30588, 0.23137, 1.],
        [1.; 4],
        [0.72549, 0.74510, 0.77647, 1.],
    ];
    match color_source(kind) {
        1 => solid,
        2 => gradient,
        3 => palette
            .get(preset as usize)
            .and_then(|row| row.get(index))
            .copied()
            .unwrap_or(1.),
        _ => 1.,
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_compiler_v1(available: bool, tinted: bool) -> u8 {
    match (available, tinted) {
        (false, _) => 0,
        (true, false) => 1,
        (true, true) => 2,
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_tint_v1(strength: bool) -> f64 {
    if strength {
        0.72
    } else {
        0.60
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_master_v1(ios: bool, ipad: bool, watch: bool) -> bool {
    ios || ipad || watch
}
#[no_mangle]
pub extern "C" fn faber_icon_mask_name_v1(index: usize) -> u8 {
    match index {
        0 => 1,
        1 => 2,
        _ => 0,
    }
}

pub fn snapshot(pins: bool, studio: bool, cancelled: bool) -> u8 {
    match (cancelled, pins, studio) {
        (true, ..) => 4,
        (_, false, _) => 1,
        (_, _, false) => 2,
        _ => 3,
    }
}
fn prepare(cancel: bool, mut send: impl FnMut(u8) -> bool) -> bool {
    if cancel {
        if snapshot(false, false, true) == 4 {
            send(4);
            send(3);
        }
        return true;
    }
    let pins = send(1);
    let studio = pins && send(2);
    match snapshot(pins, studio, false) {
        3 => true,
        2 => {
            send(3);
            false
        }
        _ => false,
    }
}
/// # Safety
/// The application owns the context and executes a synchronous native command.
/// 1 save pins, 2 save document, 3 discard pins, 4 discard document.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_prepare_v1(
    cancel: bool,
    ctx: *mut std::ffi::c_void,
    send: unsafe extern "C" fn(*mut std::ffi::c_void, u8) -> bool,
) -> bool {
    prepare(cancel, |op| unsafe { send(ctx, op) })
}
pub fn studio_target(platform: u8, selected: bool) -> u8 {
    if selected && platform <= 6 {
        platform
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_studio_order_v1(mask: u8) -> u32 {
    (1..=6).rev().fold(0, |order, id| {
        let tag = studio_target(id, mask & (1 << (id - 1)) != 0);
        if tag == 0 {
            order
        } else {
            (order << 4) | u32::from(tag)
        }
    })
}
pub fn render_plan(ok: bool, save: bool, refine: bool) -> u8 {
    if ok {
        u8::from(save) | (u8::from(refine) << 1)
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_render_plan_v1(
    ok: bool,
    save: bool,
    fixture: bool,
    enabled: bool,
    overridden: bool,
) -> u8 {
    render_plan(
        ok,
        super::session::faber_icon_autosave_v1(save, ok, fixture),
        super::studio::refinement(true, enabled, overridden, 0) == super::studio::Action::Compile,
    )
}
#[no_mangle]
pub extern "C" fn faber_icon_scan_v1(primary: bool, tray: bool) -> u8 {
    match (primary, tray) {
        (true, _) => 1,
        (_, true) => 2,
        _ => 0,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rollback_only_completed_writes() {
        for (cancel, failed, expected) in [
            (false, 1, vec![1]),
            (false, 2, vec![1, 2, 3]),
            (true, 0, vec![4, 3]),
            (false, 0, vec![1, 2]),
        ] {
            let mut trace = Vec::new();
            assert_eq!(
                prepare(cancel, |op| {
                    trace.push(op);
                    op != failed
                }),
                failed == 0
            );
            assert_eq!(trace, expected);
        }
    }
    #[test]
    fn target_order_and_render_isolation() {
        assert_eq!(faber_icon_studio_order_v1(63), 0x654321);
        assert_eq!(faber_icon_studio_order_v1(33), 0x61);
        assert_eq!(faber_icon_render_plan_v1(true, true, true, true, false), 2);
        assert_eq!(
            faber_icon_render_plan_v1(false, true, false, true, false),
            0
        );
    }
}
