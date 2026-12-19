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

extension AdapterWorkflow {
    package enum DaemonReservation: UInt8 { case standard, guest, remote, browser }
    package static func daemonReservation(formal: Bool, remote: Bool, desktop: Bool) -> DaemonReservation {
        DaemonReservation(rawValue: faber_adapter_daemon_reservation_v1(formal, remote, desktop)) ?? .standard
    }

    package static func checkpointPeer(same: Bool, named: Bool, windows: Bool, host: Bool) -> Bool {
        faber_adapter_checkpoint_peer_v1(same, named, windows, host)
    }

    package static func isolatedGuest(local: Bool, opted: Bool, matching: Bool) -> Bool {
        faber_adapter_isolated_guest_v1(local, opted, matching)
    }

    package enum ShutdownLane: UInt8 { case desktop, mobile, suspended, windows, web }
    package static func shutdownLane(mobile: Bool, windows: Bool, suspended: Bool, web: Bool) -> ShutdownLane {
        ShutdownLane(rawValue: faber_adapter_shutdown_lane_v1(mobile, windows, suspended, web)) ?? .desktop
    }

    package enum GuestShutdown: UInt8 { case reject, remote, detach, stop }
    package static func guestShutdown(remote: Bool, managed: Bool, shared: Bool) -> GuestShutdown {
        GuestShutdown(rawValue: faber_adapter_guest_shutdown_v1(remote, managed, shared)) ?? .reject
    }

    package static func baseline(contrast: Bool, scale: Bool, locale: Bool) -> Bool {
        faber_adapter_baseline_v1(contrast, scale, locale)
    }

    package enum TargetLane: UInt8 { case reject, linux, web, navigate, resize }
    package static func targetLane(linux: Bool, web: Bool, valid: Bool, route: Bool) -> TargetLane {
        TargetLane(rawValue: faber_adapter_target_lane_v1(linux, web, valid, route)) ?? .reject
    }

    package static func guestMatch(present: Bool, matching: Bool, suspended: Bool) -> Bool {
        faber_adapter_guest_match_v1(present, matching, suspended)
    }

    package static func restoreDriver(driver: Bool, bundle: Bool, browser: Bool, revision: Bool) -> Bool {
        faber_adapter_restore_driver_v1(driver, bundle, browser, revision)
    }

    package static func effectProof(changed: Bool, matched: Bool, gradable: Bool, consistent: Bool) -> Bool {
        faber_adapter_effect_proof_v1(changed, matched, gradable, consistent)
    }

    package static func effectChange(route: Bool, focus: Bool, inputs: Bool, nodes: Bool) -> Bool {
        faber_adapter_effect_change_v1(route, focus, inputs, nodes)
    }

    package enum PreviewReply: UInt8 { case reject, closed, surface }
    package static func previewReply(closed: Bool, engine: Bool, version: Bool, geometry: Bool) -> PreviewReply {
        PreviewReply(rawValue: faber_adapter_preview_reply_v1(closed, engine, version, geometry)) ?? .reject
    }

    package enum PreviewDelta: UInt8 { case reject, ready, changed, warning, both }
    package static func previewDelta(same: Bool, changed: Bool, warning: Bool) -> PreviewDelta {
        PreviewDelta(rawValue: faber_adapter_preview_delta_v1(same, changed, warning)) ?? .reject
    }
}

extension AdapterWorkflow {
    package enum DriverOwner: UInt8 { case reject, attach, reuse }
    package static func driverOwner(verified: Bool, exists: Bool, same: Bool) -> DriverOwner {
        DriverOwner(rawValue: faber_adapter_driver_owner_v1(verified, exists, same)) ?? .reject
    }

    package static func matrixReady(stable: Bool, gradable: Bool, identity: Bool, route: Bool) -> Bool {
        faber_adapter_matrix_ready_v1(stable, gradable, identity, route)
    }

    package enum BridgeGeometry: UInt8 { case reject, scale, derive }
    package static func bridgeGeometry(width: Bool, height: Bool, positive: Bool, scale: Bool) -> BridgeGeometry {
        BridgeGeometry(rawValue: faber_adapter_bridge_geometry_v1(width, height, positive, scale)) ?? .reject
    }

    package static func driverContext(known: Bool, matching: Bool, observed: Bool, ready: Bool) -> Bool {
        faber_adapter_driver_context_v1(known, matching, observed, ready)
    }
}

extension AdapterWorkflow {
    package enum Limit: UInt8 {
        case gracefulPolls = 1, forcedPolls, pollMilliseconds, lifetime, depth
        package var value: Int { Int(faber_adapter_driver_limit_v1(rawValue)) }
    }

    package static func rasterScale(width: Double, height: Double, pixels: (Int, Int)) -> Double? {
        let scale = faber_adapter_driver_scale_v1(width, height, UInt64(clamping: pixels.0), UInt64(clamping: pixels.1))
        return BrowserRuntime.validFrame(width: pixels.0, height: pixels.1, scale: scale) ? scale : nil
    }
}

extension AdapterWorkflow {
    package static func manifestMatch(root: Bool, saved: Bool, exact: Bool, standard: Bool) -> Bool {
        faber_adapter_manifest_match_v1(root, saved, exact, standard)
    }

    package enum ManifestBind: UInt8 { case retain, direct, directory }
    package static func manifestBind(provided: Bool, direct: Bool, same: Bool) -> ManifestBind {
        ManifestBind(rawValue: faber_adapter_manifest_bind_v1(provided, direct, same)) ?? .retain
    }

    package enum EffectStatus: UInt8 { case reject, report, accept, publish }
    package static func effectStatus(ok: Bool, studio: Bool) -> EffectStatus {
        EffectStatus(rawValue: faber_adapter_effect_status_v1(ok, studio)) ?? .reject
    }
}
