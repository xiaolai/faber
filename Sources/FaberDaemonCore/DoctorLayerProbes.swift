import Darwin
import FaberCore
import FaberProtocol
import FaberRuntime
import Foundation

/// Options driving unified 5-layer `faber doctor` (`RuntimeDoctor.diagnose`).
public struct DoctorOptions: Equatable, Sendable {
    public var platform: FaberPlatform?
    public var layer: DoctorLayer
    public var projectDir: String?
    public var deep: Bool
    public var fix: Bool
    public var includeErrorLimit: Int
    public var cliVersion: String
    public var anonymize: Bool

    public init(
        platform: FaberPlatform? = nil,
        layer: DoctorLayer = .all,
        projectDir: String? = nil,
        deep: Bool = false,
        fix: Bool = false,
        includeErrorLimit: Int = 20,
        cliVersion: String = FaberVersion.current,
        anonymize: Bool = false
    ) {
        self.platform = platform
        self.layer = layer
        self.projectDir = projectDir
        self.deep = deep
        self.fix = fix
        self.includeErrorLimit = max(1, min(200, includeErrorLimit))
        self.cliVersion = cliVersion
        self.anonymize = anonymize
    }
}

/// Result of probing a paired SSH/LAN runner (never attests local VM teardown).
public struct RemoteRunnerProbeResult: Equatable, Sendable {
    public let reachable: Bool
    public let osName: String?
    public let helperVersion: String?
    public let latencyMs: Int?
    public let detail: String?
    public let consoleUser: String?
    public let atLoginScreen: Bool

    public init(
        reachable: Bool,
        osName: String? = nil,
        helperVersion: String? = nil,
        latencyMs: Int? = nil,
        detail: String? = nil,
        consoleUser: String? = nil,
        atLoginScreen: Bool = false
    ) {
        self.reachable = reachable
        self.osName = osName
        self.helperVersion = helperVersion
        self.latencyMs = latencyMs
        self.detail = detail
        self.consoleUser = consoleUser
        self.atLoginScreen = atLoginScreen
    }
}

/// Injectable remote runner probe seam (real SSH `BatchMode=yes` in production, deterministic fake in tests).
public protocol RemoteRunnerProber: Sendable {
    func probe(platform: FaberPlatform, host: String, timeoutSeconds: TimeInterval) -> RemoteRunnerProbeResult
}

public struct DefaultRemoteRunnerProber: RemoteRunnerProber {
    public init() {}

    public static func probeCommand(for platform: FaberPlatform) -> String {
        switch platform {
        case .macos:
            return "uname -s && echo \"console:$(stat -f '%Su' /dev/console 2>/dev/null || echo unknown)\" && (command -v faber-macos-guest >/dev/null 2>&1 && echo helper:1.0 || ([ -x \"$HOME/.local/bin/faber-macos-guest\" ] && echo helper:1.0 || echo helper:missing))"
        case .windows:
            let psScript = """
                Write-Output 'Windows'
                $p = Join-Path $env:USERPROFILE '.faber\\faber-win-agent.ps1'
                if ((Test-Path -LiteralPath $p) -or (Get-Command faber-win-agent -ErrorAction SilentlyContinue)) { Write-Output 'helper:1.0' } else { Write-Output 'helper:missing' }
                """
            let encoded = WindowsLiveAdapter.encodePowerShellCommand(psScript)
            return "powershell.exe -NoProfile -NonInteractive -EncodedCommand \(encoded)"
        case .linux:
            return "uname -s && ((command -v grim >/dev/null 2>&1 || command -v import >/dev/null 2>&1 || command -v scrot >/dev/null 2>&1 || command -v gnome-screenshot >/dev/null 2>&1 || command -v limactl >/dev/null 2>&1) && echo helper:1.0 || echo helper:missing)"
        default:
            return "uname -s && echo helper:missing"
        }
    }

    public func probe(platform: FaberPlatform, host: String, timeoutSeconds: TimeInterval) -> RemoteRunnerProbeResult {
        guard let spec = try? SSHConnectionSpec.parse(host) else {
            return RemoteRunnerProbeResult(reachable: false, detail: "Invalid SSH target syntax.")
        }
        let helperCmd = Self.probeCommand(for: platform)
        let connectSec = max(1, Int(ceil(min(timeoutSeconds, 3.0))))
        let wrapped = SSHCommandBuilder.wrapRawCommand(
            helperCmd,
            target: spec,
            connectTimeout: connectSec,
            connectionAttempts: 1
        )
        let deadline = max(0.5, timeoutSeconds)
        let result: SafeSubprocessResult
        do {
            result = try SafeSubprocess.run(
                executableURL: URL(fileURLWithPath: wrapped.executable),
                arguments: wrapped.arguments,
                maxStdoutBytes: 64 * 1024,
                maxStderrBytes: 64 * 1024,
                stderrTailBytes: 256,
                timeout: deadline,
                gracePeriod: 0.5,
                stderrRedactor: SafeSubprocess.defaultStderrRedactor
            )
        } catch {
            return RemoteRunnerProbeResult(reachable: false, detail: "Unable to invoke ssh: \(error.localizedDescription)")
        }
        if result.timedOut {
            return RemoteRunnerProbeResult(reachable: false, detail: "SSH probe timed out after \(Int(ceil(deadline)))s.")
        }
        let elapsedMs = result.durationMs
        guard result.exitCode == 0 else {
            let errText = result.stderrTail ?? ""
            return RemoteRunnerProbeResult(
                reachable: false,
                latencyMs: elapsedMs,
                detail: errText.isEmpty ? "SSH exit \(result.exitCode)." : errText
            )
        }
        let lines = result.stdoutString
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let osName = lines.first
        let consoleUser: String? = lines
            .first(where: { $0.hasPrefix("console:") })
            .map { String($0.dropFirst("console:".count)).trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let consoleKnown = platform != .macos || (consoleUser != nil && consoleUser?.lowercased() != "unknown")
        let atLoginScreen = platform == .macos && consoleKnown && MachinesRegistry.isLoginScreenConsoleUser(consoleUser)
        let helperVersion: String? = lines
            .first(where: { $0.hasPrefix("helper:") })
            .map { String($0.dropFirst("helper:".count)) }
            .flatMap { $0 == "missing" || $0.isEmpty ? nil : $0 }
        let detail: String? = if atLoginScreen {
            "Remote Mac '\(host)' is at the macOS login screen (loginwindow)."
        } else if !consoleKnown {
            "SSH succeeded on '\(host)', but the macOS console session could not be determined."
        } else {
            nil
        }
        return RemoteRunnerProbeResult(
            reachable: !atLoginScreen && consoleKnown,
            osName: osName,
            helperVersion: helperVersion,
            latencyMs: max(0, elapsedMs),
            detail: detail,
            consoleUser: consoleUser,
            atLoginScreen: atLoginScreen
        )
    }
}

/// Optional loopback-only local AI server probe seam (never calls external cloud hosts).
public protocol LocalAIProber: Sendable {
    func probeLoopback() -> [DoctorAIProviderSummary]
}

public struct DefaultLocalAIProber: LocalAIProber {
    private let scanner: AIProviderScanner

    public init(scanner: AIProviderScanner = AIProviderScanner(requestTimeoutSeconds: 0.5)) {
        self.scanner = scanner
    }

