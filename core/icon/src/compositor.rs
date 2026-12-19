//! Portable geometry and appearance decisions for platform compositors.
use crate::material::Paint;

#[repr(C)]
pub struct Mask {
    pub corner: f64,
    pub safe: f64,
    pub optical: f64,
    pub trimmed: f64,
    pub tight: f64,
    pub margin: f64,
    pub side: f64,
    pub circular: bool,
}
#[no_mangle]
pub extern "C" fn faber_icon_platform_v1(id: u8, width: f64, height: f64) -> Mask {
    let safe = match id {
        1 | 8 => 0.8,
        2..=5 => 66. / 108.,
        6 => 0.72,
        7 => 0.84,
        _ => 0.,
    };
    let (corner, trimmed) = match id {
        1 | 3 | 6 => (0.2237, 0.038),
        2 => (0.5, 1. - std::f64::consts::PI / 4.),
        4 => (0.2, 0.034),
        5 => (0.5, 0.172),
        8 => (0.5, 1. - std::f64::consts::PI * 0.4 * 0.4),
        _ => (0., 0.),
    };
    Mask {
        corner,
        safe,
        optical: if id == 1 { 0.68 } else { 0. },
        trimmed,
        tight: if id == 5 { 0.12 } else { 0. },
        margin: (1. - safe) * 50.,
        side: width.min(height) * safe,
        circular: matches!(id, 2..=5 | 8),
    }
}
#[repr(C)]
pub struct Squircle {
    p: f64,
    c1: f64,
    c2: f64,
    p1x: f64,
    p1y: f64,
    c3x: f64,
    c3y: f64,
}
#[no_mangle]
pub extern "C" fn faber_icon_squircle_v1(side: f64) -> Squircle {
    let factor = 1.52866483;
    let radius = (side * faber_icon_platform_v1(1, side, side).corner).min((side * 0.5) / factor);
    Squircle {
        p: factor * radius,
        c1: 1.08849323 * radius,
        c2: 0.86840689 * radius,
        p1x: 0.66993427 * radius,
        p1y: 0.065496 * radius,
        c3x: 0.37282392 * radius,
        c3y: 0.16354185 * radius,
    }
}

#[repr(C)]
pub struct Dock {
    pub inset: f64,
    pub size: f64,
    pub offset: f64,
    pub blur: f64,
}
#[no_mangle]
pub extern "C" fn faber_icon_dock_v1(canvas: usize, rounded: bool) -> Dock {
    let scale = canvas as f64 / 1024.;
    let units = |v: f64| {
        if rounded {
            (v * scale).round()
        } else {
            v * scale
        }
    };
    Dock {
        inset: units(100.),
        size: units(824.),
        offset: -10. * scale,
        blur: 18. * scale,
    }
}
pub fn dock_fit(same: bool, aligned: bool, corners: bool) -> bool {
    same && aligned && corners
}
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Bounds {
    pub x: usize,
    pub y: usize,
    pub w: usize,
    pub h: usize,
}
#[no_mangle]
pub extern "C" fn faber_icon_dock_fit_v1(
    canvas: usize,
    w: usize,
    h: usize,
    b: Bounds,
    corners: bool,
) -> bool {
    let plan = faber_icon_dock_v1(canvas, true);
    let aligned = (b.x as f64 - plan.inset).abs() <= 2.
        && (b.y as f64 - plan.inset).abs() <= 2.
        && (b.w as f64 - plan.size).abs() <= 4.
        && (b.h as f64 - plan.size).abs() <= 4.;
    dock_fit(w == canvas && h == canvas, aligned, corners)
}

/// # Safety
/// Pixels must be a valid readable RGBA buffer of len bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_corners_v1(
    pixels: *const u8,
    len: usize,
    w: usize,
    h: usize,
    b: Bounds,
) -> bool {
    if pixels.is_null()
        || len == 0
        || len > isize::MAX as usize
        || w.checked_mul(h).and_then(|n| n.checked_mul(4)) != Some(len)
    {
        return false;
    }
    let data = unsafe { std::slice::from_raw_parts(pixels, len) };
    let pad = (b.w as f64 * 0.015).round().max(2.) as usize;
    let samples = |x: usize, n: usize| {
        [
            x.checked_add(pad),
            x.checked_add(n).and_then(|s| s.checked_sub(1 + pad)),
        ]
    };
    for y in samples(b.y, b.h).into_iter().flatten().filter(|y| *y < h) {
        for x in samples(b.x, b.w).into_iter().flatten().filter(|x| *x < w) {
            if data[(y * w + x) * 4 + 3] >= 128 {
                return false;
            }
        }
    }
    true
}

