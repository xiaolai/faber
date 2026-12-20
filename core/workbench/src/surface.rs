//! Canonical 13-Surface Matrix & Multi-Simulator Orchestration Policy.
//!
//! Completes Faber's 13-surface matrix by adding first-class profiles for:
//! - `Apple Watch` (`watchOS` simulator: crown, tap, sideButton, 205×251)
//! - `Apple TV` (`tvOS` simulator: remote focus navigation, 1920×1080)
//! - `iPad` (`iPadOS` first-class tablet surface, 1024×1366)
//! - `iPhone Duo` (paired 2-simulator / 2-viewport side-by-side session binding, 786×852)

use crate::workbench_sm::{
    PLATFORM_ANDROID, PLATFORM_HARMONY, PLATFORM_IOS, PLATFORM_LINUX, PLATFORM_MACOS,
    PLATFORM_WEB, PLATFORM_WINDOWS,
};

pub const SURFACE_COUNT: u64 = 13;

pub const SURFACE_MACOS: u8 = 1;
pub const SURFACE_WINDOWS: u8 = 2;
pub const SURFACE_LINUX_GNOME: u8 = 3;
pub const SURFACE_LINUX_KDE: u8 = 4;
pub const SURFACE_WEB: u8 = 5;
pub const SURFACE_IPHONE: u8 = 6;
pub const SURFACE_IPAD: u8 = 7;
pub const SURFACE_IPHONE_DUO: u8 = 8;
pub const SURFACE_APPLE_WATCH: u8 = 9;
pub const SURFACE_APPLE_TV: u8 = 10;
pub const SURFACE_ANDROID: u8 = 11;
pub const SURFACE_HARMONY: u8 = 12;
pub const SURFACE_REAL_MACHINE: u8 = 13;

/// Apple CoreSimulator family tags.
pub const SIM_FAMILY_NONE: u8 = 0;
pub const SIM_FAMILY_IPHONE: u8 = 1;
pub const SIM_FAMILY_IPAD: u8 = 2;
pub const SIM_FAMILY_WATCHOS: u8 = 3;
pub const SIM_FAMILY_TVOS: u8 = 4;
pub const SIM_FAMILY_IPHONE_DUO: u8 = 5;

/// Surface-level input operation tags.
pub const INPUT_OP_TAP: u8 = 1;
pub const INPUT_OP_SWIPE: u8 = 2;
pub const INPUT_OP_TYPE: u8 = 3;
pub const INPUT_OP_KEY: u8 = 4;
pub const INPUT_OP_SCROLL: u8 = 5;
pub const INPUT_OP_CROWN: u8 = 6;
pub const INPUT_OP_REMOTE_FOCUS: u8 = 7;

#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FaberSurfaceProfile {
    pub valid: bool,
    pub surface_id: u8,
    pub platform_id: u8,
    pub sim_family: u8,
    pub default_width: u32,
    pub default_height: u32,
    pub is_paired: bool,
    pub supports_crown: bool,
    pub supports_remote_focus: bool,
    pub supports_rfb_direct: bool,
}

#[no_mangle]
pub extern "C" fn faber_surface_count_v1() -> u64 {
    SURFACE_COUNT
}

