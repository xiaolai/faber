import Darwin
import FaberCore
import FaberProtocol
import FaberRuntime
import Foundation

/// Atomic `0o600` persistence for `~/.faber/onboarding-state.json` (isolated by `$FABER_HOME`).
/// Never stores credentials, tokens, or raw API keys.
public enum OnboardingStateStore {
    public static let fileName = "onboarding-state.json"
    public static let lockFileName = "onboarding-state.lock"

    public static func fileURL(for paths: DaemonPaths = .standard) -> URL {
        paths.rootURL.appendingPathComponent(fileName, isDirectory: false)
    }

    private static func store(for paths: DaemonPaths) -> AtomicLockedJSONStore<OnboardingState> {
        let url = fileURL(for: paths)
        let lockURL = url.deletingLastPathComponent().appendingPathComponent(lockFileName, isDirectory: false)
        return AtomicLockedJSONStore<OnboardingState>(
            fileURL: url,
            lockURL: lockURL,
            mode: 0o600,
            directoryMode: 0o700,
            withoutEscapingSlashes: true
        )
    }

    public static func readIfPresent(paths: DaemonPaths = .standard) throws -> OnboardingState? {
        do {
            return try store(for: paths).loadIfPresent()
        } catch AtomicStoreError.symlinkDisallowed(let path) {
            throw SafeFileIOError.symlinkDisallowed(path)
        } catch AtomicStoreError.notRegularFile(let path) {
            throw SafeFileIOError.notRegularFile(path)
        }
    }

    @discardableResult
    public static func save(_ state: OnboardingState, paths: DaemonPaths = .standard) throws -> URL {
        let s = store(for: paths)
        try s.save(state)
        return s.fileURL
    }
}

/// Request options for `OnboardingService` operations (reuses `RuntimeDoctor`'s exact probes).
public struct OnboardApplyRequest: Codable, Equatable, Sendable {
    public var projectDir: String?
    public var platforms: [String]
    public var dryRun: Bool
    public var autoAcceptLocal: Bool
    public var skipDownloads: Bool
    public var fixSafe: Bool
    public var preferLan: Bool
    public var allowDownloads: Bool
    public var resume: Bool

    public init(
        projectDir: String? = nil,
        platforms: [String] = [],
        dryRun: Bool = true,
        autoAcceptLocal: Bool = false,
        skipDownloads: Bool = true,
        fixSafe: Bool = false,
        preferLan: Bool = false,
        allowDownloads: Bool = false,
        resume: Bool = false
    ) {
        self.projectDir = projectDir
        self.platforms = platforms
        self.dryRun = dryRun
        self.autoAcceptLocal = autoAcceptLocal
        self.skipDownloads = skipDownloads
        self.fixSafe = fixSafe
        self.preferLan = preferLan
        self.allowDownloads = allowDownloads
        self.resume = resume
    }
}

public struct OnboardPlanPayload: Codable, Equatable, Sendable {
    public let state: OnboardingState
    public let doctor: DoctorReport
    public let plannedSteps: [AgentNextAction]
    public let discoveredPeers: [DiscoveredPeer]?
    public let pairing: RemotePairingReport?

    public init(
        state: OnboardingState,
        doctor: DoctorReport,
        plannedSteps: [AgentNextAction],
        discoveredPeers: [DiscoveredPeer]? = nil,
        pairing: RemotePairingReport? = nil
    ) {
        self.state = state
        self.doctor = doctor
        self.plannedSteps = plannedSteps
        self.discoveredPeers = discoveredPeers
        self.pairing = pairing
    }
}

/// Unified onboarding coordinator strictly delegating probing to `RuntimeDoctor.diagnose` (zero duplicate probes).
public struct OnboardingService: Sendable {
    private let paths: DaemonPaths
    private let doctor: RuntimeDoctor
    private let cliVersion: String
    private let discoveryService: LANDiscoveryService
    private let pairingService: RemotePairingService

    public static func resolvedRunnersConfigURL(for paths: DaemonPaths) -> URL {
        paths.effectiveRunnerConfigURL
    }

