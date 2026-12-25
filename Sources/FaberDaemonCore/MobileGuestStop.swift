import Darwin
import FaberProtocol
import FaberRuntime
import FaberRust
import Foundation

extension RuntimeSessions {
    /// The caller holds the mobile lifecycle lock. Keep the registration and
    /// reservation until the exact simulator or emulator has stopped.
    func stopMobile(_ session: Session, manager: LiveSessionManager, platform: LivePlatform) throws -> StopOutcome {
        let records = try manager.loadSessions()
        let matches = records.filter { $0.sessionId == session.session }
        guard let live = matches.first,
              faber_mobile_owner_v1(matches.count, live.platform == platform,
                  session.platform.rawValue == platform.rawValue, live.host == "local",
                  live.device != nil, live.device == session.device),
              let device = live.device else {
            throw JSONRPCError.offline("Cannot establish the local mobile guest identity.")
        }
        if MobileObservationDriver.isPhysicalSession(live) {
            // Never send shutdown/kill commands to a physical phone; detach registration only.
            try manager.forgetStoppedSession(platform: platform, sessionId: session.session)
            return .physicalDetached
        }
        let identity: (valid: Bool, key: String)
        switch platform {
        case .ios: identity = (UUID(uuidString: device) != nil, "simulator")
        case .android:
            let bytes = Array(device.utf8)
            identity = (faber_android_serial_v1(bytes, bytes.count), "serial")
        case .harmony: identity = (HarmonyOSLiveAdapter.isLocalEmulatorTarget(device), "target")
        default: throw JSONRPCError.offline("No verified mobile shutdown protocol for this runtime.")
        }
        let peers = records.filter { $0.platform == platform && $0.host == live.host && $0.sessionId != session.session }
        let nameValid = live.metadata["emulatorName"].map { (try? RuntimeInputSanitizer.validateDeviceIdentifier($0)) == $0 }
        let decision = faber_mobile_stop_v1(ProjectTargetPolicy.platformID(session.platform),
            identity.valid, live.metadata[identity.key] == device, nameValid == true,
            peers.contains { $0.device == device },
            peers.contains { $0.device == nil || $0.device == "booted" || $0.device?.caseInsensitiveCompare(device) == .orderedSame })
        switch decision {
        case 1: break
        case 2: try stopSimulator(device)
        case 3: try stopEmulator(device, live: live)
        case 6: try stopHarmony(live, target: device)
        default: throw JSONRPCError.offline("Cannot verify the registered mobile device or unique ownership. Refresh the session registry.")
        }
        try manager.forgetStoppedSession(platform: platform, sessionId: session.session)
        return decision == 1 ? .detached : .stopped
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

    /// Android's local console port is the decimal suffix of emulator-N.
    /// Only observe this PID. Never send a termination signal to the host process.
    private func emulatorOwner(_ serial: String) throws -> pid_t {
        guard let port = UInt16(serial.dropFirst("emulator-".count)), port > 0 else {
            throw JSONRPCError.offline("Invalid emulator console port.")
        }
        let data = try mobileCommand("/usr/sbin/lsof", ["-nP", "+c", "0", "-Fpc", "-iTCP:\(port)", "-sTCP:LISTEN"])
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
        let owners = lines.filter { $0.first == "p" }
        let commands = lines.filter { $0.first == "c" }
        guard owners.count == 1, let owner = pid_t(owners[0].dropFirst()), owner > 1,
              commands.count == 1, commands[0].hasPrefix("cqemu-system-") else {
            throw JSONRPCError.offline("Cannot establish a unique Android emulator console process.")
        }
        return owner
    }

    static func emulatorExited(_ pid: pid_t) -> Bool {
        pid > 1 && Darwin.kill(pid, 0) == -1 && errno == ESRCH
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
        let owner = try emulatorOwner(serial)
        let data = try mobileCommand(adb, ["-s", serial, "emu", "kill"])
        guard String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
            .contains(where: { $0 == "OK" || $0.hasPrefix("OK: killing emulator") }) else {
            throw JSONRPCError.offline("The emulator did not acknowledge shutdown.")
        }
        // An offline transport is not a stopped emulator. Require a positive
        // console acknowledgement and removal from the full ADB inventory.
        // ADB can drop the transport before QEMU saves its Quick Boot snapshot.
        // Do not allow the next start to race the old console or its disk lock.
        for _ in 0..<150 {
            if Self.emulatorExited(owner), try state() == nil { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw JSONRPCError.offline("The emulator process or ADB transport has not finished shutting down.")
    }
}
