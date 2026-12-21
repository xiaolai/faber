//! Centralized capability-matrix routing decisions for `CapabilityGate`.
//! Enforces invariants such as refusing the `qemu-rfb` bypass when `then_inspect` is true.

use crate::operations::{faber_proof_path_v1, faber_remote_guest_v1};

const PLATFORM_MACOS: u8 = 1;
const PLATFORM_WINDOWS: u8 = 4;
const PLATFORM_LINUX: u8 = 5;

const OP_CAPTURE: u8 = 1;

/// Start capability route:
/// 0 = standard platform capability check
/// 1 = managed Linux preview inventory check
/// 2 = managed Linux console inventory check
/// 3 = reject (managed Linux console requires a local guest)
/// 4 = bypass for remote macOS/Windows guest
/// 5 = bypass for local provisioned Windows QEMU-HVF guest
#[no_mangle]
pub extern "C" fn faber_capability_start_route_v1(
    platform_id: u8,
    has_runtime_sessions: bool,
    is_managed_linux_desktop: bool,
    has_linux_preview: bool,
    has_remote_ssh: bool,
    windows_qemu_provisioned_match: bool,
) -> u8 {
    if !has_runtime_sessions {
        return 0;
    }
    if platform_id == PLATFORM_LINUX && is_managed_linux_desktop {
        if has_linux_preview {
            return 1;
        }
        return if has_remote_ssh { 3 } else { 2 };
    }
    if faber_remote_guest_v1(
        platform_id == PLATFORM_MACOS,
        platform_id == PLATFORM_WINDOWS,
        has_remote_ssh,
        false,
        true,
        false,
    ) {
        return 4;
    }
    if platform_id == PLATFORM_WINDOWS && !has_remote_ssh && windows_qemu_provisioned_match {
        return 5;
    }
    0
}

