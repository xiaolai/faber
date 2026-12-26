import Foundation

/// Per-platform diagnostic entry shared by `DoctorReport` v1 (legacy) and v2 (unified 5-layer doctor).
public struct DoctorPlatformReport: Codable, Equatable, Sendable {
    public let platform: FaberPlatform
    public let status: String
    public let transport: String
    public let hostRef: String?
    public let attestationScope: String
    public let verifiedLocalTeardown: Bool
    public let helperVersion: String?
    public let fingerprint: String?
    public let checkedAt: String
    public let passed: [String]
    public let quarantined: [String]
    public let checksPassed: [String]
    public let checksPending: [String]
    public let remediation: String?
    public let cacheHit: Bool
    public let steps: [String]

    public init(
        platform: FaberPlatform,
        status: String,
        transport: String = "local",
        hostRef: String? = nil,
        attestationScope: String = "localCanary",
        verifiedLocalTeardown: Bool = false,
        helperVersion: String? = nil,
        fingerprint: String? = nil,
        checkedAt: String,
        passed: [String] = [],
        quarantined: [String] = [],
        checksPassed: [String]? = nil,
        checksPending: [String]? = nil,
        remediation: String? = nil,
        cacheHit: Bool = false,
        steps: [String] = []
    ) {
        self.platform = platform
        self.status = status
        self.transport = transport
        self.hostRef = hostRef
        self.attestationScope = attestationScope
        self.verifiedLocalTeardown = verifiedLocalTeardown
        self.helperVersion = helperVersion
        self.fingerprint = fingerprint
        self.checkedAt = checkedAt
        self.passed = passed
        self.quarantined = quarantined
        self.checksPassed = checksPassed ?? passed
        self.checksPending = checksPending ?? quarantined
        self.remediation = remediation
        self.cacheHit = cacheHit
        self.steps = steps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        platform = try c.decode(FaberPlatform.self, forKey: .platform)
        status = try c.decode(String.self, forKey: .status)
        transport = try c.decodeIfPresent(String.self, forKey: .transport) ?? "local"
        hostRef = try c.decodeIfPresent(String.self, forKey: .hostRef)
        attestationScope = try c.decodeIfPresent(String.self, forKey: .attestationScope)
            ?? (transport == "ssh" ? "remoteRunner" : "localCanary")
        let passedList = try c.decodeIfPresent([String].self, forKey: .passed) ?? []
        let quarantinedList = try c.decodeIfPresent([String].self, forKey: .quarantined) ?? []
        verifiedLocalTeardown = try c.decodeIfPresent(Bool.self, forKey: .verifiedLocalTeardown)
            ?? (attestationScope == "localCanary"
                && (status == "VERIFIED" || status == "VERIFIED_LOCAL")
                && (passedList.contains("verifiedStop") || passedList.contains("verifiedProcessExit")))
        helperVersion = try c.decodeIfPresent(String.self, forKey: .helperVersion)
        fingerprint = try c.decodeIfPresent(String.self, forKey: .fingerprint)
        checkedAt = try c.decodeIfPresent(String.self, forKey: .checkedAt) ?? ""
        passed = passedList
        quarantined = quarantinedList
        checksPassed = try c.decodeIfPresent([String].self, forKey: .checksPassed) ?? passedList
        checksPending = try c.decodeIfPresent([String].self, forKey: .checksPending) ?? quarantinedList
        remediation = try c.decodeIfPresent(String.self, forKey: .remediation)
        cacheHit = try c.decodeIfPresent(Bool.self, forKey: .cacheHit) ?? false
        steps = try c.decodeIfPresent([String].self, forKey: .steps) ?? []
    }
}

/// Layer 1: Daemon, control/media IPC sockets, SHM orphans, version drift, and state hygiene.
public struct DoctorDaemonLayer: Codable, Equatable, Sendable {
    public let running: Bool
    public let mode: String
    public let cliVersion: String
    public let daemonVersion: String?
    public let versionDrift: Bool
    public let socketHealthy: Bool
    public let mediaSocketHealthy: Bool
    public let shmHealthy: Bool
    public let reviewShmOrphans: Int
    public let writerLeaseOwner: String
    public let workbenchStatePolluted: Bool
    public let workbenchStatePath: String?
    public let staleLocks: Int
    public let artifactsDirExists: Bool
    public let warning: String?
    public let shmFramesSent: UInt64?
    public let shmBytesAvoidedOnSocket: UInt64?
    public let socketFallbackFrames: UInt64?

