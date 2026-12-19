//! Synchronous state transitions. Callers serialize events and keep native
//! browser handles, receipt payloads and frame buffers outside the machine.
#[no_mangle]
pub extern "C" fn faber_parity_capacity_v1(
    count: u64,
    verify: bool,
    duplicate: bool,
    unavailable: bool,
    equal: bool,
) -> u8 {
    if duplicate {
        if unavailable {
            2
        } else if equal {
            1
        } else {
            3
        }
    } else if count >= if verify { 1 } else { 3 } {
        4
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_parity_route_v1(action: u8, exists: bool, closing: bool, busy: bool) -> u8 {
    if busy {
        return 0;
    }
    match (action, exists, closing) {
        (0, _, _) => 1,
        (1, false, _) => 2,
        (2, false, _) => 3,
        (_, false, _) => 5,
        (1 | 2, true, _) | (_, true, false) => 6,
        _ => 4,
    }
}
#[no_mangle]
pub extern "C" fn faber_parity_publish_v1(
    close: bool,
    failed: bool,
    settings: bool,
    columns: bool,
) -> u8 {
    if close {
        u8::from(failed)
    } else if settings {
        2
    } else if columns {
        3
    } else {
        4
    }
}
#[no_mangle]
pub extern "C" fn faber_parity_intent_v1(
    action: u8,
    attached: bool,
    saved: bool,
    working: bool,
    same: bool,
    permitted: bool,
) -> u8 {
    if action == 3 && !permitted {
        return 0;
    }
    if working {
        return if action == 3 { 4 } else { 0 };
    }
    match action {
        0 if !attached || saved => 3,
        4 => {
            if same {
                0
            } else {
                3
            }
        }
        _ if saved || (action == 1 && same) => 0,
        1 | 2 if !attached => 1,
        _ if !attached => 0,
        1 => 3,
        _ => 2,
    }
}
#[no_mangle]
pub extern "C" fn faber_parity_fence_v1(
    current: bool,
    same: bool,
    good: bool,
    ready: bool,
) -> bool {
    current && same && good && ready
}

#[repr(C)]
#[derive(Default, Copy, Clone)]
pub struct Session {
    generation: u64,
    working: bool,
    polling: bool,
    capturing: bool,
    owned: bool,
}

#[no_mangle]
pub extern "C" fn faber_parity_session_v1(
    mut state: Session,
    event: u8,
    generation: u64,
) -> Session {
    if state.generation != generation {
        return state;
    }
    match event {
        0 => {
            return Session {
                generation: state.generation.wrapping_add(1),
                ..Default::default()
            }
        }
        1 => state.working = true,
        2 => state.working = false,
        3 | 4 if !state.working && !state.polling => {
            state.polling = true;
            state.capturing = event == 4;
        }
        5 => {
            state.polling = false;
            state.capturing = false;
        }
        6 | 7 => state.owned = event == 6,
        _ => {}
    }
    state
}

#[repr(C)]
#[derive(Default, Copy, Clone)]
pub struct Board {
    started: u8,
    closing: bool,
    busy: bool,
}
#[no_mangle]
pub extern "C" fn faber_parity_board_v1(mut board: Board, event: u8, mask: u8) -> Board {
    match event {
        0 => board.busy = true,
        1 => board.busy = false,
        2 => board.started |= mask,
        3 => board.started &= !mask,
        4 => board.closing = true,
        _ => {}
    }
    board
}

// Wire tags and the input facts are documented in FaberParity.h.
#[no_mangle]
pub extern "C" fn faber_parity_effect_v1(
    event: u8,
    a: bool,
    b: bool,
    c: bool,
    d: bool,
    e: bool,
) -> u8 {
    match event {
        0 | 2 => u8::from(a && b),
        1 => u8::from(a && b && !c && !d),
        3 => match (a, b, c, d) {
            (false, ..) | (_, _, _, true) => 0,
            (_, true, false, _) => 1,
            _ => 2,
        },
        4 => u8::from(!a && b && c && d && !e),
        5 if a && c && (!b || d) => 1,
        5 if d => {
            if e {
                2
            } else {
                3
            }
        }
        6 => u8::from(a && (b || c)),
        7 => u8::from(a || b),
        8 => u8::from(a && b && c),
        9 => u8::from(a && (!b || c)),
        10 if a => {
            if b {
                1
            } else {
                2
            }
        }
        11 => u8::from(a && b && !c),
        _ => 0,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn stale_completions_cannot_clear_new_actions() {
        let step = faber_parity_session_v1;
        let s = step(Default::default(), 4, 0);
        assert!(s.polling && s.capturing);
        let s = step(step(s, 0, 0), 1, 1);
        assert!(step(s, 2, 0).working);
        assert!(!step(s, 4, 1).polling);
        assert!(!step(s, 6, 0).owned);
    }
    #[test]
    fn closing_is_sticky_across_lane_release() {
        let step = faber_parity_board_v1;
        let s = step(step(Default::default(), 2, 3), 3, 1);
        assert_eq!(s.started, 2);
        let s = step(step(step(s, 0, 0), 4, 0), 1, 0);
        assert!(s.closing && !s.busy);
        assert_eq!(faber_parity_route_v1(4, true, s.closing, s.busy), 4);
        assert_eq!(faber_parity_route_v1(1, true, s.closing, s.busy), 6);
    }
}
