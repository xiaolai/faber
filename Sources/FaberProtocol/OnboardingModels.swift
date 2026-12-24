import Foundation

/// Progressive capability readiness tiers for Faber (non-blocking first-run UX).
public enum ReadinessTier: String, Codable, Equatable, Hashable, Sendable, CaseIterable, Comparable {
    case t0AuditReady = "T0_AUDIT_READY"
    case t1WebFast = "T1_WEB_FAST"
    case t2PartialNative = "T2_PARTIAL_NATIVE"
    case t3FullMatrix = "T3_FULL_MATRIX"

    private var rank: Int {
        switch self {
        case .t0AuditReady: 0
        case .t1WebFast: 1
        case .t2PartialNative: 2
        case .t3FullMatrix: 3
        }
    }

    public static func < (lhs: ReadinessTier, rhs: ReadinessTier) -> Bool {
        lhs.rank < rhs.rank
    }
}

/// Honest attestation status separating local VM proofs, remote SSH runners,
/// unconfigured setup states, config errors, degraded runtimes, and hard incompatibilities.
public enum AttestationStatus: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case verifiedLocal = "VERIFIED_LOCAL"
    case verifiedRemote = "VERIFIED_REMOTE"
    case needsSetup = "NEEDS_SETUP"
    case configError = "CONFIG_ERROR"
    case degraded = "DEGRADED"
    case incompatible = "INCOMPATIBLE"
    case unknown = "UNKNOWN"

    public var isHealthy: Bool {
        self == .verifiedLocal || self == .verifiedRemote
    }
}

/// Scope selector for unified 5-layer `faber doctor`.
public enum DoctorLayer: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case all
    case daemon
    case vms
    case lan
    case ai
    case project
}

/// Canonical onboarding workflow steps persisted in `~/.faber/onboarding-state.json`.
public enum OnboardingStepName: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case detectEnvironment = "detect_environment"
    case configureProject = "configure_project"
    case localRuntimes = "local_runtimes"
    case lanRunners = "lan_runners"
    case aiProviders = "ai_providers"
    case healthVerify = "health_verify"
}

/// Lifecycle state for each onboarding step.
public enum OnboardingStepStatus: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case notStarted = "not_started"
    case scanning
    case planned
    case inProgress = "in_progress"
    case completed
    case partial
    case needsAttention = "needs_attention"
    case skippedOptional = "skipped_optional"
    case failed
    case incompatible
}

public struct OnboardingStepState: Codable, Equatable, Sendable {
    public var status: OnboardingStepStatus
    public var completedAt: String?
    public var summary: String?
    public var blockingReason: String?
    public var remediation: String?
    public var ready: [String]?
    public var pending: [String]?
    public var skipped: [String]?
    public var pairedCount: Int?
    public var reason: String?
    public var lastReportId: String?
    public var inputFingerprint: String?
    public var operationId: String?

    public init(
        status: OnboardingStepStatus = .notStarted,
        completedAt: String? = nil,
        summary: String? = nil,
        blockingReason: String? = nil,
        remediation: String? = nil,
        ready: [String]? = nil,
        pending: [String]? = nil,
        skipped: [String]? = nil,
        pairedCount: Int? = nil,
        reason: String? = nil,
        lastReportId: String? = nil,
        inputFingerprint: String? = nil,
        operationId: String? = nil
    ) {
        self.status = status
        self.completedAt = completedAt
        self.summary = summary
        self.blockingReason = blockingReason
        self.remediation = remediation
        self.ready = ready
        self.pending = pending
        self.skipped = skipped
        self.pairedCount = pairedCount
        self.reason = reason
        self.lastReportId = lastReportId
        self.inputFingerprint = inputFingerprint
        self.operationId = operationId
    }
}

/// Tracks resumable provisioning downloads without storing any secrets.
public struct OnboardingDownloadState: Codable, Equatable, Sendable {
    public var id: String
    public var platform: String
    public var state: String
    public var bytesDownloaded: UInt64
    public var totalBytes: UInt64?
    public var speedBps: UInt64?
    public var etaSec: UInt64?
    public var partPath: String?
    public var sha256: String?

