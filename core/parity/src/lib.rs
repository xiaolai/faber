//! Hint precedence for unambiguous DOM samples. Hosts match keys and format messages.
/// Validate a frame before caching or displaying it. The host supplies
/// identity and digest comparisons for the exact requested column.
#[no_mangle]
pub extern "C" fn faber_parity_frame_v1(
    ok: bool,
    board: bool,
    revision: bool,
    bytes: bool,
    digest: bool,
) -> bool {
    ok && board && revision && bytes && digest
}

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

/// Operations are up, matrix, down, set, inspect, act. The actor holds a
/// session's lane until publication or compensation completes.
#[no_mangle]
pub extern "C" fn faber_parity_web_v1(
    op: u8,
    known: bool,
    busy: bool,
    bound: bool,
    stage: u8,
    failed: bool,
) -> u8 {
    if op > 5 {
        return 10;
    }
    match (stage, op) {
        (0, _) if busy => 1,
        (0, 0 | 1) => 3,
        (0, _) if !known => 0,
        (0, 2) => 6,
        (0, 3) => 7,
        (0, 4) => 4,
        (0, 5) => {
            if bound {
                8
            } else {
                2
            }
        }
        (1, 0) if !failed => 5,
        (1, 1) if !failed => 4,
        (2, 1 | 4) if !failed => 5,
        (2, 1) => 9,
        _ => 10,
    }
}

/// Skip, reject, use desktop viewport or use the explicit viewport.
#[no_mangle]
pub extern "C" fn faber_parity_cell_v1(selected: bool, admitted: bool, viewport: bool) -> u8 {
    match (selected, admitted, viewport) {
        (false, _, _) => 0,
        (_, false, _) => 1,
        (_, _, false) => 2,
        _ => 3,
    }
}

/// Plan each browser independently, including retries after partial closure.
#[no_mangle]
pub extern "C" fn faber_parity_column_v1(
    action: u8,
    exists: bool,
    closing: bool,
    other: bool,
    problem: bool,
    started: bool,
    resize: bool,
) -> u8 {
    let reuse = if closing {
        !problem
    } else {
        other || problem && (action == 3 || action == 4 && !started)
    };
    match action {
        _ if exists && reuse => 1,
        1 | 2 if exists && problem => 2,
        1 if resize => 3,
        _ => 0,
    }
}

#[no_mangle]
pub extern "C" fn faber_parity_refresh_v1(
    archived: bool,
    working: bool,
    pending: bool,
    attached: bool,
    live: bool,
    pinned: bool,
) -> u8 {
    if archived || working || pending || !attached {
        0
    } else if live && !pinned {
        2
    } else {
        1
    }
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
    fn web_matrix_and_pinned_capture() {
        assert_eq!(faber_parity_web_v1(1, false, false, false, 0, false), 3);
        assert_eq!(faber_parity_web_v1(1, false, false, false, 1, false), 4);
        assert_eq!(faber_parity_web_v1(1, false, false, false, 2, false), 5);
        assert_eq!(faber_parity_web_v1(1, false, false, false, 2, true), 9);
        assert_eq!(faber_parity_web_v1(5, true, true, true, 0, false), 1);
        assert_eq!(
            faber_parity_refresh_v1(false, false, false, true, true, true),
            1
        );
        assert_eq!(
            faber_parity_refresh_v1(false, false, false, true, true, false),
            2
        );
    }
    #[test]
    fn column_retries_only_failed_peers_on_close() {
        assert_eq!(
            faber_parity_column_v1(5, true, true, false, false, true, false),
            1
        );
        assert_eq!(
            faber_parity_column_v1(5, true, true, false, true, true, false),
            0
        );
        assert_eq!(
            faber_parity_column_v1(1, true, false, false, true, true, true),
            2
        );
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

mod session;
pub use session::*;
pub mod observations;
pub mod request;
