//! URL assembly and route graph validation shared by native drivers and CLI.
use std::ffi::{c_char, CStr, CString};
pub fn base_prefix(scheme: bool, loopback: bool, host: bool) -> u8 {
    if scheme {
        0
    } else if loopback {
        1
    } else if host {
        2
    } else {
        0
    }
}
fn base(raw: &str) -> String {
    let raw = raw.trim();
    let authority = raw.split(['/', '?', '#']).next().unwrap_or_default();
    let host = authority.split_once(':').map_or(authority, |p| p.0);
    let local = host.eq_ignore_ascii_case("localhost")
        || host == "127.0.0.1"
        || authority == "[::1]"
        || authority.starts_with("[::1]:");
    match base_prefix(raw.contains("://"), local, authority.contains(['.', ':'])) {
        1 => format!("http://{raw}"),
        2 => format!("https://{raw}"),
        _ => raw.to_owned(),
    }
}
fn parts(s: &str) -> (&str, &str, &str) {
    let (main, fragment) = s.split_once('#').unwrap_or((s, ""));
    let (path, query) = main.split_once('?').unwrap_or((main, ""));
    (path, query, fragment)
}
fn assemble(path: &str, queries: &[&str], fragment: &str) -> String {
    let mut result = path.to_owned();
    let mut sep = '?';
    for value in queries.iter().filter(|s| !s.is_empty()) {
        result.push(sep);
        result.push_str(value);
        sep = '&';
    }
    if !fragment.is_empty() {
        result.push('#');
        result.push_str(fragment);
    }
    result
}
fn resolve(raw: &str, link: &str) -> String {
    let link = link.trim();
    let lower = link.to_ascii_lowercase();
    if lower.starts_with("http://") || lower.starts_with("https://") {
        return link.to_owned();
    }
    let base = base(raw);
    let (path, query, frag) = parts(&base);
    let (rel, extra, anchor) = parts(link);
    let rel = if rel.starts_with('/') {
        rel
    } else {
        rel.split_once("://").map_or(rel, |x| x.1)
    }
    .trim_start_matches('/');
    let mut path = path.trim_end_matches('/').to_owned();
    if !rel.is_empty() {
        path.push('/');
        path.push_str(rel);
    }
    assemble(
        &path,
        &[query, extra],
        if anchor.is_empty() { frag } else { anchor },
    )
}
fn encode(input: &str) -> String {
    use std::fmt::Write;
    let mut out = String::new();
    for b in input.bytes() {
        if b.is_ascii_alphanumeric() || b"-._~".contains(&b) {
            out.push(b as char)
        } else {
            write!(out, "%{b:02X}").unwrap()
        }
    }
    out
}
fn scheme(app: &str, explicit: &str) -> String {
    if !explicit.trim().is_empty() {
        return explicit.trim().to_lowercase();
    }
    let value: String = app
        .to_ascii_lowercase()
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || *c == '-')
        .collect();
    if value.starts_with(|c: char| c.is_ascii_alphabetic()) {
        value
    } else {
        "faberapp".into()
    }
}
/// # Safety
/// Each pointer must reference a NUL-terminated string for this call.
#[no_mangle]
pub unsafe extern "C" fn faber_route_string_v1(
    op: u8,
    x: *const c_char,
    y: *const c_char,
) -> *mut c_char {
    if x.is_null() || y.is_null() {
        return std::ptr::null_mut();
    }
    let (Ok(x), Ok(y)) = (
        unsafe { CStr::from_ptr(x) }.to_str(),
        unsafe { CStr::from_ptr(y) }.to_str(),
    ) else {
        return std::ptr::null_mut();
    };
    let value = match op {
        0 => base(x),
        1 => resolve(x, y),
        2 => format!("{}={}", encode(x), encode(y)),
        3 => {
            let (path, query, frag) = parts(x);
            assemble(path, &[query, y], frag)
        }
        4 => scheme(x, y),
        5 => y
            .strip_prefix('/')
            .map_or_else(|| y.to_owned(), |path| format!("{x}://{path}")),
        _ => return std::ptr::null_mut(),
    };
    CString::new(value).expect("no embedded NUL").into_raw()
}
/// # Safety
/// Pass a non-null return from faber_route_string_v1 exactly once.
#[no_mangle]
pub unsafe extern "C" fn faber_route_free_v1(data: *mut c_char) {
    if !data.is_null() {
        drop(unsafe { CString::from_raw(data) })
    }
}
#[no_mangle]
pub extern "C" fn faber_link_admit_v1(
    relative: bool,
    declared: bool,
    http: bool,
    web: bool,
) -> bool {
    relative || declared || (http && web)
}
#[no_mangle]
pub extern "C" fn faber_flow_input_v1(
    op: u8,
    target: bool,
    point: bool,
    text: bool,
    end: bool,
    posture: bool,
    duration: bool,
) -> bool {
    match op {
        0 => target || point,
        1 => text,
        2 => point && end,
        3 => posture,
        4 => duration,
        _ => false,
    }
}
#[no_mangle]
pub extern "C" fn faber_route_start_v1(exists: bool, force: bool, named: bool) -> u8 {
    if exists && !force {
        0
    } else if named {
        2
    } else {
        1
    }
}
#[no_mangle]
pub extern "C" fn faber_graph_edge_v1(source: bool, destination: bool, continuous: bool) -> u8 {
    u8::from(!source) | (u8::from(!destination) << 1) | (u8::from(!continuous) << 2)
}
fn template_ok(s: &str) -> bool {
    let mut token = None;
    for (i, b) in s.bytes().enumerate() {
        match b {
            b'{' if token.is_none() => token = Some(i),
            b'}' if token.is_some_and(|j| j + 1 < i) => token = None,
            b'{' | b'}' => return false,
            _ => (),
        }
    }
    token.is_none()
}
/// # Safety
/// data references a NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn faber_route_valid_v1(kind: u8, data: *const c_char) -> bool {
    if data.is_null() {
        return false;
    }
    let Ok(s) = unsafe { CStr::from_ptr(data) }.to_str() else {
        return false;
    };
    match kind {
        0 => {
            s.starts_with(|c: char| c.is_ascii_alphabetic())
                && s.bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"+.-".contains(&b))
        }
        1 => {
            s.starts_with(|c: char| c.is_ascii_alphanumeric())
                && s.bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"._/-".contains(&b))
        }
        2 => template_ok(s),
        3 => !s.chars().any(|c| c.is_whitespace() || c.is_control()),
        _ => false,
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn route_inputs() {
        assert_eq!(
            resolve("localhost:8000/?a=2", "app://inbox?b=1#here"),
            "http://localhost:8000/inbox?a=2&b=1#here"
        );
        assert_eq!(base("localhost.example"), "https://localhost.example");
        assert_eq!(encode("a=b&c#d"), "a%3Db%26c%23d");
        assert!(template_ok("x/{a}/{b}"));
        for bad in ["{}", "{{x}}", "}{", "{a", "a}"] {
            assert!(!template_ok(bad));
        }
    }
}
