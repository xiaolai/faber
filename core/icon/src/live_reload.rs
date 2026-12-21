//! Pure finite-state decision kernel for Icon Studio live file watching and autosave races.
//! Modelled and proved in `verification/live_reload/`.

#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FaberExternalReloadPlan {
    /// 0=IGNORE, 1=RELOAD_PRESERVE_SELECTION, 2=PAUSE_CONFLICT_CANCEL_AUTOSAVE, 3=HOLD_CORRUPT_KEEP_CANVAS
    pub action: u8,
    pub cancel_autosave: bool,
    pub render_preview_only: bool,
    pub clear_error: bool,
    /// 0=none, 1=corrupt_or_unreadable, 2=external_conflict
    pub error_kind: u8,
}

#[no_mangle]
pub extern "C" fn faber_icon_external_event_v1(
    active_mode_matches: bool,
    has_valid_read: bool,
    digest_changed_from_disk: bool,
    is_self_echo: bool,
    has_pending_autosave: bool,
    autosave_is_dirty_doc: bool,
) -> FaberExternalReloadPlan {
    if !active_mode_matches {
        return FaberExternalReloadPlan {
            action: 0,
            cancel_autosave: false,
            render_preview_only: false,
            clear_error: false,
            error_kind: 0,
        };
    }
    if !has_valid_read {
        return FaberExternalReloadPlan {
            action: 3,
            cancel_autosave: true,
            render_preview_only: false,
            clear_error: false,
            error_kind: 1,
        };
    }
    if !digest_changed_from_disk || is_self_echo {
        return FaberExternalReloadPlan {
            action: 0,
            cancel_autosave: false,
            render_preview_only: false,
            clear_error: true,
            error_kind: 0,
        };
    }
    if has_pending_autosave && autosave_is_dirty_doc {
        return FaberExternalReloadPlan {
            action: 2,
            cancel_autosave: true,
            render_preview_only: false,
            clear_error: false,
            error_kind: 2,
        };
    }
    FaberExternalReloadPlan {
        action: 1,
        cancel_autosave: has_pending_autosave,
        render_preview_only: true,
        clear_error: true,
        error_kind: 0,
    }
}

#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FaberAutosaveOutcomePlan {
    pub update_last_disk_digest: bool,
    pub clear_local_dirty: bool,
    pub record_self_digest: bool,
}

#[no_mangle]
pub extern "C" fn faber_icon_autosave_outcome_v1(
    write_ok: bool,
    doc_gen_matches_snapshot: bool,
    has_external_conflict: bool,
) -> FaberAutosaveOutcomePlan {
    if !write_ok || has_external_conflict {
        return FaberAutosaveOutcomePlan {
            update_last_disk_digest: false,
            clear_local_dirty: false,
            record_self_digest: false,
        };
    }
    FaberAutosaveOutcomePlan {
        update_last_disk_digest: true,
        clear_local_dirty: doc_gen_matches_snapshot,
        record_self_digest: true,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn exhaustive_external_event_rules() {
        for mask in 0u8..64 {
            let mode = mask & 32 != 0;
            let valid = mask & 16 != 0;
            let changed = mask & 8 != 0;
            let echo = mask & 4 != 0;
            let pending = mask & 2 != 0;
            let dirty = mask & 1 != 0;
            let plan = faber_icon_external_event_v1(mode, valid, changed, echo, pending, dirty);
            if !mode {
                assert_eq!(plan.action, 0);
                assert!(!plan.cancel_autosave && !plan.render_preview_only && !plan.clear_error);
                assert_eq!(plan.error_kind, 0);
            } else if !valid {
                assert_eq!(plan.action, 3);
                assert!(plan.cancel_autosave && !plan.render_preview_only && !plan.clear_error);
                assert_eq!(plan.error_kind, 1);
            } else if !changed || echo {
                assert_eq!(plan.action, 0);
                assert!(!plan.cancel_autosave && !plan.render_preview_only && plan.clear_error);
                assert_eq!(plan.error_kind, 0);
            } else if pending && dirty {
                assert_eq!(plan.action, 2);
                assert!(plan.cancel_autosave && !plan.render_preview_only && !plan.clear_error);
                assert_eq!(plan.error_kind, 2);
            } else {
                assert_eq!(plan.action, 1);
                assert_eq!(plan.cancel_autosave, pending);
                assert!(plan.render_preview_only && plan.clear_error);
                assert_eq!(plan.error_kind, 0);
            }
        }
    }

    #[test]
    fn exhaustive_autosave_outcome_rules() {
        for mask in 0u8..8 {
            let ok = mask & 4 != 0;
            let gen_match = mask & 2 != 0;
            let conflict = mask & 1 != 0;
            let plan = faber_icon_autosave_outcome_v1(ok, gen_match, conflict);
            if !ok || conflict {
                assert_eq!(
                    plan,
                    FaberAutosaveOutcomePlan {
                        update_last_disk_digest: false,
                        clear_local_dirty: false,
                        record_self_digest: false,
                    }
                );
            } else {
                assert_eq!(
                    plan,
                    FaberAutosaveOutcomePlan {
                        update_last_disk_digest: true,
                        clear_local_dirty: gen_match,
                        record_self_digest: true,
                    }
                );
            }
        }
    }
}
