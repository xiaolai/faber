//! Hint precedence for unambiguous DOM samples. Hosts match keys and format messages.
#[repr(u32)]
#[derive(Debug, PartialEq, Eq)]
pub enum Hint {
    None,
    Clipped,
    Restored,
    Absent,
    Compare,
}

pub fn hint(
    history: bool,
    prior: bool,
    clipped: bool,
    missing: bool,
    control: bool,
    same_tag: bool,
) -> Hint {
    if !history && clipped {
        return Hint::Clipped;
    }
    if missing {
        return if control { Hint::Absent } else { Hint::None };
    }
    if history && prior != clipped {
        return if clipped {
            Hint::Clipped
        } else {
            Hint::Restored
        };
    }
    if !clipped && same_tag {
        Hint::Compare
    } else {
        Hint::None
    }
}

#[no_mangle]
pub extern "C" fn faber_parity_hint_v1(
    history: bool,
    prior: bool,
    clipped: bool,
    missing: bool,
    control: bool,
    same_tag: bool,
) -> u32 {
    hint(history, prior, clipped, missing, control, same_tag) as u32
}

#[no_mangle]
pub extern "C" fn faber_parity_geometry_v1(spread: f64) -> bool {
    spread > 2.0
}
#[no_mangle]
pub extern "C" fn faber_parity_style_v1(spread: f64) -> bool {
    spread > 0.01
}
#[no_mangle]
pub extern "C" fn faber_parity_scroll_v1(distance: f64) -> bool {
    distance.abs() <= 0.01 + f64::EPSILON
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn clipping_has_priority_over_peer_absence() {
        assert_eq!(hint(false, false, true, true, true, true), Hint::Clipped);
        assert_eq!(hint(true, true, false, true, true, false), Hint::Absent);
        assert_eq!(hint(true, true, false, false, false, false), Hint::Restored);
        assert_eq!(hint(true, true, true, false, true, true), Hint::None);
    }
    #[test]
    fn thresholds() {
        assert!(!faber_parity_geometry_v1(2.0));
        assert!(faber_parity_geometry_v1(2.0_f64.next_up()));
        assert!(!faber_parity_style_v1(0.01));
        assert!(faber_parity_style_v1(0.01_f64.next_up()));
        assert!(faber_parity_scroll_v1(0.31 - 0.30));
        assert!(!faber_parity_scroll_v1(-0.011));
    }
}