#[no_mangle]
pub extern "C" fn faber_surface_profile_v1(surface_id: u8) -> FaberSurfaceProfile {
    match surface_id {
        SURFACE_MACOS => FaberSurfaceProfile {
            valid: true,
            surface_id,
            platform_id: PLATFORM_MACOS,
            sim_family: SIM_FAMILY_NONE,
            default_width: 1440,
            default_height: 900,
            is_paired: false,
            supports_crown: false,
            supports_remote_focus: false,
            supports_rfb_direct: true,
        },
        SURFACE_WINDOWS => FaberSurfaceProfile {
            valid: true,
            surface_id,
            platform_id: PLATFORM_WINDOWS,
            sim_family: SIM_FAMILY_NONE,
            default_width: 1440,
            default_height: 900,
            is_paired: false,
            supports_crown: false,
            supports_remote_focus: false,
            supports_rfb_direct: true,
        },
        SURFACE_LINUX_GNOME | SURFACE_LINUX_KDE => FaberSurfaceProfile {
            valid: true,
            surface_id,
            platform_id: PLATFORM_LINUX,
            sim_family: SIM_FAMILY_NONE,
            default_width: 1440,
            default_height: 900,
            is_paired: false,
            supports_crown: false,
            supports_remote_focus: false,
            supports_rfb_direct: true,
        },
        SURFACE_WEB => FaberSurfaceProfile {
            valid: true,
            surface_id,
            platform_id: PLATFORM_WEB,
            sim_family: SIM_FAMILY_NONE,
            default_width: 1440,
            default_height: 900,
            is_paired: false,
            supports_crown: false,
            supports_remote_focus: false,
            supports_rfb_direct: false,
        },
        SURFACE_IPHONE => FaberSurfaceProfile {
            valid: true,
            surface_id,
            platform_id: PLATFORM_IOS,
            sim_family: SIM_FAMILY_IPHONE,
            default_width: 393,
            default_height: 852,
            is_paired: false,
            supports_crown: false,
            supports_remote_focus: false,
            supports_rfb_direct: false,
        },
        SURFACE_IPAD => FaberSurfaceProfile {
            valid: true,
            surface_id,
            platform_id: PLATFORM_IOS,
            sim_family: SIM_FAMILY_IPAD,
            default_width: 1024,
            default_height: 1366,
            is_paired: false,
            supports_crown: false,
            supports_remote_focus: false,
            supports_rfb_direct: false,
        },
        SURFACE_IPHONE_DUO => FaberSurfaceProfile {
            valid: true,
            surface_id,
            platform_id: PLATFORM_IOS,
            sim_family: SIM_FAMILY_IPHONE_DUO,
            default_width: 786,
            default_height: 852,
            is_paired: true,
            supports_crown: false,
            supports_remote_focus: false,
            supports_rfb_direct: false,
        },
        SURFACE_APPLE_WATCH => FaberSurfaceProfile {
            valid: true,
            surface_id,
            platform_id: PLATFORM_IOS,
            sim_family: SIM_FAMILY_WATCHOS,
            default_width: 205,
            default_height: 251,
            is_paired: false,
            supports_crown: true,
            supports_remote_focus: false,
            supports_rfb_direct: false,
        },
        SURFACE_APPLE_TV => FaberSurfaceProfile {
            valid: true,
            surface_id,
            platform_id: PLATFORM_IOS,
            sim_family: SIM_FAMILY_TVOS,
            default_width: 1920,
            default_height: 1080,
            is_paired: false,
            supports_crown: false,
            supports_remote_focus: true,
            supports_rfb_direct: false,
        },
        SURFACE_ANDROID => FaberSurfaceProfile {
            valid: true,
            surface_id,
            platform_id: PLATFORM_ANDROID,
            sim_family: SIM_FAMILY_NONE,
            default_width: 412,
            default_height: 915,
            is_paired: false,
            supports_crown: false,
            supports_remote_focus: false,
            supports_rfb_direct: false,
        },
        SURFACE_HARMONY => FaberSurfaceProfile {
            valid: true,
            surface_id,
            platform_id: PLATFORM_HARMONY,
            sim_family: SIM_FAMILY_NONE,
            default_width: 412,
            default_height: 915,
            is_paired: false,
            supports_crown: false,
            supports_remote_focus: false,
            supports_rfb_direct: false,
        },
        SURFACE_REAL_MACHINE => FaberSurfaceProfile {
            valid: true,
            surface_id,
            platform_id: PLATFORM_MACOS,
            sim_family: SIM_FAMILY_NONE,
            default_width: 1440,
            default_height: 900,
            is_paired: false,
            supports_crown: false,
            supports_remote_focus: false,
            supports_rfb_direct: true,
        },
        _ => FaberSurfaceProfile {
            valid: false,
            surface_id: 0,
            platform_id: 0,
            sim_family: SIM_FAMILY_NONE,
            default_width: 0,
            default_height: 0,
            is_paired: false,
            supports_crown: false,
            supports_remote_focus: false,
            supports_rfb_direct: false,
        },
    }
}

/// Paired iPhone Duo 2-simulator / 2-viewport binding policy:
/// 0 = reject (invalid or duplicate simulator UDIDs),
/// 1 = paired ready (both distinct simulators running),
/// 2 = partial (primary ready, awaiting secondary simulator).
#[no_mangle]
pub extern "C" fn faber_surface_duo_bind_v1(
    primary_valid: bool,
    secondary_valid: bool,
    distinct: bool,
    both_running: bool,
) -> u8 {
    if !primary_valid || !secondary_valid || !distinct {
        0
    } else if both_running {
        1
    } else {
        2
    }
}

