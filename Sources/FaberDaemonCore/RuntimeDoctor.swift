#if !FABER_APP_STORE
import Darwin
import FaberProtocol
import FaberRuntime
import Foundation

public struct DoctorPlatformReport: Codable, Sendable {
    public let platform: FaberPlatform
    public let status: String
    public let fingerprint: String?
    public let checkedAt: String
    public let passed: [String]
    public let quarantined: [String]
    public let remediation: String?
    public let cacheHit: Bool
    public let steps: [String]

    init(_ proof: RuntimeCapability, steps: [String], cacheHit: Bool = false) {
        platform = proof.platform
        status = proof.status
        fingerprint = proof.fingerprint
        checkedAt = proof.checkedAt
        passed = proof.passed
        quarantined = proof.quarantined
        remediation = proof.remediation
        self.cacheHit = cacheHit
        self.steps = steps
    }
}

public struct DoctorReport: Codable, Sendable {
    public let schemaVersion: Int
    public let ok: Bool
    public let exitCode: Int32
    public let status: String
    public let checkedAt: String
    public let platforms: [DoctorPlatformReport]
    public let transport: String
    public let coverage: [String: Int]
    public let sourceDigests: [String: String]
    public let remediation: [String]
    public let findings: [String]
}

struct CanaryRequirements {
    let discover: Set<String>
    let canary: Set<String>
    var all: Set<String> { discover.union(canary) }

    init(_ platform: FaberPlatform) {
        switch platform {
        case .macos:
            discover = ["tart"]
            canary = ["clone", "boot", "screenCaptureKit", "axUIElement", "verifiedStop"]
        case .ios:
            discover = ["runtimeBuildMatch"]
            canary = ["boot", "wdaMJPEG", "xcTestTree", "verifiedStop"]
        case .windows:
            discover = ["qemuHVF"]
            canary = ["qmpQueryCommands", "agentHealth", "wgc", "uia", "verifiedProcessExit"]
        case .linux:
            discover = ["limaJSONInventory"]
            canary = ["grimPNG", "atSPI2", "notoSansCJKSC", "verifiedStop"]
        case .android:
            discover = ["avdMatch"]
            canary = ["emulatorSerial", "bootCompleted", "scrcpy", "uiAutomation", "posture", "verifiedStop"]
        case .harmony:
            discover = ["devEco61", "emulatorList", "emulatorStart"]
            canary = ["hdcEmulator", "uiTestScreenCap", "dumpLayout", "verifiedStop"]
        case .web:
            discover = ["browserRevision"]
            canary = ["isolatedContext", "cdpScreencast", "dom", "ax", "axeCore", "verifiedStop"]
        }
    }
}

struct CanaryEvidence {
    var passed: Set<String> = []
    var failed: Set<String> = []
}

/// Keep the guest lifetime separate from the capability verdict. A failed
/// probe can have a verified stop, and a passing capture can orphan a VM.
struct CanaryRun {
    let instance = UUID().uuidString
    var mayBeRunning = false
}

/// Providers must use disposable guests only and verify teardown even on a failed probe.
protocol RuntimeCanary: Sendable {
    func inputs(for platform: FaberPlatform) throws -> RuntimeInputs
    func discover(_ inputs: RuntimeInputs) throws -> CanaryEvidence
    func canary(_ inputs: RuntimeInputs, run: inout CanaryRun) throws -> CanaryEvidence
}

enum DoctorFailure: Error {
    case unavailable(String)
    case incompatible(String)
}

/// The CLI and daemon share both the durable cache and a per-platform process
/// lock. Do not hold a SQLite transaction while booting a disposable guest.
public struct RuntimeDoctor: Sendable {
    private let paths: DaemonPaths
    private let ledger: SQLiteLedger
    private let wall: LiveWallStateStore
    private let governor: ResourceGovernor
    private let probe: any RuntimeCanary

    public init(paths: DaemonPaths = .standard, ledger: SQLiteLedger? = nil,
                governor: ResourceGovernor = .shared, mobileCandidate: MobileTargetInstallation? = nil) throws {
        try self.init(paths: paths, ledger: ledger, governor: governor,
                      probe: LocalRuntimeCanary(paths: paths, mobileCandidate: mobileCandidate))
    }

    init(paths: DaemonPaths, ledger: SQLiteLedger? = nil, governor: ResourceGovernor = .shared,
         probe: any RuntimeCanary) throws {
        self.paths = paths
        self.ledger = try ledger ?? SQLiteLedger(url: paths.databaseURL)
        self.wall = LiveWallStateStore(fileURL: paths == .standard ? nil :
            paths.rootURL.appendingPathComponent("live-wall-state.json"))
        self.governor = governor
        self.probe = probe
    }

