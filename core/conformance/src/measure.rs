//! Geometry and contrast grading for measured UI evidence.
use crate::grading::{apca, bits, hex, luminance, number, rgb};
pub fn sample(
    visible: bool,
    enabled: bool,
    foreground: bool,
    alpha: bool,
    opaque: bool,
    image: bool,
) -> u8 {
    if !(visible && enabled && foreground && alpha) {
        0
    } else if opaque {
        1
    } else if image {
        2
    } else {
        0
    }
}
pub fn noisy(transparent: bool, stable: bool, variable: bool) -> bool {
    transparent || (!stable && variable)
}
pub fn contrast_fail(large: bool, ui: bool, wt: bool, wu: bool, at: bool, au: bool) -> u8 {
    if large || ui {
        4 | u8::from(wu) | (u8::from(au) << 1)
    } else {
        u8::from(wt) | (u8::from(at) << 1)
    }
}
pub fn accessible_name(
    check: bool,
    enabled: bool,
    action: bool,
    image: bool,
    decorative: bool,
    named: bool,
) -> bool {
    check && enabled && (action || image) && !decorative && !named
}
pub fn geometry_target(
    enabled: bool,
    action: bool,
    inline: bool,
    web: bool,
    hit: bool,
    bounds: bool,
) -> u8 {
    if !enabled || !action || inline {
        0
    } else if web && !hit && bounds {
        2
    } else {
        1
    }
}
pub fn safe_area(hit: bool, ignore: bool, outside: bool, overlap: bool) -> bool {
    hit && !ignore && (outside || overlap)
}
pub fn cjk_truncated(
    cjk: bool,
    truncated: bool,
    changed: bool,
    overflow: bool,
    title: bool,
    name: bool,
) -> bool {
    cjk && (truncated || changed || overflow) && !(title && name)
}
pub fn clip_reason(
    viewport: bool,
    container: bool,
    popover: bool,
    width: bool,
    vertical: bool,
    height: bool,
) -> u8 {
    if viewport {
        1
    } else if container && !popover {
        2
    } else if width {
        3
    } else if vertical && height {
        4
    } else {
        0
    }
}
pub fn target_failure(
    gtk: bool,
    allocated: bool,
    short: bool,
    hit: bool,
    floor: bool,
    small: bool,
) -> u8 {
    if gtk {
        u8::from(allocated && short)
    } else if hit && floor && small {
        2
    } else {
        0
    }
}

fn pixels(f: &[&str]) -> Option<String> {
    let [transparent, threshold, data] = f else {
        return None;
    };
    let [transparent] = bits(&[transparent])?;
    let threshold = number(threshold)?;
    let (chunks, rest) = data.as_bytes().as_chunks::<6>();
    let n = chunks.len();
    if n == 0 || n > 97 * 97 || !rest.is_empty() {
        return None;
    }
    let mut colors = Vec::with_capacity(n);
    let mut hist = [[0usize; 256]; 3];
    for p in chunks {
        let mut pixel = [0u8; 3];
        for (i, c) in pixel.iter_mut().enumerate() {
            *c = (hex(p[i * 2])? * 16 + hex(p[i * 2 + 1])?) as u8;
            hist[i][*c as usize] += 1;
        }
        colors.push(pixel);
    }
    let mut medians = [0u8; 3];
    let mut variable = false;
    for (channel, h) in hist.iter().enumerate() {
        let mut cumulative = 0;
        let mut median = 0;
        let mut sum = 0.;
        let mut squares = 0.;
        for (i, &count) in h.iter().enumerate() {
            for m in [(n - 1) / 2, n / 2] {
                if (cumulative..cumulative + count).contains(&m) {
                    median += i;
                }
            }
            cumulative += count;
            sum += (count * i) as f64;
            squares += (count * i * i) as f64;
        }
        medians[channel] = (median / 2) as u8;
        let mean = sum / n as f64;
        variable |= (squares / n as f64 - mean * mean).max(0.).sqrt() > threshold;
    }
    let stable = colors
        .iter()
        .filter(|p| p.iter().zip(medians).all(|(&x, m)| x.abs_diff(m) <= 10))
        .count();
    Some(if noisy(transparent, stable * 10 >= n * 7, variable) {
        "[]".into()
    } else {
        format!("{medians:?}")
    })
}
fn pair(f: &[&str]) -> Option<String> {
    if f.len() != 13 {
        return None;
    }
    let [large, ui] = bits(&f[..2])?;
    let alpha = number(f[2])?;
    let bg = rgb(&f[6..9])?;
    let mut fg = rgb(&f[3..6])?;
    if alpha < 1. {
        for i in 0..3 {
            fg[i] = (number(f[3 + i])? * alpha + number(f[6 + i])? * (1. - alpha))
                .round_ties_even()
                / 255.;
        }
    }
    let (a, b) = (luminance(fg), luminance(bg));
    let ratio = (a.max(b) + 0.05) / (a.min(b) + 0.05);
    let lc = apca(fg, bg);
    let (wt, wu, at, au) = (
        number(f[9])?,
        number(f[10])?,
        number(f[11])?,
        number(f[12])?,
    );
    let flags = contrast_fail(
        large,
        ui,
        ratio < wt,
        ratio < wu,
        lc.abs() < at,
        lc.abs() < au,
    );
    let (w, a) = if flags & 4 != 0 { (wu, au) } else { (wt, at) };
    Some(format!("[{flags},{ratio},{lc},{w},{a}]"))
}
const POINTER_DIP: f64 = 28.;
const TOUCH_DIP: f64 = 40.;

