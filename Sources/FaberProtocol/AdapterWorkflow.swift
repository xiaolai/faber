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

extension AdapterWorkflow {
    package enum LiveAxTier: UInt8 { case none, partialName, partialIdentifier, name, identifier }
    package static func liveAxTier(identifier: Bool, name: Bool, partialId: Bool, partialName: Bool) -> LiveAxTier {
        LiveAxTier(rawValue: faber_adapter_live_ax_tier_v1(identifier, name, partialId, partialName)) ?? .none
    }

    package enum InputPath: UInt8 { case direct, tap, focus }
    package static func inputPath(targeted: Bool, typing: Bool, direct: Bool, coordinates: Bool) -> InputPath {
        InputPath(rawValue: faber_adapter_input_path_v1(targeted, typing, direct, coordinates)) ?? .direct
    }

    package static func logHeader(prefix: Bool, ios: Bool, dashes: Bool) -> Bool {
        faber_adapter_log_header_v1(prefix, ios, dashes)
    }

    package static func linuxPreview(scene: Bool, theme: Bool, viewport: Bool) -> Bool {
        faber_adapter_linux_preview_v1(scene, theme, viewport)
    }

    package enum LinuxShell: UInt8 { case sway, gnome, plasma }
    package static func linuxShell(native: Bool, gnome: Bool) -> LinuxShell {
        LinuxShell(rawValue: faber_adapter_linux_shell_v1(native, gnome)) ?? .sway
    }

    package static func linuxIdentity(desktop: Bool, toolkit: Bool, process: Bool, shell: Bool) -> Bool {
        faber_adapter_linux_identity_v1(desktop, toolkit, process, shell)
    }

    package static func linuxMatches(project: Bool, scene: Bool, theme: Bool, size: Bool) -> Bool {
        faber_adapter_linux_matches_v1(project, scene, theme, size)
    }

    package enum FlowEvidence: UInt8 { case none, grade, tree, both }
    package static func flowEvidence(verify: Bool, visual: Bool, ax: Bool) -> FlowEvidence {
        FlowEvidence(rawValue: faber_adapter_flow_evidence_v1(verify, visual, ax)) ?? .none
    }
}

extension AdapterWorkflow {
    package enum Kind: UInt8 { case platform, posture, android, assertion, property }
    package enum Field: UInt8 {
        case platform, posture, back, syntheticRoot, remediation
        case backend = 11, family, compositor, buildTarget
    }

    package static func tag(_ kind: Kind, _ value: String) -> UInt8 {
        var text = value
        return text.withUTF8 {
            faber_adapter_tag_v1(kind.rawValue, FaberWallString(data: $0.baseAddress, count: $0.count))
        }
    }

    package static func label(_ field: Field, _ tag: UInt8) -> String? {
        faber_adapter_label_v1(tag, field.rawValue).map { String(cString: $0) }
    }

    package static func headers(_ tag: UInt8) -> [String] {
        (5...10).compactMap { faber_adapter_label_v1(tag, UInt8($0)).map { String(cString: $0) } }
    }
}
