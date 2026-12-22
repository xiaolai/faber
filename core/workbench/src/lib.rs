//! Review console, guest display and comparison policies. The host supplies identity and UI.
//!
//! Wave 2 boundary split:
//! - `kernel`: domain-agnostic review state machines, pin/record/session/workflow/surface policies.
//! - `ui_craft`: browser/console/desktop/editor/host/runtime/sharing/QEMU/RFB/Windows guest policies (`FaberPluginUICraft`).
pub mod desktop;
pub mod sharing;
pub use desktop::*;
pub use sharing::*;
pub mod browser;
pub mod console;
pub mod editor;
pub mod rfb;
pub use console::*;
pub use editor::*;
pub mod runtime;
pub use browser::*;
pub use runtime::*;
pub mod host;
pub use host::*;
pub mod pin;
pub use pin::*;
pub mod effects;
pub use effects::*;
pub mod session;
pub use session::*;
pub mod workflow;
pub use workflow::*;
pub const COLUMNS: u64 = 3;
pub const POSTURES: u64 = 6;

#[no_mangle]
pub extern "C" fn faber_compare_columns_v1() -> u64 {
    COLUMNS
}

#[no_mangle]
pub extern "C" fn faber_posture_count_v1() -> u64 {
    POSTURES
}

/// 0 reject, 1 append, 2 open another window. Reject before considering capacity.
#[no_mangle]
pub extern "C" fn faber_compare_admit_v1(
    count: u64,
    duplicate: u8,
    same_class: u8,
    cross_class: u8,
) -> u8 {
    if duplicate != 0 || (same_class != 1 && cross_class != 1) {
        0
    } else if count >= COLUMNS {
        2
    } else {
        1
    }
}

/// Platform 1 Android, 2 Harmony, 0 other. Partial manifests expose the focused control
/// but the column picker and broadcast require all six declared postures.
#[no_mangle]
pub extern "C" fn faber_posture_scope_v1(platform: u8, declared: u64) -> u8 {
    if !matches!(platform, 1 | 2) || declared == 0 {
        0
    } else if declared == POSTURES {
        2
    } else {
        1
    }
}

/// 0 absent, 1 desktop, 2 phone, 3 tablet, 4 folded, 5 unfolded, 6 half-open.
#[no_mangle]
pub extern "C" fn faber_posture_broadcast_v1(scope: u8, selected: u8, current: u8) -> u8 {
    if scope != 2 || !(1..=6).contains(&selected) || current > 6 {
        return 0;
    }
    match (selected, current) {
        (1, 0) => 2,
        (1, previous) => previous,
        _ => selected,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rejects_before_overflow() {
        assert_eq!(faber_compare_admit_v1(2, 0, 1, 0), 1);
        assert_eq!(faber_compare_admit_v1(3, 0, 0, 1), 2);
        assert_eq!(faber_compare_admit_v1(u64::MAX, 1, 1, 1), 0);
        assert_eq!(faber_compare_admit_v1(3, 0, 0, 0), 0);
    }

    #[test]
    fn posture_requires_declared_capabilities() {
        assert_eq!(faber_posture_scope_v1(0, 6), 0);
        for platform in [1, 2] {
            assert_eq!(faber_posture_scope_v1(platform, 0), 0);
            assert_eq!(faber_posture_scope_v1(platform, 5), 1);
            assert_eq!(faber_posture_scope_v1(platform, 7), 1);
            assert_eq!(faber_posture_scope_v1(platform, 6), 2);
        }
        assert_eq!(faber_posture_broadcast_v1(1, 2, 3), 0);
        assert_eq!(faber_posture_broadcast_v1(2, 1, 0), 2);
        assert_eq!(faber_posture_broadcast_v1(2, 1, 4), 4);
        assert_eq!(faber_posture_broadcast_v1(2, 5, 4), 5);
        assert_eq!(faber_posture_broadcast_v1(2, 7, 4), 0);
    }
}

pub mod record;
pub use record::*;

pub mod linux_qemu;
pub mod qemu_display;

pub mod windows_account;
pub mod windows_qemu;
pub mod workbench_sm;
pub use workbench_sm::*;
pub mod surface;
pub use surface::*;
pub mod live_switch;
pub use live_switch::*;

/// Domain-agnostic workbench comparison, pin, record, session, surface, and state-machine cores.
pub mod kernel {
    pub use crate::{
        effects, faber_compare_admit_v1, faber_compare_columns_v1, faber_posture_broadcast_v1,
        faber_posture_count_v1, faber_posture_scope_v1, live_switch, pin, record, session,
        surface, workbench_sm, workflow, COLUMNS, POSTURES,
    };
}

/// UI-Craft browser, console, desktop, editor, host, runtime, sharing, QEMU, RFB, and Windows guest policies.
pub mod ui_craft {
    pub use crate::{
        browser, console, desktop, editor, host, linux_qemu, qemu_display, rfb, runtime, sharing,
        windows_account, windows_qemu,
    };
}