fn undersized(width: f64, height: f64, floor: f64) -> bool {
    width.min(height) < floor - 1e-6
}

const FLOORS: [(&str, f64, &str); 6] = [
    ("macos", 28., "pt"),
    ("windows", POINTER_DIP, "DIP"),
    ("ios", 44., "pt"),
    ("android", 48., "dp"),
    ("harmony", 48., "vp"),
    ("web", 24., "CSS px"),
];
fn target(f: &[&str]) -> Option<String> {
    let [os, gtk, touch, custom, def, allocated, hit, w, h, min_web] = f else {
        return None;
    };
    let [gtk, touch, custom, hit] = bits(&[gtk, touch, custom, hit])?;
    let known = FLOORS.iter().find(|(id, _, _)| id == os);
    let mut floor = known.map_or(0., |v| v.1);
    let unit = known.map_or("", |v| v.2);
    match *os {
        "web" => floor = number(min_web)?,
        "windows" if touch => floor = TOUCH_DIP,
        "linux" if gtk => floor = if custom { 24f64.max(number(def)?) } else { 24. },
        _ => {}
    }
    let height = if *allocated == "none" {
        None
    } else {
        Some(number(allocated)?)
    };
    let mode = target_failure(
        *os == "linux" && gtk,
        height.is_some(),
        height.is_some_and(|v| v < floor),
        hit,
        known.is_some(),
        undersized(number(w)?, number(h)?, floor),
    );
    Some(format!(r#"[{mode},{floor},"{unit}"]"#))
}

pub fn decide(op: &str, f: &[&str]) -> Option<String> {
    Some(match op {
        "sample" | "accessible" | "geometry-target" | "cjk" | "clip-reason" => {
            let [a, b, c, d, e, g] = bits(f)?;
            match op {
                "sample" => sample(a, b, c, d, e, g).to_string(),
                "accessible" => accessible_name(a, b, c, d, e, g).to_string(),
                "geometry-target" => geometry_target(a, b, c, d, e, g).to_string(),
                "cjk" => cjk_truncated(a, b, c, d, e, g).to_string(),
                _ => clip_reason(a, b, c, d, e, g).to_string(),
            }
        }
        "safe-area" => {
            let [a, b, c, d] = bits(f)?;
            safe_area(a, b, c, d).to_string()
        }
        "pair" => return pair(f),
        "pixels" => return pixels(f),
        "target-size" => return target(f),
        "floors" if f.is_empty() => format!(
            "{{{}}}",
            FLOORS
                .iter()
                .map(|(os, floor, unit)| format!(r#""{os}":[{floor},"{unit}"]"#))
                .collect::<Vec<_>>()
                .join(",")
        ),
        "below" if f.len() == 2 => (f[0] != "none" && number(f[0])? < number(f[1])?).to_string(),
        "row-spread" if f.len() == 2 => (number(f[0])? > number(f[1])? + 1e-6).to_string(),
        _ => return None,
    })
}

#[test]
fn sample_evidence() {
    assert_eq!(pixels(&["0", "35", "000000ffffff"]).as_deref(), Some("[]"));
    assert_eq!(
        pixels(&["0", "35", "010305020406"]).as_deref(),
        Some("[1, 3, 5]")
    );
    assert_eq!(pixels(&["1", "35", "010305"]).as_deref(), Some("[]"));
    assert_eq!(pixels(&["0", "35", "0103"]), None);
    assert_eq!(decide("below", &["none", "0.5"]).as_deref(), Some("false"));
}

/// 0 is absent, 1 pointer, 2 touch. Unknown or conflicting fields do
/// not establish a profile, even when the other field is valid.
#[no_mangle]
pub extern "C" fn faber_windows_marker_v1(name: u8, text: u8) -> u8 {
    match (name, text) {
        (1, 0 | 1) | (0, 1) => 1,
        (2, 0 | 2) | (0, 2) => 2,
        _ => 0,
    }
}

/// Only Windows hit-area failures need a comparable profile and DIP unit.
#[no_mangle]
pub extern "C" fn faber_windows_rule_v1(hit: bool, comparable: bool, dip: bool) -> bool {
    !hit || (comparable && dip)
}

/// Positive evidence requires the same observed input profile on both captures.
/// Unknown modes cannot inherit the audit's legacy pointer default.
pub fn windows_pin(
    mode: u8,
    comparable: bool,
    dip: bool,
    action: bool,
    hit: bool,
    pointer: bool,
    touch: bool,
) -> bool {
    comparable
        && dip
        && action
        && hit
        && match mode {
            1 => pointer,
            2 => touch,
            _ => false,
        }
}

#[no_mangle]
pub extern "C" fn faber_windows_pin_v1(
    mode: u8,
    comparable: bool,
    dip: bool,
    interactive: bool,
    inline: bool,
    width: f64,
    height: f64,
) -> bool {
    let hit = width.is_finite() && height.is_finite() && width > 0. && height > 0.;
    let action = geometry_target(true, interactive, inline, false, hit, false) == 1;
    windows_pin(
        mode,
        comparable,
        dip,
        action,
        hit,
        !undersized(width, height, POINTER_DIP),
        !undersized(width, height, TOUCH_DIP),
    )
}

#[test]
fn windows_pin_requires_positive_measured_evidence() {
    for (mode, floor) in [(1, 28.), (2, 40.)] {
        let check = |w, h| faber_windows_pin_v1(mode, true, true, true, false, w, h);
        assert!(check(floor, floor));
        for value in [0., floor - 0.01, f64::NAN, f64::INFINITY] {
            assert!(!check(value, floor));
            assert!(!check(floor, value));
        }
    }
}
