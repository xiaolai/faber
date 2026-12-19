//! Ordered gradient and deterministic texture passes, shared by all renderers.
pub fn grain(bucket: u64, brush: bool) -> u8 {
    let (low, high) = if brush { (72, 184) } else { (40, 215) };
    if bucket < low {
        1
    } else if bucket > high {
        2
    } else {
        0
    }
}
pub fn material_steps(id: u64) -> u8 {
    match id {
        1 | 6 => 3,
        5 => 1,
        2..=4 => 2,
        _ => 0,
    }
}

#[repr(C)]
#[derive(Default, Debug, PartialEq)]
pub struct Paint {
    pub a: [f64; 4],
    pub b: [f64; 4],
    pub c: [f64; 4],
    pub middle: f64,
    pub x: f64,
    pub y: f64,
    pub u: f64,
    pub v: f64,
    pub radius: f64,
    pub width: usize,
    pub height: usize,
    pub extend: bool,
}

#[no_mangle]
pub extern "C" fn faber_icon_material_steps_v1(id: u8) -> u8 {
    material_steps(id as u64)
}

#[no_mangle]
pub extern "C" fn faber_icon_material_v1(id: u8, pass: u8, size: usize) -> Paint {
    if size == 0 || size > crate::MAX_CANVAS as usize {
        return Paint::default();
    }
    let d = size as f64;
    match (id, pass) {
        (1, 0) => Paint {
            a: [0.972, 0.968, 0.949, 1.0],
            b: [0.945, 0.937, 0.906, 1.0],
            x: 0.,
            y: d,
            u: d,
            v: 0.,
            ..Default::default()
        },
        (1, 1) => Paint {
            a: [1.0, 0.996, 0.984, 0.45],
            b: [0.918, 0.902, 0.859, 0.18],
            x: d * 0.5,
            y: d * 0.62,
            radius: d * 0.78,
            extend: true,
            ..Default::default()
        },
        (2, 0) => Paint {
            a: [0.968, 0.976, 0.992, 1.0],
            b: [0.894, 0.914, 0.949, 1.0],
            c: [0.847, 0.875, 0.922, 1.0],
            middle: 0.55,
            x: 0.,
            y: d,
            u: d,
            v: 0.,
            ..Default::default()
        },
        (2, 1) => Paint {
            a: [1.0, 1.0, 1.0, 0.72],
            b: [1.0, 1.0, 1.0, 0.0],
            x: d * 0.28,
            y: d * 0.78,
            radius: d * 0.65,
            extend: false,
            ..Default::default()
        },
        (3, 0) => Paint {
            a: [0.114, 0.125, 0.157, 1.0],
            b: [0.055, 0.063, 0.082, 1.0],
            c: [0.031, 0.035, 0.047, 1.0],
            middle: 0.52,
            x: d * 0.5,
            y: d,
            u: d * 0.5,
            v: 0.,
            ..Default::default()
        },
        (3, 1) => Paint {
            a: [0.34, 0.39, 0.50, 0.24],
            b: [0.03, 0.035, 0.047, 0.0],
            x: d * 0.5,
            y: d * 0.86,
            radius: d * 0.62,
            extend: false,
            ..Default::default()
        },
        (4, 0) => Paint {
            a: [0.024, 0.306, 0.231, 1.0],
            b: [0.008, 0.173, 0.133, 1.0],
            x: d * 0.5,
            y: d,
            u: d * 0.5,
            v: 0.,
            ..Default::default()
        },
        (4, 1) => Paint {
            a: [0.204, 0.827, 0.600, 0.58],
            b: [0.063, 0.725, 0.506, 0.22],
            c: [0.008, 0.173, 0.133, 0.0],
            middle: 0.42,
            x: d * 0.5,
            y: d * 0.66,
            radius: d * 0.68,
            extend: false,
            ..Default::default()
        },
        (5, 0) => Paint {
            a: [1.0, 1.0, 1.0, 1.0],
            b: [0.969, 0.973, 0.980, 1.0],
            x: d * 0.5,
            y: d,
            u: d * 0.5,
            v: 0.,
            ..Default::default()
        },
        (6, 0) => Paint {
            a: [0.835, 0.851, 0.875, 1.0],
            b: [0.710, 0.729, 0.761, 1.0],
            c: [0.588, 0.612, 0.647, 1.0],
            middle: 0.52,
            x: 0.,
            y: d,
            u: d,
            v: 0.,
            ..Default::default()
        },
        (6, 1) => Paint {
            a: [1.0, 1.0, 1.0, 0.32],
            b: [1.0, 1.0, 1.0, 0.0],
            x: d * 0.36,
            y: d * 0.74,
            radius: d * 0.68,
            extend: false,
            ..Default::default()
        },

        (1, 2) => {
            let step = (size / 256).max(2);
            Paint {
                a: [0.42, 0.39, 0.34, 0.022],
                b: [1., 1., 1., 0.022 * 0.85],
                width: step,
                height: step,
                ..Default::default()
            }
        }
        (6, 2) => Paint {
            a: [0.28, 0.30, 0.34, 0.038],
            b: [1., 1., 1., 0.045],
            width: size,
            height: (size / 256).max(1),
            ..Default::default()
        },
        _ => Paint::default(),
    }
}

/// # Safety
/// Output must hold exactly len writable bytes without aliases.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_grain_v1(
    id: u8,
    size: usize,
    out: *mut u8,
    len: usize,
) -> bool {
    let plan = faber_icon_material_v1(id, 2, size);
    if out.is_null()
        || plan.width == 0
        || len != size.div_ceil(plan.width) * size.div_ceil(plan.height)
    {
        return false;
    }
    let mut state: u64 = if id == 1 {
        0x5EED_1024
    } else {
        0x717A_4100_2026
    };
    for byte in std::slice::from_raw_parts_mut(out, len) {
        state = state
            .wrapping_mul(6364136223846793005)
            .wrapping_add(1442695040888963407);
        *byte = grain(state >> 56, id == 6);
    }
    true
}
#[no_mangle]
pub extern "C" fn faber_icon_gradient_v1(size: usize, radial: bool, degrees: f64) -> Paint {
    let d = size as f64;
    let h = d * 0.5;
    if radial {
        return Paint {
            x: h,
            y: h,
            radius: d * 0.72,
            extend: true,
            ..Default::default()
        };
    }
    let angle = degrees * std::f64::consts::PI / 180.;
    let (dx, dy) = (angle.sin() * h, angle.cos() * h);
    Paint {
        x: h - dx,
        y: h + dy,
        u: h + dx,
        v: h - dy,
        ..Default::default()
    }
}
#[test]
fn material_order() {
    for id in 1..=6 {
        let n = faber_icon_material_steps_v1(id);
        for pass in 0..n {
            let p = faber_icon_material_v1(id, pass, 64);
            assert!(p.a[3] > 0.);
            match pass {
                0 => assert_eq!(p.y, 64.),
                1 => assert!(p.radius > 0.),
                _ => assert!(p.width > 0),
            }
        }
        assert_eq!(faber_icon_material_v1(id, n, 64), Paint::default());
    }
    let mut bytes = [0; 16];
    assert!(!unsafe { faber_icon_grain_v1(6, 16, bytes.as_mut_ptr(), 15) });
    assert!(unsafe { faber_icon_grain_v1(6, 16, bytes.as_mut_ptr(), 16) });
    assert_eq!(bytes, [0, 2, 2, 0, 0, 1, 0, 2, 0, 0, 0, 1, 0, 0, 0, 0]);
}
