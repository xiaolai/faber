//! Canonical Workbench state machine reducer.
//! Owns target focus switching, frozen-tile re-focus + guest-key clearing,
//! annotation-vs-external-control mutex, dedicated pin ticket vs background
//! inspection ticket isolation, observation-only reset masks, and runtime
//! session lifecycle + preview-producer eligibility.

/// Platform IDs matching `ProjectTargetPolicy.platformID`.
pub const PLATFORM_MACOS: u8 = 1;
pub const PLATFORM_IOS: u8 = 2;
pub const PLATFORM_ANDROID: u8 = 3;
pub const PLATFORM_WINDOWS: u8 = 4;
pub const PLATFORM_LINUX: u8 = 5;
pub const PLATFORM_HARMONY: u8 = 6;
pub const PLATFORM_WEB: u8 = 7;

/// Plan for focusing a frozen console tile (user-initiated or system-blocked).
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FaberFocusPlan {
    pub focus_target: bool,
    pub clear_guest_keys: bool,
    pub clear_hover: bool,
    pub clear_empty_pin_draft: bool,
    pub disable_pin_mode: bool,
}

/// Plan for acquiring a dedicated pin ticket vs a background inspection ticket.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FaberTicketPlan {
    pub allow: bool,
    /// 0 = reject, 1 = acquire dedicated pin ticket, 2 = acquire background ticket.
    pub mode: u8,
    pub clear_pin_ticket_on_defer: bool,
    pub clear_background_awaiting_on_defer: bool,
}

/// Decoded reset mask separating epoch/session-meta resets from observation-only resets.
/// Observation-only resets MUST preserve `sessionDevice` and `autoInspection`.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FaberResetMask {
    pub clear_diagnostic: bool,
    pub reset_epoch_and_session_meta: bool,
    pub clear_media: bool,
    pub clear_observations: bool,
    pub clear_scene: bool,
    pub clear_settings: bool,
}

/// Plan for detaching an unmatched session during daemon sync.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FaberSessionDetachPlan {
    pub detach: bool,
    pub clear_asleep: bool,
    pub set_offline: bool,
}

/// Target focus switching: 0 = ignore, 1 = focus without posture, 2 = focus with posture.
#[no_mangle]
pub extern "C" fn faber_workbench_focus_target_v1(target_exists: bool, has_posture: bool) -> u8 {
    if !target_exists {
        0
    } else if has_posture {
        2
    } else {
        1
    }
}

/// Frozen-tile re-focus + guest-key clearing reducer.
/// Clicking or dragging a frozen tile always re-focuses it, clears guest key ownership,
/// clears hover, drops an empty pin draft (preserving authored notes), and disables pin mode.
#[no_mangle]
pub extern "C" fn faber_workbench_focus_frozen_v1(
    user_initiated: bool,
    guest_keys_on_target: bool,
    hover_on_target: bool,
    draft_on_target: bool,
    draft_note_empty: bool,
    target_is_focused_after: bool,
) -> FaberFocusPlan {
    FaberFocusPlan {
        focus_target: user_initiated,
        clear_guest_keys: user_initiated || guest_keys_on_target,
        clear_hover: hover_on_target,
        clear_empty_pin_draft: draft_on_target && draft_note_empty,
        disable_pin_mode: target_is_focused_after,
    }
}

/// Annotation-vs-external-control mutex:
/// 0 = disabled, 1 = can activate freeze/annotate, 2 = can resume live control.
#[no_mangle]
pub extern "C" fn faber_workbench_annotate_mutex_v1(
    has_console: bool,
    console_busy: bool,
    console_frozen: bool,
    live_frame_held: bool,
) -> u8 {
    if !has_console || console_busy {
        0
    } else if console_frozen {
        2
    } else if live_frame_held {
        0
    } else {
        1
    }
}

/// Dedicated pin ticket vs background inspection ticket isolation.
/// A live pin placement owns a dedicated pin ticket; background polls never preempt or share it.
#[no_mangle]
pub extern "C" fn faber_workbench_inspection_ticket_v1(
    target_matched: bool,
    is_applying: bool,
    is_pin_request: bool,
    has_active_pin_ticket: bool,
) -> FaberTicketPlan {
    if !target_matched || is_applying || has_active_pin_ticket {
        return FaberTicketPlan {
            allow: false,
            mode: 0,
            clear_pin_ticket_on_defer: false,
            clear_background_awaiting_on_defer: false,
        };
    }
    if is_pin_request {
        FaberTicketPlan {
            allow: true,
            mode: 1,
            clear_pin_ticket_on_defer: true,
            clear_background_awaiting_on_defer: false,
        }
    } else {
        FaberTicketPlan {
            allow: true,
            mode: 2,
            clear_pin_ticket_on_defer: false,
            clear_background_awaiting_on_defer: true,
        }
    }
}

