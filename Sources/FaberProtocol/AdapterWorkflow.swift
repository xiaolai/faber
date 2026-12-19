import FaberRust

package enum AdapterWorkflow {
    package enum ProbeStatus: UInt8 { case skip, fast, probe }
    package static func probeStatus(probe: Bool, fast: Bool, remote: Bool) -> ProbeStatus {
        ProbeStatus(rawValue: faber_adapter_probe_status_v1(probe, fast, remote)) ?? .skip
    }

    package enum ProfileStatus: UInt8 { case unavailable, listed, probe }
    package static func profileStatus(enabled: Bool, ssh: Bool, host: Bool, probe: Bool) -> ProfileStatus {
        ProfileStatus(rawValue: faber_adapter_profile_status_v1(enabled, ssh, host, probe)) ?? .unavailable
    }

    package static func profileConfig(declared: Bool, ssh: Bool, enabled: Bool) -> Bool {
        faber_adapter_profile_config_v1(declared, ssh, enabled)
    }

    package static func sessionMatch(platform: Bool, identity: Bool, host: Bool, device: Bool) -> Bool {
        faber_adapter_session_match_v1(platform, identity, host, device)
    }

    package enum Registration: UInt8 { case invalid, duplicate, persist }
    package static func registration(platform: Bool, identity: Bool, duplicate: Bool) -> Registration {
        Registration(rawValue: faber_adapter_registration_v1(platform, identity, duplicate)) ?? .invalid
    }

    package enum StopLane: UInt8 { case reject, registry, adapter }
    package static func stopLane(owned: Bool, explicit: Bool) -> StopLane {
        StopLane(rawValue: faber_adapter_stop_lane_v1(owned, explicit)) ?? .reject
    }

    package enum StopResult: UInt8 { case foreign, preserve, diagnose, remove, publish }
    package static func stopResult(owner: Bool, ok: Bool, studio: Bool) -> StopResult {
        StopResult(rawValue: faber_adapter_stop_result_v1(owner, ok, studio)) ?? .foreign
    }

    package static func stopTarget(shared: Bool, identified: Bool, permitted: Bool) -> Bool {
        faber_adapter_stop_target_v1(shared, identified, permitted)
    }

    package static func manageWindows(windows: Bool, remote: Bool, owner: Bool) -> Bool {
        faber_adapter_manage_windows_v1(windows, remote, owner)
    }

    package enum SourceChoice: UInt8 { case reject, bound, saved, root }
    package static func sourceChoice(bound: Bool, matches: Bool, saved: Bool, exists: Bool) -> SourceChoice {
        SourceChoice(rawValue: faber_adapter_source_choice_v1(bound, matches, saved, exists)) ?? .reject
    }
}

extension AdapterWorkflow {
    package enum ConnectedDevice: UInt8 { case disconnected, selected, emulator, physicalOnly, missing }
    package static func connectedDevice(specified: Bool, present: Bool, emulator: Bool, physical: Bool) -> ConnectedDevice {
        ConnectedDevice(rawValue: faber_adapter_connected_device_v1(specified, present, emulator, physical)) ?? .disconnected
    }

    package static func deviceInventory(success: Bool, header: Bool) -> Bool {
        faber_adapter_device_inventory_v1(success, header)
    }

    package enum SimulatorRank: UInt8 { case other, runningOther, preferred, runningPreferred }
    package static func simulatorRank(family: Bool, booted: Bool) -> SimulatorRank {
        SimulatorRank(rawValue: faber_adapter_simulator_rank_v1(family, booted)) ?? .other
    }

    package enum SimulatorStart: UInt8 { case discover, reuse, wait, boot }
    package static func simulatorStart(specified: Bool, known: Bool, ready: Bool) -> SimulatorStart {
        SimulatorStart(rawValue: faber_adapter_simulator_start_v1(specified, known, ready)) ?? .discover
    }

    package enum MacTarget: UInt8 { case isolated, remote, host }
    package static func macTarget(remote: Bool, permitted: Bool) -> MacTarget {
        MacTarget(rawValue: faber_adapter_mac_target_v1(remote, permitted)) ?? .isolated
    }

    package enum GuestStart: UInt8 { case unavailable, reuse, start }
    package static func guestStart(provisioned: Bool, running: Bool, allowCreate: Bool) -> GuestStart {
        GuestStart(rawValue: faber_adapter_guest_start_v1(provisioned, running, allowCreate)) ?? .unavailable
    }

    package static func guestAck(success: Bool, already: Bool) -> Bool {
        faber_adapter_guest_ack_v1(success, already)
    }

    package enum PreviewEngine: UInt8 { case unknown, defaulted, chromium, webkit, branded }
    package static func previewEngine(blank: Bool, chromium: Bool, webkit: Bool, branded: Bool) -> PreviewEngine {
        PreviewEngine(rawValue: faber_adapter_preview_engine_v1(blank, chromium, webkit, branded)) ?? .unknown
    }
}

extension AdapterWorkflow {
    package enum MobileStart: UInt8 { case discover, selected, emulator, managed }
    package static func mobileStart(specified: Bool, managed: Bool, present: Bool, emulator: Bool) -> MobileStart {
        MobileStart(rawValue: faber_adapter_mobile_start_v1(specified, managed, present, emulator)) ?? .discover
    }

    package enum BootCapability: UInt8 { case noTool, guiOnly, unavailable, launch }
    package static func bootCapability(tool: Bool, emulator: Bool, headless: Bool) -> BootCapability {
        BootCapability(rawValue: faber_adapter_boot_capability_v1(tool, emulator, headless)) ?? .noTool
    }

    package static func guestIdentity(emulator: Bool, bound: Bool, matches: Bool) -> Bool {
        faber_adapter_guest_identity_v1(emulator, bound, matches)
    }

    package enum DaemonStop: UInt8 { case ignore, stale, shutdown }
    package static func daemonStop(local: Bool, persistent: Bool, stored: Bool, alive: Bool) -> DaemonStop {
        DaemonStop(rawValue: faber_adapter_daemon_stop_v1(local, persistent, stored, alive)) ?? .ignore
    }

    package static func daemonConfirm(ack: Bool, retired: Bool) -> Bool {
        faber_adapter_daemon_confirm_v1(ack, retired)
    }
}