    public init(
        paths: DaemonPaths = .standard,
        doctor: RuntimeDoctor? = nil,
        cliVersion: String = FaberVersion.current,
        discoveryService: LANDiscoveryService = LANDiscoveryService(),
        pairingService: RemotePairingService? = nil
    ) throws {
        self.paths = paths
        self.doctor = try doctor ?? RuntimeDoctor(paths: paths)
        self.cliVersion = cliVersion
        self.discoveryService = discoveryService
        self.pairingService = pairingService ?? RemotePairingService(
            runnersConfigURL: paths.runnersConfigURL,
            machinesConfigURL: paths.effectiveRunnerConfigURL.lastPathComponent == "machines.json"
                ? paths.effectiveRunnerConfigURL
                : nil
        )
    }

    public func status(projectDir: String? = nil) throws -> AgentEnvelope<OnboardPlanPayload> {
        let report = try doctor.diagnose(DoctorOptions(projectDir: projectDir, cliVersion: cliVersion))
        let state = Self.syncState(
            existing: try? OnboardingStateStore.readIfPresent(paths: paths),
            report: report,
            cliVersion: cliVersion,
            projectDir: projectDir
        )
        return makeEnvelope(state: state, report: report)
    }

    public func scan(projectDir: String? = nil, includeLAN: Bool = true, includeAI: Bool = true) throws -> AgentEnvelope<OnboardPlanPayload> {
        let report = try doctor.diagnose(DoctorOptions(projectDir: projectDir, cliVersion: cliVersion))
        var state = Self.syncState(
            existing: try? OnboardingStateStore.readIfPresent(paths: paths),
            report: report,
            cliVersion: cliVersion,
            projectDir: projectDir
        )
        if !includeLAN {
            state.setStep(.lanRunners, OnboardingStepState(status: .skippedOptional, reason: "lan_scan_skipped"))
        }
        if !includeAI {
            state.setStep(.aiProviders, OnboardingStepState(status: .skippedOptional, reason: "ai_scan_skipped"))
        }
        try OnboardingStateStore.save(state, paths: paths)
        return makeEnvelope(state: state, report: report)
    }

    public func plan(projectDir: String? = nil) throws -> AgentEnvelope<OnboardPlanPayload> {
        let report = try doctor.diagnose(DoctorOptions(projectDir: projectDir, cliVersion: cliVersion))
        let state = Self.syncState(
            existing: try? OnboardingStateStore.readIfPresent(paths: paths),
            report: report,
            cliVersion: cliVersion,
            projectDir: projectDir
        )
        return makeEnvelope(state: state, report: report, summaryPrefix: "Planned")
    }

    public func apply(_ request: OnboardApplyRequest) throws -> AgentEnvelope<OnboardPlanPayload> {
        let shouldFix = !request.dryRun && (request.fixSafe || request.autoAcceptLocal)
        let report = try doctor.diagnose(DoctorOptions(
            projectDir: request.projectDir,
            fix: shouldFix,
            cliVersion: cliVersion
        ))
        var state = Self.syncState(
            existing: try? OnboardingStateStore.readIfPresent(paths: paths),
            report: report,
            cliVersion: cliVersion,
            projectDir: request.projectDir
        )
        if !request.dryRun {
            try OnboardingStateStore.save(state, paths: paths)
        } else {
            state.setStep(.healthVerify, OnboardingStepState(
                status: .planned,
                summary: "Dry run only; no state mutated.",
                lastReportId: report.reportId
            ))
        }
        let prefix = request.dryRun ? "Dry-run plan" : "Applied safe onboarding"
        return makeEnvelope(state: state, report: report, summaryPrefix: prefix)
    }

    public func verify(projectDir: String? = nil, platform: FaberPlatform? = nil, deep: Bool = false) throws -> AgentEnvelope<OnboardPlanPayload> {
        let report = try doctor.diagnose(DoctorOptions(
            platform: platform,
            projectDir: projectDir,
            deep: deep,
            cliVersion: cliVersion
        ))
        var state = Self.syncState(
            existing: try? OnboardingStateStore.readIfPresent(paths: paths),
            report: report,
            cliVersion: cliVersion,
            projectDir: projectDir
        )
        state.setStep(.healthVerify, OnboardingStepState(
            status: report.ok ? .completed : (report.exitCode == 5 ? .incompatible : .needsAttention),
            completedAt: report.ok ? report.checkedAt : nil,
            summary: report.ok ? "Health verification passed." : "Health verification reported pending setup or errors.",
            lastReportId: report.reportId
        ))
        try OnboardingStateStore.save(state, paths: paths)
        return makeEnvelope(state: state, report: report)
    }

