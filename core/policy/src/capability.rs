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
}
