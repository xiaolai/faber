//! Console control policy. The host serializes commands against a session,
//! compares its epoch and freeze token, and retains the immutable frame.

/// Input and freeze match the rendered live frame. Save matches the retained
/// frozen frame even if the guest keeps streaming. Dismiss never needs pixels.
#[no_mangle]
pub extern "C" fn faber_console_transition_v1(
    operation: u8,
    bound: bool,
    frozen: bool,
    frame_matches: bool,
    token_matches: bool,
) -> u8 {
    if !bound {
        return 0;
    }
    match (operation, frozen) {
        (0, false) if frame_matches => 1,
        (1, false) if frame_matches => 2,
        (2, true) if frame_matches && token_matches => 3,
        (3, true) if token_matches => 4,
        (4, false) => 5,
        (4, true) => 6,
        _ => 0,
    }
}

/// The proof treats floating-point geometry as predicates. Test their
/// construction here, separately from the policy comparison.
pub fn console_region(inside: bool, point: bool, area: bool, note_bytes: u64) -> bool {
    inside && (point || area) && (1..=4096).contains(&note_bytes)
}

#[no_mangle]
pub extern "C" fn faber_console_region_v1(
    x: f64,
    y: f64,
    w: f64,
    h: f64,
    trimmed_note_bytes: u64,
) -> bool {
    let axis = |start: f64, length: f64| {
        start >= 0.
            && length >= 0.
            && start + length <= 1.
            && (length == 0. || start < 1.)
            && (start == 0. || length < 1.)
    };
    console_region(
        axis(x, w) && axis(y, h),
        w == 0.0 && h == 0.0,
        w > 0.0 && h > 0.0,
        trimmed_note_bytes,
    )
}

#[cfg(test)]
mod tests {
    use super::{faber_console_region_v1 as region, faber_console_transition_v1 as step};

    #[test]
    fn input_cannot_leak_through_an_overlay() {
        assert_eq!(step(0, true, false, true, false), 1);
        assert_eq!(step(1, true, false, true, false), 2);
        for token in [false, true] {
            assert_eq!(step(0, true, true, true, token), 0);
            assert_eq!(step(1, true, true, true, token), 0);
            assert_eq!(step(2, true, true, true, token), if token { 3 } else { 0 });
            assert_eq!(step(3, true, true, false, token), if token { 4 } else { 0 });
        }
        for op in 0..=u8::MAX {
            assert_eq!(step(op, false, true, true, true), 0);
            if op > 4 {
                assert_eq!(step(op, true, true, true, true), 0);
            }
        }
    }

    #[test]
    fn point_or_bounded_area_with_nonempty_trimmed_utf8() {
        assert!(region(1., 1., 0., 0., 1));
        assert!(region(0., 0., 1., 1., 4096));
        assert!(region(0.25, 0.5, 0.75, 0.5, 12));
        assert!(region(0.8, 0.9, 0.2, 0.1, 12));
        for size in [0, 4097, u64::MAX] {
            assert!(!region(0., 0., 0., 0., size));
        }
        for bad in [f64::NAN, f64::INFINITY, f64::NEG_INFINITY, -0.1, 1.1] {
            assert!(!region(bad, 0., 0., 0., 1));
            assert!(!region(0., bad, 0., 0., 1));
            assert!(!region(0., 0., bad, 1., 1));
            assert!(!region(0., 0., 1., bad, 1));
        }
        assert!(!region(1., 0., f64::MIN_POSITIVE, 0.1, 1));
        assert!(!region(f64::MIN_POSITIVE, 0., 1., 0.1, 1));
        assert!(!region(0., f64::MIN_POSITIVE, 0.1, 1., 1));
        assert!(!region(0., 0.75, 0.5, 0.26, 1));
        assert!(!region(0., 0., 0., 0.5, 1));
        assert!(!region(0., 0., 0.5, 0., 1));
    }
}
