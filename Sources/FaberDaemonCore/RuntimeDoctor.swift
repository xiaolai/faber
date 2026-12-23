import Darwin
import FaberProtocol
import FaberRuntime
import FaberRust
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
    public let scope: String
    public let workbenchVerified: Bool
    public let checkedAt: String
    public let platforms: [DoctorPlatformReport]
    public let transport: String
    public let coverage: [String: Int]
    public let sourceDigests: [String: String]
    public let remediation: [String]
    public let findings: [String]

    public init(
        schemaVersion: Int,
        ok: Bool,
        exitCode: Int32,
        status: String,
        scope: String = "runtimeCapabilities",
        workbenchVerified: Bool = false,
        checkedAt: String,
        platforms: [DoctorPlatformReport],
        transport: String,
        coverage: [String: Int],
        sourceDigests: [String: String],
        remediation: [String],
        findings: [String]
    ) {
        self.schemaVersion = schemaVersion
        self.ok = ok
        self.exitCode = exitCode
        self.status = status
        self.scope = scope
        self.workbenchVerified = workbenchVerified
        self.checkedAt = checkedAt
        self.platforms = platforms
        self.transport = transport
        self.coverage = coverage
        self.sourceDigests = sourceDigests
        self.remediation = remediation
        self.findings = findings
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        ok = try c.decode(Bool.self, forKey: .ok)
        exitCode = try c.decode(Int32.self, forKey: .exitCode)
        status = try c.decode(String.self, forKey: .status)
        scope = try c.decodeIfPresent(String.self, forKey: .scope) ?? "runtimeCapabilities"
        workbenchVerified = try c.decodeIfPresent(Bool.self, forKey: .workbenchVerified) ?? false
        checkedAt = try c.decode(String.self, forKey: .checkedAt)
        platforms = try c.decode([DoctorPlatformReport].self, forKey: .platforms)
        transport = try c.decode(String.self, forKey: .transport)
        coverage = try c.decode([String: Int].self, forKey: .coverage)
        sourceDigests = try c.decode([String: String].self, forKey: .sourceDigests)
        remediation = try c.decode([String].self, forKey: .remediation)
        findings = try c.decode([String].self, forKey: .findings)
    }
}

struct CanaryRequirements {
    let discover: Set<String>
    let canary: Set<String>
    var all: Set<String> { discover.union(canary) }

    init(_ platform: FaberPlatform) {
        discover = CapabilityOperation.probes(platform, 7)
        canary = CapabilityOperation.probes(platform, 8)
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
    private let ownsWriterLease: Bool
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
        self.ownsWriterLease = (ledger == nil)
        self.ledger = try ledger ?? SQLiteLedger(url: paths.databaseURL)
        self.wall = LiveWallStateStore(fileURL: paths == .standard ? nil :
            paths.rootURL.appendingPathComponent("live-wall-state.json"))
        self.governor = governor
        self.probe = probe
    }