    public init(
        running: Bool = false,
        mode: String = "local",
        cliVersion: String,
        daemonVersion: String? = nil,
        versionDrift: Bool = false,
        socketHealthy: Bool = false,
        mediaSocketHealthy: Bool = false,
        shmHealthy: Bool = true,
        reviewShmOrphans: Int = 0,
        writerLeaseOwner: String = "none",
        workbenchStatePolluted: Bool = false,
        workbenchStatePath: String? = nil,
        staleLocks: Int = 0,
        artifactsDirExists: Bool = false,
        warning: String? = nil,
        shmFramesSent: UInt64? = nil,
        shmBytesAvoidedOnSocket: UInt64? = nil,
        socketFallbackFrames: UInt64? = nil
    ) {
        self.running = running
        self.mode = mode
        self.cliVersion = cliVersion
        self.daemonVersion = daemonVersion
        self.versionDrift = versionDrift
        self.socketHealthy = socketHealthy
        self.mediaSocketHealthy = mediaSocketHealthy
        self.shmHealthy = shmHealthy
        self.reviewShmOrphans = reviewShmOrphans
        self.writerLeaseOwner = writerLeaseOwner
        self.workbenchStatePolluted = workbenchStatePolluted
        self.workbenchStatePath = workbenchStatePath
        self.staleLocks = staleLocks
        self.artifactsDirExists = artifactsDirExists
        self.warning = warning
        self.shmFramesSent = shmFramesSent
        self.shmBytesAvoidedOnSocket = shmBytesAvoidedOnSocket
        self.socketFallbackFrames = socketFallbackFrames
    }
}

/// Layer 2: Host capacity and local VMs / simulators / emulators / Playwright readiness.
public struct DoctorLocalVMsLayer: Codable, Equatable, Sendable {
    public let hostArch: String
    public let diskFreeBytes: UInt64
    public let memoryCeilingBytes: UInt64
    public let activeVMs: Int
    public let verifiedLocal: [String]
    public let needsSetup: [String]
    public let detectedTools: [String]

    public init(
        hostArch: String = "unknown",
        diskFreeBytes: UInt64 = 0,
        memoryCeilingBytes: UInt64 = 0,
        activeVMs: Int = 0,
        verifiedLocal: [String] = [],
        needsSetup: [String] = [],
        detectedTools: [String] = []
    ) {
        self.hostArch = hostArch
        self.diskFreeBytes = diskFreeBytes
        self.memoryCeilingBytes = memoryCeilingBytes
        self.activeVMs = activeVMs
        self.verifiedLocal = verifiedLocal
        self.needsSetup = needsSetup
        self.detectedTools = detectedTools
    }
}

public struct DoctorWarmHelperSummary: Codable, Equatable, Sendable {
    public let platform: String
    public let status: String
    public let hostRef: String?
    public let version: String?
    public let latencyMs: Int?

    public init(
        platform: String,
        status: String,
        hostRef: String? = nil,
        version: String? = nil,
        latencyMs: Int? = nil
    ) {
        self.platform = platform
        self.status = status
        self.hostRef = hostRef
        self.version = version
        self.latencyMs = latencyMs
    }
}

/// Layer 3: LAN/SSH fleet runners and warm guest helpers.
public struct DoctorLANRunnersLayer: Codable, Equatable, Sendable {
    public let configPath: String
    public let configExists: Bool
    public let configValid: Bool
    public let configError: String?
    public let configured: Int
    public let reachable: Int
    public let warmHelpers: [DoctorWarmHelperSummary]

    public init(
        configPath: String,
        configExists: Bool,
        configValid: Bool = true,
        configError: String? = nil,
        configured: Int = 0,
        reachable: Int = 0,
        warmHelpers: [DoctorWarmHelperSummary] = []
    ) {
        self.configPath = configPath
        self.configExists = configExists
        self.configValid = configValid
        self.configError = configError
        self.configured = configured
        self.reachable = reachable
        self.warmHelpers = warmHelpers
    }
}

public struct DoctorAIProviderSummary: Codable, Equatable, Sendable {
    public let id: String
    public let kind: String
    public let execution: String
    public let reachable: Bool
    public let endpoint: String?
    public let modelCount: Int?

