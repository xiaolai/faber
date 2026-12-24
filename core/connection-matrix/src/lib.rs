//! Pure zero-float 7-platform x 5-connection-mode capability gate and machine routing kernel (#3074).
//! Exact implementation of the proved Rattle T2 contract `verification/connection_matrix/src/main.rt`.
//!
//! Platforms: 0=macos, 1=ios, 2=android, 3=windows, 4=linux, 5=harmony, 6=web.
//! Modes: 0=local_vm, 1=local_native, 2=physical_device, 3=lan_ssh, 4=host_window_opt_in.
//! Ops: 0=start, 1=capture, 2=inspect, 3=act, 4=checkpoint, 5=posture, 6=audit, 7=discover, 8=canary.
//! Sub-kinds:
//!   linux_rk: 0=none, 1=remote_lima, 2=bare_metal_ssh.
//!   web_rk: 0=none, 1=remote_url, 2=remote_browser.
//!   dev_tr: 0=none, 1=usb, 2=wifi_adb, 3=wifi_hdc, 4=devicectl.
//! Machine kinds: 0=local_vm, 1=lan_ssh, 2=local_simulator, 3=local_browser, 4=physical_device.

pub const MAX_PLATFORM: u64 = 6;
pub const MAX_MODE: u64 = 4;
pub const MAX_OP: u64 = 8;
pub const MAX_PROBE_ID: u64 = 45;

/// Canonical probe name for `probe_id` (`0..=45`). Empty string if reserved/out-of-range.
pub fn cm_probe_name(probe_id: u64) -> &'static str {
    match probe_id {
        0 => "tart",
        1 => "clone",
        2 => "boot",
        3 => "screenCaptureKit",
        4 => "axUIElement",
        5 => "verifiedStop",
        6 => "runtimeBuildMatch",
        7 => "wdaMJPEG",
        8 => "xcTestTree",
        10 => "avdMatch",
        11 => "emulatorSerial",
        12 => "bootCompleted",
        13 => "scrcpy",
        14 => "uiAutomation",
        15 => "posture",
        16 => "qemuHVF",
        17 => "qmpQueryCommands",
        18 => "agentHealth",
        19 => "wgc",
        20 => "uia",
        21 => "verifiedProcessExit",
        22 => "limaJSONInventory",
        23 => "grimPNG",
        24 => "atSPI2",
        25 => "notoSansCJKSC",
        26 => "devEco61",
        27 => "emulatorList",
        28 => "emulatorStart",
        29 => "hdcEmulator",
        30 => "uiTestScreenCap",
        31 => "dumpLayout",
        32 => "browserRevision",
        33 => "isolatedContext",
        34 => "cdpScreencast",
        35 => "dom",
        36 => "ax",
        37 => "axeCore",
        38 => "simctl",
        39 => "adbDeviceSerial",
        40 => "hdcDeviceTarget",
        41 => "devicectlUDID",
        42 => "sshReachable",
        43 => "remoteDisplay",
        44 => "remoteUrlReachable",
        45 => "hostWindowConsent",
        _ => "",
    }
}

/// 7x5 mode admission table. Returns `1` if `(platform, mode)` is permitted, else `0`.
pub fn cm_mode_allowed(platform: u64, mode: u64) -> u64 {
    if platform > MAX_PLATFORM || mode > MAX_MODE {
        return 0;
    }
    if mode == 0 {
        match platform {
            0 | 3 | 4 => 1,
            _ => 0,
        }
    } else if mode == 1 {
        match platform {
            1 | 2 | 5 | 6 => 1,
            _ => 0,
        }
    } else if mode == 2 {
        match platform {
            1 | 2 | 5 => 1,
            _ => 0,
        }
    } else if mode == 3 {
        1
    } else { u64::from(platform == 0) }
}

/// Validate sub-kinds for `(platform, mode)`.
/// `0=OK`, `1=INVALID_MODE`, `2=BAD_LINUX_KIND`, `3=BAD_WEB_KIND`,
/// `4=BAD_DEVICE_TRANSPORT`, `5=SUBKIND_MISMATCH`.
pub fn cm_subkind_check(platform: u64, mode: u64, linux_rk: u64, web_rk: u64, dev_tr: u64) -> u64 {
    if cm_mode_allowed(platform, mode) == 0 {
        return 1;
    }
    if linux_rk > 2 {
        return 2;
    }
    if web_rk > 2 {
        return 3;
    }
    if dev_tr > 4 {
        return 4;
    }
    match mode {
        3 => match platform {
            4 => {
                if linux_rk != 0 && web_rk == 0 && dev_tr == 0 {
                    0
                } else {
                    5
                }
            }
            6 => {
                if web_rk != 0 && linux_rk == 0 && dev_tr == 0 {
                    0
                } else {
                    5
                }
            }
            _ => {
                if linux_rk == 0 && web_rk == 0 && dev_tr == 0 {
                    0
                } else {
                    5
                }
            }
        },
        2 => {
            if linux_rk != 0 || web_rk != 0 {
                return 5;
            }
            let ok = match platform {
                1 => u64::from(dev_tr == 4),
                2 => u64::from(dev_tr == 1 || dev_tr == 2),
                5 => u64::from(dev_tr == 1 || dev_tr == 3),
                _ => 0,
            };
            if ok == 1 { 0 } else { 5 }
        }
        _ => {
            if linux_rk == 0 && web_rk == 0 && dev_tr == 0 {
                0
            } else {
                5
            }
        }
    }
}

