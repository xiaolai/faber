//! Relaunch is idempotent. Only a confirmed absent live document can start blank.
#[no_mangle]
pub extern "C" fn faber_icon_reopen_v1(started: bool, exists: bool, valid: bool) -> u8 {
    if started {
        0 // preserve edits on subsequent appearances
    } else if !valid {
        3 // block writes until recovery succeeds
    } else if exists {
        2 // install the complete document
    } else {
        1 // new canvas
    }
}

#[no_mangle]
pub extern "C" fn faber_icon_writable_v1(enabled: bool, preview: bool, blocked: bool) -> bool {
    enabled && !preview && !blocked
}