/// Pin placement entry decision:
/// 0 = reject, 1 = begin local smart pin immediately, 2 = refresh with dedicated pin ticket.
#[no_mangle]
pub extern "C" fn faber_workbench_pin_place_v1(
    target_exists: bool,
    console_blocks_input: bool,
    has_pending_draft: bool,
    daemon_connected: bool,
    has_session: bool,
    live_frame_held: bool,
    has_active_pin_ticket: bool,
) -> u8 {
    if !target_exists || console_blocks_input || has_pending_draft || has_active_pin_ticket {
        return 0;
    }
    if !daemon_connected || !has_session || live_frame_held {
        return 1;
    }
    2
}

/// Pin placement defer feedback classification:
/// 0 = none, 1 = preview changed, 2 = last error, 3 = inspect retry.
#[no_mangle]
pub extern "C" fn faber_workbench_pin_feedback_v1(
    placed: bool,
    same_context: bool,
    same_focus: bool,
    pin_mode_enabled: bool,
    has_pending_draft: bool,
    preview_changed: bool,
    has_last_error: bool,
) -> u8 {
    if placed || !same_context || !same_focus || !pin_mode_enabled || has_pending_draft {
        0
    } else if preview_changed {
        1
    } else if has_last_error {
        2
    } else {
        3
    }
}

/// Observation-only reset mask decoder.
/// Bit layout matches `WorkbenchWorkflow.Reset` / `faber_workbench_reset_v1`:
/// 1 (bit 0) = media, 2 (bit 1) = scene, 4 (bit 2) = observations (never touches
/// sessionDevice/autoInspection), 8 (bit 3) = settings,
/// 16 (bit 4) = epoch (+ sessionDevice/autoInspection), 32 (bit 5) = diagnostic.
#[no_mangle]
pub extern "C" fn faber_workbench_reset_mask_v1(reset_bits: u8) -> FaberResetMask {
    FaberResetMask {
        clear_diagnostic: (reset_bits & 32) != 0,
        reset_epoch_and_session_meta: (reset_bits & 16) != 0,
        clear_media: (reset_bits & 1) != 0,
        clear_observations: (reset_bits & 4) != 0,
        clear_scene: (reset_bits & 2) != 0,
        clear_settings: (reset_bits & 8) != 0,
    }
}

/// Detach plan when a target has no matching session in the latest daemon list.
#[no_mangle]
pub extern "C" fn faber_workbench_session_detach_v1(
    session_bound: bool,
    is_busy: bool,
    preserve_errors: bool,
    has_last_error: bool,
) -> FaberSessionDetachPlan {
    if !session_bound || is_busy {
        return FaberSessionDetachPlan {
            detach: false,
            clear_asleep: false,
            set_offline: false,
        };
    }
    FaberSessionDetachPlan {
        detach: true,
        clear_asleep: true,
        set_offline: !(preserve_errors && has_last_error),
    }
}

/// Canonical preview-producer eligibility (`needsPreviewProducer`).
/// Linux requires either a managed desktop VM or a remote/BYO host; Web requires a known
/// formal browser product; Windows, macOS, and mobile platforms always run a preview producer.
#[no_mangle]
pub extern "C" fn faber_workbench_needs_preview_producer_v1(
    platform_id: u8,
    managed_linux_desktop: bool,
    remote_linux: bool,
    known_web_product: bool,
) -> bool {
    match platform_id {
        PLATFORM_LINUX => managed_linux_desktop || remote_linux,
        PLATFORM_WEB => known_web_product,
        PLATFORM_MACOS | PLATFORM_WINDOWS | PLATFORM_IOS | PLATFORM_ANDROID | PLATFORM_HARMONY => {
            true
        }
        _ => false,
    }
}

/// Runtime session `discardStart` decision:
/// 0 = reject (retain RAM reservation until verified shutdown),
/// 1 = forget local web session,
/// 2 = rehydrate & close W3C session then forget.
#[no_mangle]
pub extern "C" fn faber_runtime_discard_start_v1(is_web: bool, has_w3c_session: bool) -> u8 {
    if !is_web {
        0
    } else if has_w3c_session {
        2
    } else {
        1
    }
}

