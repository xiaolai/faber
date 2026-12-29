import FaberProtocol
import FaberRuntime
import Foundation
import FaberRust

extension RuntimeSessions {
    /// Called on the session's serialized RPC lane. Only a current, full display
    /// can authorize coordinates. A transport error never triggers a second send.
    func sendNativeInput(_ request: PreviewInputRequest, session: Session) throws {
        guard request.session == session.session, request.epoch == session.epoch,
              session.status == "running", session.platform != .web else {
            throw JSONRPCError.offline("The preview session changed. Refresh before sending input.")
        }
        let live = try nativeGuest(session)
        try validateInputGuest(live, session: session)
        if live.metadata["transport"] == RealMachineRFBClient.transportTag {
            guard try nativeGuest(session) == live else {
                throw JSONRPCError.offline("The real-machine RFB session changed before input.")
            }
            let endpoint = try RealMachineRFBClient.endpoint(from: live)
            let client = RealMachineRFBClient(tunnelRegistry: rfbTunnelRegistry)
            let keychainHost = live.metadata["sshTunnelHost"]
            let keychainPort = live.metadata["sshRemotePort"].flatMap(Int.init)
            if request.action.op == .scroll {
                _ = try client.exchange(
                    endpoint: endpoint,
                    sessionId: live.sessionId,
                    width: request.width,
                    height: request.height,
                    wheel: request.action,
                    keychainHost: keychainHost,
                    keychainPort: keychainPort
                )
            } else {
                let action = try request.nativeAction(platform: live.platform, scale: 1)
                _ = try client.exchange(
                    endpoint: endpoint,
                    sessionId: live.sessionId,
                    width: request.width,
                    height: request.height,
                    action: action,
                    keychainHost: keychainHost,
                    keychainPort: keychainPort
                )
            }
            return
        }
        if live.metadata["transport"] == "qemu-rfb", request.action.op == .scroll {
            guard try nativeGuest(session) == live else {
                throw JSONRPCError.offline("The guest changed before scrolling.")
            }
            _ = try windows.consoleFrame(live, width: request.width, height: request.height, wheel: request.action)
            return
        }
        try native.sendPreviewInput(live, width: request.width, height: request.height) { scale in
            let action = try request.nativeAction(platform: live.platform, scale: scale)
            guard try nativeGuest(session) == live else {
                throw JSONRPCError.offline("The guest changed while checking the preview.")
            }
            return action
        }
    }