/// Per-probe requirement check across all `(platform, mode, op, subkind, probe_id)`.
/// Returns `1` if `probe_id` is required, else `0`. Fail-closed for invalid inputs.
pub fn cm_probe_required(
    platform: u64,
    mode: u64,
    op: u64,
    linux_rk: u64,
    web_rk: u64,
    dev_tr: u64,
    probe_id: u64,
) -> u64 {
    if op > MAX_OP || probe_id > MAX_PROBE_ID {
        return 0;
    }
    if cm_subkind_check(platform, mode, linux_rk, web_rk, dev_tr) != 0 {
        return 0;
    }
    match mode {
        0 => match platform {
            0 => match probe_id {
                0 => u64::from(matches!(op, 0 | 4 | 7 | 8)),
                1 | 2 | 5 => u64::from(matches!(op, 0 | 4 | 8)),
                3 => u64::from(matches!(op, 1 | 2 | 8)),
                4 => u64::from(matches!(op, 2 | 3 | 8)),
                _ => 0,
            },
            3 => match probe_id {
                16 => u64::from(matches!(op, 0 | 4 | 7 | 8)),
                17 => u64::from(matches!(op, 4 | 8)),
                18 => u64::from(op <= 3 || op == 8),
                19 => u64::from(matches!(op, 1 | 2 | 8)),
                20 => u64::from(matches!(op, 2 | 3 | 8)),
                21 => u64::from(matches!(op, 0 | 4 | 8)),
                _ => 0,
            },
            _ => match probe_id {
                22 => u64::from(matches!(op, 0 | 4 | 7 | 8)),
                23 => u64::from(matches!(op, 1 | 2 | 8)),
                24 => u64::from(matches!(op, 2 | 3 | 8)),
                25 => u64::from(matches!(op, 6 | 8)),
                5 => u64::from(matches!(op, 0 | 4 | 8)),
                _ => 0,
            },
        },
        1 => match platform {
            1 => match probe_id {
                6 | 38 => u64::from(matches!(op, 0 | 7 | 8)),
                2 | 5 => u64::from(matches!(op, 0 | 8)),
                7 => u64::from(matches!(op, 1 | 2 | 8)),
                8 => u64::from(matches!(op, 2 | 3 | 8)),
                _ => 0,
            },
            2 => match probe_id {
                10 => u64::from(matches!(op, 0 | 7 | 8)),
                11 => u64::from(op <= 3 || matches!(op, 5 | 8)),
                12 | 5 => u64::from(matches!(op, 0 | 8)),
                13 => u64::from(matches!(op, 1 | 2 | 8)),
                14 => u64::from(matches!(op, 2 | 3 | 8)),
                15 => u64::from(matches!(op, 5 | 8)),
                _ => 0,
            },
            5 => match probe_id {
                26..=28 => u64::from(matches!(op, 0 | 7 | 8)),
                29 => u64::from(op <= 3 || op == 8),
                30 => u64::from(matches!(op, 1 | 2 | 8)),
                31 => u64::from(matches!(op, 2 | 3 | 8)),
                5 => u64::from(matches!(op, 0 | 8)),
                _ => 0,
            },
            _ => match probe_id {
                32 => u64::from(matches!(op, 0 | 7 | 8)),
                33 => u64::from(op <= 3 || op == 8),
                34 => u64::from(matches!(op, 1 | 2 | 8)),
                35 | 36 => u64::from(matches!(op, 2 | 3 | 8)),
                37 => u64::from(matches!(op, 6 | 8)),
                5 => u64::from(matches!(op, 0 | 8)),
                _ => 0,
            },
        },
        2 => match platform {
            1 => match probe_id {
                41 => u64::from(op <= 3 || matches!(op, 7 | 8)),
                7 => u64::from(matches!(op, 1 | 2 | 8)),
                8 => u64::from(matches!(op, 2 | 3 | 8)),
                _ => 0,
            },
            2 => match probe_id {
                39 => u64::from(op <= 3 || matches!(op, 7 | 8)),
                13 => u64::from(matches!(op, 1 | 2 | 8)),
                14 => u64::from(matches!(op, 2 | 3 | 8)),
                _ => 0,
            },
            _ => match probe_id {
                40 => u64::from(op <= 3 || matches!(op, 7 | 8)),
                30 => u64::from(matches!(op, 1 | 2 | 8)),
                31 => u64::from(matches!(op, 2 | 3 | 8)),
                _ => 0,
            },
        },
        3 => match platform {
            4 if linux_rk == 1 => match probe_id {
                42 => u64::from(op <= 3 || matches!(op, 7 | 8)),
                23 => u64::from(matches!(op, 1 | 2 | 8)),
                24 => u64::from(matches!(op, 2 | 3 | 8)),
                25 => u64::from(matches!(op, 6 | 8)),
                _ => 0,
            },
            4 => match probe_id {
                42 => u64::from(op <= 3 || matches!(op, 7 | 8)),
                43 => u64::from(matches!(op, 1 | 2 | 8)),
                24 => u64::from(matches!(op, 2 | 3 | 8)),
                25 => u64::from(matches!(op, 6 | 8)),
                _ => 0,
            },
            6 if web_rk == 1 => match probe_id {
                44 => u64::from(op <= 3 || matches!(op, 7 | 8)),
                32 => u64::from(op <= 1 || matches!(op, 7 | 8)),
                33 => u64::from(op <= 3 || op == 8),
                34 => u64::from(matches!(op, 1 | 2 | 8)),
                35 | 36 => u64::from(matches!(op, 2 | 3 | 8)),
                37 => u64::from(matches!(op, 6 | 8)),
                _ => 0,
            },
            6 => match probe_id {
                42 => u64::from(op <= 3 || matches!(op, 7 | 8)),
                32 => u64::from(matches!(op, 0 | 7 | 8)),
                33 => u64::from(op <= 3 || op == 8),
                34 => u64::from(matches!(op, 1 | 2 | 8)),
                35 | 36 => u64::from(matches!(op, 2 | 3 | 8)),
                37 => u64::from(matches!(op, 6 | 8)),
                _ => 0,
            },
            0 => match probe_id {
                42 => u64::from(op <= 3 || matches!(op, 7 | 8)),
                3 => u64::from(matches!(op, 1 | 2 | 8)),
                4 => u64::from(matches!(op, 2 | 3 | 8)),
                _ => 0,
            },
            1 => match probe_id {
                42 => u64::from(op <= 3 || matches!(op, 7 | 8)),
                7 => u64::from(matches!(op, 1 | 2 | 8)),
                8 => u64::from(matches!(op, 2 | 3 | 8)),
                _ => 0,
            },
            2 => match probe_id {
                42 => u64::from(op <= 3 || matches!(op, 7 | 8)),
                13 => u64::from(matches!(op, 1 | 2 | 8)),
                14 => u64::from(matches!(op, 2 | 3 | 8)),
                _ => 0,
            },
            3 => match probe_id {
                42 => u64::from(op <= 3 || matches!(op, 7 | 8)),
                18 => u64::from(op <= 3 || op == 8),
                19 => u64::from(matches!(op, 1 | 2 | 8)),
                20 => u64::from(matches!(op, 2 | 3 | 8)),
                _ => 0,
            },
            _ => match probe_id {
                42 => u64::from(op <= 3 || matches!(op, 7 | 8)),
                30 => u64::from(matches!(op, 1 | 2 | 8)),
                31 => u64::from(matches!(op, 2 | 3 | 8)),
                _ => 0,
            },
        },
        _ => match probe_id {
            45 => u64::from(op <= 3 || matches!(op, 7 | 8)),
            3 => u64::from(matches!(op, 1 | 2 | 8)),
            4 => u64::from(matches!(op, 2 | 3 | 8)),
            _ => 0,
        },
    }
}

