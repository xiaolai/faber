#if !FABER_APP_STORE
import FaberProtocol
import FaberRuntime
import Foundation

/// Check the proof needed for the requested operation, not the overall
/// health of the runtime. Recovery and stop deliberately have no gate.
enum CapabilityOperation: String, Sendable {
    case start, capture, inspect, act, checkpoint, posture, audit

    func requirements(for platform: FaberPlatform) -> Set<String> {
        switch self {
        case .start:
            let startup: Set<String> = switch platform {
            case .macos: ["clone", "boot"]
            case .ios: ["boot"]
            case .windows: ["agentHealth"]
            case .linux: []
            case .android: ["emulatorSerial", "bootCompleted"]
            case .harmony: ["hdcEmulator"]
            case .web: ["isolatedContext"]
            }
            return CanaryRequirements(platform).discover.union(startup)
                .union([platform == .windows ? "verifiedProcessExit" : "verifiedStop"])
        case .capture:
            switch platform {
            case .macos: return ["screenCaptureKit"]
            case .ios: return ["wdaMJPEG"]
            case .windows: return ["agentHealth", "wgc"]
            case .linux: return ["grimPNG"]
            case .android: return ["emulatorSerial", "scrcpy"]
            case .harmony: return ["hdcEmulator", "uiTestScreenCap"]
            case .web: return ["isolatedContext", "cdpScreencast"]
            }
        case .inspect:
            return Self.capture.requirements(for: platform).union(Self.act.requirements(for: platform))
        case .act:
            switch platform {
            case .macos: return ["axUIElement"]
            case .ios: return ["xcTestTree"]
            case .windows: return ["agentHealth", "uia"]
            case .linux: return ["atSPI2"]
            case .android: return ["emulatorSerial", "uiAutomation"]
            case .harmony: return ["hdcEmulator", "dumpLayout"]
            case .web: return ["isolatedContext", "dom", "ax"]
            }
        case .checkpoint:
            switch platform {
            case .macos, .linux: return Self.start.requirements(for: platform)
            case .windows: return ["qemuHVF", "qmpQueryCommands", "verifiedProcessExit"]
            default: return [] // The checkpoint driver rejects unsupported platforms.
            }
        case .posture:
            return platform == .android ? ["emulatorSerial", "posture"] : []
        case .audit:
            switch platform {
            case .web: return ["axeCore"]
            case .linux: return ["notoSansCJKSC"]
            default: return []
            }
        }
    }
}

extension LinuxPreview {
    /// Never infer ownership from the generic Linux guest or from a failed lookup.
    func inventoryState(executor: any RuntimeCommandExecutor = ProcessCommandExecutor()) throws -> String {
        struct Guest: Decodable { let name, status: String }
        let name = desktop.defaultDevice
        let command = RuntimeCommandSpec(executable: "limactl", arguments: ["list", "--json", name])
        guard let output = try? executor.execute(command), output.exitCode == 0,
              let guest = try? JSONDecoder().decode(Guest.self, from: output.stdout),
              guest.name == name, ["running", "stopped"].contains(guest.status.lowercased()) else {
            let cli = FaberRuntimeProfile.current.cliName
            throw JSONRPCError.offline("Cannot verify \(name). Check \(cli) vm list or run \(cli) vm setup linux --name \(name).")
        }
        return guest.status.lowercased()
    }

    /// Only invoke the same guest drivers used by the requested operation.
    func probe(_ operation: CapabilityOperation, live: LiveSession, executor: any RuntimeCommandExecutor) throws {
        guard live.platform == .linux, live.device == desktop.defaultDevice, live.host == "local" else {
            throw JSONRPCError.offline("The Linux preview guest changed.")
        }
        let driver = DesktopObservationDriver(executor: executor)
        let checks = operation.requirements(for: .linux)
        if checks.contains("grimPNG"), (try? driver.frame(live)) == nil {
            throw JSONRPCError.offline("Cannot capture \(desktop.defaultDevice). Check grim and the guest compositor.")
        }
        if checks.contains("atSPI2"), (try? driver.tree(live).isEmpty) != false {
            throw JSONRPCError.offline("No AT-SPI2 tree is available in \(desktop.defaultDevice).")
        }
        if checks.contains("notoSansCJKSC") {
            let fontCmd = RuntimeCommandSpec(
                executable: "limactl",
                arguments: ["shell", "--workdir=/tmp", desktop.defaultDevice, "--", "fc-list", ":", "family"]
            )
            guard let output = try? executor.execute(fontCmd), output.exitCode == 0,
                  output.stdoutString.split(whereSeparator: { $0.isNewline || $0 == "," }).contains(where: {
                      $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("Noto Sans CJK SC") == .orderedSame
                  }) else {
                throw JSONRPCError.offline("Noto Sans CJK SC is not installed in \(desktop.defaultDevice).")
            }
        }
    }
}

