use faber_project::yaml::{parse, Value};
use std::ffi::c_void;
type Visit = extern "C" fn(*mut c_void, u8, i64, f64, *const u8, usize, usize, usize);
struct Sink(*mut c_void, Visit);
impl Sink {
    fn send(&self, k: u8, n: i64, f: f64, s: &str) {
        (self.1)(self.0, k, n, f, s.as_ptr(), s.len(), 0, 0)
    }
    fn visit(&self, v: &Value) {
        match v {
            Value::Null => self.send(0, 0, 0., ""),
            Value::Bool(b) => self.send(1, i64::from(*b), 0., ""),
            Value::Integer(n) => self.send(2, *n, 0., ""),
            Value::Number(f) => self.send(3, 0, *f, ""),
            Value::String(s) => self.send(4, 0, 0., s),
            Value::Array(a) => {
                for item in a {
                    self.visit(item)
                }
                self.send(5, a.len() as i64, 0., "")
            }
            Value::Object(o) => {
                for (k, v) in o {
                    self.send(4, 0, 0., k);
                    self.visit(v)
                }
                self.send(6, o.len() as i64, 0., "")
            }
        }
    }
}
/// # Safety
/// Input is readable for len bytes and context is valid throughout all
/// synchronous callbacks. The visitor copies any strings it retains.
#[no_mangle]
pub unsafe extern "C" fn faber_project_parse_v1(
    input: *const u8,
    len: usize,
    ctx: *mut c_void,
    visit: Option<Visit>,
) -> u8 {
    let Some(visit) = visit else { return 0 };
    if input.is_null() || len > isize::MAX as usize {
        return 0;
    }
    let Ok(s) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(input, len) }) else {
        return 0;
    };
    match parse(s) {
        Ok(value) => {
            Sink(ctx, visit).visit(&value);
            1
        }
        Err(e) => {
            visit(
                ctx,
                7,
                0,
                0.,
                e.message.as_ptr(),
                e.message.len(),
                e.line,
                e.column,
            );
            0
        }
    }
}
/// # Safety
/// Same borrowing rules as faber_project_parse_v1. Input must be the
/// schema-decoded, normalized manifest including default collections.
#[no_mangle]
pub unsafe extern "C" fn faber_project_validate_v1(
    input: *const u8,
    len: usize,
    ctx: *mut c_void,
    visit: Option<Visit>,
) -> u8 {
    let Some(visit) = visit else { return 0 };
    if input.is_null() || len > isize::MAX as usize {
        return 0;
    }
    let Ok(s) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(input, len) }) else {
        return 0;
    };
    let normalized = protect_json(s);
    match parse(&normalized)
        .map_err(|e| e.message)
        .and_then(|v| faber_project::manifest::validate(&v))
    {
        Ok(()) => 1,
        Err(e) => {
            visit(ctx, 7, 0, 0., e.as_ptr(), e.len(), 0, 0);
            0
        }
    }
}

fn protect_json(s: &str) -> String {
    // JSON permits literal NEL, LS and PS inside strings. The YAML lexer
    // treats them as line breaks, so protect them before reading JSON.
    s.replace('\u{85}', "\\u0085")
        .replace('\u{2028}', "\\u2028")
        .replace('\u{2029}', "\\u2029")
}
/// # Safety
/// Borrowing rules match faber_project_parse_v1. The input is an expanded
/// legacy wire record, serialized by the host's schema decoder.
#[no_mangle]
pub unsafe extern "C" fn faber_project_upgrade_v1(
    input: *const u8,
    len: usize,
    ctx: *mut c_void,
    visit: Option<Visit>,
) -> u8 {
    let Some(visit) = visit else { return 0 };
    if input.is_null() || len > isize::MAX as usize {
        return 0;
    }
    let Ok(s) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(input, len) }) else {
        return 0;
    };
    match parse(&protect_json(s))
        .map_err(|e| e.message)
        .and_then(|v| faber_project::manifest::legacy::upgrade(&v))
    {
        Ok(v) => {
            Sink(ctx, visit).visit(&v);
            1
        }
        Err(e) => {
            visit(ctx, 7, 0, 0., e.as_ptr(), e.len(), 1, 1);
            0
        }
    }
}
/// # Safety
/// Both UTF-8 spans must remain readable for the duration of this call.
#[no_mangle]
pub unsafe extern "C" fn faber_project_probe_v1(
    path: *const u8,
    n: usize,
    body: *const u8,
    m: usize,
) -> u32 {
    if path.is_null() || body.is_null() || n > isize::MAX as usize || m > isize::MAX as usize {
        return 0;
    }
    let Ok(p) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(path, n) }) else {
        return 0;
    };
    let Ok(s) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(body, m) }) else {
        return 0;
    };
    use faber_project::discovery::*;
    u32::from(classify(p, s)) | (u32::from(route_priority(p)) << 16)
}
/// # Safety
/// The UTF-8 expression must be readable for len bytes during the call.
#[no_mangle]
pub unsafe extern "C" fn faber_live_expression_v1(
    input: *const u8,
    len: usize,
) -> faber_project::live::Expression {
    if input.is_null() || len > isize::MAX as usize {
        return Default::default();
    }
    std::str::from_utf8(unsafe { std::slice::from_raw_parts(input, len) })
        .map(faber_project::live::expression)
        .unwrap_or_default()
}
#[repr(C)]
#[derive(Default)]
pub struct Era {
    start: usize,
    size: usize,
    result: u8,
}
/// # Safety
/// Each input must be a readable, NUL-terminated UTF-8 string for this call.
#[no_mangle]
pub unsafe extern "C" fn faber_project_era_v1(
    op: u8,
    src: *const i8,
    key: *const i8,
    field: *const i8,
    version: *const i8,
) -> Era {
    use faber_project::era;
    let [Some(src), Some(key), Some(field), Some(version)] = [src, key, field, version].map(|p| {
        if p.is_null() {
            return None;
        }
        unsafe { std::ffi::CStr::from_ptr(p) }.to_str().ok()
    }) else {
        return Era::default();
    };
    let mut out = Era::default();
    out.result = match op {
        0 => match era::block(src, key) {
            None => 0,
            Some((_, false)) => 1,
            Some((_, true)) => 2,
        },
        1 | 2 => {
            let Some(range) = era::field(src, key, field) else {
                return out;
            };
            if op == 2
                && (!era::valid(version) || field == "minOS" || src[range.clone()] == *version)
            {
                return out;
            }
            out.start = range.start;
            out.size = range.len();
            1
        }
        3 => u8::from(era::valid(version)),
        4 => u8::from(era::precedes(src, version)),
        _ => 0,
    };
    out
}
