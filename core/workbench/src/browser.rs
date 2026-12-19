//! Board lifecycle and verified browser actions. The host supplies the guest
//! transport, decoded image dimensions and the existing parity scroll tolerance.
use crate::browser_product;

#[no_mangle]
pub extern "C" fn faber_board_delay_v1(cancelled: bool, current: bool) -> u64 {
    if cancelled || !current {
        0
    } else {
        1200
    }
}

#[no_mangle]
pub extern "C" fn faber_board_scroll_v1(
    current: bool,
    working: bool,
    pending: bool,
    same: bool,
) -> u8 {
    u8::from(current && working && pending) * (1 + u8::from(same))
}

#[no_mangle]
pub extern "C" fn faber_board_release_v1(
    owned: bool,
    attached: bool,
    archived: bool,
    closing: bool,
    refresh: bool,
) -> u8 {
    u8::from(owned && attached && !archived && !closing) * (1 + u8::from(refresh))
}

#[no_mangle]
pub extern "C" fn faber_board_width_v1(preset: u64) -> u64 {
    match preset {
        0 => 1440,
        1 => 768,
        2 => 390,
        3 => 1280,
        _ => 0,
    }
}

#[no_mangle]
pub extern "C" fn faber_board_height_v1(preset: u64) -> u64 {
    match preset {
        0 => 900,
        1 => 1024,
        2 => 844,
        3 => 720,
        _ => 0,
    }
}

#[no_mangle]
pub extern "C" fn faber_driver_product_v1(webkit: bool, chromium: bool, firefox: bool) -> u8 {
    browser_product(webkit, chromium, firefox)
}

#[no_mangle]
pub extern "C" fn faber_driver_step_v1(action: u64, exists: bool, endpoint: bool) -> u8 {
    match (action, exists, endpoint) {
        (5, _, _) => 1,
        (0, true, _) => 2,
        (0, false, false) => 3,
        (0, false, true) => 4,
        (1..=4, true, _) => 5,
        _ => 0,
    }
}

#[no_mangle]
pub extern "C" fn faber_driver_capture_v1(
    action: u64,
    verified: bool,
    version: bool,
    same: bool,
    scroll: bool,
) -> u8 {
    if !verified || !version || !same {
        return 0;
    }
    match action {
        0 | 1 => 1,
        2 => 2,
        3 if scroll => 3,
        4 => 4,
        _ => 0,
    }
}

#[no_mangle]
pub extern "C" fn faber_driver_evidence_v1(width: bool, height: bool, pixels: bool) -> bool {
    width && height && pixels
}

#[no_mangle]
pub extern "C" fn faber_driver_warning_v1(
    system_theme: bool,
    system_locale: bool,
    scroll: bool,
    aligned: bool,
) -> u8 {
    u8::from(!system_theme) | (u8::from(!system_locale) << 1) | (u8::from(scroll && !aligned) << 2)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn do_not_release_shared_history_or_discard_unfinished_work() {
        assert_eq!(faber_board_release_v1(false, true, false, false, true), 0);
        assert_eq!(faber_board_release_v1(true, true, true, false, true), 0);
        assert_eq!(faber_board_release_v1(true, true, false, false, true), 2);
        assert_eq!(faber_board_scroll_v1(false, true, true, true), 0);
        assert_eq!(faber_board_scroll_v1(true, true, true, false), 1);
    }

    #[test]
    fn require_a_known_driver_and_matching_capture() {
        assert_eq!(faber_driver_product_v1(true, false, false), 1);
        assert_eq!(faber_driver_step_v1(0, true, true), 2);
        assert_eq!(faber_driver_capture_v1(3, true, true, true, false), 0);
        assert_eq!(faber_driver_capture_v1(4, true, false, true, true), 0);
        assert_eq!(faber_driver_capture_v1(4, true, true, false, true), 0);
        assert!(!faber_driver_evidence_v1(true, true, false));
    }
}
