//! Decisions taken at the native event boundary. Identity comparisons are
//! supplied by the host, which owns session handles and project generations.
#[no_mangle]
pub extern "C" fn faber_pin_reply_v1(
    context: bool,
    identity: bool,
    pending: bool,
    present: bool,
) -> bool {
    context && identity && pending && present
}
#[no_mangle]
pub extern "C" fn faber_preview_effect_v1(
    current: bool,
    same: bool,
    scroll: bool,
    previous: bool,
) -> u8 {
    if !current {
        0
    } else {
        1 + u8::from(same && scroll && previous)
    }
}
#[no_mangle]
pub extern "C" fn faber_rebind_v1(changed: bool, media: bool) -> u8 {
    u8::from(changed) * (1 + u8::from(media))
}
#[no_mangle]
pub extern "C" fn faber_phone_rank_v1(platform: u64) -> u8 {
    match platform {
        2 => 0,
        3 => 1,
        6 => 2,
        7 => 3,
        _ => 4,
    }
}
#[no_mangle]
pub extern "C" fn faber_remove_column_v1(count: u64, member: bool) -> bool {
    member && count > 1
}
#[no_mangle]
pub extern "C" fn faber_era_match_v1(direct: bool, apple: bool, platform: u64) -> bool {
    direct || (apple && matches!(platform, 1 | 2))
}
#[no_mangle]
pub extern "C" fn faber_workspace_mode_v1(icon: bool, atlas: bool) -> u8 {
    if icon {
        1
    } else {
        u8::from(atlas) * 2
    }
}
#[no_mangle]
pub extern "C" fn faber_focus_rank_v1(selected: bool, frame: bool, session: bool) -> u8 {
    if selected {
        0
    } else {
        2 - u8::from(frame || session)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn stale_or_removed_pin_is_not_resurrected() {
        for mask in 0..16 {
            assert_eq!(
                faber_pin_reply_v1(mask & 1 != 0, mask & 2 != 0, mask & 4 != 0, mask & 8 != 0),
                mask == 15
            );
        }
    }
    #[test]
    fn stale_input_cannot_coalesce() {
        assert_eq!(faber_preview_effect_v1(false, true, true, true), 0);
        assert_eq!(faber_preview_effect_v1(true, false, true, true), 1);
        assert_eq!(faber_preview_effect_v1(true, true, true, true), 2);
    }
}