    public func pairSummary(host: String?, dryRun: Bool = true) throws -> AgentEnvelope<OnboardPlanPayload> {
        try pair(discover: host == nil, host: host, platforms: [], installHelpers: false, dryRun: dryRun)
    }

    public func pair(
        discover: Bool = false,
        host: String? = nil,
        platforms: [String] = [],
        installHelpers: Bool = false,
        dryRun: Bool = true,
        discoveryOptions: LANDiscoveryOptions = LANDiscoveryOptions()
    ) throws -> AgentEnvelope<OnboardPlanPayload> {
        let discovered: [DiscoveredPeer]? = (discover || host == nil)
            ? discoveryService.discover(options: discoveryOptions).peers
            : nil
        var pairingReport: RemotePairingReport?
        if let host, !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pairingReport = pairingService.pair(RemotePairingRequest(
                host: host,
                platforms: platforms,
                installHelpers: installHelpers,
                dryRun: dryRun
            ))
        }

        let report = try doctor.diagnose(DoctorOptions(layer: .lan, cliVersion: cliVersion))
        var state = Self.syncState(
            existing: try? OnboardingStateStore.readIfPresent(paths: paths),
            report: report,
            cliVersion: cliVersion,
            projectDir: nil
        )
        if !dryRun, let pairingReport, pairingReport.ok {
            let pairedSet = Set(pairingReport.pairedPlatforms)
            let blockingReports = report.platforms.filter {
                pairedSet.contains($0.platform.rawValue)
                    && ($0.status == "login_screen_locked" || $0.status == "console_unknown")
            }
            let effectiveAttestation: String = blockingReports.isEmpty
                ? pairingReport.attestationStatus
                : AttestationStatus.degraded.rawValue
            let stepStatus: OnboardingStepStatus = blockingReports.isEmpty
                && effectiveAttestation == AttestationStatus.verifiedRemote.rawValue
                ? .completed
                : .partial
            let preservedNote: String = {
                guard let preserved = pairingReport.preservedPlatforms, !preserved.isEmpty else { return "" }
                return "; preserved local_native: \(preserved.joined(separator: ", "))"
            }()
            let blockNote: String = blockingReports.isEmpty
                ? ""
                : "; blocked: \(blockingReports.map { "\($0.platform.rawValue)=\($0.status)" }.joined(separator: ", "))"
            state.setStep(.lanRunners, OnboardingStepState(
                status: stepStatus,
                completedAt: stepStatus == .completed ? report.checkedAt : nil,
                summary: "Paired '\(pairingReport.host)' (\(pairingReport.pairedPlatforms.joined(separator: ", "))\(preservedNote)\(blockNote)) as \(effectiveAttestation).",
                pairedCount: report.layers?.lanRunnersAndHelpers?.configured
            ))
            try OnboardingStateStore.save(state, paths: paths)
        }

