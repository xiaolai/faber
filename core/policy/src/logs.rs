//! Portable log retention, selection and redaction policy.
use std::ffi::c_char;
const RULES: &[(&str, &str)] = &[
    (
        concat!(r"(?i)\bBearer\s+[A-Za-z0-9._\-+/=]+", "\0"),
        "Bearer [REDACTED]\0",
    ),
    (concat!(r"\bsk-[A-Za-z0-9_-]{8,}", "\0"), "[REDACTED]\0"),
    (concat!(r"\bghp_[A-Za-z0-9_-]{8,}", "\0"), "[REDACTED]\0"),
    (concat!(r"\bAIza[0-9A-Za-z_\-]{8,}", "\0"), "[REDACTED]\0"),
    (
        concat!(
            r"\b(?:10\.\d{1,3}\.\d{1,3}\.\d{1,3}|192\.168\.\d{1,3}\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01])\.\d{1,3}\.\d{1,3})\b",
            "\0"
        ),
        "[REDACTED_IP]\0",
    ),
];

#[no_mangle]
pub extern "C" fn faber_log_rule_v1(index: usize, replacement: bool) -> *const c_char {
    RULES
        .get(index)
        .map_or(std::ptr::null(), |&(pattern, value)| {
            (if replacement { value } else { pattern }).as_ptr().cast()
        })
}

/// # Safety
/// For nonzero length, data points to len readable UTF-8 bytes for this call.
#[no_mangle]
pub unsafe extern "C" fn faber_log_prefix_v1(data: *const u8, len: usize, limit: usize) -> usize {
    if data.is_null() || len == 0 {
        return 0;
    }
    let bytes = unsafe { std::slice::from_raw_parts(data, len.min(limit)) };
    std::str::from_utf8(bytes).map_or_else(|err| err.valid_up_to(), str::len)
}
#[no_mangle]
pub extern "C" fn faber_log_rotate_v1(size: i64, extra: usize, limit: i64) -> bool {
    limit > 0 && size > 0 && (size > limit || extra as u64 > (limit - size) as u64)
}
#[no_mangle]
pub extern "C" fn faber_log_keep_v1(rank: u8, minimum: u8, time: f64, since: f64) -> bool {
    rank >= minimum && time >= since
}
#[no_mangle]
pub extern "C" fn faber_log_duration_v1(amount: f64, unit: u8) -> f64 {
    let scale = match unit {
        b's' => 1.,
        b'm' => 60.,
        b'h' => 3600.,
        b'd' => 86400.,
        _ => return 0.,
    };
    let value = amount * scale;
    if value > 0. && value.is_finite() {
        value
    } else {
        0.
    }
}
#[no_mangle]
pub extern "C" fn faber_log_before_v1(t: f64, seq: i64, u: f64, other: i64) -> bool {
    t < u || (t == u && seq < other)
}
#[no_mangle]
pub extern "C" fn faber_log_window_v1() -> u64 {
    256 * 1024
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn boundaries() {
        assert!(faber_log_rotate_v1(i64::MAX, 1, i64::MAX));
        assert!(!faber_log_rotate_v1(9, 1, 10));
        assert_eq!(faber_log_duration_v1(f64::MAX, b'd'), 0.);
        let bytes = "a世b".as_bytes();
        for (limit, want) in [0, 1, 1, 1, 4, 5].into_iter().enumerate() {
            assert_eq!(
                unsafe { faber_log_prefix_v1(bytes.as_ptr(), bytes.len(), limit) },
                want
            );
        }
        assert!(faber_log_rule_v1(RULES.len(), false).is_null());
    }
}
