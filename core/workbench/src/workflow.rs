//! Workbench state transitions. Host IDs are opaque; adapters report equality,
//! availability, and observations from the same session snapshot.

#[no_mangle]
pub extern "C" fn faber_frame_accept_v1(
    held: bool,
    minimum: u64,
    old: u64,
    seq: u64,
    generation: u64,
    next: u64,
) -> bool {
    !held && generation >= minimum && (generation, next) > (old, seq)
}

/// 0 reject, 1 append, 2 coalesce, 3 cancel pending actions.
#[no_mangle]
pub extern "C" fn faber_input_queue_v1(current: bool, merge: bool, count: u64) -> u8 {
    match (current, merge, count) {
        (false, ..) => 0,
        (_, true, _) => 2,
        (_, _, 0..=127) => 1,
        _ => 3,
    }
}

#[no_mangle]
pub extern "C" fn faber_input_allowed_v1(
    focused: bool,
    interactive: bool,
    browser: bool,
    pin: bool,
    draft: bool,
    held: bool,
    asleep: bool,
    busy: bool,
    applying: bool,
    error: bool,
    offline: bool,
) -> bool {
    focused
        && interactive
        && !(browser || pin || draft || held || asleep || busy || applying || error || offline)
}

#[no_mangle]
pub extern "C" fn faber_input_frame_v1(
    same_session: bool,
    same_hash: bool,
    epoch: u64,
    generation: u64,
    display: u64,
    seq: u64,
    shown: u64,
    size: bool,
) -> bool {
    same_session
        && same_hash
        && epoch == generation
        && generation == display
        && seq == shown
        && size
}

/// 0 none, 1 focused, 2 compare columns, 3 same class, 4 all.
#[no_mangle]
pub extern "C" fn faber_target_scope_v1(scope: u8, compare: bool) -> u8 {
    match (scope, compare) {
        (0, _) => 1,
        (1, true) => 2,
        (1, false) => 3,
        (2, _) => 4,
        _ => 0,
    }
}

/// 0 no binding, 1 eligible, 2 preferred Linux populated scene.
#[no_mangle]
pub extern "C" fn faber_route_scope_v1(
    targets: u64,
    bound: u64,
    desktops: u64,
    populated: u64,
) -> u8 {
    if targets == 0 || targets != bound || desktops > targets || populated > desktops {
        0
    } else if populated == desktops {
        2
    } else {
        1
    }
}

#[no_mangle]
pub extern "C" fn faber_route_selection_v1(
    available: bool,
    explicit: bool,
    same_scope: bool,
) -> u8 {
    if available {
        1
    } else if explicit && same_scope {
        0
    } else {
        2
    }
}

#[no_mangle]
pub extern "C" fn faber_target_match_v1(
    platform: bool,
    desktop: bool,
    device: bool,
    known_path: bool,
    same_path: bool,
    same_session: bool,
) -> bool {
    platform
        && device
        && if known_path {
            same_path
        } else {
            !desktop || same_session
        }
}

/// 0 refused, 1 keep, 2 select.
#[no_mangle]
pub extern "C" fn faber_primary_target_v1(
    known: bool,
    was_desktop: bool,
    width: u64,
    desktop: bool,
    new_width: u64,
) -> u8 {
    if !known || desktop && (!was_desktop || new_width > width) {
        2
    } else {
        1
    }
}

#[no_mangle]
pub extern "C" fn faber_linux_viewport_v1(width: i64, height: i64) -> bool {
    (320..=1440).contains(&width) && (240..=900).contains(&height)
}

/// 0 dispatch, 1 no shared route, 2 contrast unavailable, 3 invalid viewport.
#[no_mangle]
pub extern "C" fn faber_scenario_gate_v1(
    populated: bool,
    declared: bool,
    bound: bool,
    desktop: bool,
    contrast: bool,
    size: bool,
) -> u8 {
    if !populated || (declared || desktop) && !bound {
        1
    } else if desktop && contrast {
        2
    } else if desktop && !size {
        3
    } else {
        0
    }
}

/// Start, stop, provision, start all, restart after stop, legacy wall input.
#[no_mangle]
pub extern "C" fn faber_target_action_v1(
    op: u8,
    busy: bool,
    session: bool,
    verified: bool,
    web: bool,
    pin: bool,
) -> bool {
    if busy {
        return false;
    }
    match op {
        0 | 2 => true,
        1 => session,
        3 => !session && verified,
        4 => !session,
        5 => !web && !pin,
        _ => false,
    }
}

#[no_mangle]
pub extern "C" fn faber_pin_commit_v1(
    applying: bool,
    scene_missing: bool,
    session: bool,
    epoch: bool,
    screen: bool,
) -> bool {
    !applying && !scene_missing && session && epoch && screen
}

#[no_mangle]
pub extern "C" fn faber_pin_visible_v1(
    scene_missing: bool,
    target: bool,
    platform: bool,
    screen: bool,
    desktop: bool,
    size: bool,
    appearance: bool,
) -> bool {
    !scene_missing && target && platform && screen && (!desktop || size && appearance)
}