        let summaryPrefix: String
        if let pairingReport {
            if pairingReport.dryRun {
                summaryPrefix = "LAN pairing preview for \(pairingReport.host)"
            } else if pairingReport.ok {
                if let preserved = pairingReport.preservedPlatforms, !preserved.isEmpty {
                    let activeList = (pairingReport.activatedPlatforms ?? []).joined(separator: ", ")
                    summaryPrefix = "Paired LAN runner \(pairingReport.host) (\(pairingReport.attestationStatus); activated: \(activeList.isEmpty ? "none" : activeList); preserved local_native: \(preserved.joined(separator: ", ")))"
                } else {
                    summaryPrefix = "Paired LAN runner \(pairingReport.host) (\(pairingReport.attestationStatus))"
                }
            } else {
                summaryPrefix = "LAN pairing failed for \(pairingReport.host)"
            }
        } else if let discovered {
            summaryPrefix = "Discovered \(discovered.count) LAN/fleet peer(s) (read-only; none auto-connected)"
        } else {
            summaryPrefix = "LAN runner status"
        }
        return makeEnvelope(
            state: state,
            report: report,
            summaryPrefix: summaryPrefix,
            discoveredPeers: discovered,
            pairing: pairingReport
        )
    }

    public func aiSummary() throws -> AgentEnvelope<OnboardPlanPayload> {
        let report = try doctor.diagnose(DoctorOptions(layer: .ai, cliVersion: cliVersion))
        let state = Self.syncState(
            existing: try? OnboardingStateStore.readIfPresent(paths: paths),
            report: report,
            cliVersion: cliVersion,
            projectDir: nil
        )
        return makeEnvelope(state: state, report: report, summaryPrefix: "AI providers (optional)")
    }

    public func projectSummary(projectDir: String?) throws -> AgentEnvelope<OnboardPlanPayload> {
        let report = try doctor.diagnose(DoctorOptions(layer: .project, projectDir: projectDir, cliVersion: cliVersion))
        let state = Self.syncState(
            existing: try? OnboardingStateStore.readIfPresent(paths: paths),
            report: report,
            cliVersion: cliVersion,
            projectDir: projectDir
        )
        return makeEnvelope(state: state, report: report, summaryPrefix: "Project inspection")
    }

    // MARK: - Helpers

    private static func syncState(
        existing: OnboardingState?,
        report: DoctorReport,
        cliVersion: String,
        projectDir: String?
    ) -> OnboardingState {
        var state = existing ?? OnboardingState(faberVersion: cliVersion)
        state.faberVersion = cliVersion
        state.updatedAt = report.checkedAt
        state.readinessTier = report.readinessTier
        state.lastHealthReportId = report.reportId
        if let projectDir {
            state.activeProjectPath = projectDir
        } else if let path = report.layers?.projectAndErrors?.activeProject?.path {
            state.activeProjectPath = path
        }

        if let vms = report.layers?.localVmsAndEmulators {
            state.setStep(.detectEnvironment, OnboardingStepState(
                status: .completed,
                completedAt: report.checkedAt,
                summary: vms.detectedTools.isEmpty
                    ? "No optional native tooling detected yet."
                    : "Detected: \(vms.detectedTools.joined(separator: ", "))."
            ))
            let ready = report.platforms
                .filter { $0.status == "VERIFIED" || $0.status == AttestationStatus.verifiedLocal.rawValue || $0.status == AttestationStatus.verifiedRemote.rawValue }
                .map { $0.platform.rawValue }
            let pending = report.platforms
                .filter { !ready.contains($0.platform.rawValue) }
                .map { $0.platform.rawValue }
            let stepStatus: OnboardingStepStatus = pending.isEmpty ? .completed : (ready.isEmpty ? .needsAttention : .partial)
            state.setStep(.localRuntimes, OnboardingStepState(
                status: stepStatus,
                completedAt: pending.isEmpty ? report.checkedAt : nil,
                summary: "\(ready.count)/\(report.platforms.count) platforms ready.",
                ready: ready,
                pending: pending
            ))
        }

        if let lan = report.layers?.lanRunnersAndHelpers {
            let status: OnboardingStepStatus = !lan.configValid
                ? .needsAttention
                : (lan.configured == 0 ? .skippedOptional : (lan.reachable == lan.configured ? .completed : .partial))
            state.setStep(.lanRunners, OnboardingStepState(
                status: status,
                completedAt: lan.configValid && lan.reachable == lan.configured ? report.checkedAt : nil,
                summary: lan.configValid
                    ? "\(lan.reachable)/\(lan.configured) SSH runner(s) reachable."
                    : (lan.configError ?? "Invalid runners.json."),
                blockingReason: lan.configValid ? nil : "CONFIG_RUNNERS_INVALID",
                pairedCount: lan.configured
            ))
        }

        if let ai = report.layers?.aiProviders {
            let status: OnboardingStepStatus = ai.configured > 0 ? .completed : .skippedOptional
            state.setStep(.aiProviders, OnboardingStepState(
                status: status,
                summary: ai.configured > 0
                    ? "\(ai.configured) AI provider(s) configured."
                    : (ai.detectedLocal.isEmpty
                        ? "Optional — core audits and tests run offline without AI."
                        : "Detected local AI server(s): \(ai.detectedLocal.map(\.id).joined(separator: ", "))."),
                reason: ai.configured > 0 ? nil : "optional_unconfigured"
            ))
        }

        if let proj = report.layers?.projectAndErrors?.activeProject {
            if proj.loadStatus == "partial" {
                let firstQ = proj.quarantined.first ?? "platform"
                state.setStep(.configureProject, OnboardingStepState(
                    status: .needsAttention,
                    summary: "\(proj.readyTargets) target(s) ready; quarantined: \(proj.quarantined.joined(separator: ", ")).",
                    blockingReason: proj.warnings.first { $0.contains("CONFIG_") } ?? "CONFIG_\(firstQ.uppercased())_INVALID",
                    remediation: "Run 'faber onboard project --repair --dir \(proj.path) --json'."
                ))
            } else if proj.loadStatus == "failed" {
                state.setStep(.configureProject, OnboardingStepState(
                    status: .failed,
                    summary: "Project manifest could not be loaded.",
                    blockingReason: "CONFIG_MANIFEST_INVALID",
                    remediation: proj.warnings.first
                ))
            } else {
                state.setStep(.configureProject, OnboardingStepState(
                    status: .completed,
                    completedAt: report.checkedAt,
                    summary: "\(proj.readyTargets) target(s) ready."
                ))
            }
        }
        return state
    }

    private func makeEnvelope(
        state: OnboardingState,
        report: DoctorReport,
        summaryPrefix: String? = nil,
        discoveredPeers: [DiscoveredPeer]? = nil,
        pairing: RemotePairingReport? = nil
    ) -> AgentEnvelope<OnboardPlanPayload> {
        let blockingReason: String?
        if let pairing, !pairing.ok {
            blockingReason = pairing.errorCode ?? "SSH_PAIR_FAILED"
        } else if let active = report.layers?.projectAndErrors?.activeProject, active.loadStatus == "partial" {
            blockingReason = active.warnings.first(where: { $0.contains("CONFIG_LINUX_MISSING_LIBADWAITA") })
                .map { _ in "CONFIG_LINUX_MISSING_LIBADWAITA" }
                ?? "CONFIG_PROJECT_PARTIAL"
        } else if report.layers?.lanRunnersAndHelpers?.configValid == false {
            blockingReason = "CONFIG_RUNNERS_INVALID"
        } else if report.exitCode == 5 {
            blockingReason = "RUNTIME_INCOMPATIBLE"
        } else if report.layers?.daemonIpcShm?.workbenchStatePolluted == true {
            blockingReason = "STATE_TEMP_MANIFEST_POLLUTION"
        } else if !report.ok {
            blockingReason = "NEEDS_SETUP"
        } else {
            blockingReason = nil
        }

        let ready = report.coverage["verified"] ?? 0
        let total = report.coverage["requested"] ?? report.platforms.count
        let baseSummary: String
        if let active = report.layers?.projectAndErrors?.activeProject, active.loadStatus == "partial" {
            baseSummary = "\(active.readyTargets) target(s) ready; quarantined: \(active.quarantined.joined(separator: ", "))."
        } else {
            baseSummary = "\(ready)/\(total) platform(s) ready (tier \(report.readinessTier.rawValue))."
        }
        let summary = summaryPrefix.map { "\($0): \(baseSummary)" } ?? baseSummary
        let firstAction = report.recommendedActions.first
        let remediation: AgentRemediation?
        if let pairing, let pairRem = pairing.remediation {
            remediation = AgentRemediation(
                title: pairRem,
                command: pairing.errorCode == "SSH_KEY_NOT_AUTHORIZED" ? "ssh-copy-id \(pairing.host)" : nil,
                safeAutoFix: false
            )
        } else {
            remediation = firstAction.map {
                AgentRemediation(
                    title: report.remediation.first ?? "Run recommended action",
                    command: $0.command,
                    safeAutoFix: $0.safe
                )
            }
        }
        let envelopeOK: Bool
        let envelopeExitCode: Int32
        if let pairing {
            if pairing.dryRun {
                envelopeOK = pairing.ok
                envelopeExitCode = pairing.exitCode
            } else if pairing.ok {
                let verified = pairing.attestationStatus == AttestationStatus.verifiedRemote.rawValue
                envelopeOK = verified
                envelopeExitCode = verified ? 0 : 3
            } else {
                envelopeOK = false
                envelopeExitCode = pairing.exitCode
            }
        } else if discoveredPeers != nil {
            envelopeOK = true
            envelopeExitCode = 0
        } else {
            envelopeOK = report.ok
            envelopeExitCode = report.exitCode
        }
        let payload = OnboardPlanPayload(
            state: state,
            doctor: report,
            plannedSteps: report.recommendedActions,
            discoveredPeers: discoveredPeers,
            pairing: pairing
        )
        return AgentEnvelope(
            ok: envelopeOK,
            readinessTier: report.readinessTier,
            blockingReason: blockingReason,
            retryable: (envelopeExitCode == 3) && blockingReason != "CONFIG_LINUX_MISSING_LIBADWAITA",
            exitCode: envelopeExitCode,
            summary: summary,
            remediation: remediation,
            nextActions: report.recommendedActions,
            data: payload
        )
    }
}
