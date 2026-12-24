import Darwin
import FaberProtocol
import FaberRuntime
import FaberRust
import Foundation

public typealias DoctorPlatformReport = FaberProtocol.DoctorPlatformReport
public typealias DoctorReport = FaberProtocol.DoctorReport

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

enum DoctorFailure: Error, LocalizedError {
    case unavailable(String)
    case incompatible(String)

    var errorDescription: String? {
        switch self {
        case .unavailable(let message), .incompatible(let message):
            return message
        }
    }
}

/// The CLI and daemon share both the durable cache and a per-platform process
/// lock. Do not hold a SQLite transaction while booting a disposable guest.
public struct RuntimeDoctor: Sendable {
    let paths: DaemonPaths
    private let ownsWriterLease: Bool
    private let injectedLedger: SQLiteLedger?
    let wall: LiveWallStateStore
    let governor: ResourceGovernor
    private let probe: any RuntimeCanary
    let remoteProber: any RemoteRunnerProber
    let aiProber: any LocalAIProber

    public init(
        paths: DaemonPaths = .standard,
        ledger: SQLiteLedger? = nil,
        governor: ResourceGovernor = .shared,
        mobileCandidate: MobileTargetInstallation? = nil,
        remoteProber: (any RemoteRunnerProber)? = nil,
        aiProber: (any LocalAIProber)? = nil
    ) throws {
        try self.init(
            paths: paths,
            ledger: ledger,
            governor: governor,
            probe: LocalRuntimeCanary(paths: paths, mobileCandidate: mobileCandidate),
            remoteProber: remoteProber ?? DefaultRemoteRunnerProber(),
            aiProber: aiProber ?? DefaultLocalAIProber()
        )
    }

    init(
        paths: DaemonPaths,
        ledger: SQLiteLedger? = nil,
        governor: ResourceGovernor = .shared,
        probe: any RuntimeCanary,
        remoteProber: any RemoteRunnerProber = DefaultRemoteRunnerProber(),
        aiProber: any LocalAIProber = DefaultLocalAIProber()
    ) throws {
        self.paths = paths
        self.ownsWriterLease = (ledger == nil)
        self.injectedLedger = ledger
        self.wall = LiveWallStateStore(fileURL: paths == .standard ? nil :
            paths.rootURL.appendingPathComponent("live-wall-state.json"))
        self.governor = governor
        self.probe = probe
        self.remoteProber = remoteProber
        self.aiProber = aiProber
    }

    func forwardToDaemon(
        platform: FaberPlatform? = nil,
        layer: DoctorLayer = .all,
        projectDir: String? = nil,
        deep: Bool = false,
        fix: Bool = false,
        includeErrorLimit: Int = 20
    ) throws -> DoctorReport? {
        guard ownsWriterLease, probe is LocalRuntimeCanary, Self.isDaemonReachable(paths: paths) else {
            return nil
        }
        var rpcParams: [String: JSONValue] = [
            "platform": .string(platform?.rawValue ?? "all"),
            "deep": .bool(deep),
            "fix": .bool(fix),
            "layer": .string(layer.rawValue),
            "includeErrorLimit": .integer(Int64(includeErrorLimit)),
        ]
        if let projectDir, !projectDir.isEmpty {
            rpcParams["dir"] = .string(projectDir)
        }
        let client = FaberDaemonClient(paths: paths, timeout: 1_800)
        let response = try client.call("doctor", params: .object(rpcParams), autoLaunch: false)
        return try response.decode(DoctorReport.self)
    }

    var hasInjectedLedger: Bool { injectedLedger != nil }