    public func run(platform: FaberPlatform? = nil, deep: Bool = false, fix: Bool = false) throws -> DoctorReport {
        let writerLease = ownsWriterLease ? try DaemonWriterLease(databaseURL: paths.databaseURL) : nil
        defer { writerLease?.release() }
        if fix {
            try FileManager.default.createDirectory(at: paths.artifactsURL, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        let targets = platform.map { [$0] } ?? FaberPlatform.allCases
        let reports: [DoctorPlatformReport]
        if targets.count <= 1 {
            reports = try targets.map { target in
                let root = Self.mobile(target) ? paths.mobileVMRoot : paths.rootURL.appending(path: "vms")
                let pair = VerifiedRuntimePair(root: root.appending(path: target.rawValue))
                return try pair.withLock { try check(target, pair: pair, deep: deep || fix) }
            }
        } else {
            // Parallelize independent platform checks (each platform owns its own file lock;
            // SQLiteLedger and LiveWallStateStore serialize mutations safely).
            final class ResultSlots: @unchecked Sendable {
                let lock = NSLock()
                var results: [Result<DoctorPlatformReport, Error>?]
                init(count: Int) { results = Array(repeating: nil, count: count) }
            }
            let slots = ResultSlots(count: targets.count)
            // Serialize heavy disposable-VM canary execution so concurrent checks never exhaust RAM ceiling;
            // fingerprinting, cache hits, and read-only discovery run fully in parallel.
            let canaryLock = NSLock()
            DispatchQueue.concurrentPerform(iterations: targets.count) { index in
                let target = targets[index]
                let outcome: Result<DoctorPlatformReport, Error> = Result {
                    let root = Self.mobile(target) ? paths.mobileVMRoot : paths.rootURL.appending(path: "vms")
                    let pair = VerifiedRuntimePair(root: root.appending(path: target.rawValue))
                    return try pair.withLock { try check(target, pair: pair, deep: deep || fix, canaryLock: canaryLock) }
                }
                slots.lock.withLock { slots.results[index] = outcome }
            }
            var ordered: [DoctorPlatformReport] = []
            ordered.reserveCapacity(targets.count)
            for item in slots.results {
                guard let item else { continue }
                ordered.append(try item.get())
            }
            reports = ordered
        }
        let verified = reports.filter { $0.status == "VERIFIED" }.count
        let incompatible = reports.contains { $0.status == "INCOMPATIBLE" }
        let code = faber_doctor_result_v1(!reports.isEmpty, verified == reports.count, incompatible, false)
        return DoctorReport(schemaVersion: 1, ok: code == 0, exitCode: .init(code),
            status: code == 0 ? "VERIFIED" : code == 5 ? "INCOMPATIBLE" : "UNKNOWN",
            checkedAt: Self.timestamp(), platforms: reports, transport: "local",
            coverage: ["verified": verified, "requested": reports.count],
            sourceDigests: Dictionary(uniqueKeysWithValues: reports.compactMap { report in
                report.fingerprint.map { (report.platform.rawValue, $0) }
            }), remediation: reports.compactMap(\.remediation),
            findings: reports.flatMap { report in report.quarantined.map { "\(report.platform.rawValue).\($0)" } })
    }

    private static func mobile(_ platform: FaberPlatform) -> Bool {
        faber_mobile_stamp_v1(ProjectTargetPolicy.platformID(platform), false, false, false) != 0
    }

    private static func timestamp() -> String { ISO8601DateFormatter().string(from: Date()) }

    private func invalidate(_ platform: FaberPlatform) throws {
        try ledger.invalidateRuntimeCapability(platform)
        try wall.update { $0.runtimeCapabilities?[platform.rawValue] = nil }
    }

    private func check(_ platform: FaberPlatform, pair: VerifiedRuntimePair, deep: Bool, canaryLock: NSLock? = nil) throws -> DoctorPlatformReport {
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
            if let old = try ledger.runtimeCapability(platform) {
                let candidate = try faber_doctor_cache_v1(old.platform == platform, old.fingerprint == fingerprint,
                    old.status == "VERIFIED", old.quarantined.isEmpty, Set(old.passed) == required.all,
                    wall.readIfPresent()?.runtimeCapabilities?[platform.rawValue] == old)
                let mobile = Self.mobile(platform)
                let retained = try candidate && pair.matches(identity)
                let active = try retained && deep && mobile && !ledger.sessions(platform: platform).isEmpty
                let mode = faber_doctor_mode_v1(candidate, retained, deep, mobile, active)
                if mode == 1 {
                    return DoctorPlatformReport(old, steps: steps + ["cache"], cacheHit: true)
                }
                // A mobile preview validates the receipt and retained pair on each frame.
                // Don't revoke a matching proof under an active guest to run a disposable
                // canary. Return a non-success to the caller requesting fresh evidence.
                if mode == 2 {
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
                var failed = false
                var complete = true
                for key in operations {
                    switch faber_doctor_probe_v1(true, evidence.passed.contains(key), evidence.failed.contains(key)) {
                    case 1: passed.insert(key)
                    case 3: failed = true
                    default: complete = false
                    }
                }
                let verdict = faber_doctor_result_v1(true, complete, failed, false)
                if verdict == 5 {
                    throw DoctorFailure.incompatible("Incompatible \(platform.rawValue) operations. \(retry)")
                }
                guard verdict == 0 else {
                    throw DoctorFailure.unavailable("Incomplete \(platform.rawValue) evidence. \(retry)")
                }
            }
            steps.append("discover")
            try accept(probe.discover(inputs), requiring: required.discover)
            steps.append("canary")
            let evidence: CanaryEvidence
            if let canaryLock {
                canaryLock.lock()
                defer { canaryLock.unlock() }
                try governor.admit(.init(platform: platform), id: run.instance, at: pair.root)
                defer { if !run.mayBeRunning { governor.release(run.instance) } }
                evidence = try probe.canary(inputs, run: &run)
            } else {
                try governor.admit(.init(platform: platform), id: run.instance, at: pair.root)
                defer { if !run.mayBeRunning { governor.release(run.instance) } }
                evidence = try probe.canary(inputs, run: &run)
            }
            try accept(evidence, requiring: required.canary)
            guard faber_doctor_result_v1(true, required.all == passed, false, run.mayBeRunning) == 0 else {
                throw DoctorFailure.unavailable("Incomplete proof or unverified canary stop.")
            }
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