    public init(
        id: String,
        kind: String,
        execution: String,
        reachable: Bool,
        endpoint: String? = nil,
        modelCount: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.execution = execution
        self.reachable = reachable
        self.endpoint = endpoint
        self.modelCount = modelCount
    }
}

/// Layer 4: Optional local/cloud AI providers (core audits/tests run 100% offline without AI).
public struct DoctorAILayer: Codable, Equatable, Sendable {
    public let configured: Int
    public let optional: Bool
    public let status: String
    public let detectedLocal: [DoctorAIProviderSummary]

    public init(
        configured: Int = 0,
        optional: Bool = true,
        status: String = "not_configured",
        detectedLocal: [DoctorAIProviderSummary] = []
    ) {
        self.configured = configured
        self.optional = optional
        self.status = status
        self.detectedLocal = detectedLocal
    }
}

public struct DoctorActiveProjectSummary: Codable, Equatable, Sendable {
    public let path: String
    public let projectId: String?
    public let projectName: String?
    public let loadStatus: String
    public let readyTargets: Int
    public let declaredPlatforms: [String]
    public let quarantined: [String]
    public let warnings: [String]

    public init(
        path: String,
        projectId: String? = nil,
        projectName: String? = nil,
        loadStatus: String,
        readyTargets: Int,
        declaredPlatforms: [String] = [],
        quarantined: [String] = [],
        warnings: [String] = []
    ) {
        self.path = path
        self.projectId = projectId
        self.projectName = projectName
        self.loadStatus = loadStatus
        self.readyTargets = readyTargets
        self.declaredPlatforms = declaredPlatforms
        self.quarantined = quarantined
        self.warnings = warnings
    }
}

public struct DoctorDedupedError: Codable, Equatable, Sendable {
    public let fingerprint: String
    public let code: String
    public let count: Int
    public let title: String
    public let summary: String
    public let lastSeenAt: String
    public let platform: String?

    public init(
        fingerprint: String,
        code: String,
        count: Int,
        title: String,
        summary: String,
        lastSeenAt: String,
        platform: String? = nil
    ) {
        self.fingerprint = fingerprint
        self.code = code
        self.count = count
        self.title = title
        self.summary = summary
        self.lastSeenAt = lastSeenAt
        self.platform = platform
    }
}

/// Layer 5: Active/target project manifest resilience and deduplicated recent errors.
public struct DoctorProjectErrorsLayer: Codable, Equatable, Sendable {
    public let activeProject: DoctorActiveProjectSummary?
    public let recentErrors: [DoctorDedupedError]

    public init(
        activeProject: DoctorActiveProjectSummary? = nil,
        recentErrors: [DoctorDedupedError] = []
    ) {
        self.activeProject = activeProject
        self.recentErrors = recentErrors
    }
}

/// Unified 5-layer snapshot embedded in `DoctorReport` v2.
public struct DoctorLayers: Codable, Equatable, Sendable {
    public let daemonIpcShm: DoctorDaemonLayer?
    public let localVmsAndEmulators: DoctorLocalVMsLayer?
    public let lanRunnersAndHelpers: DoctorLANRunnersLayer?
    public let aiProviders: DoctorAILayer?
    public let projectAndErrors: DoctorProjectErrorsLayer?

    public init(
        daemonIpcShm: DoctorDaemonLayer? = nil,
        localVmsAndEmulators: DoctorLocalVMsLayer? = nil,
        lanRunnersAndHelpers: DoctorLANRunnersLayer? = nil,
        aiProviders: DoctorAILayer? = nil,
        projectAndErrors: DoctorProjectErrorsLayer? = nil
    ) {
        self.daemonIpcShm = daemonIpcShm
        self.localVmsAndEmulators = localVmsAndEmulators
        self.lanRunnersAndHelpers = lanRunnersAndHelpers
        self.aiProviders = aiProviders
        self.projectAndErrors = projectAndErrors
    }
}

/// Record of one safe deterministic repair performed by `faber doctor --fix`.
public struct DoctorFixAction: Codable, Equatable, Sendable {
    public let id: String
    public let description: String
    public let applied: Bool
    public let backupPath: String?

    public init(id: String, description: String, applied: Bool, backupPath: String? = nil) {
        self.id = id
        self.description = description
        self.applied = applied
        self.backupPath = backupPath
    }
}