/// Start capability route generalized across all 7x5 modes.
#[allow(clippy::too_many_arguments)]
pub fn cm_start_route(
    platform: u64,
    mode: u64,
    linux_rk: u64,
    web_rk: u64,
    has_sessions: u64,
    linux_preview_kind: u64,
    win_qemu_match: u64,
    allow_host_window: u64,
) -> u64 {
    if cm_mode_allowed(platform, mode) == 0 || linux_rk > 2 || web_rk > 2 {
        return 0;
    }
    match mode {
        4 => {
            if linux_rk != 0 || web_rk != 0 {
                return 0;
            }
            if allow_host_window == 1 { 8 } else { 9 }
        }
        2 => {
            if linux_rk == 0 && web_rk == 0 {
                7
            } else {
                0
            }
        }
        3 => match platform {
            4 => {
                if web_rk != 0 {
                    0
                } else if linux_rk == 1 {
                    if has_sessions == 1 && linux_preview_kind == 2 {
                        4
                    } else {
                        5
                    }
                } else if linux_rk == 2 {
                    11
                } else {
                    0
                }
            }
            6 => {
                if linux_rk != 0 {
                    0
                } else if web_rk == 1 {
                    10
                } else if web_rk == 2 {
                    5
                } else {
                    0
                }
            }
            _ => {
                if linux_rk == 0 && web_rk == 0 {
                    5
                } else {
                    0
                }
            }
        },
        0 => {
            if linux_rk != 0 || web_rk != 0 {
                return 0;
            }
            if has_sessions != 1 {
                return 1;
            }
            if platform == 4 {
                if linux_preview_kind == 1 {
                    2
                } else if linux_preview_kind == 2 {
                    3
                } else {
                    1
                }
            } else if platform == 3 && win_qemu_match == 1 {
                6
            } else {
                1
            }
        }
        _ => {
            if linux_rk == 0 && web_rk == 0 {
                1
            } else {
                0
            }
        }
    }
}