/// Runtime QEMU-RFB console ownership check (Linux and Windows unified on qemu-rfb):
/// 0 = skip (not a qemu-rfb session),
/// 1 = verified owner matches,
/// 2 = reject (ownership changed).
#[no_mangle]
pub extern "C" fn faber_runtime_linux_console_owner_v1(
    _is_linux: bool,
    is_qemu_rfb: bool,
    pid_matches: bool,
    instance_matches: bool,
) -> u8 {
    if !is_qemu_rfb {
        0
    } else if pid_matches && instance_matches {
        1
    } else {
        2
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn frozen_focus_clears_guest_keys_and_preserves_authored_pin_note() {
        let user_click = faber_workbench_focus_frozen_v1(true, false, true, true, false, true);
        assert!(user_click.focus_target);
        assert!(user_click.clear_guest_keys);
        assert!(user_click.clear_hover);
        assert!(!user_click.clear_empty_pin_draft);
        assert!(user_click.disable_pin_mode);

        let empty_draft = faber_workbench_focus_frozen_v1(false, true, false, true, true, false);
        assert!(!empty_draft.focus_target);
        assert!(empty_draft.clear_guest_keys);
        assert!(empty_draft.clear_empty_pin_draft);
        assert!(!empty_draft.disable_pin_mode);
    }

    #[test]
    fn annotate_mutex_blocks_when_held_or_busy() {
        assert_eq!(faber_workbench_annotate_mutex_v1(false, false, false, false), 0);
        assert_eq!(faber_workbench_annotate_mutex_v1(true, true, false, false), 0);
        assert_eq!(faber_workbench_annotate_mutex_v1(true, false, false, true), 0);
        assert_eq!(faber_workbench_annotate_mutex_v1(true, false, false, false), 1);
        assert_eq!(faber_workbench_annotate_mutex_v1(true, false, true, true), 2);
    }

    #[test]
    fn pin_ticket_isolates_from_background_inspection_polls() {
        let pin = faber_workbench_inspection_ticket_v1(true, false, true, false);
        assert!(pin.allow);
        assert_eq!(pin.mode, 1);
        assert!(pin.clear_pin_ticket_on_defer);
        assert!(!pin.clear_background_awaiting_on_defer);

        // Background poll is blocked while a dedicated pin ticket is active.
        let bg_blocked = faber_workbench_inspection_ticket_v1(true, false, false, true);
        assert!(!bg_blocked.allow);
        assert_eq!(bg_blocked.mode, 0);

        let bg_ok = faber_workbench_inspection_ticket_v1(true, false, false, false);
        assert!(bg_ok.allow);
        assert_eq!(bg_ok.mode, 2);
        assert!(bg_ok.clear_background_awaiting_on_defer);
    }

    #[test]
    fn observation_only_reset_preserves_session_device_and_auto_inspection() {
        let obs_only = faber_workbench_reset_mask_v1(4);
        assert!(obs_only.clear_observations);
        assert!(!obs_only.reset_epoch_and_session_meta);
        assert!(!obs_only.clear_media);
        assert!(!obs_only.clear_scene);
        assert!(!obs_only.clear_settings);
        assert!(!obs_only.clear_diagnostic);

        let full_rebind = faber_workbench_reset_mask_v1(1 | 2 | 4 | 8 | 16 | 32);
        assert!(full_rebind.reset_epoch_and_session_meta);
        assert!(full_rebind.clear_observations);
        assert!(full_rebind.clear_diagnostic);
    }

    #[test]
    fn preview_producer_eligibility_matrix() {
        assert!(faber_workbench_needs_preview_producer_v1(PLATFORM_LINUX, true, false, false));
        assert!(faber_workbench_needs_preview_producer_v1(PLATFORM_LINUX, false, true, false));
        assert!(!faber_workbench_needs_preview_producer_v1(PLATFORM_LINUX, false, false, false));
        assert!(faber_workbench_needs_preview_producer_v1(PLATFORM_WEB, false, false, true));
        assert!(!faber_workbench_needs_preview_producer_v1(PLATFORM_WEB, false, false, false));
        assert!(faber_workbench_needs_preview_producer_v1(PLATFORM_WINDOWS, false, false, false));
        assert!(faber_workbench_needs_preview_producer_v1(PLATFORM_MACOS, false, false, false));
        assert!(faber_workbench_needs_preview_producer_v1(PLATFORM_IOS, false, false, false));
        assert!(faber_workbench_needs_preview_producer_v1(PLATFORM_ANDROID, false, false, false));
        assert!(faber_workbench_needs_preview_producer_v1(PLATFORM_HARMONY, false, false, false));
        assert!(!faber_workbench_needs_preview_producer_v1(99, true, true, true));
    }

    #[test]
    fn runtime_discard_and_linux_console_owner_decisions() {
        assert_eq!(faber_runtime_discard_start_v1(false, true), 0);
        assert_eq!(faber_runtime_discard_start_v1(true, false), 1);
        assert_eq!(faber_runtime_discard_start_v1(true, true), 2);

        // Non-qemu-rfb skips; both Linux and Windows qemu-rfb enforce PID + instance ownership.
        assert_eq!(faber_runtime_linux_console_owner_v1(true, false, false, false), 0);
        assert_eq!(faber_runtime_linux_console_owner_v1(false, false, false, false), 0);
        assert_eq!(faber_runtime_linux_console_owner_v1(true, true, true, true), 1);
        assert_eq!(faber_runtime_linux_console_owner_v1(true, true, true, false), 2);
        assert_eq!(faber_runtime_linux_console_owner_v1(true, true, false, true), 2);
        assert_eq!(faber_runtime_linux_console_owner_v1(false, true, true, true), 1);
        assert_eq!(faber_runtime_linux_console_owner_v1(false, true, false, true), 2);
        assert_eq!(faber_runtime_linux_console_owner_v1(false, true, true, false), 2);
    }

    #[test]
    fn focus_target_and_pin_place_precedence() {
        assert_eq!(faber_workbench_focus_target_v1(false, true), 0);
        assert_eq!(faber_workbench_focus_target_v1(true, false), 1);
        assert_eq!(faber_workbench_focus_target_v1(true, true), 2);

        // Reject guards including active pin ticket even when frame is held or disconnected.
        assert_eq!(faber_workbench_pin_place_v1(false, false, false, true, true, false, false), 0);
        assert_eq!(faber_workbench_pin_place_v1(true, true, false, true, true, false, false), 0);
        assert_eq!(faber_workbench_pin_place_v1(true, false, true, true, true, false, false), 0);
        assert_eq!(faber_workbench_pin_place_v1(true, false, false, true, true, false, true), 0);
        assert_eq!(faber_workbench_pin_place_v1(true, false, false, true, true, true, true), 0);
        assert_eq!(faber_workbench_pin_place_v1(true, false, false, false, false, false, true), 0);
        // Local smart pin when disconnected, no session, or frame held (with no active pin ticket).
        assert_eq!(faber_workbench_pin_place_v1(true, false, false, false, true, false, false), 1);
        assert_eq!(faber_workbench_pin_place_v1(true, false, false, true, false, false, false), 1);
        assert_eq!(faber_workbench_pin_place_v1(true, false, false, true, true, true, false), 1);
        // Live dedicated pin ticket refresh.
        assert_eq!(faber_workbench_pin_place_v1(true, false, false, true, true, false, false), 2);
    }

    #[test]
    fn pin_feedback_and_session_detach_decisions() {
        assert_eq!(faber_workbench_pin_feedback_v1(true, true, true, true, false, true, true), 0);
        assert_eq!(faber_workbench_pin_feedback_v1(false, false, true, true, false, true, true), 0);
        assert_eq!(faber_workbench_pin_feedback_v1(false, true, false, true, false, true, true), 0);
        assert_eq!(faber_workbench_pin_feedback_v1(false, true, true, false, false, true, true), 0);
        assert_eq!(faber_workbench_pin_feedback_v1(false, true, true, true, true, true, true), 0);
        assert_eq!(faber_workbench_pin_feedback_v1(false, true, true, true, false, true, true), 1);
        assert_eq!(faber_workbench_pin_feedback_v1(false, true, true, true, false, false, true), 2);
        assert_eq!(faber_workbench_pin_feedback_v1(false, true, true, true, false, false, false), 3);

        let unbound = faber_workbench_session_detach_v1(false, false, false, false);
        assert!(!unbound.detach && !unbound.clear_asleep && !unbound.set_offline);
        let busy = faber_workbench_session_detach_v1(true, true, false, false);
        assert!(!busy.detach && !busy.clear_asleep && !busy.set_offline);
        let preserve_err = faber_workbench_session_detach_v1(true, false, true, true);
        assert!(preserve_err.detach && preserve_err.clear_asleep && !preserve_err.set_offline);
        let clear_offline = faber_workbench_session_detach_v1(true, false, true, false);
        assert!(clear_offline.detach && clear_offline.clear_asleep && clear_offline.set_offline);
        let force_offline = faber_workbench_session_detach_v1(true, false, false, true);
        assert!(force_offline.detach && force_offline.clear_asleep && force_offline.set_offline);
    }
}