/// Validates whether an input operation is supported on the given surface.
#[no_mangle]
pub extern "C" fn faber_surface_input_kind_v1(surface_id: u8, op: u8) -> bool {
    let profile = faber_surface_profile_v1(surface_id);
    if !profile.valid {
        return false;
    }
    match op {
        INPUT_OP_TAP | INPUT_OP_KEY => true,
        INPUT_OP_SWIPE | INPUT_OP_TYPE => surface_id != SURFACE_APPLE_TV || op == INPUT_OP_TYPE,
        INPUT_OP_SCROLL => {
            matches!(
                surface_id,
                SURFACE_MACOS
                    | SURFACE_WINDOWS
                    | SURFACE_LINUX_GNOME
                    | SURFACE_LINUX_KDE
                    | SURFACE_WEB
                    | SURFACE_IPAD
                    | SURFACE_REAL_MACHINE
            )
        }
        INPUT_OP_CROWN => profile.supports_crown,
        INPUT_OP_REMOTE_FOCUS => profile.supports_remote_focus,
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn thirteen_surface_matrix_is_complete_and_valid() {
        assert_eq!(faber_surface_count_v1(), 13);
        for id in 1..=13u8 {
            let p = faber_surface_profile_v1(id);
            assert!(p.valid, "surface {id} must be valid");
            assert!(p.default_width > 0 && p.default_height > 0);
        }
        assert!(!faber_surface_profile_v1(0).valid);
        assert!(!faber_surface_profile_v1(14).valid);
    }

    #[test]
    fn watch_tv_ipad_and_duo_profiles_match_capabilities() {
        let watch = faber_surface_profile_v1(SURFACE_APPLE_WATCH);
        assert_eq!(watch.sim_family, SIM_FAMILY_WATCHOS);
        assert!(watch.supports_crown);
        assert!(!watch.supports_remote_focus);
        assert!(faber_surface_input_kind_v1(SURFACE_APPLE_WATCH, INPUT_OP_CROWN));
        assert!(faber_surface_input_kind_v1(SURFACE_APPLE_WATCH, INPUT_OP_TAP));
        assert!(!faber_surface_input_kind_v1(SURFACE_APPLE_WATCH, INPUT_OP_REMOTE_FOCUS));

        let tv = faber_surface_profile_v1(SURFACE_APPLE_TV);
        assert_eq!(tv.sim_family, SIM_FAMILY_TVOS);
        assert_eq!((tv.default_width, tv.default_height), (1920, 1080));
        assert!(tv.supports_remote_focus);
        assert!(faber_surface_input_kind_v1(SURFACE_APPLE_TV, INPUT_OP_REMOTE_FOCUS));
        assert!(!faber_surface_input_kind_v1(SURFACE_APPLE_TV, INPUT_OP_CROWN));

        let ipad = faber_surface_profile_v1(SURFACE_IPAD);
        assert_eq!(ipad.sim_family, SIM_FAMILY_IPAD);
        assert_eq!((ipad.default_width, ipad.default_height), (1024, 1366));
        assert!(faber_surface_input_kind_v1(SURFACE_IPAD, INPUT_OP_SCROLL));

        let duo = faber_surface_profile_v1(SURFACE_IPHONE_DUO);
        assert_eq!(duo.sim_family, SIM_FAMILY_IPHONE_DUO);
        assert!(duo.is_paired);
        assert_eq!((duo.default_width, duo.default_height), (786, 852));

        let real = faber_surface_profile_v1(SURFACE_REAL_MACHINE);
        assert!(real.supports_rfb_direct);
    }

    #[test]
    fn iphone_duo_binding_requires_distinct_simulators() {
        assert_eq!(faber_surface_duo_bind_v1(true, true, true, true), 1);
        assert_eq!(faber_surface_duo_bind_v1(true, true, true, false), 2);
        assert_eq!(faber_surface_duo_bind_v1(true, true, false, true), 0);
        assert_eq!(faber_surface_duo_bind_v1(false, true, true, true), 0);
        assert_eq!(faber_surface_duo_bind_v1(true, false, true, true), 0);
    }
}