#[no_mangle]
pub extern "C" fn faber_icon_visible_v1(limited: bool, included: bool) -> bool {
    !limited || included
}
#[no_mangle]
pub extern "C" fn faber_icon_treatment_v1(appearance: u8, explicit: bool) -> u8 {
    if explicit || appearance > 3 {
        0
    } else {
        appearance
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_wash_v1(id: u8, r: f64, g: f64, b: f64) -> Paint {
    match id {
        1 => Paint {
            a: [0.09, 0.10, 0.13, 0.72],
            b: [0.04, 0.045, 0.06, 0.82],
            x: 0.5,
            u: 0.5,
            ..Default::default()
        },
        2 => Paint {
            a: [0.92, 0.95, 0.99, 0.56],
            b: [0.76, 0.82, 0.90, 0.42],
            x: 0.,
            u: 1.,
            ..Default::default()
        },
        3 => Paint {
            a: [0.5, 0.5, 0.5, 1.],
            b: [r * 0.35, g * 0.35, b * 0.35, 0.68],
            ..Default::default()
        },
        _ => Paint::default(),
    }
}
#[test]
fn dock_fit_requires_matching_ink_and_transparency() {
    let b = Bounds {
        x: 100,
        y: 100,
        w: 824,
        h: 824,
    };
    assert!(faber_icon_dock_fit_v1(1024, 1024, 1024, b, true));
    assert!(!faber_icon_dock_fit_v1(
        1024,
        1024,
        1024,
        Bounds { x: 103, ..b },
        true
    ));
    let mut pixels = [0; 10 * 10 * 4];
    let rect = Bounds {
        x: 0,
        y: 0,
        w: 10,
        h: 10,
    };
    let corners = |p: &[u8]| unsafe { faber_icon_corners_v1(p.as_ptr(), p.len(), 10, 10, rect) };
    assert!(corners(&pixels));
    pixels[4 * 22 + 3] = 128;
    assert!(!corners(&pixels));
}

#[no_mangle]
pub extern "C" fn faber_icon_mask_path_v1(mask: u8) -> u8 {
    match mask {
        1 | 3 | 6 => 1,
        2 => 2,
        4 => 3,
        5 => 4,
        8 => 5,
        _ => 0,
    }
}
pub fn cast_shadow(kind: u8, positive: bool) -> u8 {
    if positive && matches!(kind, 1 | 2) {
        kind
    } else {
        0
    }
}
#[repr(C)]
pub struct Effects {
    red: f64,
    green: f64,
    blue: f64,
    alpha: f64,
    tint: f64,
}
#[no_mangle]
pub extern "C" fn faber_icon_effects_v1(
    kind: u8,
    opacity: f64,
    red: f64,
    green: f64,
    blue: f64,
    tinted: bool,
) -> Effects {
    let shadow = cast_shadow(kind, opacity > 0.);
    let scale = if shadow == 2 { 0.4 } else { 0. };
    Effects {
        red: red * scale,
        green: green * scale,
        blue: blue * scale,
        alpha: if shadow == 0 { 0. } else { opacity.min(1.) },
        tint: if tinted { 0.75 } else { 0. },
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_bg_source_v1(bare: bool, replacement: bool) -> u8 {
    if bare {
        0
    } else if replacement {
        2
    } else {
        1
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_layer_role_v1(slot: usize, total: usize) -> u8 {
    use std::cmp::Ordering::*;
    match slot.cmp(&total) {
        Less => 1,
        Equal => 2,
        Greater => 0,
    }
}
#[test]
fn chromatic_shadow() {
    let plan = faber_icon_effects_v1(2, 1.4, 1., 0., 0.5, true);
    assert_eq!(
        (plan.red, plan.green, plan.blue, plan.alpha, plan.tint),
        (0.4, 0., 0.2, 1., 0.75)
    );
    assert_eq!(faber_icon_effects_v1(0, 1., 1., 1., 1., false).alpha, 0.);
}