    public init(
        id: String,
        platform: String,
        state: String,
        bytesDownloaded: UInt64 = 0,
        totalBytes: UInt64? = nil,
        speedBps: UInt64? = nil,
        etaSec: UInt64? = nil,
        partPath: String? = nil,
        sha256: String? = nil
    ) {
        self.id = id
        self.platform = platform
        self.state = state
        self.bytesDownloaded = bytesDownloaded
        self.totalBytes = totalBytes
        self.speedBps = speedBps
        self.etaSec = etaSec
        self.partPath = partPath
        self.sha256 = sha256
    }
}

/// Persisted onboarding state (`~/.faber/onboarding-state.json`, schemaVersion 1).
/// Never stores credentials, tokens, or raw API keys — only opaque Keychain refs and step summaries.
public struct OnboardingState: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var profile: String
    public var faberVersion: String
    public var updatedAt: String
    public var dismissedBanner: Bool
    public var readinessTier: ReadinessTier
    public var steps: [String: OnboardingStepState]
    public var lastHealthReportId: String?
    public var activeDownloads: [OnboardingDownloadState]
    public var activeProjectPath: String?

    public init(
        schemaVersion: Int = OnboardingState.currentSchemaVersion,
        profile: String = FaberRuntimeProfile.current.kind.rawValue,
        faberVersion: String,
        updatedAt: String = ISO8601DateFormatter().string(from: Date()),
        dismissedBanner: Bool = false,
        readinessTier: ReadinessTier = .t0AuditReady,
        steps: [String: OnboardingStepState] = [:],
        lastHealthReportId: String? = nil,
        activeDownloads: [OnboardingDownloadState] = [],
        activeProjectPath: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.profile = profile
        self.faberVersion = faberVersion
        self.updatedAt = updatedAt
        self.dismissedBanner = dismissedBanner
        self.readinessTier = readinessTier
        self.steps = steps
        self.lastHealthReportId = lastHealthReportId
        self.activeDownloads = activeDownloads
        self.activeProjectPath = activeProjectPath
    }

    public func step(_ name: OnboardingStepName) -> OnboardingStepState {
        steps[name.rawValue] ?? OnboardingStepState()
    }

    public mutating func setStep(_ name: OnboardingStepName, _ state: OnboardingStepState) {
        steps[name.rawValue] = state
    }
}

/// Actionable remediation metadata for agent and human consumers.
public struct AgentRemediation: Codable, Equatable, Sendable {
    public let title: String
    public let command: String?
    public let safeAutoFix: Bool

    public init(title: String, command: String? = nil, safeAutoFix: Bool = false) {
        self.title = title
        self.command = command
        self.safeAutoFix = safeAutoFix
    }
}

/// Typed next-step command recommendation emitted by `faber doctor` and `faber onboard`.
public struct AgentNextAction: Codable, Equatable, Sendable {
    public let id: String
    public let command: String
    public let requiresHuman: Bool
    public let estimatedDownloadBytes: UInt64
    public let safe: Bool
    public let estimatedSeconds: Int?

    public init(
        id: String,
        command: String,
        requiresHuman: Bool = false,
        estimatedDownloadBytes: UInt64 = 0,
        safe: Bool = true,
        estimatedSeconds: Int? = nil
    ) {
        self.id = id
        self.command = command
        self.requiresHuman = requiresHuman
        self.estimatedDownloadBytes = estimatedDownloadBytes
        self.safe = safe
        self.estimatedSeconds = estimatedSeconds
    }
}

/// Standardized JSON envelope shared by `faber onboard ... --json` and `faber doctor --json` extensions.
public struct AgentEnvelope<DataPayload: Codable & Sendable>: Codable, Sendable {
    public let ok: Bool
    public let readinessTier: ReadinessTier
    public let blockingReason: String?
    public let retryable: Bool
    public let exitCode: Int32
    public let summary: String
    public let remediation: AgentRemediation?
    public let nextActions: [AgentNextAction]
    public let data: DataPayload

    public init(
        ok: Bool,
        readinessTier: ReadinessTier,
        blockingReason: String? = nil,
        retryable: Bool = false,
        exitCode: Int32,
        summary: String,
        remediation: AgentRemediation? = nil,
        nextActions: [AgentNextAction] = [],
        data: DataPayload
    ) {
        self.ok = ok
        self.readinessTier = readinessTier
        self.blockingReason = blockingReason
        self.retryable = retryable
        self.exitCode = exitCode
        self.summary = summary
        self.remediation = remediation
        self.nextActions = nextActions
        self.data = data
    }
}
