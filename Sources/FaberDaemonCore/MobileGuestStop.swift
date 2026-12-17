#if !FABER_APP_STORE
import FaberProtocol
import FaberRuntime
import Foundation

extension RuntimeSessions {
    /// The caller holds the mobile lifecycle lock. Keep the registration and
    /// reservation until the exact simulator or emulator has stopped.
    func stopMobile(_ session: Session, manager: LiveSessionManager, platform: LivePlatform) throws -> StopOutcome {
        let records = try manager.loadSessions()
        let matches = records.filter { $0.sessionId == session.session }
        guard matches.count == 1, let live = matches.first, live.platform == platform,
              session.platform.rawValue == platform.rawValue, live.host == "local",
              let device = live.device, device == session.device else {
            throw JSONRPCError.offline("Cannot establish the local mobile guest identity.")
        }
        switch platform {
        case .ios:
            guard UUID(uuidString: device) != nil, live.metadata["simulator"] == device else {
                throw JSONRPCError.offline("Stopping iOS requires the registered simulator UDID.")
            }
        case .android:
            guard live.metadata["serial"] == device, device.wholeMatch(of: /emulator-[1-9][0-9]{0,4}/) != nil,
                  UInt16(device.dropFirst("emulator-".count)) != nil else {
                throw JSONRPCError.offline("Stopping Android requires the registered emulator serial.")
            }
        case .harmony:
            guard HarmonyOSLiveAdapter.isLocalEmulatorTarget(device), live.metadata["target"] == device,
                  let name = live.metadata["emulatorName"],
                  (try? RuntimeInputSanitizer.validateDeviceIdentifier(name)) == name else {
                throw JSONRPCError.offline("Cannot identify the managed HarmonyOS emulator.")
            }
        default:
            throw JSONRPCError.offline("No verified mobile shutdown protocol for this runtime.")
        }

        let peers = records.filter { $0.platform == platform && $0.host == live.host && $0.sessionId != session.session }
        let shared = peers.contains { $0.device == device }
        if !shared {
            guard !peers.contains(where: { $0.device == nil || $0.device == "booted" ||
                $0.device?.caseInsensitiveCompare(device) == .orderedSame }) else {
                throw JSONRPCError.offline("Ambiguous mobile guest ownership. Refresh the session registry.")
            }
            if platform == .ios { try stopSimulator(device) }
            else if platform == .harmony { try stopHarmony(live, target: device) }
            else { try stopEmulator(device, live: live) }
        }
        try manager.forgetStoppedSession(platform: platform, sessionId: session.session)
        return shared ? .detached : .stopped
    }

    private func mobileCommand(_ tool: String, _ args: [String]) throws -> Data {
        let output = try windows.executor.execute(.init(executable: tool, arguments: args))
        guard output.exitCode == 0 else {
            throw JSONRPCError.offline("Mobile shutdown could not be verified. Check \(tool) and retry.")
        }
        return output.stdout
    }

    private func stopHarmony(_ live: LiveSession, target: String) throws {
        guard let name = live.metadata["emulatorName"] else { throw JSONRPCError.offline("Unknown emulator name.") }
        let hdc = live.metadata["hdc"] ?? "hdc"
        let emulator = live.metadata["emulator"] ?? "Emulator"
        func present() throws -> Bool {
            let raw = try String(decoding: mobileCommand(hdc, ["list", "targets"]), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let targets = HarmonyOSLiveAdapter.parseHDCTargets(raw)
            guard !targets.isEmpty || raw == "[Empty]" else { throw JSONRPCError.offline("Unverified HDC inventory.") }
            return targets.contains(target)
        }
        guard try present() else { throw JSONRPCError.offline("Registered HarmonyOS emulator is not online.") }
        _ = try mobileCommand(emulator, ["-stop", name])
        for _ in 0..<50 {
            if try !present() { return }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw JSONRPCError.offline("HDC still lists the registered HarmonyOS emulator.")
    }

    private func stopSimulator(_ udid: String) throws {
        struct Inventory: Decodable {
            struct Device: Decodable { let udid, state: String }
            let devices: [String: [Device]]
        }
        func state() throws -> String {
            let data = try mobileCommand("xcrun", ["simctl", "list", "devices", "-j"])
            guard let inventory = try? JSONDecoder().decode(Inventory.self, from: data) else {
                throw JSONRPCError.offline("Unreadable simulator inventory.")
            }
            let matches = inventory.devices.values.flatMap { $0 }.filter { $0.udid.caseInsensitiveCompare(udid) == .orderedSame }
            guard matches.count == 1 else { throw JSONRPCError.offline("No unique simulator with this UDID.") }
            return matches[0].state
        }
        switch try state() {
        case "Shutdown": return
        case "Booted": _ = try mobileCommand("xcrun", ["simctl", "shutdown", udid])
        default: throw JSONRPCError.offline("Simulator is transitioning. Retry shutdown.")
        }
        for _ in 0..<30 {
            if try state() == "Shutdown" { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw JSONRPCError.offline("simctl did not confirm Shutdown for this UDID.")
    }

    private func stopEmulator(_ serial: String, live: LiveSession) throws {
        let adb = live.metadata["adb"] ?? "adb"
        func state() throws -> String? {
            let data = try mobileCommand(adb, ["devices", "-l"])
            guard let text = String(data: data, encoding: .utf8) else { throw JSONRPCError.offline("Invalid ADB inventory.") }
            let lines = text.split(whereSeparator: \.isNewline)
            guard lines.first == "List of devices attached" else { throw JSONRPCError.offline("Missing ADB inventory.") }
            var found: String?
            for line in lines.dropFirst() {
                let fields = line.split(whereSeparator: \.isWhitespace)
                guard fields.count >= 2 else { throw JSONRPCError.offline("Malformed ADB inventory.") }
                guard fields[0] == serial else { continue }
                guard found == nil, !fields.contains(where: { $0.hasPrefix("usb:") }) else {
                    throw JSONRPCError.offline("ADB identity is ambiguous or bound to a physical device.")
                }
                found = String(fields[1])
            }
            return found
        }
        guard try state() == "device" else { throw JSONRPCError.offline("ADB cannot confirm this emulator is online.") }
        if let name = live.metadata["avdName"] {
            let reply = try mobileCommand(adb, ["-s", serial, "emu", "avd", "name"])
            let lines = String(decoding: reply, as: UTF8.self).split(whereSeparator: \.isNewline)
            guard lines.first == Substring(name) else {
                throw JSONRPCError.offline("The registered serial now belongs to a different AVD.")
            }
        }
        let data = try mobileCommand(adb, ["-s", serial, "emu", "kill"])
        guard String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
            .contains(where: { $0 == "OK" || $0.hasPrefix("OK: killing emulator") }) else {
            throw JSONRPCError.offline("The emulator did not acknowledge shutdown.")
        }
        // An offline transport is not a stopped emulator. Require a positive
        // console acknowledgement and removal from the full ADB inventory.
        // Saving a large foldable's Quick Boot snapshot can take several seconds.
        for _ in 0..<150 {
            if try state() == nil { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw JSONRPCError.offline("The emulator is still registered with ADB.")
    }
}
#endif
