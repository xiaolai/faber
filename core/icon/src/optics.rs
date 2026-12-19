//! Optical measurements over tightly packed, premultiplied RGBA pixels.
pub fn stroke(high: u64, low: u64) -> u8 {
    if high < 128 {
        0
    } else if low < 64 {
        1
    } else {
        2
    }
}
pub fn alpha_zone(alpha: u64, cut: u64, upper: u64) -> u8 {
    if alpha == 0 {
        0
    } else if cut == 0 {
        1
    } else if alpha < cut {
        0
    } else if alpha < upper {
        3
    } else {
        2
    }
}
pub fn outside(alpha: u64, cut: u64, android: bool, pwa: bool) -> u8 {
    if alpha <= cut {
        0
    } else {
        1 + u8::from(android) + 2 * u8::from(pwa)
    }
}
pub fn placement(trimmed: bool, weight: bool, center: bool) -> u8 {
    if trimmed {
        u8::from(weight) + 2 * u8::from(center)
    } else {
        0
    }
}
pub fn snap(size: u64) -> bool {
    size <= 32
}
pub fn desktop(selected: bool, plate: bool, platform: u8, corners: u64) -> bool {
    selected && plate && matches!(platform, 3 | 4) && corners >= 3
}
pub fn contrast(alpha: u64) -> bool {
    alpha > 32
}
#[no_mangle]
pub extern "C" fn faber_icon_alpha_v1(a: u8, cut: u8, ramp: u8) -> u8 {
    let upper = cut.saturating_add(ramp);
    match alpha_zone(a.into(), cut.into(), upper.into()) {
        0 => 0,
        1 => a,
        2 => 255,
        _ => {
            let t = f64::from(a - cut) / f64::from(upper - cut);
            (t * t * (3. - 2. * t) * 255.).round() as u8
        }
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_overshoot_v1(fill: f64) -> f64 {
    if !fill.is_finite() {
        return 1.;
    }
    1. + 0.08 * ((0.92 - fill.clamp(0., 1.)) / 0.42).clamp(0., 1.)
}
#[repr(C)]
#[derive(Default, Debug)]
pub struct Measurement {
    x: usize,
    y: usize,
    w: usize,
    h: usize,
    fill: f64,
    overshoot: f64,
    cx: f64,
    cy: f64,
    dx: f64,
    dy: f64,
    coverage: f64,
}
fn measure(data: &[u8], w: usize, h: usize, cut: u8) -> Measurement {
    let (mut x, mut y, mut right, mut bottom) = (w, h, 0, 0);
    let (mut ink, mut total, mut xs, mut ys) = (0., 0., 0., 0.);
    for (index, p) in data.as_chunks::<4>().0.iter().enumerate() {
        let a = f64::from(p[3]) / 255.;
        total += a;
        if outside(p[3].into(), cut.into(), false, false) == 0 {
            continue;
        }
        let (u, v) = (index % w, index / w);
        x = x.min(u);
        y = y.min(v);
        right = right.max(u + 1);
        bottom = bottom.max(v + 1);
        ink += a;
        xs += (u as f64 + 0.5) * a;
        ys += (v as f64 + 0.5) * a;
    }
    if ink == 0. {
        return Measurement::default();
    }
    let (iw, ih) = (right - x, bottom - y);
    let (cx, cy) = (xs / ink, ys / ink);
    let fill = (ink / (iw * ih) as f64).clamp(0., 1.);
    Measurement {
        x,
        y,
        w: iw,
        h: ih,
        fill,
        overshoot: faber_icon_overshoot_v1(fill),
        cx,
        cy,
        dx: (cx - (x as f64 + iw as f64 * 0.5)) / iw as f64,
        dy: (cy - (y as f64 + ih as f64 * 0.5)) / ih as f64,
        coverage: (total / (w * h) as f64).clamp(0., 1.),
    }
}
/// # Safety
/// Input references n readable bytes. No pointer escapes this call.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_ink_v1(
    data: *const u8,
    n: usize,
    w: usize,
    h: usize,
    cut: u8,
) -> Measurement {
    if data.is_null()
        || n == 0
        || n > isize::MAX as usize
        || w.checked_mul(h).and_then(|v| v.checked_mul(4)) != Some(n)
    {
        return Measurement::default();
    }
    measure(unsafe { std::slice::from_raw_parts(data, n) }, w, h, cut)
}
#[repr(C)]
pub struct Layout {
    canvas_w: f64,
    canvas_h: f64,
    ink_w: f64,
    ink_h: f64,
    dx: f64,
    dy: f64,
    scale: f64,
    overshoot: f64,
    size: usize,
    empty: bool,
    trim: bool,
    weight: bool,
    center: bool,
}
#[repr(C)]
#[derive(Default)]
pub struct Frame {
    x: f64,
    y: f64,
    w: f64,
    h: f64,
    dx: f64,
    dy: f64,
    scale: f64,
    overshoot: f64,
    span: f64,
    size: usize,
}
#[no_mangle]
pub extern "C" fn faber_icon_place_v1(layout: Layout) -> Frame {
    let scale = super::document_host::faber_icon_clamp_v1(2, layout.scale);
    let size = layout.size.max(1);
    if layout.empty {
        return Frame {
            size,
            scale,
            overshoot: 1.,
            ..Frame::default()
        };
    }
    let side = size as f64;
    let mode = placement(layout.trim, layout.weight, layout.center);
    let overshoot = if mode & 1 != 0 { layout.overshoot } else { 1. };
    let scale = (scale * overshoot).min(0.94);
    let (sw, sh) = if layout.trim {
        (layout.ink_w.max(1.), layout.ink_h.max(1.))
    } else {
        (layout.canvas_w.max(1.), layout.canvas_h.max(1.))
    };
    let rounded = snap(size as u64);
    let quantize = |v: f64| {
        if rounded {
            v.round().clamp(1., side)
        } else {
            v
        }
    };
    let major = quantize(side * scale);
    let minor = quantize(major * (sw.min(sh) / sw.max(sh)));
    let (w, h) = if sw >= sh {
        (major, minor)
    } else {
        (minor, major)
    };
    let axis = |span: f64, offset: f64| {
        let limit = side * 0.06;
        let shift = if mode & 2 != 0 {
            (offset * span * 0.5).clamp(-limit, limit)
        } else {
            0.
        };
        let origin = (side - span) * 0.5 + shift;
        let value = if rounded { origin.floor() } else { origin };
        (value.clamp(0., (side - span).max(0.)), shift)
    };
    let (x, dx) = axis(w, -layout.dx);
    let (y, dy) = axis(h, layout.dy);
    let span = if layout.trim {
        major
    } else {
        (layout.ink_w * (w / sw)).max(layout.ink_h * (h / sh))
    };
    Frame {
        x,
        y,
        w,
        h,
        dx,
        dy,
        scale,
        overshoot,
        span,
        size,
    }
}
#[repr(C)]
#[derive(Default)]
pub struct Zones {
    android: f64,
    pwa: f64,
}
const N: usize = 128;
const BYTES: usize = N * N * 4;
/// # Safety
/// Input references n readable bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_zones_v1(data: *const u8, n: usize, cut: u8) -> Zones {
    if data.is_null() || n != BYTES {
        return Zones::default();
    }
    let data = unsafe { std::slice::from_raw_parts(data, n) };
    let center = N as f64 * 0.5;
    let small = 66. / 108. * center;
    let large = 0.8 * center;
    let (mut total, mut android, mut pwa) = (0., 0., 0.);
    for (i, p) in data.as_chunks::<4>().0.iter().enumerate() {
        let x = (i % N) as f64 + 0.5 - center;
        let y = (i / N) as f64 + 0.5 - center;
        let d = x * x + y * y;
        let flags = outside(
            p[3] as u64,
            cut as u64,
            d > small * small,
            d > large * large,
        );
        if flags == 0 {
            continue;
        }
        total += 1.;
        android += f64::from((flags - 1) & 1);
        pwa += f64::from((flags - 1) >> 1);
    }
    if total == 0. {
        return Zones::default();
    }
    Zones {
        android: android / total,
        pwa: pwa / total,
    }
}
fn lum(p: &[u8], alpha: f64) -> f64 {
    let linear = |v: u8| {
        let c = (f64::from(v) / 255. / alpha).min(1.);
        if c <= 0.03928 {
            c / 12.92
        } else {
            ((c + 0.055) / 1.055).powf(2.4)
        }
    };
    0.2126 * linear(p[0]) + 0.7152 * linear(p[1]) + 0.0722 * linear(p[2])
}
/// # Safety
/// Input buffers reference n and m readable bytes respectively.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_metric_v1(
    mode: u8,
    a: *const u8,
    n: usize,
    b: *const u8,
    m: usize,
) -> f64 {
    if a.is_null()
        || b.is_null()
        || n != BYTES
        || !matches!(mode, 0 | 1)
        || m != if mode == 0 { 18 * 18 * 4 } else { BYTES }
    {
        return f64::NAN;
    }
    let a = unsafe { std::slice::from_raw_parts(a, n) };
    let b = unsafe { std::slice::from_raw_parts(b, m) };
    let (mut total, mut fg, mut bg) = (0., 0., 0.);
    for (i, p) in a.as_chunks::<4>().0.iter().enumerate() {
        if mode == 0 {
            let k = ((i / N) * 18 / N) * 18 + (i % N) * 18 / N;
            let v = stroke(p[3].into(), b[4 * k + 3].into());
            total += f64::from(v != 0);
            fg += f64::from(v == 2);
        } else if contrast(p[3].into()) {
            let alpha = f64::from(p[3]) / 255.;
            total += alpha;
            fg += lum(p, alpha) * alpha;
            bg += lum(&b[i * 4..], 1.) * alpha;
        }
    }
    if mode == 0 {
        return if total == 0. { 1. } else { fg / total };
    }
    if total == 0. {
        return f64::NAN;
    }
    (fg.max(bg) / total + 0.05) / (fg.min(bg) / total + 0.05)
}
#[no_mangle]
pub extern "C" fn faber_icon_desktop_warning_v1(
    selected: bool,
    plate: bool,
    platform: u8,
    alphas: u32,
) -> bool {
    let corners = alphas.to_le_bytes().iter().filter(|&&a| a < 32).count();
    desktop(selected, plate, platform, corners as u64)
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn alpha_boundaries() {
        for cut in 0..=255 {
            for ramp in [0, 1, 28, 255] {
                let mut last = 0;
                for alpha in 0..=255 {
                    let out = faber_icon_alpha_v1(alpha, cut, ramp);
                    assert!(out >= last);
                    if alpha < cut {
                        assert_eq!(out, 0);
                    }
                    last = out;
                }
            }
        }
    }
    #[test]
    fn measure_opaque_and_transparent() {
        assert_eq!(measure(&[0; 16], 2, 2, 12).w, 0);
        let ink = measure(&[255; 16], 2, 2, 12);
        assert_eq!((ink.w, ink.h, ink.fill, ink.cx, ink.dy), (2, 2, 1., 1., 0.));
        assert_eq!(
            unsafe { faber_icon_ink_v1([0; 4].as_ptr(), 4, usize::MAX, 2, 0) }.w,
            0
        );
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_audit_input_v1(layers: bool, decoded: bool, ink: bool) -> bool {
    layers && decoded && ink
}
#[no_mangle]
pub extern "C" fn faber_icon_trim_frame_v1(trim: bool, available: bool) -> bool {
    trim && available
}
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Sample {
    pixels: *const u8,
    count: usize,
}
#[repr(C)]
pub struct Sampling {
    foreground: usize,
    reference: usize,
    tiny: usize,
    tray: usize,
    corner: usize,
}
#[no_mangle]
pub extern "C" fn faber_icon_sampling_v1() -> Sampling {
    Sampling {
        foreground: 256,
        reference: N,
        tiny: 16,
        tray: 18,
        corner: 64,
    }
}
#[repr(C)]
pub struct Audit {
    coverage: f64,
    survival: f64,
    android: f64,
    pwa: f64,
    light: f64,
    dark: f64,
}
/// # Safety
/// All samples are optional, otherwise each must reference count bytes of borrowed premultiplied RGBA.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_audit_v1(
    tiny: Sample,
    high: Sample,
    low: Sample,
    fg: Sample,
    light: Sample,
    dark: Sample,
    cut: u8,
) -> Audit {
    let tiny_side = faber_icon_sampling_v1().tiny;
    let ink = if !tiny.pixels.is_null() && tiny.count == tiny_side * tiny_side * 4 {
        let bytes = unsafe { std::slice::from_raw_parts(tiny.pixels, tiny.count) };
        measure(bytes, tiny_side, tiny_side, cut)
    } else {
        Measurement::default()
    };
    let metric = |mode, a: Sample, b: Sample| unsafe {
        faber_icon_metric_v1(mode, a.pixels, a.count, b.pixels, b.count)
    };
    let survival = metric(0, high, low);
    let zones = unsafe { faber_icon_zones_v1(fg.pixels, fg.count, cut) };
    Audit {
        coverage: crate::host_input::faber_icon_coverage16_v1(ink.w as _, ink.h as _),
        survival: if survival.is_finite() { survival } else { 1. },
        android: zones.android,
        pwa: zones.pwa,
        light: metric(1, fg, light),
        dark: metric(1, fg, dark),
    }
}
/// # Safety
/// The input must be readable for count bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_corner_alpha_v1(pixels: *const u8, count: usize) -> u32 {
    let size = faber_icon_sampling_v1().corner;
    if pixels.is_null() || count != size * size * 4 {
        return u32::MAX;
    }
    let data = unsafe { std::slice::from_raw_parts(pixels, count) };
    u32::from_be_bytes([0, size - 1, size * (size - 1), size * size - 1].map(|i| data[i * 4 + 3]))
}
#[test]
fn audit_coverage() {
    let tiny = [255; 16 * 16 * 4];
    let sample = Sample {
        pixels: tiny.as_ptr(),
        count: tiny.len(),
    };
    let a = unsafe { faber_icon_audit_v1(sample, sample, sample, sample, sample, sample, 10) };
    assert_eq!((a.coverage, a.survival, a.android, a.pwa), (1., 1., 0., 0.));
    assert!(a.light.is_nan())
}
