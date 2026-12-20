//! Canonical IconWorkspace mode, recovery, and autosave gating state machine.

use crate::reopen::faber_icon_reopen_v1;

pub const RESUME_SKIP: u8 = 0;
pub const RESUME_BLANK_AND_OPEN: u8 = 1;
pub const RESUME_RESTORE_AND_OPEN: u8 = 2;
pub const RESUME_BLANK_KEEP_LOCKED: u8 = 3;

#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FaberWorkspaceResumePlan {
    pub action: u8,
    pub cancel_autosave: bool,
    pub set_standalone_opened: bool,
    pub detach_project: bool,
}

#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FaberWorkspaceRecoveryPlan {
    pub proceed: bool,
    pub clear_session_issue: bool,
    pub mark_checked_for_autosave: bool,
    pub mark_standalone_opened: bool,
}

#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FaberWorkspaceStandalonePlan {
    pub cancel_autosave: bool,
    pub inspect_session_dir: bool,
    pub set_standalone_opened: bool,
    pub reset_blank_canvas: bool,
}

/// Decides idempotent standalone window resume without overwriting corrupt `faber.json`.
#[no_mangle]
pub extern "C" fn faber_icon_workspace_resume_v1(
    standalone_opened: bool,
    has_snapshot: bool,
    has_session_issue: bool,
) -> FaberWorkspaceResumePlan {
    if standalone_opened {
        return FaberWorkspaceResumePlan {
            action: RESUME_SKIP,
            cancel_autosave: false,
            set_standalone_opened: false,
            detach_project: false,
        };
    }
    match faber_icon_reopen_v1(false, has_snapshot, !has_session_issue) {
        1 => FaberWorkspaceResumePlan {
            action: RESUME_BLANK_AND_OPEN,
            cancel_autosave: true,
            set_standalone_opened: true,
            detach_project: true,
        },
        2 => FaberWorkspaceResumePlan {
            action: RESUME_RESTORE_AND_OPEN,
            cancel_autosave: true,
            set_standalone_opened: true,
            detach_project: true,
        },
        _ => FaberWorkspaceResumePlan {
            // Render a neutral preview while keeping writes blocked until recovery.
            action: RESUME_BLANK_KEEP_LOCKED,
            cancel_autosave: true,
            set_standalone_opened: false,
            detach_project: true,
        },
    }
}

/// Explicit standalone mode entry always cancels pending autosave and marks standalone opened.
#[no_mangle]
pub extern "C" fn faber_icon_workspace_enter_standalone_v1(
    has_session_directory: bool,
) -> FaberWorkspaceStandalonePlan {
    FaberWorkspaceStandalonePlan {
        cancel_autosave: true,
        inspect_session_dir: has_session_directory,
        set_standalone_opened: true,
        reset_blank_canvas: true,
    }
}

/// Recovery unlocks writes by clearing `sessionIssue` and marking standalone opened.
#[no_mangle]
pub extern "C" fn faber_icon_workspace_recover_v1(has_snapshot: bool) -> FaberWorkspaceRecoveryPlan {
    if !has_snapshot {
        return FaberWorkspaceRecoveryPlan {
            proceed: false,
            clear_session_issue: false,
            mark_checked_for_autosave: false,
            mark_standalone_opened: false,
        };
    }
    FaberWorkspaceRecoveryPlan {
        proceed: true,
        clear_session_issue: true,
        mark_checked_for_autosave: true,
        mark_standalone_opened: true,
    }
}

/// Unified autosave gate: requires autosave enabled, rendered state, non-fixture,
/// no active `sessionIssue` lock, and non-preview mode.
#[no_mangle]
pub extern "C" fn faber_icon_workspace_autosave_gate_v1(
    enabled: bool,
    rendered: bool,
    fixture: bool,
    has_session_issue: bool,
    is_preview_only: bool,
) -> bool {
    enabled && rendered && !fixture && !has_session_issue && !is_preview_only
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resume_skips_when_already_opened() {
        let plan = faber_icon_workspace_resume_v1(true, true, false);
        assert_eq!(plan.action, RESUME_SKIP);
        assert!(!plan.cancel_autosave);
    }

    #[test]
    fn resume_locks_writes_on_corrupt_session_issue() {
        let plan = faber_icon_workspace_resume_v1(false, false, true);
        assert_eq!(plan.action, RESUME_BLANK_KEEP_LOCKED);
        assert!(plan.cancel_autosave);
        assert!(!plan.set_standalone_opened);
    }

    #[test]
    fn resume_restores_valid_snapshot_and_opens() {
        let plan = faber_icon_workspace_resume_v1(false, true, false);
        assert_eq!(plan.action, RESUME_RESTORE_AND_OPEN);
        assert!(plan.set_standalone_opened);
        assert!(plan.detach_project);
    }

    #[test]
    fn recover_clears_session_issue_and_unlocks() {
        let miss = faber_icon_workspace_recover_v1(false);
        assert!(!miss.proceed);
        assert!(!miss.clear_session_issue);

        let hit = faber_icon_workspace_recover_v1(true);
        assert!(hit.proceed);
        assert!(hit.clear_session_issue);
        assert!(hit.mark_checked_for_autosave);
        assert!(hit.mark_standalone_opened);
    }

    #[test]
    fn autosave_gate_blocks_on_session_issue_or_fixture() {
        assert!(faber_icon_workspace_autosave_gate_v1(true, true, false, false, false));
        assert!(!faber_icon_workspace_autosave_gate_v1(true, true, false, true, false));
        assert!(!faber_icon_workspace_autosave_gate_v1(true, true, true, false, false));
        assert!(!faber_icon_workspace_autosave_gate_v1(false, true, false, false, false));
        assert!(!faber_icon_workspace_autosave_gate_v1(true, true, false, false, true));
    }
}