/// 0 skip, 1 save, 2 restore, 3 replace, 4 insert.
#[no_mangle]
pub extern "C" fn faber_pin_snapshot_v1(op: u8, a: bool, b: bool) -> u8 {
    match op {
        0 if a || b => 1,
        1 if !a || b => 2,
        2 if a => 3,
        2 => 4,
        _ => 0,
    }
}

/// 0 ignore stale reply, 1 reconcile status, 2 close, 3 reject, 4 wrong board,
/// 5 preserve pinned frame, 6 install.
#[no_mangle]
pub extern "C" fn faber_board_read_v1(
    current: bool,
    status: bool,
    ok: bool,
    conflict: bool,
    closed: bool,
    archived: bool,
    mark: bool,
    columns: bool,
    same: bool,
    refresh: bool,
    pinned: bool,
) -> u8 {
    if !current {
        0
    } else if !status && !ok && conflict {
        1
    } else if closed {
        2
    } else if !(ok || archived || !mark && columns) {
        3
    } else if !same {
        4
    } else if refresh && status && !archived && pinned {
        5
    } else {
        6
    }
}

/// bit 0 can pin, bit 1 can scroll, bit 2 draft invalid.
#[no_mangle]
pub extern "C" fn faber_board_access_v1(
    archived: bool,
    board: bool,
    revision: bool,
    frames: bool,
    working: bool,
    pin: bool,
    review: bool,
    draft: bool,
    same: bool,
) -> u8 {
    let active = !archived && board;
    u8::from(active && revision && frames && !working)
        | (u8::from(active && !pin && !review) << 1)
        | (u8::from(draft && (!active || !same)) << 2)
}

/// 0 ignore, 1 close stale board, 2 install, 3 install and close predecessor.
#[no_mangle]
pub extern "C" fn faber_board_change_v1(
    current: bool,
    own: bool,
    previous: bool,
    same: bool,
) -> u8 {
    if !current {
        u8::from(own)
    } else if previous && !same {
        3
    } else {
        2
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn queue_and_epoch_fences() {
        assert_eq!(faber_input_queue_v1(false, true, 128), 0);
        assert_eq!(faber_input_queue_v1(true, false, 127), 1);
        assert_eq!(faber_input_queue_v1(true, true, 128), 2);
        assert_eq!(faber_input_queue_v1(true, false, 128), 3);
        assert!(!faber_frame_accept_v1(false, 5, 2, 2, 4, u64::MAX));
        assert!(faber_frame_accept_v1(false, 5, 4, u64::MAX, 5, 0));
        assert!(!faber_frame_accept_v1(true, 5, 4, 0, 5, 1));
        assert!(!faber_input_frame_v1(true, true, 5, 5, 5, 2, 1, true));
        assert!(!faber_input_allowed_v1(
            true, true, false, false, true, false, false, false, false, false, false
        ));
    }

    #[test]
    fn never_start_twice_after_a_failed_stop() {
        assert!(!faber_target_action_v1(4, false, true, true, false, false));
        assert!(faber_target_action_v1(4, false, false, true, false, false));
        assert!(!faber_target_action_v1(5, false, true, true, true, false));
        assert!(!faber_target_match_v1(
            true, true, true, false, false, false
        ));
        assert!(!faber_target_match_v1(true, true, true, true, false, true));
    }

    #[test]
    fn route_must_be_bound_to_every_target() {
        assert_eq!(faber_route_scope_v1(2, 1, 1, 1), 0);
        assert_eq!(faber_route_scope_v1(2, 2, 1, 0), 1);
        assert_eq!(faber_route_scope_v1(2, 2, 1, 1), 2);
        assert_eq!(faber_route_selection_v1(false, true, true), 0);
        assert_eq!(
            faber_scenario_gate_v1(true, true, false, true, false, true),
            1
        );
        assert!(!faber_linux_viewport_v1(1441, 900));
    }

    #[test]
    fn late_board_results_and_pins() {
        assert_eq!(faber_board_change_v1(false, true, false, false), 1);
        assert_eq!(
            faber_board_read_v1(
                false, true, true, false, false, false, false, true, true, true, false
            ),
            0
        );
        assert_eq!(
            faber_board_read_v1(
                true, true, true, false, false, false, false, true, true, true, true
            ),
            5
        );
        assert_eq!(
            faber_board_read_v1(
                true, true, true, false, false, false, false, true, false, true, false
            ),
            4
        );
        assert_eq!(
            faber_board_access_v1(false, true, true, true, false, true, false, true, true),
            1
        );
        assert!(!faber_pin_commit_v1(false, false, true, false, true));
        assert_eq!(faber_pin_snapshot_v1(1, true, false), 0);
        assert_eq!(faber_pin_snapshot_v1(1, false, false), 2);
    }
}