    public func run(platform: FaberPlatform? = nil, deep: Bool = false, fix: Bool = false) throws -> DoctorReport {
        if fix {
            try FileManager.default.createDirectory(at: paths.artifactsURL, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        let reports = try (platform.map { [$0] } ?? FaberPlatform.allCases).map { target in
            let root = [.ios, .android, .harmony].contains(target) ? paths.mobileVMRoot : paths.rootURL.appending(path: "vms")
            let pair = VerifiedRuntimePair(root: root.appending(path: target.rawValue))
            return try pair.withLock { try check(target, pair: pair, deep: deep || fix) }
        }
        let verified = reports.filter { $0.status == "VERIFIED" }.count
        let ok = verified == reports.count
        let incompatible = reports.contains { $0.status == "INCOMPATIBLE" }
        return DoctorReport(schemaVersion: 1, ok: ok, exitCode: ok ? 0 : incompatible ? 5 : 3,
            status: ok ? "VERIFIED" : incompatible ? "INCOMPATIBLE" : "UNKNOWN",
            checkedAt: Self.timestamp(), platforms: reports, transport: "local",
            coverage: ["verified": verified, "requested": reports.count],
            sourceDigests: Dictionary(uniqueKeysWithValues: reports.compactMap { report in
                report.fingerprint.map { (report.platform.rawValue, $0) }
            }), remediation: reports.compactMap(\.remediation),
            findings: reports.flatMap { report in report.quarantined.map { "\(report.platform.rawValue).\($0)" } })
    }

    private static func timestamp() -> String { ISO8601DateFormatter().string(from: Date()) }

    private func invalidate(_ platform: FaberPlatform) throws {
        try ledger.invalidateRuntimeCapability(platform)
        try wall.update { $0.runtimeCapabilities?[platform.rawValue] = nil }
    }

    private func check(_ platform: FaberPlatform, pair: VerifiedRuntimePair, deep: Bool) throws -> DoctorPlatformReport {
        let required = CanaryRequirements(platform)
        var steps = ["fingerprint"]
        var fingerprint: String?
        var passed = Set<String>()
        var status = "UNKNOWN"
        var remediation: String?
        var run = CanaryRun()
        let retry = "Run faber doctor --platform \(platform.rawValue) --deep after repairing the runtime."
        do {
            let inputs = try probe.inputs(for: platform)
            guard inputs.platform == platform else { throw DoctorFailure.incompatible("Wrong runtime. \(retry)") }
            let identity = try inputs.identity()
            fingerprint = try identity.fingerprint
            if let old = try ledger.runtimeCapability(platform),
               old.platform == platform, old.fingerprint == fingerprint, old.status == "VERIFIED",
               old.quarantined.isEmpty, Set(old.passed) == required.all,
               wall.load().runtimeCapabilities?[platform.rawValue] == old,
               try pair.matches(identity) {
                if !deep {
                    return DoctorPlatformReport(old, steps: steps + ["cache"], cacheHit: true)
                }
                // A mobile preview validates the receipt and retained pair on each frame.
                // Don't revoke a matching proof under an active guest to run a disposable
                // canary. Return a non-success to the caller requesting fresh evidence.
                if [.ios, .android, .harmony].contains(platform),
                   try !ledger.sessions(platform: platform).isEmpty {
                    let deferred = RuntimeCapability(platform: platform, fingerprint: fingerprint,
                        checkedAt: Self.timestamp(), status: "UNKNOWN", passed: [],
                        quarantined: required.all.sorted(),
                        remediation: "Stop the active \(platform.rawValue) session before running doctor --deep.")
                    return DoctorPlatformReport(deferred, steps: steps + ["active-session"])
                }
            }
            // Invalidate both views before discovery, including forced rechecks.
            try invalidate(platform)
            try pair.retainPrevious(unless: identity)
            func accept(_ evidence: CanaryEvidence, requiring operations: Set<String>) throws {
                passed.formUnion(operations.intersection(evidence.passed).subtracting(evidence.failed))
                if !operations.isDisjoint(with: evidence.failed) {
                    throw DoctorFailure.incompatible("Incompatible \(platform.rawValue) operations. \(retry)")
                }
                guard operations.isSubset(of: passed) else {
                    throw DoctorFailure.unavailable("Incomplete \(platform.rawValue) evidence. \(retry)")
                }
            }
            steps.append("discover")
            try accept(probe.discover(inputs), requiring: required.discover)
            steps.append("canary")
            try governor.admit(.init(platform: platform), id: run.instance, at: pair.root)
            defer { if !run.mayBeRunning { governor.release(run.instance) } }
            let evidence = try probe.canary(inputs, run: &run)
            try accept(evidence, requiring: required.canary)
            guard !run.mayBeRunning else { throw DoctorFailure.unavailable("Unverified canary stop.") }
            // Verify cloned bytes before publishing the pair. A publication
            // failure after verified teardown still refunds the reservation.
            try governor.checkDiskHeadroom(at: pair.root)
            try pair.publish(inputs, identity: identity)
            status = "VERIFIED"
        } catch {
            try invalidate(platform)
            // A failed replacement must leave the last known-good bytes usable.
            try pair.retainPrevious(unless: nil)
            switch error {
            case DoctorFailure.incompatible(let message):
                status = "INCOMPATIBLE"
                remediation = message
            case let refusal as ResourceGovernor.Refusal:
                remediation = refusal.localizedDescription
            case DoctorFailure.unavailable(let message):
                remediation = message
            default:
                remediation = "Could not verify \(platform.rawValue) resources or runtime files. \(retry)"
            }
            if run.mayBeRunning {
                status = "UNKNOWN"
                remediation = "Could not verify teardown of \(platform.rawValue) canary \(run.instance). " +
                    "RAM and disk remain reserved. Inspect this instance and confirm shutdown before retrying."
            }
        }
        let record = RuntimeCapability(platform: platform, fingerprint: fingerprint, checkedAt: Self.timestamp(),
            status: status, passed: passed.sorted(), quarantined: required.all.subtracting(passed).sorted(),
            remediation: remediation)
        steps.append("cache")
        try ledger.saveRuntimeCapability(record)
        do {
            try wall.update { state in
                if state.runtimeCapabilities == nil { state.runtimeCapabilities = [:] }
                state.runtimeCapabilities?[platform.rawValue] = record
            }
        } catch {
            try ledger.invalidateRuntimeCapability(platform)
            throw error
        }
        return DoctorPlatformReport(record, steps: steps)
    }
}
#endif