extension DaemonRouter {
    func requireStartCapability(_ request: SessionStart) throws {
        // A dedicated desktop boots only after normal scheduler admission. Its launcher
        // checks the guest marker, mount isolation and client identity before registration.
        if request.platform == .linux, let sessions = runtime as? RuntimeSessions,
           LocalVMManager.isManagedLinuxDesktop(.linux, name: request.device),
           let preview = try LinuxPreview(path: request.manifestPath, targetId: request.targetId,
                                          device: request.device, bundle: request.bundleId) {
            _ = try preview.inventoryState(executor: sessions.windows.executor)
            return
        }
        if [.macos, .windows].contains(request.platform),
           let sessions = runtime as? RuntimeSessions,
           sessions.remoteSSHHost(for: request.platform) != nil {
            return
        }
        try requireCapability(.start, for: request.platform)
    }

    func requireCapability(_ operation: CapabilityOperation, for session: Session, thenInspect: Bool = false) throws {
        if session.platform == .linux, [.capture, .act, .inspect, .audit].contains(operation),
           let sessions = runtime as? RuntimeSessions,
           LocalVMManager.isManagedLinuxDesktop(.linux, name: session.device),
           let preview = try LinuxPreview(path: session.manifestPath, targetId: session.targetId, device: session.device) {
            let live = try sessions.nativeGuest(session)
            _ = try preview.evidence(live)
            try preview.probe(thenInspect ? .inspect : operation, live: live, executor: sessions.windows.executor)
            return
        }
        if [.macos, .windows].contains(session.platform),
           [.capture, .inspect, .act].contains(operation),
           let sessions = runtime as? RuntimeSessions,
           let live = try? sessions.nativeGuest(session),
           live.host != "local",
           (session.platform == .macos || live.metadata["vmPID"] == nil) {
            return
        }
        try requireCapability(operation, for: session.platform)
        if thenInspect { try requireCapability(.inspect, for: session.platform) }
    }

    func requireCapability(_ operation: CapabilityOperation, for platform: FaberPlatform) throws {
        let required = operation.requirements(for: platform)
        guard !required.isEmpty else { return }

        // Existing installations without a doctor history keep the legacy
        // sampled-preview path. A pending or damaged record is not legacy.
        let recorded = try ledger.runtimeCapability(platform, includePending: true)
        let matches = mobileIdentity.matches(paths: paths, platform: platform, fingerprint: recorded?.fingerprint)
        if matches && recorded == nil { return }
        let proof = recorded ?? RuntimeCapability(platform: platform, fingerprint: nil, checkedAt: "",
            status: "UNKNOWN", passed: [], quarantined: [], remediation: nil)
        let valid = matches && proof.platform == platform && proof.fingerprint?.wholeMatch(of: /[0-9a-f]{64}/) != nil &&
            ["VERIFIED", "UNKNOWN", "INCOMPATIBLE"].contains(proof.status)
        let quarantined = required.intersection(proof.quarantined)
        let missing = valid ? required.subtracting(proof.passed).union(quarantined) : required
        guard !missing.isEmpty else { return }

        let incompatible = valid && proof.status == "INCOMPATIBLE" && !quarantined.isEmpty
        let recovery = "Run faber doctor --platform \(platform.rawValue) --deep after repairing the runtime."
        let remediation = valid ? proof.remediation.flatMap { $0.isEmpty ? nil : $0 } ?? recovery : recovery
        let names = missing.sorted()
        throw JSONRPCError(code: incompatible ? -32005 : -32003,
            message: "\(platform.rawValue) \(operation.rawValue) requires \(names.joined(separator: ", ")). \(remediation)",
            data: .object([
                "exitCode": .integer(incompatible ? 5 : 3),
                "status": .string(incompatible ? "INCOMPATIBLE" : "UNKNOWN"),
                "platform": .string(platform.rawValue), "operation": .string(operation.rawValue),
                "quarantined": .array(names.map(JSONValue.string)), "remediation": .string(remediation)
            ]))
    }
}
#endif
