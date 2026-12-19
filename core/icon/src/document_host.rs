//! Export coordinator. The sink executes one native effect at a time.
//! Failed optional compilation always cleans its partial files before proceeding.
use crate::document::{plan, Effect};
pub fn advance(ok: bool, car: bool, required: bool) -> u8 {
    match (ok, car, required) {
        (true, ..) => 1,
        (false, true, false) => 2,
        _ => 0,
    }
}
pub fn receipt(apple: bool, skipped: bool, success: bool) -> u8 {
    match (success, apple, skipped) {
        (false, ..) => 0,
        (true, true, false) => 2,
        _ => 1,
    }
}
fn run(
    ids: &[u8],
    previews: bool,
    required: bool,
    existing: bool,
    mut send: impl FnMut(u8) -> bool,
) -> u8 {
    let Some(steps) = plan(ids, previews) else {
        return 0;
    };
    let mut skipped = false;
    let apple = ids.contains(&1);
    for step in steps {
        let op = match step {
            Effect::Icon if existing => 15,
            Effect::Publish => {
                if apple && !send(if skipped { 18 } else { 17 }) {
                    return 0;
                }
                step as u8
            }
            _ => step as u8,
        };
        match advance(send(op), step == Effect::Car, required) {
            1 => {}
            2 => {
                skipped = true;
                if !send(16) {
                    return 0;
                }
            }
            _ => return receipt(apple, skipped, false),
        }
    }
    receipt(apple, skipped, true)
}
/// # Safety
/// ids references n readable platform codes. The context is valid for all
/// synchronous calls to send. Neither pointer is retained.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_run_v1(
    ids: *const u8,
    n: usize,
    previews: bool,
    required: bool,
    existing: bool,
    context: *mut std::ffi::c_void,
    send: unsafe extern "C" fn(*mut std::ffi::c_void, u8) -> bool,
) -> u8 {
    if n > isize::MAX as usize || n > 0 && ids.is_null() {
        return 0;
    }
    let ids = if n == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(ids, n) }
    };
    run(ids, previews, required, existing, |op| unsafe {
        send(context, op)
    })
}
pub fn channel(finite: bool, low: bool, high: bool, zero: bool) -> u8 {
    match (finite, low, high, zero) {
        (false, _, _, true) => 0,
        (_, true, ..) => 1,
        (_, _, true, _) => 2,
        (true, ..) => 3,
        _ => 4,
    }
}
fn bounds(kind: u8) -> (f64, f64) {
    match kind {
        2 => (0.5, 0.96),
        3 => (0., 0.9),
        _ => (0., 1.),
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_clamp_v1(kind: u8, v: f64) -> f64 {
    let (min, max) = bounds(kind);
    match channel(v.is_finite(), v < min, v > max, kind == 0) {
        0 => 0.,
        1 => min,
        2 => max,
        _ => v,
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_valid_v1(kind: u8, v: f64) -> bool {
    let (min, max) = bounds(kind);
    channel(v.is_finite(), v < min, v > max, false) == 3
}
#[no_mangle]
pub extern "C" fn faber_icon_metadata_v1(name: bool, path: bool) -> u8 {
    u8::from(!name) | (u8::from(!path) << 1)
}
fn parse(text: &str) -> Option<[f64; 4]> {
    let text = text.trim();
    let body = text
        .strip_prefix("srgb:")
        .or_else(|| text.strip_prefix("extended-srgb:"))?;
    let mut fields = body.split(',').filter(|v| !v.is_empty());
    let mut values = [0.; 4];
    for v in &mut values {
        let value = fields.next()?.trim().parse::<f64>().ok()?;
        if !value.is_finite() {
            return None;
        }
        *v = faber_icon_clamp_v1(0, value);
    }
    fields.next().is_none().then_some(values)
}
/// # Safety
/// bytes references n readable bytes. out has room for four doubles.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_srgb_v1(bytes: *const u8, n: usize, out: *mut f64) -> bool {
    if n > isize::MAX as usize || bytes.is_null() || out.is_null() {
        return false;
    }
    let Ok(s) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(bytes, n) }) else {
        return false;
    };
    let Some(channels) = parse(s) else {
        return false;
    };
    unsafe { out.copy_from_nonoverlapping(channels.as_ptr(), 4) };
    true
}
#[no_mangle]
pub extern "C" fn faber_icon_bound_v1(kind: u8, upper: bool) -> f64 {
    let limits = if kind == 4 { (0., 1.5) } else { bounds(kind) };
    if upper {
        limits.1
    } else {
        limits.0
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn failure_stops_publication() {
        let mut visited = vec![];
        assert_eq!(
            run(&[1, 2, 1], false, true, true, |op| {
                visited.push(op);
                op != 2
            }),
            0
        );
        assert_eq!(visited, [15, 2]);
        visited.clear();
        assert_eq!(
            run(&[1, 2, 1], false, false, false, |op| {
                visited.push(op);
                op != 2
            }),
            1
        );
        assert_eq!(visited, [1, 2, 16, 3, 4, 5, 7, 9, 18, 14]);
        visited.clear();
        assert_eq!(
            run(&[1], false, false, false, |op| {
                visited.push(op);
                op != 2 && op != 16
            }),
            0
        );
        assert_eq!(visited, [1, 2, 16]);
        assert_eq!(run(&[1], false, false, false, |_| true), 2);
        assert_eq!(run(&[2], false, true, false, |_| true), 1);
    }
    #[test]
    fn finite_colors() {
        assert_eq!(parse("extended-srgb:-1, 2,0.5,1"), Some([0., 1., 0.5, 1.]));
        assert!(parse("srgb:0,NaN,0,1").is_none());
        assert!(parse("srgb:0,1,0,1,0").is_none());
        assert_eq!(faber_icon_clamp_v1(0, f64::INFINITY), 0.);
        assert_eq!(faber_icon_clamp_v1(2, 1.), 0.96);
    }
}
