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
    // JSON permits literal NEL, LS and PS inside strings. The YAML lexer
    // treats them as line breaks, so protect them before reading JSON.
    let normalized = s
        .replace('\u{85}', "\\u0085")
        .replace('\u{2028}', "\\u2028")
        .replace('\u{2029}', "\\u2029");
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