/// Session capability route:
/// 0 = standard platform capability check (plus `.inspect` if `then_inspect`)
/// 1 = bypass for managed hypervisor display capture (`qemu-rfb` + `vmPID` + `!then_inspect`)
/// 2 = managed Linux preview evidence + probe
/// 3 = bypass for remote macOS/Windows guest
#[no_mangle]
pub extern "C" fn faber_capability_session_route_v1(
    operation: u8,
    then_inspect: bool,
    platform_id: u8,
    has_runtime_sessions: bool,
    has_live_guest: bool,
    is_qemu_rfb: bool,
    has_vm_pid: bool,
    linux_console_only: bool,
    is_managed_linux_desktop: bool,
    has_linux_preview: bool,
    live_is_remote: bool,
) -> u8 {
    if has_runtime_sessions
        && operation == OP_CAPTURE
        && !then_inspect
        && has_live_guest
        && is_qemu_rfb
        && has_vm_pid
        && (platform_id == PLATFORM_WINDOWS || (platform_id == PLATFORM_LINUX && linux_console_only))
    {
        return 1;
    }
    let path = faber_proof_path_v1(operation, platform_id == PLATFORM_LINUX);
    if path == 1 && has_runtime_sessions && is_managed_linux_desktop && has_linux_preview {
        return 2;
    }
    let interactive = path == 2;
    let is_macos = platform_id == PLATFORM_MACOS;
    let is_windows = platform_id == PLATFORM_WINDOWS;
    if has_runtime_sessions
        && has_live_guest
        && faber_remote_guest_v1(is_macos, is_windows, true, false, false, interactive)
        && faber_remote_guest_v1(is_macos, is_windows, live_is_remote, has_vm_pid, false, interactive)
    {
        return 3;
    }
    0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn windows_qemu_rfb_bypass_never_skips_then_inspect() {
        // Pure capture bypasses when qemu-rfb + vmPID are present.
        assert_eq!(
            faber_capability_session_route_v1(
                OP_CAPTURE, false, PLATFORM_WINDOWS, true, true, true, true, false, false, false, false
            ),
            1
        );
        // With then_inspect=true, MUST NOT bypass (falls through to standard capability check).
        assert_eq!(
            faber_capability_session_route_v1(
                OP_CAPTURE, true, PLATFORM_WINDOWS, true, true, true, true, false, false, false, false
            ),
            0
        );
    }

    #[test]
    fn linux_managed_start_and_console_routes() {
        assert_eq!(
            faber_capability_start_route_v1(PLATFORM_LINUX, true, true, true, false, false),
            1
        );
        assert_eq!(
            faber_capability_start_route_v1(PLATFORM_LINUX, true, true, false, false, false),
            2
        );
        assert_eq!(
            faber_capability_start_route_v1(PLATFORM_LINUX, true, true, false, true, false),
            3
        );
        assert_eq!(
            faber_capability_start_route_v1(PLATFORM_WINDOWS, true, false, false, false, true),
            5
        );
    }

    #[test]
    fn start_route_remote_and_denied_branches() {
        // Without runtime sessions, always route to standard check.
        assert_eq!(
            faber_capability_start_route_v1(PLATFORM_LINUX, false, true, true, false, false),
            0
        );
        assert_eq!(
            faber_capability_start_route_v1(PLATFORM_MACOS, false, false, false, true, false),
            0
        );
        // Route 4: remote macOS and remote Windows bypass standard local start check.
        assert_eq!(
            faber_capability_start_route_v1(PLATFORM_MACOS, true, false, false, true, false),
            4
        );
        assert_eq!(
            faber_capability_start_route_v1(PLATFORM_WINDOWS, true, false, false, true, false),
            4
        );
        // Remote Windows does not take local QEMU route 5.
        assert_eq!(
            faber_capability_start_route_v1(PLATFORM_WINDOWS, true, false, false, true, true),
            4
        );
        // Negative cases: local macOS, local Windows without QEMU match, remote non-managed Linux.
        assert_eq!(
            faber_capability_start_route_v1(PLATFORM_MACOS, true, false, false, false, false),
            0
        );
        assert_eq!(
            faber_capability_start_route_v1(PLATFORM_WINDOWS, true, false, false, false, false),
            0
        );
        assert_eq!(
            faber_capability_start_route_v1(PLATFORM_LINUX, true, false, false, true, false),
            0
        );
    }

    #[test]
    fn session_route_covers_all_bypass_and_negative_branches() {
        // Route 1: Linux console-only qemu-rfb capture bypasses only when all preconditions hold.
        assert_eq!(
            faber_capability_session_route_v1(
                OP_CAPTURE, false, PLATFORM_LINUX, true, true, true, true, true, false, false, false
            ),
            1
        );
        // Negative: Linux NOT console-only must not bypass via route 1.
        assert_eq!(
            faber_capability_session_route_v1(
                OP_CAPTURE, false, PLATFORM_LINUX, true, true, true, true, false, false, false, false
            ),
            0
        );
        // Negative: macOS qemu-rfb capture must not bypass via route 1.
        assert_eq!(
            faber_capability_session_route_v1(
                OP_CAPTURE, false, PLATFORM_MACOS, true, true, true, true, true, false, false, false
            ),
            0
        );
        // Negative: missing live guest, missing vmPID, or missing runtime sessions.
        assert_eq!(
            faber_capability_session_route_v1(
                OP_CAPTURE, false, PLATFORM_WINDOWS, true, false, true, true, false, false, false, false
            ),
            0
        );
        assert_eq!(
            faber_capability_session_route_v1(
                OP_CAPTURE, false, PLATFORM_WINDOWS, true, true, true, false, false, false, false, false
            ),
            0
        );
        assert_eq!(
            faber_capability_session_route_v1(
                OP_CAPTURE, false, PLATFORM_WINDOWS, false, true, true, true, false, false, false, false
            ),
            0
        );

        // Route 2: managed Linux preview evidence + probe (capture/inspect/act where proof_path == 1).
        for op in [OP_CAPTURE, 2 /* inspect */, 3 /* act */] {
            assert_eq!(
                faber_capability_session_route_v1(
                    op, false, PLATFORM_LINUX, true, true, false, false, false, true, true, false
                ),
                2
            );
        }
        // Negative: managed Linux without preview falls back to standard route 0.
        assert_eq!(
            faber_capability_session_route_v1(
                OP_CAPTURE, false, PLATFORM_LINUX, true, true, false, false, false, true, false, false
            ),
            0
        );
        // Negative: non-managed Linux with preview flag set falls back to standard route 0.
        assert_eq!(
            faber_capability_session_route_v1(
                OP_CAPTURE, false, PLATFORM_LINUX, true, true, false, false, false, false, true, false
            ),
            0
        );
        // Negative: non-interactive/non-preview op on Linux (e.g. checkpoint=4) does not take route 2.
        assert_eq!(
            faber_capability_session_route_v1(
                4, false, PLATFORM_LINUX, true, true, false, false, false, true, true, false
            ),
            0
        );

        // Route 3: remote macOS/Windows interactive bypasses (capture=1, inspect=2, act=3 -> path==2).
        for op in [OP_CAPTURE, 2, 3] {
            assert_eq!(
                faber_capability_session_route_v1(
                    op, false, PLATFORM_MACOS, true, true, false, false, false, false, false, true
                ),
                3
            );
            assert_eq!(
                faber_capability_session_route_v1(
                    op, false, PLATFORM_WINDOWS, true, true, false, false, false, false, false, true
                ),
                3
            );
        }
        // Route 3 allows vmPID=true on macOS, but blocks vmPID=true on Windows (local hypervisor owner).
        assert_eq!(
            faber_capability_session_route_v1(
                OP_CAPTURE, false, PLATFORM_MACOS, true, true, false, true, false, false, false, true
            ),
            3
        );
        assert_eq!(
            faber_capability_session_route_v1(
                OP_CAPTURE, false, PLATFORM_WINDOWS, true, true, false, true, false, false, false, true
            ),
            0
        );
        // Negative: local (live_is_remote=false) or has_live_guest=false must never bypass via route 3.
        assert_eq!(
            faber_capability_session_route_v1(
                OP_CAPTURE, false, PLATFORM_MACOS, true, true, false, false, false, false, false, false
            ),
            0
        );
        assert_eq!(
            faber_capability_session_route_v1(
                OP_CAPTURE, false, PLATFORM_WINDOWS, true, false, false, false, false, false, false, true
            ),
            0
        );
        // Negative: non-interactive op (start=0, checkpoint=4) must not take route 3.
        assert_eq!(
            faber_capability_session_route_v1(
                0, false, PLATFORM_MACOS, true, true, false, false, false, false, false, true
            ),
            0
        );
    }
}
