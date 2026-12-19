#if !FABER_APP_STORE
import FaberProtocol
import FaberRuntime
import Foundation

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
        guard live.sessionId == session.session, live.status == "running",
              live.platform.rawValue == session.platform.rawValue, info["targetId"] == session.targetId,
              let device = live.device, !device.isEmpty, info["allowHostWindow"] != "1",
              info["mode"] != "local-window" else { throw invalid }
        switch live.platform {
        case .ios:
            guard live.host == "local", UUID(uuidString: device) != nil, info["simulator"] == device else { throw invalid }
        case .android:
            guard live.host == "local", AndroidLiveAdapter.isEmulatorSerial(device),
                  info["serial"] == device, info["avdName"]?.isEmpty == false else { throw invalid }
        case .harmony:
            guard live.host == "local", HarmonyOSLiveAdapter.isLocalEmulatorTarget(device),
                  info["target"] == device, info["emulatorName"]?.isEmpty == false else { throw invalid }
        case .linux:
            // grim -s 1 captures the outer monitor including the nested shell.
            // Never stretch an app crop to fit that monitor or guess its origin.
            guard live.host == "local", info["instance"] == device, info["backend"] == "lima",
                  info["linuxLaunchError"] == nil else { throw invalid }
            if LocalVMManager.isManagedLinuxDesktop(.linux, name: device) {
                guard let preview = try LinuxPreview(path: session.manifestPath, targetId: session.targetId, device: device),
                      info["linuxDesktop"] == preview.desktop.rawValue,
                      info["linuxProject"] == LinuxDesktopEvidence.key(for: preview.root),
                      let pid = info["linuxPID"].flatMap(Int.init), pid > 1 else { throw invalid }
            }
        case .macos:
            guard info["vmName"] == device else { throw invalid }
            if live.host == "local" {
                guard info["mode"] == "vz-vm" else { throw invalid }
            } else {
                guard info["mode"] == "remote-host", try matchesRunner(live) else { throw invalid }
            }
        case .windows:
            guard live.host != "local", info["transport"] == "ssh-win-agent" else { throw invalid }
            if let pid = info["vmPID"] {
                let owner = try windows.windowsGuest(forwardedHost: live.host)
                guard info["vmName"] == owner.name, pid == String(owner.pid) else { throw invalid }
            } else {
                guard try matchesRunner(live) else { throw invalid }
            }
        case .web: throw invalid
        }
    }

    private func matchesRunner(_ live: LiveSession) throws -> Bool {
        guard let host = remoteSSHHost(for: live.platform == .macos ? .macos : .windows) else { return false }
        let expected = try SSHConnectionSpec.parse(host)
        let actual = try SSHConnectionSpec.parse(live.host)
        let name = actual.host.split(separator: "@").last?.lowercased() ?? ""
        return expected == actual && !name.hasPrefix("127.") &&
            !["", "local", "localhost", "::1", "[::1]", "0.0.0.0"].contains(name)
    }
}

extension PreviewInputRequest {
    func nativeAction(platform: LivePlatform, scale: Double) throws -> LiveInputAction {
        let invalid = JSONRPCError.invalid("Invalid direct input for this preview.")
        guard action.ref == nil, action.target == nil, width > 0, height > 0,
              scale.isFinite, scale > 0, platform != .web else { throw invalid }
        let w = Double(width), h = Double(height)
        func point(_ xy: [Double]) throws -> (Double, Double) {
            guard (0..<w).contains(xy[0]), (0..<h).contains(xy[1]) else { throw invalid }
            return (min(xy[0], w - 1) / scale, min(xy[1], h - 1) / scale)
        }
        func normalized() throws -> (Double, Double) {
            guard let norm = action.norm else { throw invalid }
            return (min(norm[0] * w, w - 1), min(norm[1] * h, h - 1))
        }
        switch action.op {
        case .tap:
            let (x, y) = try normalized()
            return .tap(x: x / scale, y: y / scale, target: nil)
        case .swipe:
            guard let xy = action.xy, let end = action.endXY, (action.durationMs ?? 200) <= 30_000 else { throw invalid }
            let (x, y) = try point(xy), (ex, ey) = try point(end)
            return .swipe(x1: x, y1: y, x2: ex, y2: ey, durationMs: action.durationMs.map { Int($0) })
        case .scroll:
            guard [.ios, .android, .harmony].contains(platform) else {
                throw JSONRPCError.invalid("This desktop driver does not support mouse wheel input.")
            }
            guard let delta = action.delta else { throw invalid }
            let (x, y) = try normalized()
            let ex = min(w - 1, max(0, x - delta[0])), ey = min(h - 1, max(0, y - delta[1]))
            guard x != ex || y != ey else { throw invalid }
            return .swipe(x1: x / scale, y1: y / scale, x2: ex / scale, y2: ey / scale, durationMs: 250)
        case .type:
            guard platform != .harmony, action.norm == nil, action.xy == nil,
                  let text = action.text, !text.isEmpty else { throw invalid }
            return .type(text: try RuntimeInputSanitizer.validateTextInput(text), target: nil)
        case .key:
            guard let key = action.key else { throw invalid }
            return .key(name: try RuntimeInputSanitizer.validateKeyName(key))
        case .wait, .back: throw invalid
        }
    }
}
#endif