    public func run(platform: FaberPlatform? = nil, deep: Bool = false, fix: Bool = false) throws -> DoctorReport {
        if let forwarded = try forwardToDaemon(platform: platform, deep: deep, fix: fix) {
            return forwarded
        }
        let writerLease = ownsWriterLease ? try DaemonWriterLease(databaseURL: paths.databaseURL) : nil
        defer { writerLease?.release() }
        let activeLedger = try injectedLedger ?? SQLiteLedger(url: paths.databaseURL)
        var fixes: [DoctorFixAction] = []
        if fix {
            fixes = applySafeFixes()
        }
        let targets = platform.map { [$0] } ?? FaberPlatform.allCases
        let reports: [DoctorPlatformReport]
        if targets.count <= 1 {
            reports = try targets.map { target in
                let root = Self.mobile(target) ? paths.mobileVMRoot : paths.rootURL.appending(path: "vms")
                let pair = VerifiedRuntimePair(root: root.appending(path: target.rawValue))
                return try pair.withLock { try check(target, pair: pair, deep: deep || fix, ledger: activeLedger) }
            }
        } else {
            final class ResultSlots: @unchecked Sendable {
                let lock = NSLock()
                var results: [Result<DoctorPlatformReport, Error>?]
                init(count: Int) { results = Array(repeating: nil, count: count) }
            }
            let slots = ResultSlots(count: targets.count)
            let canaryLock = NSLock()
            DispatchQueue.concurrentPerform(iterations: targets.count) { index in
                let target = targets[index]
                let outcome: Result<DoctorPlatformReport, Error> = Result {
                    let root = Self.mobile(target) ? paths.mobileVMRoot : paths.rootURL.appending(path: "vms")
                    let pair = VerifiedRuntimePair(root: root.appending(path: target.rawValue))
                    return try pair.withLock { try check(target, pair: pair, deep: deep || fix, ledger: activeLedger, canaryLock: canaryLock) }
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
        let verified = reports.filter {
            $0.status == "VERIFIED"
                || $0.status == AttestationStatus.verifiedLocal.rawValue
                || $0.status == AttestationStatus.verifiedRemote.rawValue
        }.count
        let incompatible = reports.contains { $0.status == AttestationStatus.incompatible.rawValue }
        let code = faber_doctor_result_v1(!reports.isEmpty, verified == reports.count, incompatible, false)
        let status: String
        if code == 0 {
            status = reports.allSatisfy({ $0.status == AttestationStatus.verifiedRemote.rawValue })
                ? AttestationStatus.verifiedRemote.rawValue
                : "VERIFIED"
        } else if code == 5 {
            status = "INCOMPATIBLE"
        } else {
            status = "UNKNOWN"
        }
        let tier = Self.computeReadinessTier(platforms: reports, projectLayer: nil)
        return DoctorReport(
            schemaVersion: DoctorReport.currentSchemaVersion,
            ok: code == 0,
            exitCode: .init(code),
            status: status,
            overallStatus: code == 0 ? "ready" : (code == 5 ? "incompatible" : "unknown"),
            readinessTier: tier,
            scope: "runtimeCapabilities",
            layer: .all,
            mode: deep ? "deep" : "fast",
            workbenchVerified: false,
            checkedAt: Self.timestamp(),
            platforms: reports,
            transport: reports.count == 1 ? reports[0].transport : "local",
            coverage: ["verified": verified, "requested": reports.count],
            sourceDigests: Dictionary(uniqueKeysWithValues: reports.compactMap { report in
                report.fingerprint.map { (report.platform.rawValue, $0) }
            }),
            remediation: reports.compactMap(\.remediation),
            findings: reports.flatMap { report in report.quarantined.map { "\(report.platform.rawValue).\($0)" } },
            fixesApplied: fixes
        )
    }

    private static func mobile(_ platform: FaberPlatform) -> Bool {
        faber_mobile_stamp_v1(ProjectTargetPolicy.platformID(platform), false, false, false) != 0
    }

    static func timestamp() -> String { ISO8601DateFormatter().string(from: Date()) }

    private func invalidate(_ platform: FaberPlatform, ledger: SQLiteLedger) throws {
        try ledger.invalidateRuntimeCapability(platform)
        try wall.update { $0.runtimeCapabilities?[platform.rawValue] = nil }
    }

    private func configuredSSHHost(for platform: FaberPlatform) -> String? {
        guard faber_remote_guest_v1(platform == .macos, platform == .windows, true, false, true, false),
              let live = LivePlatform(rawValue: platform.rawValue) else { return nil }
        return try? RunnerProfileRegistry.load(from: paths.effectiveRunnerConfigURL).resolvedHost(for: live, explicitHost: nil)
    }

    private func check(_ platform: FaberPlatform, pair: VerifiedRuntimePair, deep: Bool, ledger: SQLiteLedger, canaryLock: NSLock? = nil) throws -> DoctorPlatformReport {
        // Explicit SSH remote-runner attestation path (production LocalRuntimeCanary only — never overrides injected test fixtures).
        let doctorDriver = paths.rootURL.appendingPathComponent("vms/\(platform.rawValue)/doctor/faber-canary").path
        if probe is LocalRuntimeCanary,
           !FileManager.default.isExecutableFile(atPath: doctorDriver),
           let remoteHost = configuredSSHHost(for: platform) {
            let probeResult = remoteProber.probe(platform: platform, host: remoteHost, timeoutSeconds: 2.0)
            let remoteReport = Self.makeRemotePlatformReport(
                platform: platform,
                host: remoteHost,
                result: probeResult,
                checkedAt: Self.timestamp()
            )
            // Persist honest status (never "VERIFIED") so local VM cache gate never confuses remote SSH checks.
            let record = RuntimeCapability(
                platform: platform,
                fingerprint: nil,
                checkedAt: remoteReport.checkedAt,
                status: remoteReport.status,
                passed: remoteReport.passed,
                quarantined: remoteReport.quarantined,
                remediation: remoteReport.remediation
            )
            try ledger.saveRuntimeCapability(record)
            try wall.update { state in
                if state.runtimeCapabilities == nil { state.runtimeCapabilities = [:] }
                state.runtimeCapabilities?[platform.rawValue] = record
            }
            return remoteReport
        }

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
                    return DoctorPlatformReport(
                        platform: old.platform,
                        status: old.status,
                        transport: "local",
                        attestationScope: "localCanary",
                        verifiedLocalTeardown: true,
                        fingerprint: old.fingerprint,
                        checkedAt: old.checkedAt,
                        passed: old.passed,
                        quarantined: old.quarantined,
                        remediation: old.remediation,
                        cacheHit: true,
                        steps: steps + ["cache"]
                    )
                }
                if mode == 2 {
                    let deferred = RuntimeCapability(platform: platform, fingerprint: fingerprint,
                        checkedAt: Self.timestamp(), status: "UNKNOWN", passed: [],
                        quarantined: required.all.sorted(),
                        remediation: "Stop the active \(platform.rawValue) session before running doctor --deep.")
                    return DoctorPlatformReport(
                        platform: deferred.platform,
                        status: deferred.status,
                        transport: "local",
                        attestationScope: "localCanary",
                        verifiedLocalTeardown: false,
                        fingerprint: deferred.fingerprint,
                        checkedAt: deferred.checkedAt,
                        passed: deferred.passed,
                        quarantined: deferred.quarantined,
                        remediation: deferred.remediation,
                        steps: steps + ["active-session"]
                    )
                }
            }
            try invalidate(platform, ledger: ledger)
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
            try governor.checkDiskHeadroom(at: pair.root)
            try pair.publish(inputs, identity: identity)
            status = "VERIFIED"
        } catch {
            try invalidate(platform, ledger: ledger)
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
        let localTeardown = status == "VERIFIED" && !run.mayBeRunning &&
            (platform == .web || passed.contains("verifiedStop") || passed.contains("verifiedProcessExit"))
        return DoctorPlatformReport(
            platform: record.platform,
            status: record.status,
            transport: "local",
            attestationScope: "localCanary",
            verifiedLocalTeardown: localTeardown,
            fingerprint: record.fingerprint,
            checkedAt: record.checkedAt,
            passed: record.passed,
            quarantined: record.quarantined,
            remediation: record.remediation,
            steps: steps
        )
    }
}
