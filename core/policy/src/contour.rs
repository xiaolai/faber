//! Normalized mask geometry. Angles increase clockwise in image coordinates.
use std::f64::consts::{FRAC_PI_2, TAU};
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Mask {
    shape: u8,
    exponent: f64,
    bleed: f64,
    diameter: f64,
    corner: f64,
}
#[repr(C)]
pub struct Point {
    x: f64,
    y: f64,
}
pub fn contour(shape: u8, lower_right: bool) -> u8 {
    match shape {
        0 => 50,
        1 => 20,
        2 => 40,
        3 => 60,
        4 if lower_right => 100,
        4 => 20,
        5 => 32,
        6 => 48,
        _ => 0,
    }
}
pub fn perimeter(boxed: bool, sharp: bool) -> u8 {
    if !boxed {
        0
    } else if sharp {
        1
    } else {
        2
    }
}
#[no_mangle]
pub extern "C" fn faber_contour_count_v1(shape: u8, count: i64) -> usize {
    let count = count.clamp(16, 1 << 20) as usize;
    match shape {
        0..=8 => count,
        9 => count / 4 * 4,
        _ => 0,
    }
}
fn sample(mask: Mask, i: usize, n: usize) -> Point {
    let cr = mask.corner.clamp(0., 0.5);
    let mode = perimeter(mask.shape == 9, cr <= 0.0001);
    if mode != 0 {
        let side = n / 4;
        let t = (i % side) as f64 / side as f64;
        let q = i / side;
        if mode == 1 {
            let (x, y) = [(t, 0.), (1., t), (1. - t, 1.), (0., 1. - t)][q];
            return Point { x, y };
        }
        let (x, y) = [(1. - cr, cr), (1. - cr, 1. - cr), (cr, 1. - cr), (cr, cr)][q];
        let a = (q as f64 - 1.) * FRAC_PI_2 + t * FRAC_PI_2;
        return Point {
            x: x + cr * a.cos(),
            y: y + cr * a.sin(),
        };
    }
    let a = i as f64 / n as f64 * TAU;
    let (c, s) = (a.cos(), a.sin());
    let trim = 0.5 - mask.bleed;
    if mask.shape == 7 {
        let r = trim * (0.94 + 0.06 * (3. * a - 0.4).cos());
        return Point {
            x: 0.5 + r * c,
            y: 0.5 + r * s,
        };
    }
    let radius = match mask.shape {
        0 | 6 => 0.5,
        8 if mask.diameter.is_nan() => 0.4,
        8 => mask.diameter / 2.,
        _ => trim,
    };
    let exponent = match mask.shape {
        8 => 2.,
        1 | 4 => f64::from(contour(mask.shape, c > 0. && s > 0.)) / 10.,
        _ if mask.exponent.is_nan() => f64::from(contour(mask.shape, false)) / 10.,
        _ => mask.exponent,
    };
    let axis = |v: f64| 0.5 + radius * v.signum() * v.abs().powf(2. / exponent.max(1.));
    Point {
        x: axis(c),
        y: axis(s),
    }
}
/// # Safety
/// Output must hold n consecutive writable points.
#[no_mangle]
pub unsafe extern "C" fn faber_contour_v1(mask: Mask, out: *mut Point, n: usize) -> bool {
    if out.is_null() || n == 0 || n != faber_contour_count_v1(mask.shape, n as i64) {
        return false;
    }
    for i in 0..n {
        unsafe { out.add(i).write(sample(mask, i, n)) }
    }
    true
}
#[test]
fn sample_bounds_and_cardinality() {
    for shape in 0..10 {
        for corner in [0., 0.2] {
            let mask = Mask {
                shape,
                corner,
                bleed: 0.1,
                exponent: f64::NAN,
                diameter: f64::NAN,
            };
            let n = faber_contour_count_v1(shape, 127);
            assert_eq!(n, if shape == 9 { 124 } else { 127 });
            for i in 0..n {
                let p = sample(mask, i, n);
                assert!((0.0..=1.0).contains(&p.x) && (0.0..=1.0).contains(&p.y))
            }
        }
    }
    assert_eq!(faber_contour_count_v1(0, i64::MIN), 16);
    assert_eq!(faber_contour_count_v1(9, i64::MAX), 1 << 20);
}