/// Session capability route generalized across all 7x5 modes.
#[allow(clippy::too_many_arguments)]
pub fn cm_session_route(
    platform: u64,
    mode: u64,
    op: u64,
    then_inspect: u64,
    has_sessions: u64,
    live_kind: u64,
    linux_preview_ok: u64,
    linux_console_only: u64,
) -> u64 {
    if op > MAX_OP || cm_mode_allowed(platform, mode) == 0 {
        return 0;
    }
    match mode {
        4 => 6,
        2 => 5,
        3 => 4,
        0 if has_sessions == 1 => {
            if op == 1 && then_inspect == 0 && live_kind == 2 {
                if platform == 3 || (platform == 4 && linux_console_only == 1) {
                    return 2;
                }
            }
            if platform == 4 && linux_preview_ok == 1 && matches!(op, 1 | 2 | 3 | 6) {
                return 3;
            }
            1
        }
        _ => 1,
    }
}

/// Decision #254 & physical-device explicit-selection safety gate.
pub fn cm_isolation_verdict(
    platform: u64,
    mode: u64,
    explicit_opt_in: u64,
    serial_is_emulator: u64,
    device_selected: u64,
) -> u64 {
    if cm_mode_allowed(platform, mode) == 0 {
        return 3;
    }
    match mode {
        4 => {
            if explicit_opt_in == 1 {
                2
            } else {
                4
            }
        }
        2 => {
            if device_selected != 1 {
                return 5;
            }
            if serial_is_emulator != 0 {
                6
            } else {
                1
            }
        }
        1 if matches!(platform, 2 | 5)
            && device_selected == 1
            && serial_is_emulator == 0
            && explicit_opt_in != 1 =>
        {
            5
        }
        _ => 0,
    }
}

/// `MachineEntry.kind` <-> `activeMode` compatibility check.
pub fn cm_machine_kind_compatible(kind: u64, mode: u64) -> u64 {
    if kind > 4 || mode > MAX_MODE {
        return 0;
    }
    match (kind, mode) {
        (0, 0) => 1,
        (1, 3) => 1,
        (2, 1) => 1,
        (3, 1) => 1,
        (4, 2) => 1,
        _ => 0,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn physical_device_never_demands_emulator_probes() {
        let forbidden = [10, 11, 26, 27, 28, 29, 38];
        for (p, tr) in [(1, 4), (2, 1), (2, 2), (5, 1), (5, 3)] {
            for op in 0..=8 {
                for probe in forbidden {
                    assert_eq!(cm_probe_required(p, 2, op, 0, 0, tr, probe), 0);
                }
            }
        }
        assert_eq!(cm_probe_required(1, 2, 0, 0, 0, 4, 41), 1);
        assert_eq!(cm_probe_required(2, 2, 0, 0, 0, 1, 39), 1);
        assert_eq!(cm_probe_required(5, 2, 0, 0, 0, 3, 40), 1);
    }

    #[test]
    fn lan_ssh_never_demands_local_hypervisor_probes() {
        for (p, lrk, wrk) in [
            (0, 0, 0),
            (1, 0, 0),
            (2, 0, 0),
            (3, 0, 0),
            (4, 1, 0),
            (4, 2, 0),
            (5, 0, 0),
            (6, 0, 1),
            (6, 0, 2),
        ] {
            for op in 0..=8 {
                for probe in [0, 16, 22] {
                    assert_eq!(cm_probe_required(p, 3, op, lrk, wrk, 0, probe), 0);
                }
            }
        }
        assert_eq!(cm_probe_required(4, 3, 1, 2, 0, 0, 43), 1);
        assert_eq!(cm_probe_required(6, 3, 0, 0, 1, 0, 42), 0);
        assert_eq!(cm_probe_required(6, 3, 0, 0, 1, 0, 44), 1);
        assert_eq!(cm_probe_required(6, 3, 0, 0, 2, 0, 42), 1);
        assert_eq!(cm_probe_required(6, 3, 0, 0, 2, 0, 44), 0);
    }
}
