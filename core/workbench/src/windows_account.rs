//! A managed guest account can qualify SSH only. The console and PID check
//! continue to use the original numeric loopback endpoint.
fn allowed(user: &[u8], owner: bool, endpoint: bool, direct: bool) -> bool {
    owner
        && endpoint
        && direct
        && user.len() <= 128 - "@127.0.0.1".len()
        && user.first().is_some_and(u8::is_ascii_alphanumeric)
        && user
            .iter()
            .all(|c| c.is_ascii_alphanumeric() || b"._-".contains(c))
}

/// # Safety
/// A non-null pointer must be readable for len bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_windows_account_v1(
    user: *const u8,
    len: usize,
    owner: bool,
    endpoint: bool,
    direct: bool,
) -> bool {
    !user.is_null()
        && len <= 128
        && allowed(
            std::slice::from_raw_parts(user, len),
            owner,
            endpoint,
            direct,
        )
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn account_only_on_direct_bound_endpoint() {
        for mask in 0..8 {
            assert_eq!(
                allowed(
                    b"guest.test-1_a",
                    mask & 1 != 0,
                    mask & 2 != 0,
                    mask & 4 != 0
                ),
                mask == 7
            );
        }
        assert!(allowed(&[b'x'; 118], true, true, true));
        assert!(!allowed(&[b'x'; 119], true, true, true));
        for value in [
            "",
            "-o",
            "host@user",
            "user:1",
            "a\0b",
            "a\nb",
            "x ",
            "用户",
        ] {
            assert!(!allowed(value.as_bytes(), true, true, true));
        }
    }
}
