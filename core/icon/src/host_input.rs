//! Shared path, image admission, and non-interactive document-edit decisions.
use crate::{document, edit};
use std::ffi::{c_char, CStr};

pub fn component(empty: bool, dot: bool, separator: bool) -> bool {
    !empty && !dot && !separator
}
pub fn admit_svg(root: bool, geometry: bool, content: bool) -> bool {
    root && geometry && content
}

/// # Safety
/// Input contains len readable bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_relative_v1(data: *const u8, len: usize) -> bool {
    if data.is_null() || len == 0 || len > isize::MAX as usize {
        return false;
    }
    let Ok(path) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(data, len) }) else {
        return false;
    };
    path.split('/').all(|s| {
        component(
            s.is_empty(),
            matches!(s, "." | ".."),
            s.contains(['\\', '\0']),
        )
    })
}
fn viewbox(raw: &str) -> bool {
    let mut values = raw
        .split(|c: char| c.is_ascii_whitespace() || c == ',')
        .filter(|s| !s.is_empty());
    (0..4).all(|i| {
        values
            .next()
            .and_then(|s| s.parse::<f64>().ok())
            .is_some_and(|n| n.is_finite() && (i < 2 || n > 0.))
    }) && values.next().is_none()
}
fn positive(raw: &str) -> bool {
    raw.trim()
        .trim_end_matches("px")
        .trim_end_matches("pt")
        .parse::<f64>()
        .is_ok_and(|n| n.is_finite() && n > 0.)
}
/// # Safety
/// Non-null arguments point to NUL-terminated XML strings valid for this call.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_svg_admit_v1(
    root: *const c_char,
    view: *const c_char,
    width: *const c_char,
    height: *const c_char,
    children: usize,
) -> bool {
    let check = |ptr: *const c_char, predicate: fn(&str) -> bool| {
        ptr.is_null() || unsafe { CStr::from_ptr(ptr) }.to_str().is_ok_and(predicate)
    };
    admit_svg(
        !root.is_null() && check(root, |s| s.eq_ignore_ascii_case("svg")),
        check(view, viewbox) && check(width, positive) && check(height, positive),
        children > 0,
    )
}
pub fn edit_admit(found: bool, op: u8, gap: u64, count: u64, fields: bool) -> u8 {
    if !found {
        return 1;
    }
    match op {
        1 if !fields => 2,
        4 if gap > count => 3,
        1..=4 => 0,
        _ => 4,
    }
}
#[repr(C)]
#[derive(Default, Copy, Clone)]
pub struct EditRow {
    id: [u8; 16],
    values: [f64; 5],
    slot: usize,
}

fn apply(rows: &mut [EditRow], op: u8, gap: u64, fields: u8, request: EditRow) -> u8 {
    let n = rows.len();
    let index = rows.iter().position(|r| r.id == request.id);
    let status = edit_admit(index.is_some(), op, gap, n as u64, fields != 0);
    if status != 0 {
        return status;
    }
    let Some(i) = index else { return 1 };
    let action = match op {
        3 => edit::Change::Remove(i),
        4 => edit::Change::Move(gap as usize),
        _ => {
            let mut values = rows[i].values;
            if op == 2 {
                values = document::RESET
            } else {
                for (j, v) in values.iter_mut().enumerate() {
                    if fields & (1 << j) != 0 {
                        *v = request.values[j]
                    }
                }
            }
            if document::issues(values) != 0 {
                return 5;
            }
            rows[i].values = values;
            return 0;
        }
    };
    let slots: Vec<_> = (0..n)
        .map(|slot| edit::Layer {
            slot,
            hidden: 0,
            moving: u8::from(slot == i),
        })
        .collect();
    let Some(stack) = edit::edit(&slots, i, action) else {
        return 6;
    };
    rows[stack.layers.len()..]
        .iter_mut()
        .for_each(|r| r.slot = n);
    for (r, layer) in rows.iter_mut().zip(stack.layers) {
        r.slot = layer.slot
    }
    0
}
/// # Safety
/// rows points to n independent writable layer descriptors, in source order.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_command_v1(
    rows: *mut EditRow,
    n: usize,
    op: u8,
    gap: u64,
    fields: u8,
    request: EditRow,
) -> u8 {
    if rows.is_null() || n == 0 || n > isize::MAX as usize / size_of::<EditRow>() {
        return 1;
    }
    apply(
        unsafe { std::slice::from_raw_parts_mut(rows, n) },
        op,
        gap,
        fields,
        request,
    )
}

#[no_mangle]
pub extern "C" fn faber_icon_init_route_v1(icon: bool, repo: bool, positional: bool) -> u8 {
    match (icon, repo, positional) {
        (true, true, _) => 0,
        (true, false, _) | (false, false, true) => 1,
        _ => 2,
    }
}
pub fn strength_valid(finite: bool, negative: bool) -> bool {
    finite && !negative
}
#[no_mangle]
pub extern "C" fn faber_icon_strength_v1(value: f64) -> bool {
    strength_valid(value.is_finite(), value < 0.)
}
#[no_mangle]
pub extern "C" fn faber_icon_manual_v1(bundle: bool, empty: bool) -> u8 {
    match (bundle, empty) {
        (false, _) => 1,
        (true, false) => 2,
        (true, true) => 3,
    }
}
pub fn direction(radial: bool, diagonal: bool) -> u8 {
    match (radial, diagonal) {
        (true, _) => 2,
        (_, true) => 1,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_direction_v1(radial: bool, angle: f64) -> u8 {
    direction(radial, (angle.rem_euclid(90.) - 45.).abs() <= 22.5)
}
#[no_mangle]
pub extern "C" fn faber_icon_overflow_kind_v1(id: u8) -> u8 {
    match id {
        2..=5 => 1,
        8 => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_coverage16_v1(w: f64, h: f64) -> f64 {
    ((w * h) / 256.).clamp(0., 1.)
}
#[test]
fn directions_and_strength() {
    assert_eq!(faber_icon_direction_v1(false, -45.), 1);
    assert_eq!(faber_icon_direction_v1(false, 22.5), 1);
    assert_eq!(faber_icon_direction_v1(false, 22.4), 0);
    assert_eq!(faber_icon_direction_v1(true, 315.), 2);
    assert!(!faber_icon_strength_v1(f64::INFINITY));
    assert_eq!(faber_icon_coverage16_v1(8., 8.), 0.25);
}

#[test]
fn edit_examples() {
    let a = EditRow::default();
    let b = EditRow {
        id: [1; 16],
        slot: 1,
        ..a
    };
    let mut rows = [a, b];
    assert_eq!(apply(&mut rows, 4, 2, 0, a), 0);
    assert_eq!(rows.map(|r| r.slot), [1, 0]);
    assert_eq!(apply(&mut rows, 4, u64::MAX, 0, a), 3);
    assert_eq!(apply(&mut rows, 1, 0, 0, a), 2);
    assert_eq!(apply(&mut rows, 2, 0, 0, b), 0);
    assert_eq!(rows[1].values, document::RESET);
}
#[test]
fn paths_and_boxes() {
    for s in ["a/../b", "a//b", "/a", "a\\b", "a\0b", "./x", "x/"] {
        assert!(!unsafe { faber_icon_relative_v1(s.as_ptr(), s.len()) });
    }
    assert!(viewbox("-1,0,12 3.5"));
    assert!(!viewbox("0 0 1 inf"));
    assert!(!viewbox("0 0 1 2 3"));
    assert!(!positive("0px"));
}