    private func validateInputGuest(_ live: LiveSession, session: Session) throws {
        let invalid = JSONRPCError.offline("Preview input requires the original isolated guest and target.")
        let info = live.metadata
        guard let device = live.device,
              faber_native_guest_v1(live.sessionId == session.session, live.status == "running",
                  live.platform.rawValue == session.platform.rawValue && info["targetId"] == session.targetId,
                  !device.isEmpty, info["allowHostWindow"] == "1", info["mode"] == "local-window") else { throw invalid }
        if info["transport"] == RealMachineRFBClient.transportTag {
            _ = try RealMachineRFBClient.endpoint(from: live)
            return
        }
        switch live.platform {
        case .ios:
            guard faber_observe_device_bound_v1(live.host == "local", UUID(uuidString: device) != nil, info["simulator"] == device, true) else { throw invalid }
        case .android:
            guard faber_observe_device_bound_v1(live.host == "local", AndroidLiveAdapter.isEmulatorSerial(device),
                  info["serial"] == device, info["avdName"]?.isEmpty == false) else { throw invalid }
        case .harmony:
            guard faber_observe_device_bound_v1(live.host == "local", HarmonyOSLiveAdapter.isLocalEmulatorTarget(device),
                  info["target"] == device, info["emulatorName"]?.isEmpty == false) else { throw invalid }
        case .linux:
            // grim -s 1 captures the outer monitor including the nested shell.
            // Never stretch an app crop to fit that monitor or guess its origin.
            guard faber_observe_input_linux_v1(live.host == "local", info["instance"] == device, info["backend"] == "lima",
                  info["linuxLaunchError"] == nil) else { throw invalid }
            if info["linuxConsoleOnly"] == "1" {
                let display = try windows.managedLinuxDisplay(name: device)
                guard info["transport"] == "qemu-rfb",
                      let pid = info["vmPID"],
                      faber_observe_input_owner_v1(info["vmName"] == device, pid == String(display.pid))
                else { throw invalid }
            } else if LocalVMManager.isManagedLinuxDesktop(.linux, name: device) {
                guard let preview = try LinuxPreview(path: session.manifestPath, targetId: session.targetId, device: device),
                      let pid = info["linuxPID"].flatMap(Int.init),
                      faber_observe_input_managed_v1(info["linuxDesktop"] == preview.desktop.rawValue,
                        info["linuxProject"] == LinuxDesktopEvidence.key(for: preview.root), pid > 1) else { throw invalid }
            }
        case .macos:
            guard info["vmName"] == device else { throw invalid }
            let local = live.host == "local"
            let remote = info["mode"] == "remote-host"
            let runner = !local && remote ? try matchesRunner(live) : false
            guard faber_observe_input_mac_v1(local, info["mode"] == "vz-vm", remote, runner) else { throw invalid }
        case .windows:
            let managed = info["transport"] == "qemu-rfb" && info["vmPID"] != nil
            guard faber_observe_input_windows_v1(live.host != "local", managed || info["transport"] == "ssh-win-agent") else { throw invalid }
            if let pid = info["vmPID"] {
                let owner = try windows.windowsGuest(forwardedHost: live.host)
                guard faber_observe_input_owner_v1(info["vmName"] == owner.name, pid == String(owner.pid)) else { throw invalid }
            } else {
                // No input was sent. Preserve this preflight rejection through
                // preview.input instead of reporting an ambiguous dispatch.
                guard try matchesRunner(live) else {
                    throw JSONRPCError.invalid("Input not sent. Select a Faber-managed Windows VM or the configured remote Windows runner. An unmanaged loopback endpoint cannot receive input.")
                }
            }
        case .web: throw invalid
        }
    }

    private func matchesRunner(_ live: LiveSession) throws -> Bool {
        guard let host = remoteSSHHost(for: live.platform == .macos ? .macos : .windows) else { return false }
        let expected = try SSHConnectionSpec.parse(host)
        let actual = try SSHConnectionSpec.parse(live.host)
        let name = actual.host.split(separator: "@").last?.lowercased() ?? ""
        return faber_observe_input_remote_v1(expected == actual,
            !name.utf8.contains(0) && faber_observe_classify_v1(name, 4) == 1)
    }
}

extension PreviewInputRequest {
    func nativeAction(platform: LivePlatform, scale: Double) throws -> LiveInputAction {
        let invalid = JSONRPCError.invalid("Invalid direct input for this preview.")
        guard let id = FaberPlatform(rawValue: platform.rawValue) else { throw invalid }
        let point = action.xy ?? action.norm
        let end = action.endXY ?? action.delta
        let input = FaberMotion(op: action.op.wireTag, platform: ProjectTargetPolicy.platformID(id),
            selector: action.ref != nil || action.target != nil, has_text: action.text?.isEmpty == false,
            has_key: action.key != nil, duration: UInt64(action.durationMs ?? 0),
            width: Int64(width), height: Int64(height), scale: scale, x: point?.first ?? .nan,
            y: point?.last ?? .nan, ex: end?.first ?? .nan, ey: end?.last ?? .nan)
        let plan = faber_native_motion_v1(input)
        if plan.status == 2 {
            throw JSONRPCError.invalid("This desktop driver does not support mouse wheel input.")
        }
        guard plan.status == 1 else { throw invalid }
        switch plan.op {
        case 1: return .tap(x: plan.x, y: plan.y, target: nil)
        case 3:
            return .swipe(x1: plan.x, y1: plan.y, x2: plan.ex, y2: plan.ey,
                          durationMs: action.op == .swipe && action.durationMs == nil ? nil : Int(plan.duration))
        case 4:
            guard let text = action.text else { throw invalid }
            return .type(text: try RuntimeInputSanitizer.validateTextInput(text), target: nil)
        case 5:
            guard let key = action.key else { throw invalid }
            return .key(name: try RuntimeInputSanitizer.validateKeyName(key))
        default: throw invalid
        }
    }
}
