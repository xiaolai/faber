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

extension DaemonRouter {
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