    public func probeLoopback() -> [DoctorAIProviderSummary] {
        scanner.scanLocal().map { item in
            DoctorAIProviderSummary(
                id: item.id,
                kind: item.kind.rawValue,
                execution: item.execution.rawValue,
                reachable: item.reachable,
                endpoint: item.baseURL ?? item.cliBinary,
                modelCount: item.kind == .cli ? nil : item.models.count
            )
        }
    }
}

/// Scrubs credentials, API keys, tokens, RFC1918 IPs, and optional host/user paths from exported diagnostic bundles.
public enum DoctorBundleRedactor {
    private static let extraPatterns: [(NSRegularExpression, String)] = {
        let specs: [(String, String)] = [
            (#"(?i)\b(bearer)\s+[A-Za-z0-9\-._~+/]+=*"#, "$1 [REDACTED]"),
            (#"\bsk-[A-Za-z0-9_\-]{12,}\b"#, "[REDACTED_KEY]"),
            (#"\bgh[pousr]_[A-Za-z0-9]{20,}\b"#, "[REDACTED_TOKEN]"),
            (#"\bAIza[0-9A-Za-z_\-]{20,}\b"#, "[REDACTED_KEY]"),
            (#"\bAKIA[0-9A-Z]{16}\b"#, "[REDACTED_AWS_KEY]"),
            (#"\bxox[baprs]-[A-Za-z0-9\-]{10,}\b"#, "[REDACTED_TOKEN]"),
            (#"(?i)\b(password|passwd|api[_-]?key|secret|token)\s*[:=]\s*[^\s,;\"']+"#, "$1=[REDACTED]"),
            (#"\b(?:10\.\d{1,3}|192\.168|172\.(?:1[6-9]|2\d|3[01]))\.\d{1,3}\.\d{1,3}\b"#, "[REDACTED_IP]"),
        ]
        return specs.compactMap { pattern, replacement in
            (try? NSRegularExpression(pattern: pattern)).map { ($0, replacement) }
        }
    }()

    public static func secretScanPatterns() -> [NSRegularExpression] {
        let raw = [
            #"\bsk-[A-Za-z0-9_\-]{12,}\b"#,
            #"\bgh[pousr]_[A-Za-z0-9]{20,}\b"#,
            #"\bAIza[0-9A-Za-z_\-]{20,}\b"#,
            #"\bAKIA[0-9A-Z]{16}\b"#,
            #"\bxox[baprs]-[A-Za-z0-9\-]{10,}\b"#,
            #"(?i)\bbearer\s+(?!\[REDACTED\])[A-Za-z0-9\-._~+/]{8,}"#,
            #"(?i)\b(?:password|api[_-]?key|secret)\s*[:=]\s*(?!\[REDACTED\])[^\s,;\"']{4,}"#,
            #"\b(?:10\.\d{1,3}|192\.168|172\.(?:1[6-9]|2\d|3[01]))\.\d{1,3}\.\d{1,3}\b"#,
        ]
        return raw.compactMap { try? NSRegularExpression(pattern: $0) }
    }

    public static func redactText(_ input: String, anonymize: Bool = false) -> String {
        var text = FaberLogRedactor().redact(input)
        for (regex, replacement) in extraPatterns {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
        }
        if anonymize {
            text = FaberEnvironment.abbreviatedPath(text)
            let home = FaberEnvironment.systemHomeDirectory.path
            if !home.isEmpty {
                text = text.replacingOccurrences(of: home, with: "~")
            }
        }
        return text
    }

    public static func redactReport(_ report: DoctorReport, anonymize: Bool = false) -> DoctorReport {
        func clean(_ s: String) -> String { redactText(s, anonymize: anonymize) }
        func cleanOpt(_ s: String?) -> String? { s.map(clean) }

        let platforms = report.platforms.enumerated().map { idx, p in
            let safeHost: String?
            if let host = p.hostRef {
                safeHost = anonymize ? "<lan-runner-\(idx + 1)>" : clean(host)
            } else {
                safeHost = nil
            }
            return DoctorPlatformReport(
                platform: p.platform,
                status: p.status,
                transport: p.transport,
                hostRef: safeHost,
                attestationScope: p.attestationScope,
                verifiedLocalTeardown: p.verifiedLocalTeardown,
                helperVersion: p.helperVersion,
                fingerprint: p.fingerprint,
                checkedAt: p.checkedAt,
                passed: p.passed,
                quarantined: p.quarantined,
                checksPassed: p.checksPassed,
                checksPending: p.checksPending,
                remediation: cleanOpt(p.remediation),
                cacheHit: p.cacheHit,
                steps: p.steps
            )
        }

        let layers = report.layers.map { l in
            DoctorLayers(
                daemonIpcShm: l.daemonIpcShm.map { d in
                    DoctorDaemonLayer(
                        running: d.running,
                        mode: d.mode,
                        cliVersion: d.cliVersion,
                        daemonVersion: d.daemonVersion,
                        versionDrift: d.versionDrift,
                        socketHealthy: d.socketHealthy,
                        mediaSocketHealthy: d.mediaSocketHealthy,
                        shmHealthy: d.shmHealthy,
                        reviewShmOrphans: d.reviewShmOrphans,
                        writerLeaseOwner: d.writerLeaseOwner,
                        workbenchStatePolluted: d.workbenchStatePolluted,
                        workbenchStatePath: cleanOpt(d.workbenchStatePath),
                        staleLocks: d.staleLocks,
                        artifactsDirExists: d.artifactsDirExists,
                        warning: cleanOpt(d.warning),
                        shmFramesSent: d.shmFramesSent,
                        shmBytesAvoidedOnSocket: d.shmBytesAvoidedOnSocket,
                        socketFallbackFrames: d.socketFallbackFrames
                    )
                },
                localVmsAndEmulators: l.localVmsAndEmulators,
                lanRunnersAndHelpers: l.lanRunnersAndHelpers.map { r in
                    DoctorLANRunnersLayer(
                        configPath: clean(r.configPath),
                        configExists: r.configExists,
                        configValid: r.configValid,
                        configError: cleanOpt(r.configError),
                        configured: r.configured,
                        reachable: r.reachable,
                        warmHelpers: r.warmHelpers.enumerated().map { idx, h in
                            DoctorWarmHelperSummary(
                                platform: h.platform,
                                status: h.status,
                                hostRef: h.hostRef.map { anonymize ? "<lan-helper-\(idx + 1)>" : clean($0) },
                                version: h.version,
                                latencyMs: h.latencyMs
                            )
                        }
                    )
                },
                aiProviders: l.aiProviders.map { ai in
                    DoctorAILayer(
                        configured: ai.configured,
                        optional: ai.optional,
                        status: ai.status,
                        detectedLocal: ai.detectedLocal.map { p in
                            DoctorAIProviderSummary(
                                id: p.id,
                                kind: p.kind,
                                execution: p.execution,
                                reachable: p.reachable,
                                endpoint: cleanOpt(p.endpoint),
                                modelCount: p.modelCount
                            )
                        }
                    )
                },
                projectAndErrors: l.projectAndErrors.map { pe in
                    DoctorProjectErrorsLayer(
                        activeProject: pe.activeProject.map { ap in
                            DoctorActiveProjectSummary(
                                path: anonymize ? "<repo>/faber.yaml" : clean(ap.path),
                                projectId: ap.projectId,
                                projectName: ap.projectName,
                                loadStatus: ap.loadStatus,
                                readyTargets: ap.readyTargets,
                                declaredPlatforms: ap.declaredPlatforms,
                                quarantined: ap.quarantined,
                                warnings: ap.warnings.map(clean)
                            )
                        },
                        recentErrors: pe.recentErrors.map { e in
                            DoctorDedupedError(
                                fingerprint: e.fingerprint,
                                code: e.code,
                                count: e.count,
                                title: clean(e.title),
                                summary: clean(e.summary),
                                lastSeenAt: e.lastSeenAt,
                                platform: e.platform
                            )
                        }
                    )
                }
            )
        }

        return DoctorReport(
            schemaVersion: report.schemaVersion,
            reportId: report.reportId,
            generatedAt: report.generatedAt,
            ok: report.ok,
            exitCode: report.exitCode,
            status: report.status,
            overallStatus: report.overallStatus,
            readinessTier: report.readinessTier,
            scope: report.scope,
            layer: report.layer,
            mode: report.mode,
            workbenchVerified: report.workbenchVerified,
            checkedAt: report.checkedAt,
            durationMs: report.durationMs,
            layers: layers,
            platforms: platforms,
            transport: report.transport,
            coverage: report.coverage,
            sourceDigests: report.sourceDigests,
            remediation: report.remediation.map(clean),
            findings: report.findings.map(clean),
            fixesApplied: report.fixesApplied.map {
                DoctorFixAction(id: $0.id, description: clean($0.description), applied: $0.applied, backupPath: cleanOpt($0.backupPath))
            },
            recommendedActions: report.recommendedActions.map {
                AgentNextAction(
                    id: $0.id,
                    command: clean($0.command),
                    requiresHuman: $0.requiresHuman,
                    estimatedDownloadBytes: $0.estimatedDownloadBytes,
                    safe: $0.safe,
                    estimatedSeconds: $0.estimatedSeconds
                )
            }
        )
    }

    public static func writeBundle(_ report: DoctorReport, to url: URL, anonymize: Bool = false) throws -> URL {
        let scrubbed = redactReport(report, anonymize: anonymize)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(scrubbed)
        let text = String(decoding: data, as: UTF8.self)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for regex in secretScanPatterns() {
            if regex.firstMatch(in: text, range: range) != nil {
                throw DoctorBundleError.secretLeakDetected(pattern: regex.pattern)
            }
        }
        let target = url.standardizedFileURL
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try SafeFileIO.writeRegularFileAtomically(data, to: target, mode: 0o600)
        return target
    }
}

public enum DoctorBundleError: Error, LocalizedError {
    case secretLeakDetected(pattern: String)

    public var errorDescription: String? {
        switch self {
        case .secretLeakDetected:
            return "Refused to write diagnostic bundle because an unredacted secret pattern was detected."
        }
    }
}

extension RuntimeDoctor {
    /// Unified 5-layer `faber doctor` entrypoint.
    /// Default (`deep == false`) runs strictly read-only in parallel across layers (< 3s, zero VM boots).
    public func diagnose(_ options: DoctorOptions = DoctorOptions()) throws -> DoctorReport {
        let started = ContinuousClock.now
        var fixes: [DoctorFixAction] = []
        if options.fix {
            fixes = applySafeFixes()
        }

        let includeAll = options.layer == .all
        final class LayerSlots: @unchecked Sendable {
            let lock = NSLock()
            var daemonLayer: DoctorDaemonLayer?
            var vmsLayer: DoctorLocalVMsLayer?
            var lanLayer: DoctorLANRunnersLayer?
            var aiLayer: DoctorAILayer?
            var projectLayer: DoctorProjectErrorsLayer?
            var remotePlatforms: [FaberPlatform: DoctorPlatformReport] = [:]
        }
        let slots = LayerSlots()
        let cachedCaps: [String: DaemonRuntimeCapability] =
            (try? SQLiteLedger.cachedRuntimeCapabilities(paths: paths)) ?? [:]

        // Run independent layer probes in parallel without booting any VM.
        let projectDir = options.projectDir
        let cliVersion = options.cliVersion
        let errorLimit = options.includeErrorLimit
        let layerFilter = options.layer
        let platformFilter = options.platform
        DispatchQueue.concurrentPerform(iterations: 5) { index in
            switch index {
            case 0:
                guard includeAll || layerFilter == .daemon else { return }
                let value = self.probeDaemonLayer(cliVersion: cliVersion)
                slots.lock.withLock { slots.daemonLayer = value }
            case 1:
                guard includeAll || layerFilter == .vms else { return }
                let value = self.probeLocalVMsLayer(cachedCaps: cachedCaps)
                slots.lock.withLock { slots.vmsLayer = value }
            case 2:
                guard includeAll || layerFilter == .lan || layerFilter == .vms else { return }
                let (layer, remotes) = self.probeLANRunnersLayer(platformFilter: platformFilter)
                slots.lock.withLock {
                    if includeAll || layerFilter == .lan { slots.lanLayer = layer }
                    slots.remotePlatforms = remotes
                }
            case 3:
                guard includeAll || layerFilter == .ai else { return }
                let value = self.probeAILayer()
                slots.lock.withLock { slots.aiLayer = value }
            default:
                guard includeAll || layerFilter == .project else { return }
                let value = self.probeProjectErrorsLayer(projectDir: projectDir, limit: errorLimit)
                slots.lock.withLock { slots.projectLayer = value }
            }
        }
        let daemonLayer = slots.daemonLayer
        let vmsLayer = slots.vmsLayer
        let lanLayer = slots.lanLayer
        let aiLayer = slots.aiLayer
        let projectLayer = slots.projectLayer
        let remotePlatforms = slots.remotePlatforms

        let platformReports: [DoctorPlatformReport]
        var baseTransport = "local"
        var findings: [String] = []
        var remediations: [String] = []
        var recommendedActions: [AgentNextAction] = []
        let checkedAt = Self.timestamp()

        if options.deep && (includeAll || options.layer == .vms || options.layer == .lan) {
            if let forwarded = try forwardToDaemon(
                platform: options.platform,
                layer: options.layer,
                projectDir: options.projectDir,
                deep: true,
                fix: false,
                includeErrorLimit: options.includeErrorLimit
            ) {
                platformReports = forwarded.platforms
                baseTransport = forwarded.transport
                findings.append(contentsOf: forwarded.findings)
                remediations.append(contentsOf: forwarded.remediation)
            } else if !hasInjectedLedger && Self.isWriterLeaseHeld(databaseURL: paths.databaseURL) {
                let targets = options.platform.map { [$0] } ?? FaberPlatform.allCases
                platformReports = targets.map { target in
                    if let remote = remotePlatforms[target] {
                        return remote
                    }
                    if let cached = cachedCaps[target.rawValue],
                       cached.status == "VERIFIED" || cached.status == "VERIFIED_LOCAL" {
                        return DoctorPlatformReport(
                            platform: target,
                            status: AttestationStatus.verifiedLocal.rawValue,
                            transport: "local",
                            attestationScope: "cachedInventory",
                            verifiedLocalTeardown: true,
                            checkedAt: cached.checkedAt.isEmpty ? checkedAt : cached.checkedAt,
                            passed: ["cached_proof"],
                            quarantined: cached.quarantined,
                            checksPassed: ["cached_proof"],
                            checksPending: cached.quarantined,
                            remediation: cached.remediation,
                            cacheHit: true,
                            steps: ["fingerprint", "cache"]
                        )
                    }
                    return DoctorPlatformReport(
                        platform: target,
                        status: AttestationStatus.degraded.rawValue,
                        transport: "local",
                        attestationScope: "cachedInventory",
                        verifiedLocalTeardown: false,
                        checkedAt: checkedAt,
                        passed: [],
                        quarantined: [],
                        checksPassed: [],
                        checksPending: ["writer_lease_busy"],
                        remediation: "Another Faber process owns the active SQLite writer lease; deep runtime probes were skipped.",
                        cacheHit: false,
                        steps: ["fingerprint", "lease-busy"]
                    )
                }
                findings.append("daemon.writer_lease_held")
                remediations.append("faberd or another Faber process owns the active ledger writer lease; deep probes returned read-only cached status.")
            } else {
                let deepReport = try run(platform: options.platform, deep: true, fix: false)
                platformReports = deepReport.platforms
                baseTransport = deepReport.transport
                findings.append(contentsOf: deepReport.findings)
                remediations.append(contentsOf: deepReport.remediation)
            }
        } else {
            let targets = options.platform.map { [$0] } ?? FaberPlatform.allCases
            platformReports = targets.map { target in
                if let remote = remotePlatforms[target] {
                    return remote
                }
                if let cached = cachedCaps[target.rawValue],
                   cached.status == "VERIFIED" || cached.status == "VERIFIED_LOCAL" {
                    return DoctorPlatformReport(
                        platform: target,
                        status: AttestationStatus.verifiedLocal.rawValue,
                        transport: "local",
                        attestationScope: "cachedInventory",
                        verifiedLocalTeardown: true,
                        checkedAt: cached.checkedAt.isEmpty ? checkedAt : cached.checkedAt,
                        passed: ["cached_proof"],
                        quarantined: cached.quarantined,
                        checksPassed: ["cached_proof"],
                        checksPending: cached.quarantined,
                        remediation: cached.remediation,
                        cacheHit: true,
                        steps: ["fingerprint", "cache"]
                    )
                }
                if let cached = cachedCaps[target.rawValue], cached.status == "INCOMPATIBLE" {
                    return DoctorPlatformReport(
                        platform: target,
                        status: AttestationStatus.incompatible.rawValue,
                        transport: "local",
                        attestationScope: "cachedInventory",
                        verifiedLocalTeardown: false,
                        checkedAt: cached.checkedAt.isEmpty ? checkedAt : cached.checkedAt,
                        quarantined: cached.quarantined,
                        checksPassed: [],
                        checksPending: cached.quarantined,
                        remediation: cached.remediation ?? FaberRemediation.command(for: target),
                        cacheHit: true,
                        steps: ["fingerprint", "cache"]
                    )
                }
                let detected = Self.hasLocalTooling(for: target)
                let status: AttestationStatus = detected ? .needsSetup : .needsSetup
                let hint = FaberRemediation.command(for: target)
                return DoctorPlatformReport(
                    platform: target,
                    status: status.rawValue,
                    transport: "local",
                    attestationScope: "cachedInventory",
                    verifiedLocalTeardown: false,
                    checkedAt: checkedAt,
                    passed: [],
                    quarantined: [],
                    checksPassed: detected ? ["tooling_detected"] : [],
                    checksPending: ["doctor_deep_or_provision"],
                    remediation: detected
                        ? "Local tooling detected for \(target.rawValue); run 'faber doctor --platform \(target.rawValue) --deep' to verify."
                        : "Set up \(target.rawValue) with '\(hint)'.",
                    cacheHit: false,
                    steps: ["fingerprint", "inventory"]
                )
            }
        }

        // Gather layer-derived actions & findings cleanly.
        if let daemonLayer {
            if daemonLayer.workbenchStatePolluted {
                findings.append("daemon.workbench_state_temp_pollution")
                remediations.append("workbench-state.json points at a temporary directory; run 'faber doctor --fix' to back it up and clear it.")
                recommendedActions.append(AgentNextAction(
                    id: "fix-temp-state",
                    command: "faber doctor --fix --json",
                    safe: true,
                    estimatedSeconds: 1
                ))
            }
            if daemonLayer.staleLocks > 0 {
                findings.append("daemon.stale_locks:\(daemonLayer.staleLocks)")
                recommendedActions.append(AgentNextAction(
                    id: "fix-stale-locks",
                    command: "faber doctor --fix --json",
                    safe: true,
                    estimatedSeconds: 1
                ))
            }
            if daemonLayer.versionDrift, let warning = daemonLayer.warning {
                findings.append("daemon.version_drift")
                remediations.append(warning)
            }
            if !daemonLayer.artifactsDirExists {
                findings.append("daemon.artifacts_dir_missing")
                recommendedActions.append(AgentNextAction(
                    id: "fix-artifacts-dir",
                    command: "faber doctor --fix --json",
                    safe: true,
                    estimatedSeconds: 1
                ))
            }
        }
        if let lanLayer, !lanLayer.configValid {
            findings.append("lan.runners_config_invalid")
            if let err = lanLayer.configError { remediations.append(err) }
        }
        if let active = projectLayer?.activeProject {
            for q in active.quarantined {
                findings.append("project.\(q).quarantined")
                recommendedActions.append(AgentNextAction(
                    id: "repair-\(q)",
                    command: "faber onboard project --repair --dir \(active.path) --json",
                    safe: true,
                    estimatedSeconds: 1
                ))
            }
        }
        for p in platformReports where p.status == AttestationStatus.needsSetup.rawValue || p.status == AttestationStatus.degraded.rawValue {
            let cmd = p.transport == "ssh"
                ? "faber onboard pair --host \(p.hostRef ?? "<host>") --install-helpers --json"
                : FaberRemediation.command(for: p.platform) + " --dry-run --json"
            recommendedActions.append(AgentNextAction(
                id: "setup-\(p.platform.rawValue)",
                command: cmd,
                safe: p.transport != "ssh",
                estimatedSeconds: p.transport == "ssh" ? 15 : 5
            ))
        }

        let verifiedCount = platformReports.filter {
            $0.status == "VERIFIED" || $0.status == AttestationStatus.verifiedLocal.rawValue || $0.status == AttestationStatus.verifiedRemote.rawValue
        }.count
        let incompatible = platformReports.contains { $0.status == AttestationStatus.incompatible.rawValue }
        let hasConfigError = (lanLayer?.configValid == false)
            || (projectLayer?.activeProject?.loadStatus == "partial")
            || (projectLayer?.activeProject?.loadStatus == "failed")
        let hasDaemonWarning = (daemonLayer?.workbenchStatePolluted == true) || ((daemonLayer?.staleLocks ?? 0) > 0)
        let tier = Self.computeReadinessTier(platforms: platformReports, projectLayer: projectLayer)

        let exitCode: Int32
        let overallStatus: String
        let legacyStatus: String
        if incompatible {
            exitCode = 5
            overallStatus = "incompatible"
            legacyStatus = "INCOMPATIBLE"
        } else if !platformReports.isEmpty && verifiedCount == platformReports.count && !hasConfigError && !hasDaemonWarning {
            exitCode = 0
            overallStatus = "ready"
            legacyStatus = platformReports.allSatisfy({ $0.status == AttestationStatus.verifiedRemote.rawValue })
                ? AttestationStatus.verifiedRemote.rawValue : "VERIFIED"
        } else if options.layer == .daemon && daemonLayer != nil && !hasDaemonWarning && daemonLayer?.versionDrift != true {
            exitCode = 0
            overallStatus = "ready"
            legacyStatus = "VERIFIED"
        } else if options.layer == .ai {
            exitCode = 0
            overallStatus = aiLayer?.status ?? "not_configured"
            legacyStatus = "VERIFIED"
        } else if options.layer == .project && projectLayer?.activeProject?.loadStatus == "ok" {
            exitCode = 0
            overallStatus = "ready"
            legacyStatus = "VERIFIED"
        } else if verifiedCount > 0 {
            exitCode = 3
            overallStatus = "partial_ready"
            legacyStatus = options.deep ? "UNKNOWN" : "NEEDS_SETUP"
        } else if hasConfigError {
            exitCode = 3
            overallStatus = "config_error"
            legacyStatus = AttestationStatus.configError.rawValue
        } else {
            exitCode = 3
            overallStatus = "needs_setup"
            legacyStatus = options.deep ? "UNKNOWN" : AttestationStatus.needsSetup.rawValue
        }

        let elapsed = started.duration(to: .now)
        let durationMs = max(0, Int(elapsed.components.seconds * 1000) + Int(elapsed.components.attoseconds / 1_000_000_000_000_000))
        let layers = DoctorLayers(
            daemonIpcShm: daemonLayer,
            localVmsAndEmulators: vmsLayer,
            lanRunnersAndHelpers: lanLayer,
            aiProviders: aiLayer,
            projectAndErrors: projectLayer
        )
        let digests = Dictionary(uniqueKeysWithValues: platformReports.compactMap { report in
            report.fingerprint.map { (report.platform.rawValue, $0) }
        })
        let uniqueRemediations = Array(NSOrderedSet(array: remediations)).compactMap { $0 as? String }
        var uniqueActions: [AgentNextAction] = []
        var seenActionIDs = Set<String>()
        for action in recommendedActions where seenActionIDs.insert(action.id).inserted {
            uniqueActions.append(action)
        }

        return DoctorReport(
            schemaVersion: DoctorReport.currentSchemaVersion,
            ok: exitCode == 0,
            exitCode: exitCode,
            status: legacyStatus,
            overallStatus: overallStatus,
            readinessTier: tier,
            scope: options.deep ? "unifiedDoctorV2Deep" : "unifiedDoctorV2",
            layer: options.layer,
            mode: options.deep ? "deep" : "fast",
            workbenchVerified: false,
            checkedAt: checkedAt,
            durationMs: durationMs,
            layers: layers,
            platforms: platformReports,
            transport: baseTransport,
            coverage: ["verified": verifiedCount, "requested": platformReports.count],
            sourceDigests: digests,
            remediation: uniqueRemediations,
            findings: findings,
            fixesApplied: fixes,
            recommendedActions: uniqueActions
        )
    }

    // MARK: - Layer 1: Daemon & IPC/SHM

    private func probeDaemonLayer(cliVersion: String) -> DoctorDaemonLayer {
        let fm = FileManager.default
        let socketExists = fm.fileExists(atPath: paths.controlURL.path)
        let mediaExists = fm.fileExists(atPath: paths.mediaURL.path)
        var running = false
        var daemonVersion: String?
        var shmFramesSent: UInt64?
        var shmBytesAvoidedOnSocket: UInt64?
        var socketFallbackFrames: UInt64?
        if socketExists {
            let client = FaberDaemonClient(paths: paths, timeout: 6.0)
            if let result = try? client.callResult(method: "daemon.health", params: [:], autoLaunch: false),
               result.exitCode == 0,
               let obj = (try? JSONSerialization.jsonObject(with: result.data)) as? [String: Any] {
                running = (obj["ok"] as? Bool) != false
                daemonVersion = obj["version"] as? String
                if let shm = obj["shm"] as? [String: Any] {
                    shmFramesSent = (shm["shmFramesSent"] as? NSNumber)?.uint64Value
                    shmBytesAvoidedOnSocket = (shm["shmBytesAvoidedOnSocket"] as? NSNumber)?.uint64Value
                    socketFallbackFrames = (shm["socketFallbackFrames"] as? NSNumber)?.uint64Value
                }
            }
        }
        let drift = daemonVersion.map { !$0.isEmpty && $0 != cliVersion } ?? false
        let warning: String? = drift
            ? "faberd version (\(daemonVersion ?? "unknown")) differs from CLI (\(cliVersion))."
            : nil

        let shmDir = paths.rootURL.appendingPathComponent("review-shm", isDirectory: true)
        let shmOrphans = Self.countShmOrphans(in: shmDir, daemonRunning: running)

        let stateURL = paths == .standard
            ? WorkbenchStateStore.defaultURL
            : paths.rootURL.appendingPathComponent(WorkbenchStateStore.fileName)
        var polluted = false
        if let record = try? WorkbenchStateStore.readIfPresent(from: stateURL) {
            polluted = WorkbenchStateStore.isTempManifestPath(record.manifestPath)
        }
        let leaseHeld = Self.isWriterLeaseHeld(databaseURL: paths.databaseURL)
        let staleLocks = Self.findStaleLocks(in: paths.rootURL, daemonRunning: running, writerLeaseHeld: leaseHeld).count
        let artifactsExists = fm.fileExists(atPath: paths.artifactsURL.path)

        return DoctorDaemonLayer(
            running: running,
            mode: running ? "daemon" : "local",
            cliVersion: cliVersion,
            daemonVersion: daemonVersion,
            versionDrift: drift,
            socketHealthy: running,
            mediaSocketHealthy: running && mediaExists,
            shmHealthy: shmOrphans == 0,
            reviewShmOrphans: shmOrphans,
            writerLeaseOwner: running ? "faberd" : (leaseHeld ? "other" : "none"),
            workbenchStatePolluted: polluted,
            workbenchStatePath: fm.fileExists(atPath: stateURL.path) ? stateURL.path : nil,
            staleLocks: staleLocks,
            artifactsDirExists: artifactsExists,
            warning: warning,
            shmFramesSent: shmFramesSent,
            shmBytesAvoidedOnSocket: shmBytesAvoidedOnSocket,
            socketFallbackFrames: socketFallbackFrames
        )
    }

    // MARK: - Layer 2: Local VMs & Emulators

    private func probeLocalVMsLayer(cachedCaps: [String: DaemonRuntimeCapability]) -> DoctorLocalVMsLayer {
        let hostArch: String = {
            #if arch(arm64)
            return "arm64"
            #elseif arch(x86_64)
            return "x86_64"
            #else
            return "unknown"
            #endif
        }()
        let diskFree: UInt64 = (try? URL(fileURLWithPath: paths.rootURL.path)
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage).map { UInt64(max(0, $0)) } ?? 0
        let ceiling = ProcessInfo.processInfo.physicalMemory / 2
        let activeVMs = governor.usage.activeHeavyVMs

        var verifiedLocal: [String] = []
        var needsSetup: [String] = []
        for platform in FaberPlatform.allCases {
            let status = cachedCaps[platform.rawValue]?.status ?? ""
            if status == "VERIFIED" || status == "VERIFIED_LOCAL" {
                verifiedLocal.append(platform.rawValue)
            } else {
                needsSetup.append(platform.rawValue)
            }
        }
        let detectedTools = Self.detectLocalToolNames()
        return DoctorLocalVMsLayer(
            hostArch: hostArch,
            diskFreeBytes: diskFree,
            memoryCeilingBytes: ceiling,
            activeVMs: activeVMs,
            verifiedLocal: verifiedLocal,
            needsSetup: needsSetup,
            detectedTools: detectedTools
        )
    }

    // MARK: - Layer 3: LAN/SSH Runners & Warm Helpers

    func probeLANRunnersLayer(platformFilter: FaberPlatform?) -> (DoctorLANRunnersLayer, [FaberPlatform: DoctorPlatformReport]) {
        let configURL = paths.effectiveRunnerConfigURL
        let configExists = FileManager.default.fileExists(atPath: configURL.path)
        let registry: RunnerProfileRegistry
        do {
            registry = try RunnerProfileRegistry.load(from: configURL)
        } catch {
            return (
                DoctorLANRunnersLayer(
                    configPath: configURL.path,
                    configExists: configExists,
                    configValid: false,
                    configError: "Invalid machine config: \(error.localizedDescription)",
                    configured: 0,
                    reachable: 0,
                    warmHelpers: []
                ),
                [:]
            )
        }

        let sshPlatforms = FaberPlatform.allCases.filter { platform in
            if let platformFilter, platform != platformFilter { return false }
            guard let live = LivePlatform(rawValue: platform.rawValue) else { return false }
            let profile = registry.profile(for: live)
            return profile.enabled && profile.transport == .ssh && (profile.host?.isEmpty == false)
        }

        final class RemoteSlots: @unchecked Sendable {
            let lock = NSLock()
            var reachableCount = 0
            var helpers: [DoctorWarmHelperSummary] = []
            var reports: [FaberPlatform: DoctorPlatformReport] = [:]
        }
        let remoteSlots = RemoteSlots()
        let checkedAt = Self.timestamp()

        DispatchQueue.concurrentPerform(iterations: sshPlatforms.count) { idx in
            let platform = sshPlatforms[idx]
            guard let live = LivePlatform(rawValue: platform.rawValue),
                  let host = try? registry.resolvedHost(for: live, explicitHost: nil) else { return }
            let result = self.remoteProber.probe(platform: platform, host: host, timeoutSeconds: 2.0)
            let report = Self.makeRemotePlatformReport(
                platform: platform,
                host: host,
                result: result,
                checkedAt: checkedAt
            )
            let helperStatus: String = {
                if result.atLoginScreen { return "login_screen_locked" }
                if !result.reachable { return "unreachable" }
                return result.helperVersion != nil ? "ready" : "missing"
            }()
            let helper = DoctorWarmHelperSummary(
                platform: platform.rawValue,
                status: helperStatus,
                hostRef: host,
                version: result.helperVersion,
                latencyMs: result.latencyMs
            )
            remoteSlots.lock.withLock {
                if result.reachable && !result.atLoginScreen { remoteSlots.reachableCount += 1 }
                remoteSlots.helpers.append(helper)
                remoteSlots.reports[platform] = report
            }
        }

        let layer = DoctorLANRunnersLayer(
            configPath: configURL.path,
            configExists: configExists,
            configValid: true,
            configured: sshPlatforms.count,
            reachable: remoteSlots.reachableCount,
            warmHelpers: remoteSlots.helpers.sorted { $0.platform < $1.platform }
        )
        return (layer, remoteSlots.reports)
    }

    static func makeRemotePlatformReport(
        platform: FaberPlatform,
        host: String,
        result: RemoteRunnerProbeResult,
        checkedAt: String
    ) -> DoctorPlatformReport {
        if result.atLoginScreen {
            return DoctorPlatformReport(
                platform: platform,
                status: "login_screen_locked",
                transport: "ssh",
                hostRef: host,
                attestationScope: "remoteRunner",
                verifiedLocalTeardown: false,
                helperVersion: result.helperVersion,
                checkedAt: checkedAt,
                passed: ["ssh"],
                quarantined: ["console_session"],
                checksPassed: ["ssh"],
                checksPending: ["console_session"],
                remediation: "Remote Mac '\(host)' is at the macOS login screen (loginwindow). Log into a desktop user session on '\(host)' (or switch to another Mac) to enable screen capture.",
                cacheHit: false,
                steps: ["ssh_probe", "console_check"]
            )
        }
        if result.reachable, let helperVersion = result.helperVersion {
            let macConsoleUnverified = platform == .macos
                && (result.consoleUser == nil || result.consoleUser?.lowercased() == "unknown")
            if macConsoleUnverified {
                return DoctorPlatformReport(
                    platform: platform,
                    status: "console_unknown",
                    transport: "ssh",
                    hostRef: host,
                    attestationScope: "remoteRunner",
                    verifiedLocalTeardown: false,
                    helperVersion: helperVersion,
                    checkedAt: checkedAt,
                    passed: ["ssh", "helper_ping"],
                    quarantined: ["console_session"],
                    checksPassed: ["ssh", "helper_ping"],
                    checksPending: ["console_session"],
                    remediation: "Could not verify an active macOS GUI console user on '\(host)'. Verify desktop login and retry.",
                    cacheHit: false,
                    steps: ["ssh_probe", "console_check", "helper_ping"]
                )
            }
            return DoctorPlatformReport(
                platform: platform,
                status: AttestationStatus.verifiedRemote.rawValue,
                transport: "ssh",
                hostRef: host,
                attestationScope: "remoteRunner",
                verifiedLocalTeardown: false,
                helperVersion: helperVersion,
                checkedAt: checkedAt,
                passed: ["ssh", "helper_ping"],
                quarantined: [],
                checksPassed: ["ssh", "helper_ping"],
                checksPending: [],
                remediation: nil,
                cacheHit: false,
                steps: ["ssh_probe", "helper_ping"]
            )
        }
        if result.reachable {
            return DoctorPlatformReport(
                platform: platform,
                status: AttestationStatus.degraded.rawValue,
                transport: "ssh",
                hostRef: host,
                attestationScope: "remoteRunner",
                verifiedLocalTeardown: false,
                checkedAt: checkedAt,
                passed: ["ssh"],
                quarantined: ["helper_ping"],
                checksPassed: ["ssh"],
                checksPending: ["helper_ping"],
                remediation: "SSH runner '\(host)' is reachable, but its warm guest helper is missing. Run 'faber onboard pair --host \(host) --install-helpers --json'. Local VM canary does not apply to SSH runners.",
                cacheHit: false,
                steps: ["ssh_probe"]
            )
        }
        let reason = result.detail.map { " (\($0))" } ?? ""
        return DoctorPlatformReport(
            platform: platform,
            status: AttestationStatus.degraded.rawValue,
            transport: "ssh",
            hostRef: host,
            attestationScope: "remoteRunner",
            verifiedLocalTeardown: false,
            checkedAt: checkedAt,
            passed: [],
            quarantined: ["ssh"],
            checksPassed: [],
            checksPending: ["ssh"],
            remediation: "An SSH runner ('\(host)') cannot attest local VM boot, capture or shutdown, and was unreachable via BatchMode SSH\(reason). Verify the remote target with a Workbench session.",
            cacheHit: false,
            steps: ["ssh_probe"]
        )
    }

    // MARK: - Layer 4: AI Providers (Optional)

    private func probeAILayer() -> DoctorAILayer {
        let store = AIProviderStore(fileURL: AIProviderStore.defaultURL(daemonRoot: paths.rootURL))
        let configuredCount = (try? store.load().providers.count) ?? 0
        let detected = aiProber.probeLoopback()
        let status: String
        if configuredCount > 0 {
            status = "configured"
        } else if !detected.isEmpty {
            status = "local_detected"
        } else {
            status = "not_configured"
        }
        return DoctorAILayer(
            configured: configuredCount,
            optional: true,
            status: status,
            detectedLocal: detected
        )
    }

    // MARK: - Layer 5: Project & Deduplicated Errors

    private func probeProjectErrorsLayer(projectDir: String?, limit: Int) -> DoctorProjectErrorsLayer {
        var activeProject: DoctorActiveProjectSummary?
        var manifestCandidate: URL?
        if let projectDir, !projectDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let url = URL(fileURLWithPath: projectDir).standardizedFileURL
            if url.lastPathComponent.hasSuffix(".yaml") || url.lastPathComponent.hasSuffix(".yml") || url.lastPathComponent == "faber.routes.json" {
                manifestCandidate = url
            } else {
                manifestCandidate = url.appendingPathComponent(FaberManifest.defaultRelativePath)
            }
        } else {
            let stateURL = paths == .standard
                ? WorkbenchStateStore.defaultURL
                : paths.rootURL.appendingPathComponent(WorkbenchStateStore.fileName)
            if let record = try? WorkbenchStateStore.readIfPresent(from: stateURL),
               !WorkbenchStateStore.isTempManifestPath(record.manifestPath) {
                manifestCandidate = URL(fileURLWithPath: record.manifestPath)
            }
        }

        if let manifestCandidate, FileManager.default.fileExists(atPath: manifestCandidate.path) {
            do {
                let loaded = try FaberManifest.loadResilient(from: manifestCandidate)
                let quarantined = loaded.quarantinedPlatforms.keys.map(\.rawValue).sorted()
                var warnings = loaded.warnings.map { "\($0.code): \($0.message)" }
                for (platform, diag) in loaded.quarantinedPlatforms.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                    warnings.append("\(platform.rawValue): \(diag.code)")
                }
                let declared = Array(Set(loaded.manifest.targets.values.map { $0.platform.rawValue } + quarantined)).sorted()
                activeProject = DoctorActiveProjectSummary(
                    path: manifestCandidate.path,
                    projectId: loaded.manifest.project.id,
                    projectName: loaded.manifest.project.name,
                    loadStatus: loaded.isPartial ? "partial" : "ok",
                    readyTargets: loaded.manifest.targets.count,
                    declaredPlatforms: declared,
                    quarantined: quarantined,
                    warnings: warnings
                )
            } catch {
                activeProject = DoctorActiveProjectSummary(
                    path: manifestCandidate.path,
                    loadStatus: "failed",
                    readyTargets: 0,
                    warnings: [FaberLogRedactor().logField(error.localizedDescription, maxBytes: 512)]
                )
            }
        }

        let errorsReport = try? wall.errorsReport(limit: limit)
        var buckets: [String: DoctorDedupedError] = [:]
        func recordError(platform: String?, rawMessage: String, timestamp: String) {
            guard !rawMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let faberPlat = platform.flatMap(FaberPlatform.init(rawValue:))
            let presented = FaberErrorCatalog.describe(rawMessage, platform: faberPlat)
            let key = "\(platform ?? "global"):\(presented.code)"
            if let existing = buckets[key] {
                let newest = timestamp > existing.lastSeenAt ? timestamp : existing.lastSeenAt
                buckets[key] = DoctorDedupedError(
                    fingerprint: key,
                    code: presented.code,
                    count: existing.count + 1,
                    title: existing.title,
                    summary: existing.summary,
                    lastSeenAt: newest,
                    platform: platform
                )
            } else {
                buckets[key] = DoctorDedupedError(
                    fingerprint: key,
                    code: presented.code,
                    count: 1,
                    title: presented.title,
                    summary: presented.summary,
                    lastSeenAt: timestamp,
                    platform: platform
                )
            }
        }

        if let errorsReport {
            for err in errorsReport.platformErrors {
                recordError(platform: err.platform.rawValue, rawMessage: err.message, timestamp: err.capturedAt)
            }
            for entry in errorsReport.errorHistory {
                recordError(platform: entry.platform?.rawValue, rawMessage: entry.message, timestamp: entry.timestamp)
            }
            if let readErr = errorsReport.readError {
                recordError(platform: nil, rawMessage: readErr, timestamp: errorsReport.updatedAt ?? Self.timestamp())
            }
            if let banner = errorsReport.lastBannerError {
                recordError(platform: banner.platform?.rawValue, rawMessage: banner.message, timestamp: banner.timestamp)
            }
        }

        let deduped = buckets.values
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.lastSeenAt > rhs.lastSeenAt
            }
            .prefix(limit)
        return DoctorProjectErrorsLayer(activeProject: activeProject, recentErrors: Array(deduped))
    }

    // MARK: - Safe Deterministic Fixes (`--fix`)

    func applySafeFixes() -> [DoctorFixAction] {
        let fm = FileManager.default
        var actions: [DoctorFixAction] = []

        // 1. Ensure artifacts directory exists with owner-only permissions.
        if !fm.fileExists(atPath: paths.artifactsURL.path) {
            do {
                try fm.createDirectory(at: paths.artifactsURL, withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])
                actions.append(DoctorFixAction(id: "create-artifacts-dir", description: "Created local artifacts directory (0700).", applied: true))
            } catch {
                actions.append(DoctorFixAction(id: "create-artifacts-dir", description: "Failed to create artifacts directory: \(error.localizedDescription)", applied: false))
            }
        } else {
            actions.append(DoctorFixAction(id: "verify-artifacts-dir", description: "Verified local artifacts directory exists.", applied: true))
        }

        // 2. Back up & clear temp-path-polluted workbench-state.json.
        let stateURL = paths == .standard
            ? WorkbenchStateStore.defaultURL
            : paths.rootURL.appendingPathComponent(WorkbenchStateStore.fileName)
        if let record = try? WorkbenchStateStore.readIfPresent(from: stateURL),
           WorkbenchStateStore.isTempManifestPath(record.manifestPath) {
            let backupURL = stateURL.deletingLastPathComponent()
                .appendingPathComponent("workbench-state.polluted-\(Int(Date().timeIntervalSince1970)).json")
            do {
                if fm.fileExists(atPath: backupURL.path) {
                    try fm.removeItem(at: backupURL)
                }
                try fm.copyItem(at: stateURL, to: backupURL)
                try fm.removeItem(at: stateURL)
                actions.append(DoctorFixAction(
                    id: "clear-temp-workbench-state",
                    description: "Backed up and cleared temporary-path polluted workbench-state.json.",
                    applied: true,
                    backupPath: backupURL.path
                ))
            } catch {
                actions.append(DoctorFixAction(
                    id: "clear-temp-workbench-state",
                    description: "Failed to clear polluted workbench-state.json: \(error.localizedDescription)",
                    applied: false
                ))
            }
        }

        // 3. Clean stale daemon sockets/locks ONLY when faberd is neither reachable nor holding writer.lock.
        let daemonRunning = Self.isDaemonReachable(paths: paths)
        let leaseHeld = Self.isWriterLeaseHeld(databaseURL: paths.databaseURL)
        if !daemonRunning && !leaseHeld {
            for sock in [paths.controlURL, paths.mediaURL] where fm.fileExists(atPath: sock.path) {
                if (try? fm.removeItem(at: sock)) != nil {
                    actions.append(DoctorFixAction(
                        id: "remove-stale-socket-\(sock.lastPathComponent)",
                        description: "Removed orphaned socket '\(sock.lastPathComponent)'.",
                        applied: true
                    ))
                }
            }
            for lockFile in Self.findStaleLocks(in: paths.rootURL, daemonRunning: false, writerLeaseHeld: false) {
                if (try? fm.removeItem(at: lockFile)) != nil {
                    actions.append(DoctorFixAction(
                        id: "remove-stale-lock-\(lockFile.lastPathComponent)",
                        description: "Removed stale lock '\(lockFile.lastPathComponent)'.",
                        applied: true
                    ))
                }
            }
            let shmDir = paths.rootURL.appendingPathComponent("review-shm", isDirectory: true)
            for orphan in Self.listShmOrphans(in: shmDir, daemonRunning: false) {
                if (try? fm.removeItem(at: orphan)) != nil {
                    actions.append(DoctorFixAction(
                        id: "remove-shm-orphan-\(orphan.lastPathComponent)",
                        description: "Removed orphaned review-shm temp file '\(orphan.lastPathComponent)'.",
                        applied: true
                    ))
                }
            }
        } else {
            actions.append(DoctorFixAction(
                id: "preserve-active-daemon-ledger",
                description: "faberd owns the active ledger and writer lease; skipped lock/socket cleanup.",
                applied: true
            ))
        }
        return actions
    }

    // MARK: - Helpers

    static func computeReadinessTier(
        platforms: [DoctorPlatformReport],
        projectLayer: DoctorProjectErrorsLayer?
    ) -> ReadinessTier {
        let healthy = Set(platforms.filter {
            $0.status == "VERIFIED"
                || $0.status == AttestationStatus.verifiedLocal.rawValue
                || $0.status == AttestationStatus.verifiedRemote.rawValue
        }.map(\.platform))
        guard !healthy.isEmpty else { return .t0AuditReady }
        let nativeHealthy = healthy.subtracting([.web])
        if nativeHealthy.isEmpty {
            return .t1WebFast
        }
        if let active = projectLayer?.activeProject, !active.declaredPlatforms.isEmpty {
            let declared = Set(active.declaredPlatforms.compactMap(FaberPlatform.init(rawValue:)))
            if !declared.isEmpty && declared.isSubset(of: healthy) {
                return .t3FullMatrix
            }
        } else if healthy.count == FaberPlatform.allCases.count {
            return .t3FullMatrix
        }
        return .t2PartialNative
    }

    static func isDaemonReachable(paths: DaemonPaths) -> Bool {
        guard FileManager.default.fileExists(atPath: paths.controlURL.path) else { return false }
        let client = FaberDaemonClient(paths: paths, timeout: 6.0)
        guard let res = try? client.callResult(method: "daemon.health", params: [:], autoLaunch: false) else {
            return false
        }
        return res.exitCode == 0
    }

    static func isWriterLeaseHeld(databaseURL: URL) -> Bool {
        let lockURL = databaseURL.deletingLastPathComponent()
            .appendingPathComponent(databaseURL.lastPathComponent + ".writer.lock")
        if FaberProcessLeases.isLeaseHeld(at: lockURL) {
            return true
        }
        let fd = open(lockURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            _ = flock(fd, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK || errno == EAGAIN
    }

    private static func isLockFileHeld(_ lockURL: URL) -> Bool {
        FaberProcessLeases.isLeaseHeld(at: lockURL)
    }

    private static func findStaleLocks(
        in root: URL,
        daemonRunning: Bool,
        writerLeaseHeld: Bool = false
    ) -> [URL] {
        guard !daemonRunning && !writerLeaseHeld else { return [] }
        let socketsLock = root.appendingPathComponent("daemon/sockets.lock", isDirectory: false)
        guard !isLockFileHeld(socketsLock) else { return [] }

        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-300)
        let searchDirs = [
            root,
            root.appendingPathComponent("state", isDirectory: true),
            root.appendingPathComponent("daemon", isDirectory: true),
        ]
        var stale: [URL] = []
        for dir in searchDirs {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for url in items {
                let name = url.lastPathComponent
                guard name.hasSuffix(".stale.lock") || name.hasSuffix(".tmp.lock") else { continue }
                guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                      let modified = attrs[.modificationDate] as? Date,
                      modified < cutoff else { continue }
                stale.append(url)
            }
        }
        return stale
    }

    private static func listShmOrphans(in dir: URL, daemonRunning: Bool) -> [URL] {
        guard !daemonRunning else { return [] }
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path) else { return [] }
        // Recursively scan review-shm/ including review-shm/staging/ to match cas.rs (.b3t.tmp / .tmp / .part).
        guard let enumerator = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: []
        ) else {
            return []
        }
        var orphans: [URL] = []
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            guard name.hasSuffix(".tmp") || name.hasSuffix(".b3t.tmp") || name.hasSuffix(".part") else { continue }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            orphans.append(url)
        }
        return orphans.sorted { $0.path < $1.path }
    }

    private static func countShmOrphans(in dir: URL, daemonRunning: Bool) -> Int {
        listShmOrphans(in: dir, daemonRunning: daemonRunning).count
    }

    private static func hasLocalTooling(for platform: FaberPlatform) -> Bool {
        let fm = FileManager.default
        switch platform {
        case .web:
            return PlaywrightBridge.resolveNodeExecutable(installedOnly: true) != nil
        case .ios:
            return fm.isExecutableFile(atPath: "/usr/bin/xcrun")
        case .macos:
            return ["/opt/homebrew/bin/tart", "/usr/local/bin/tart"].contains(where: fm.isExecutableFile(atPath:))
        case .linux:
            return ["/opt/homebrew/bin/limactl", "/usr/local/bin/limactl"].contains(where: fm.isExecutableFile(atPath:))
        case .windows:
            return ["/opt/homebrew/bin/qemu-system-aarch64", "/usr/local/bin/qemu-system-aarch64"].contains(where: fm.isExecutableFile(atPath:))
        case .android:
            let adbPath = FaberEnvironment.userAndroidSDKDirectory.appendingPathComponent("platform-tools/adb").path
            return fm.isExecutableFile(atPath: adbPath)
                || ["/opt/homebrew/bin/adb", "/usr/local/bin/adb"].contains(where: fm.isExecutableFile(atPath:))
        case .harmony:
            return fm.fileExists(atPath: "/Applications/DevEco-Studio.app")
        }
    }

    private static func detectLocalToolNames() -> [String] {
        FaberPlatform.allCases.filter { hasLocalTooling(for: $0) }.map(\.rawValue)
    }
}