/// Canonical unified `faber doctor` report (`schemaVersion: 2`), backward-compatible with v1 consumers.
public struct DoctorReport: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 2

    public let schemaVersion: Int
    public let reportId: String
    public let generatedAt: String
    public let ok: Bool
    public let exitCode: Int32
    public let status: String
    public let overallStatus: String
    public let readinessTier: ReadinessTier
    public let scope: String
    public let layer: DoctorLayer
    public let mode: String
    public let workbenchVerified: Bool
    public let checkedAt: String
    public let durationMs: Int
    public let layers: DoctorLayers?
    public let platforms: [DoctorPlatformReport]
    public let transport: String
    public let coverage: [String: Int]
    public let sourceDigests: [String: String]
    public let remediation: [String]
    public let findings: [String]
    public let fixesApplied: [DoctorFixAction]
    public let recommendedActions: [AgentNextAction]

    public init(
        schemaVersion: Int = DoctorReport.currentSchemaVersion,
        reportId: String = DoctorReport.makeReportId(),
        generatedAt: String? = nil,
        ok: Bool,
        exitCode: Int32,
        status: String,
        overallStatus: String? = nil,
        readinessTier: ReadinessTier = .t0AuditReady,
        scope: String = "unifiedDoctorV2",
        layer: DoctorLayer = .all,
        mode: String = "fast",
        workbenchVerified: Bool = false,
        checkedAt: String,
        durationMs: Int = 0,
        layers: DoctorLayers? = nil,
        platforms: [DoctorPlatformReport],
        transport: String,
        coverage: [String: Int],
        sourceDigests: [String: String],
        remediation: [String],
        findings: [String],
        fixesApplied: [DoctorFixAction] = [],
        recommendedActions: [AgentNextAction] = []
    ) {
        self.schemaVersion = schemaVersion
        self.reportId = reportId
        self.generatedAt = generatedAt ?? checkedAt
        self.ok = ok
        self.exitCode = exitCode
        self.status = status
        self.overallStatus = overallStatus ?? status.lowercased()
        self.readinessTier = readinessTier
        self.scope = scope
        self.layer = layer
        self.mode = mode
        self.workbenchVerified = workbenchVerified
        self.checkedAt = checkedAt
        self.durationMs = durationMs
        self.layers = layers
        self.platforms = platforms
        self.transport = transport
        self.coverage = coverage
        self.sourceDigests = sourceDigests
        self.remediation = remediation
        self.findings = findings
        self.fixesApplied = fixesApplied
        self.recommendedActions = recommendedActions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        checkedAt = try c.decode(String.self, forKey: .checkedAt)
        reportId = try c.decodeIfPresent(String.self, forKey: .reportId) ?? Self.makeReportId()
        generatedAt = try c.decodeIfPresent(String.self, forKey: .generatedAt) ?? checkedAt
        ok = try c.decode(Bool.self, forKey: .ok)
        exitCode = try c.decode(Int32.self, forKey: .exitCode)
        status = try c.decode(String.self, forKey: .status)
        overallStatus = try c.decodeIfPresent(String.self, forKey: .overallStatus) ?? status.lowercased()
        readinessTier = try c.decodeIfPresent(ReadinessTier.self, forKey: .readinessTier) ?? .t0AuditReady
        scope = try c.decodeIfPresent(String.self, forKey: .scope) ?? "runtimeCapabilities"
        layer = try c.decodeIfPresent(DoctorLayer.self, forKey: .layer) ?? .all
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? "deep"
        workbenchVerified = try c.decodeIfPresent(Bool.self, forKey: .workbenchVerified) ?? false
        durationMs = try c.decodeIfPresent(Int.self, forKey: .durationMs) ?? 0
        layers = try c.decodeIfPresent(DoctorLayers.self, forKey: .layers)
        platforms = try c.decode([DoctorPlatformReport].self, forKey: .platforms)
        transport = try c.decode(String.self, forKey: .transport)
        coverage = try c.decode([String: Int].self, forKey: .coverage)
        sourceDigests = try c.decode([String: String].self, forKey: .sourceDigests)
        remediation = try c.decode([String].self, forKey: .remediation)
        findings = try c.decode([String].self, forKey: .findings)
        fixesApplied = try c.decodeIfPresent([DoctorFixAction].self, forKey: .fixesApplied) ?? []
        recommendedActions = try c.decodeIfPresent([AgentNextAction].self, forKey: .recommendedActions) ?? []
    }

    public static func makeReportId(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let suffix = String(UUID().uuidString.prefix(6)).lowercased()
        return "dr-\(formatter.string(from: date))-\(suffix)"
    }
}
