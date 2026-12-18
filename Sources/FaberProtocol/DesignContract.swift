import FaberSpecRegistry
import Foundation

// MARK: - Design Contract Constants & Validators

public enum DesignContract {
    public static let version: Int = 1
    public static let maxSafeCounter: Int64 = 9_007_199_254_740_991
    public static let defaultLeaseTTLMs: Int64 = 300_000       // 5 minutes
    public static let maxLeaseTTLMs: Int64 = 1_800_000         // 30 minutes
    public static let defaultJobDeadlineMs: Int64 = 600_000    // 10 minutes

    public static let supportedMCPProtocolVersions: [String] = [
        "2025-06-18",
        "2025-03-26",
    ]
    public static let defaultMCPProtocolVersion: String = "2025-06-18"
    public static let legacyMCPProtocolVersion: String = "2025-03-26"

    /// Negotiates MCP protocol version per MCP 2025-06-18 lifecycle rules.
    /// Returns the requested version only if actually supported by the server;
    /// otherwise returns the server's latest supported version (`2025-06-18`).
    public static func negotiateMCPProtocolVersion(_ requested: String?) -> String {
        guard let requested, !requested.isEmpty else {
            return defaultMCPProtocolVersion
        }
        if supportedMCPProtocolVersions.contains(requested) {
            return requested
        }
        return defaultMCPProtocolVersion
    }

    public static func supportsStructuredOutput(for protocolVersion: String) -> Bool {
        protocolVersion == "2025-06-18"
    }

    /// Matches `^[A-Za-z0-9][A-Za-z0-9._-]{0,95}$` from `20261218-0932-faber-local-design.schema.json`.
    public static func isValidID(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard !bytes.isEmpty, bytes.count <= 96 else { return false }
        guard isASCIIAlphaNum(bytes[0]) else { return false }
        for byte in bytes.dropFirst() {
            if isASCIIAlphaNum(byte) || byte == 0x2E || byte == 0x5F || byte == 0x2D {
                continue
            }
            return false
        }
        return true
    }

    /// Matches `^[0-9a-f]{64}$` (lowercase SHA-256 hex digest).
    public static func isValidDigest(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 64 else { return false }
        for byte in bytes {
            let isDigit = byte >= 0x30 && byte <= 0x39
            let isLowerHex = byte >= 0x61 && byte <= 0x66
            if !isDigit && !isLowerHex { return false }
        }
        return true
    }

    /// Matches `0 <= value <= 9007199254740991` (JS safe integer ceiling).
    public static func isValidCounter(_ value: Int64) -> Bool {
        value >= 0 && value <= maxSafeCounter
    }

    /// Computes a deterministic lowercase 64-char SHA-256 hex digest of any `Encodable` value
    /// using sorted JSON keys and pure-Swift SHA-256 (zero Apple-only dependencies).
    public static func canonicalDigest<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        return PureSwiftSHA256.hexDigest(of: data)
    }

    private static func isASCIIAlphaNum(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39)
            || (byte >= 0x41 && byte <= 0x5A)
            || (byte >= 0x61 && byte <= 0x7A)
    }
}

// MARK: - Build Profiles, Tool Groups & Staged Operation Descriptors

public enum DesignBuildProfile: String, Codable, CaseIterable, Hashable, Sendable {
    case macDesignDisabled = "mac-design-disabled"
    case macDesignPilot = "mac-design-pilot"
    case macDesignEnabled = "mac-design-enabled"
    case offlinePortable = "offline-portable"
}

public enum DesignToolGroup: String, Codable, CaseIterable, Hashable, Sendable {
    case read = "faber_design_read"
    case run = "faber_design_run"
    case source = "faber_design_source"
}

public enum DesignOp: String, Codable, CaseIterable, Hashable, Sendable {
    // faber_design_read (WI-002 active)
    case describe
    case status
    case result
    case evidence

    // faber_design_run (WI-002 active)
    case open
    case capture
    case renew
    case close
    case cancel

    // faber_design_run (staged descriptors for WI-003/004/005/007/008)
    case restore
    case preview
    case compare
    case discard
    case plan
    case verify

    // faber_design_source (staged descriptors for WI-005)
    case apply
    case revert

    public var toolGroup: DesignToolGroup {
        switch self {
        case .describe, .status, .result, .evidence:
            return .read
        case .open, .capture, .renew, .close, .cancel,
             .restore, .preview, .compare, .discard, .plan, .verify:
            return .run
        case .apply, .revert:
            return .source
        }
    }

    public var stage: String {
        switch self {
        case .describe, .status, .result, .evidence, .open, .capture, .renew, .close, .cancel:
            return "wi-002"
        case .restore, .preview, .compare, .discard:
            return "wi-003"
        case .plan, .verify:
            return "wi-005"
        case .apply, .revert:
            return "wi-005-source"
        }
    }

    public var isWI002Enabled: Bool {
        stage == "wi-002"
    }

    /// Single source of truth for operations enabled in each build profile.
    /// Source-write operations (`apply`, `revert`) and unbacked async jobs (`verify`, `plan`)
    /// remain disabled until backed by a real verified production executor that links
    /// `jobId -> runId -> frozen A/B inputs -> per-cell evidence`.
    public static func enabledOps(for profile: DesignBuildProfile) -> Set<DesignOp> {
        switch profile {
        case .macDesignDisabled:
            return []
        case .offlinePortable:
            return [.describe]
        case .macDesignPilot:
            return [.describe, .status, .result, .evidence, .open, .capture, .renew, .close, .cancel]
        case .macDesignEnabled:
            return [.describe, .status, .result, .evidence, .open, .capture, .renew, .close, .cancel]
        }
    }

    public func isEnabled(in profile: DesignBuildProfile) -> Bool {
        Self.enabledOps(for: profile).contains(self)
    }

    public static func enabledToolGroups(for profile: DesignBuildProfile) -> [DesignToolGroup] {
        let enabled = enabledOps(for: profile)
        return DesignToolGroup.allCases.filter { group in
            enabled.contains { $0.toolGroup == group }
        }
    }

    /// Operations that support `--dry-run` / `dryRun: true` zero-mutation preflight.
    public var supportsDryRun: Bool {
        switch self {
        case .describe, .open, .close, .capture:
            return true
        case .status, .result, .evidence, .renew, .cancel,
             .restore, .preview, .compare, .discard, .verify, .plan, .apply, .revert:
            return false
        }
    }

    public var isReadOnly: Bool {
        toolGroup == .read
    }

    public var isIdempotent: Bool {
        switch self {
        case .describe, .status, .result, .evidence, .cancel:
            return true
        default:
            return false
        }
    }

    public var isDestructive: Bool {
        switch self {
        case .discard, .apply, .revert:
            return true
        default:
            return false
        }
    }

    /// Short control-plane operations that must never block behind slow build/verify jobs.
    public var isFastControlPath: Bool {
        switch self {
        case .describe, .status, .result, .evidence, .cancel:
            return true
        default:
            return false
        }
    }

    public var sensitivity: String {
        switch self {
        case .describe, .status, .result, .evidence:
            return "none"
        case .apply, .revert:
            return "source-write"
        default:
            return "session"
        }
    }

    public var defaultTimeoutMs: Int {
        switch self {
        case .describe, .status, .result, .evidence, .renew, .close, .cancel:
            return 5_000
        case .open, .restore, .capture, .preview, .compare, .discard:
            return 30_000
        case .plan, .verify, .apply, .revert:
            return 600_000
        }
    }

    public var preconditions: [String] {
        switch self {
        case .describe:
            return []
        case .status:
            return ["projectId or session"]
        case .result:
            return ["projectId", "jobId or operationId"]
        case .evidence:
            return ["session or evidenceId"]
        case .open:
            return ["projectId", "operationId", "ownerId", "writerId"]
        case .capture:
            return ["projectId", "operationId", "session", "writerId", "epoch", "leaseGeneration", "baseRevision",
                    "running manifest target bound at open or a registered session frame"]
        case .renew:
            return ["projectId", "operationId", "session", "writerId", "epoch", "leaseGeneration"]
        case .close:
            return ["projectId", "operationId", "session", "writerId", "epoch", "leaseGeneration"]
        case .cancel:
            return ["projectId", "operationId", "jobId"]
        case .restore:
            return ["active session lease", "sceneDigest", "WI-003 runtime enabled"]
        case .preview:
            return ["active session lease", "baseRevision", "binding", "points", "WI-003/004 enabled"]
        case .compare:
            return ["active session lease", "immutable baseline and candidate captures", "WI-003/004 enabled"]
        case .discard:
            return ["active session lease", "WI-003/004 enabled"]
        case .plan:
            return ["active session lease", "candidate revision or patch digest", "WI-005 enabled"]
        case .verify:
            return ["projectId", "operationId", "suite or candidate patch", "WI-005/008 enabled"]
        case .apply:
            return ["verified cold receipt", "expectedSourceDigest", "explicit project write authorization"]
        case .revert:
            return ["original apply receipt", "current source digest", "explicit project write authorization"]
        }
    }

    public static func descriptors(for profile: DesignBuildProfile) -> [DesignOpDescriptor] {
        switch profile {
        case .macDesignDisabled:
            return []
        case .offlinePortable:
            return [DesignOp.describe.descriptor(enabled: true)]
        case .macDesignPilot, .macDesignEnabled:
            return DesignOp.allCases.map { $0.descriptor(enabled: $0.isEnabled(in: profile)) }
        }
    }

    public func descriptor(enabled: Bool) -> DesignOpDescriptor {
        DesignOpDescriptor(
            op: self,
            tool: toolGroup,
            stage: stage,
            enabled: enabled,
            readOnly: isReadOnly,
            idempotent: isIdempotent,
            destructive: isDestructive,
            sensitivity: sensitivity,
            defaultTimeoutMs: defaultTimeoutMs,
            preconditions: preconditions
        )
    }
}

public struct DesignOpDescriptor: Codable, Hashable, Sendable {
    public let op: DesignOp
    public let tool: DesignToolGroup
    public let stage: String
    public let enabled: Bool
    public let readOnly: Bool
    public let idempotent: Bool
    public let destructive: Bool
    public let sensitivity: String
    public let defaultTimeoutMs: Int
    public let preconditions: [String]

    public init(
        op: DesignOp,
        tool: DesignToolGroup,
        stage: String,
        enabled: Bool,
        readOnly: Bool,
        idempotent: Bool,
        destructive: Bool,
        sensitivity: String,
        defaultTimeoutMs: Int,
        preconditions: [String]
    ) {
        self.op = op
        self.tool = tool
        self.stage = stage
        self.enabled = enabled
        self.readOnly = readOnly
        self.idempotent = idempotent
        self.destructive = destructive
        self.sensitivity = sensitivity
        self.defaultTimeoutMs = defaultTimeoutMs
        self.preconditions = preconditions
    }
}

// MARK: - Failure Codes, Retry Policies & Exit Codes

public enum DesignRetryPolicy: String, Codable, CaseIterable, Hashable, Sendable {
    case refresh
    case reconcile
    case never
    case backoff
}

public enum DesignFailureCode: String, Codable, CaseIterable, Hashable, Sendable {
    case staleBase = "STALE_BASE"
    case outcomeUnknown = "OUTCOME_UNKNOWN"
    case unsupported = "UNSUPPORTED"
    case idConflict = "ID_CONFLICT"
    case busy = "BUSY"
    case incomparable = "INCOMPARABLE"
    case invalidInput = "INVALID_INPUT"
    case missingEvidence = "MISSING_EVIDENCE"
    case notFound = "NOT_FOUND"
    case unauthorized = "UNAUTHORIZED"
    case expiredLease = "EXPIRED_LEASE"
    case sessionFrozen = "SESSION_FROZEN"
    case daemonUnavailable = "DAEMON_UNAVAILABLE"

    public var retryPolicy: DesignRetryPolicy {
        switch self {
        case .staleBase:
            return .refresh
        case .outcomeUnknown, .sessionFrozen:
            return .reconcile
        case .busy, .daemonUnavailable:
            return .backoff
        case .unsupported, .idConflict, .incomparable, .invalidInput,
             .missingEvidence, .notFound, .unauthorized, .expiredLease:
            return .never
        }
    }

    /// Strict CLI exit-code mapping from WI-002 contract:
    /// - 0: semantic success / async accepted
    /// - 1: check failed / state conflict
    /// - 2: input error
    /// - 3: missing evidence / runtime environment / unsupported
    /// - 5: runtime error / OUTCOME_UNKNOWN / SESSION_FROZEN
    public var exitCode: Int32 {
        switch self {
        case .staleBase, .idConflict, .busy, .incomparable, .expiredLease, .unauthorized:
            return 1
        case .invalidInput:
            return 2
        case .missingEvidence, .unsupported, .notFound, .daemonUnavailable:
            return 3
        case .outcomeUnknown, .sessionFrozen:
            return 5
        }
    }

    /// Subset of error codes permitted by the pilot single-operation preview schema.
    public var isPilotSchemaCode: Bool {
        switch self {
        case .staleBase, .outcomeUnknown, .unsupported, .idConflict, .busy, .incomparable:
            return true
        default:
            return false
        }
    }
}

public enum DesignContractError: Error, LocalizedError, Equatable, Sendable {
    case domain(
        code: DesignFailureCode,
        message: String,
        hint: String? = nil,
        operationId: String? = nil,
        session: String? = nil,
        epoch: Int64? = nil,
        jobId: String? = nil
    )

    public var code: DesignFailureCode {
        switch self {
        case .domain(let code, _, _, _, _, _, _): return code
        }
    }

    public var retry: DesignRetryPolicy { code.retryPolicy }
    public var exitCode: Int32 { code.exitCode }

    public var errorDescription: String? {
        switch self {
        case .domain(_, let message, _, _, _, _, _): return message
        }
    }

    public func toReceipt(op: DesignOp) -> DesignReceipt {
        switch self {
        case .domain(let code, let message, let hint, let operationId, let session, let epoch, let jobId):
            return DesignReceipt(
                version: DesignContract.version,
                op: op,
                status: "error",
                verified: false,
                exitCode: code.exitCode,
                operationId: operationId,
                session: session,
                epoch: epoch,
                jobId: jobId,
                code: code,
                retry: code.retryPolicy,
                message: message,
                hint: hint
            )
        }
    }
}

// MARK: - Evidence, Jobs & Lease Records

public enum DesignEvidenceKind: String, Codable, CaseIterable, Hashable, Sendable {
    case preview
    case warm
    case cold
}

public enum DesignJobState: String, Codable, CaseIterable, Hashable, Sendable {
    case queued
    case running
    case cancelling
    case reconciling
    case succeeded
    case failed
    case cancelledBeforeDispatch = "cancelled_before_dispatch"
    case cancelled
    case outcomeUnknown = "outcome_unknown"

    public var isTerminal: Bool {
        switch self {
        case .succeeded, .failed, .cancelledBeforeDispatch, .cancelled, .outcomeUnknown:
            return true
        case .queued, .running, .cancelling, .reconciling:
            return false
        }
    }
}

public enum DesignPreviewNextAction: String, Codable, CaseIterable, Hashable, Sendable {
    case compare
    case plan
    case discard
}

public struct DesignLease: Codable, Hashable, Sendable {
    public let session: String
    public let projectId: String
    public let targetId: String?
    public let ownerId: String
    public let writerId: String
    public let epoch: Int64
    public let leaseGeneration: Int64
    public let expiresAt: Int64
    public let revision: Int64
    public let sceneDigest: String?
    public let sourceDigest: String?
    public let buildId: String?
    public let frozen: Bool
    public let closed: Bool

    public init(
        session: String,
        projectId: String,
        targetId: String? = nil,
        ownerId: String,
        writerId: String,
        epoch: Int64,
        leaseGeneration: Int64,
        expiresAt: Int64,
        revision: Int64,
        sceneDigest: String? = nil,
        sourceDigest: String? = nil,
        buildId: String? = nil,
        frozen: Bool = false,
        closed: Bool = false
    ) {
        self.session = session
        self.projectId = projectId
        self.targetId = targetId
        self.ownerId = ownerId
        self.writerId = writerId
        self.epoch = epoch
        self.leaseGeneration = leaseGeneration
        self.expiresAt = expiresAt
        self.revision = revision
        self.sceneDigest = sceneDigest
        self.sourceDigest = sourceDigest
        self.buildId = buildId
        self.frozen = frozen
        self.closed = closed
    }
}

public struct DesignEvidenceRecord: Codable, Hashable, Sendable {
    public let id: String
    public let sessionId: String
    public let revision: Int64
    public let kind: DesignEvidenceKind
    public let sceneDigest: String?
    public let sourceDigest: String?
    public let buildId: String?
    public let frameDigest: String?
    public let receiptDigest: String?
    public let verified: Bool
    public let expired: Bool

    public init(
        id: String,
        sessionId: String,
        revision: Int64,
        kind: DesignEvidenceKind,
        sceneDigest: String?,
        sourceDigest: String?,
        buildId: String?,
        frameDigest: String?,
        receiptDigest: String?,
        verified: Bool,
        expired: Bool = false
    ) throws {
        if verified {
            guard kind == .cold,
                  let r = receiptDigest, DesignContract.isValidDigest(r),
                  let f = frameDigest, DesignContract.isValidDigest(f),
                  let b = buildId, DesignContract.isValidID(b),
                  let s = sceneDigest, DesignContract.isValidDigest(s)
            else {
                throw DesignContractError.domain(
                    code: .invalidInput,
                    message: "Only 'cold' evidence with non-null receiptDigest, frameDigest, buildId, and sceneDigest may set verified=true."
                )
            }
        }
        self.id = id
        self.sessionId = sessionId
        self.revision = revision
        self.kind = kind
        self.sceneDigest = sceneDigest
        self.sourceDigest = sourceDigest
        self.buildId = buildId
        self.frameDigest = frameDigest
        self.receiptDigest = receiptDigest
        self.verified = verified
        self.expired = expired
    }
}

public struct DesignJobSnapshot: Codable, Hashable, Sendable {
    public let jobId: String
    public let projectId: String
    public let operationId: String
    public let inputDigest: String
    public let state: DesignJobState
    public let deadline: Int64
    public let cancelRequested: Bool
    public let effect: String?
    public let resultDigest: String?

    public init(
        jobId: String,
        projectId: String,
        operationId: String,
        inputDigest: String,
        state: DesignJobState,
        deadline: Int64,
        cancelRequested: Bool,
        effect: String? = nil,
        resultDigest: String? = nil
    ) {
        self.jobId = jobId
        self.projectId = projectId
        self.operationId = operationId
        self.inputDigest = inputDigest
        self.state = state
        self.deadline = deadline
        self.cancelRequested = cancelRequested
        self.effect = effect
        self.resultDigest = resultDigest
    }
}

// MARK: - Strict Pilot Preview Schema Types (20261218-0932-faber-local-design.schema.json)

public struct DesignPreviewRequest: Codable, Hashable, Sendable {
    public static let allowedBinding = "export.header.gap"
    public static let allowedPoints: Set<Int> = [4, 8, 12]

    public let version: Int
    public let op: String
    public let operationId: String
    public let session: String
    public let epoch: Int64
    public let writerId: String
    public let leaseGeneration: Int64
    public let sceneDigest: String
    public let baseRevision: Int64
    public let sourceDigest: String
    public let buildId: String
    public let binding: String
    public let points: Int

    public init(
        version: Int = DesignContract.version,
        op: String = "preview",
        operationId: String,
        session: String,
        epoch: Int64,
        writerId: String,
        leaseGeneration: Int64,
        sceneDigest: String,
        baseRevision: Int64,
        sourceDigest: String,
        buildId: String,
        binding: String,
        points: Int
    ) throws {
        guard version == DesignContract.version else {
            throw DesignContractError.domain(code: .invalidInput, message: "Unsupported design contract version \(version).")
        }
        guard op == "preview" else {
            throw DesignContractError.domain(code: .invalidInput, message: "Expected op 'preview', got '\(op)'.")
        }
        guard DesignContract.isValidID(operationId),
              DesignContract.isValidID(session),
              DesignContract.isValidID(writerId),
              DesignContract.isValidID(buildId)
        else {
            throw DesignContractError.domain(code: .invalidInput, message: "Invalid identifier format in preview request.")
        }
        guard DesignContract.isValidCounter(epoch),
              DesignContract.isValidCounter(leaseGeneration),
              DesignContract.isValidCounter(baseRevision)
        else {
            throw DesignContractError.domain(code: .invalidInput, message: "Counter out of safe integer range [0, \(DesignContract.maxSafeCounter)].")
        }
        guard DesignContract.isValidDigest(sceneDigest),
              DesignContract.isValidDigest(sourceDigest)
        else {
            throw DesignContractError.domain(code: .invalidInput, message: "Digest must be 64 lowercase hex characters.")
        }
        guard binding == Self.allowedBinding else {
            throw DesignContractError.domain(code: .invalidInput, message: "Unsupported binding '\(binding)'; expected '\(Self.allowedBinding)'.")
        }
        guard Self.allowedPoints.contains(points) else {
            throw DesignContractError.domain(code: .invalidInput, message: "Invalid points '\(points)'; allowed values are 4, 8, 12.")
        }
        self.version = version
        self.op = op
        self.operationId = operationId
        self.session = session
        self.epoch = epoch
        self.writerId = writerId
        self.leaseGeneration = leaseGeneration
        self.sceneDigest = sceneDigest
        self.baseRevision = baseRevision
        self.sourceDigest = sourceDigest
        self.buildId = buildId
        self.binding = binding
        self.points = points
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(
            version: c.decode(Int.self, forKey: .version),
            op: c.decode(String.self, forKey: .op),
            operationId: c.decode(String.self, forKey: .operationId),
            session: c.decode(String.self, forKey: .session),
            epoch: c.decode(Int64.self, forKey: .epoch),
            writerId: c.decode(String.self, forKey: .writerId),
            leaseGeneration: c.decode(Int64.self, forKey: .leaseGeneration),
            sceneDigest: c.decode(String.self, forKey: .sceneDigest),
            baseRevision: c.decode(Int64.self, forKey: .baseRevision),
            sourceDigest: c.decode(String.self, forKey: .sourceDigest),
            buildId: c.decode(String.self, forKey: .buildId),
            binding: c.decode(String.self, forKey: .binding),
            points: c.decode(Int.self, forKey: .points)
        )
    }
}

public struct DesignPreviewReceipt: Codable, Hashable, Sendable {
    public let version: Int
    public let operationId: String
    public let session: String
    public let epoch: Int64
    public let writerId: String
    public let leaseGeneration: Int64
    public let status: String
    public let revision: Int64
    public let frameDigest: String
    public let verified: Bool
    public let next: DesignPreviewNextAction

    public init(
        version: Int = DesignContract.version,
        operationId: String,
        session: String,
        epoch: Int64,
        writerId: String,
        leaseGeneration: Int64,
        status: String = "previewed",
        revision: Int64,
        frameDigest: String,
        verified: Bool = false,
        next: DesignPreviewNextAction
    ) throws {
        guard version == DesignContract.version else {
            throw DesignContractError.domain(code: .invalidInput, message: "Unsupported design contract version \(version).")
        }
        guard status == "previewed" else {
            throw DesignContractError.domain(code: .invalidInput, message: "Preview receipt status must be 'previewed'.")
        }
        guard verified == false else {
            throw DesignContractError.domain(code: .invalidInput, message: "Live preview receipts must always have verified=false.")
        }
        guard DesignContract.isValidID(operationId),
              DesignContract.isValidID(session),
              DesignContract.isValidID(writerId)
        else {
            throw DesignContractError.domain(code: .invalidInput, message: "Invalid identifier in preview receipt.")
        }
        guard DesignContract.isValidCounter(epoch),
              DesignContract.isValidCounter(leaseGeneration),
              DesignContract.isValidCounter(revision)
        else {
            throw DesignContractError.domain(code: .invalidInput, message: "Counter out of safe integer range in preview receipt.")
        }
        guard DesignContract.isValidDigest(frameDigest) else {
            throw DesignContractError.domain(code: .invalidInput, message: "Invalid frameDigest in preview receipt.")
        }
        self.version = version
        self.operationId = operationId
        self.session = session
        self.epoch = epoch
        self.writerId = writerId
        self.leaseGeneration = leaseGeneration
        self.status = status
        self.revision = revision
        self.frameDigest = frameDigest
        self.verified = verified
        self.next = next
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(
            version: c.decode(Int.self, forKey: .version),
            operationId: c.decode(String.self, forKey: .operationId),
            session: c.decode(String.self, forKey: .session),
            epoch: c.decode(Int64.self, forKey: .epoch),
            writerId: c.decode(String.self, forKey: .writerId),
            leaseGeneration: c.decode(Int64.self, forKey: .leaseGeneration),
            status: c.decode(String.self, forKey: .status),
            revision: c.decode(Int64.self, forKey: .revision),
            frameDigest: c.decode(String.self, forKey: .frameDigest),
            verified: c.decode(Bool.self, forKey: .verified),
            next: c.decode(DesignPreviewNextAction.self, forKey: .next)
        )
    }
}

public struct DesignFailure: Error, Codable, Hashable, Sendable {
    public let version: Int
    public let operationId: String
    public let session: String
    public let epoch: Int64
    public let status: String
    public let verified: Bool
    public let code: DesignFailureCode
    public let retry: DesignRetryPolicy

    public init(
        version: Int = DesignContract.version,
        operationId: String,
        session: String,
        epoch: Int64,
        status: String = "error",
        verified: Bool = false,
        code: DesignFailureCode,
        retry: DesignRetryPolicy? = nil
    ) throws {
        let resolvedRetry = retry ?? code.retryPolicy
        guard version == DesignContract.version else {
            throw DesignContractError.domain(code: .invalidInput, message: "Unsupported design contract version \(version).")
        }
        guard status == "error" else {
            throw DesignContractError.domain(code: .invalidInput, message: "Failure status must be 'error'.")
        }
        guard verified == false else {
            throw DesignContractError.domain(code: .invalidInput, message: "Failure verified flag must be false.")
        }
        guard code.isPilotSchemaCode else {
            throw DesignContractError.domain(code: .invalidInput, message: "Failure code '\(code.rawValue)' is outside the pilot schema enum.")
        }
        guard resolvedRetry == code.retryPolicy else {
            throw DesignContractError.domain(
                code: .invalidInput,
                message: "Mismatched retry policy '\(resolvedRetry.rawValue)' for code '\(code.rawValue)'; expected '\(code.retryPolicy.rawValue)'."
            )
        }
        guard DesignContract.isValidID(operationId), DesignContract.isValidID(session) else {
            throw DesignContractError.domain(code: .invalidInput, message: "Invalid identifier in failure receipt.")
        }
        guard DesignContract.isValidCounter(epoch) else {
            throw DesignContractError.domain(code: .invalidInput, message: "Invalid epoch counter in failure receipt.")
        }
        self.version = version
        self.operationId = operationId
        self.session = session
        self.epoch = epoch
        self.status = status
        self.verified = verified
        self.code = code
        self.retry = resolvedRetry
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(
            version: c.decode(Int.self, forKey: .version),
            operationId: c.decode(String.self, forKey: .operationId),
            session: c.decode(String.self, forKey: .session),
            epoch: c.decode(Int64.self, forKey: .epoch),
            status: c.decode(String.self, forKey: .status),
            verified: c.decode(Bool.self, forKey: .verified),
            code: c.decode(DesignFailureCode.self, forKey: .code),
            retry: c.decode(DesignRetryPolicy.self, forKey: .retry)
        )
    }
}

// MARK: - Unified Design Request & Receipt Envelopes

public struct DesignRequest: Codable, Hashable, Sendable {
    public let version: Int
    public let op: DesignOp
    public let projectId: String?
    public let operationId: String?
    public let session: String?
    public let targetId: String?
    public let ownerId: String?
    public let writerId: String?
    public let epoch: Int64?
    public let leaseGeneration: Int64?
    public let baseRevision: Int64?
    public let ttlMs: Int64?
    public let sceneDigest: String?
    public let sourceDigest: String?
    public let buildId: String?
    public let frameDigest: String?
    public let receiptDigest: String?
    public let evidenceId: String?
    public let evidenceKind: DesignEvidenceKind?
    public let jobId: String?
    public let targetOperationId: String?
    public let binding: String?
    public let points: Int?
    public let suite: String?
    public let baseline: String?
    public let candidate: String?
    public let dryRun: Bool?
    public let limit: Int?
    public let offset: Int?
    public let profile: DesignBuildProfile?

    public init(
        version: Int = DesignContract.version,
        op: DesignOp,
        projectId: String? = nil,
        operationId: String? = nil,
        session: String? = nil,
        targetId: String? = nil,
        ownerId: String? = nil,
        writerId: String? = nil,
        epoch: Int64? = nil,
        leaseGeneration: Int64? = nil,
        baseRevision: Int64? = nil,
        ttlMs: Int64? = nil,
        sceneDigest: String? = nil,
        sourceDigest: String? = nil,
        buildId: String? = nil,
        frameDigest: String? = nil,
        receiptDigest: String? = nil,
        evidenceId: String? = nil,
        evidenceKind: DesignEvidenceKind? = nil,
        jobId: String? = nil,
        targetOperationId: String? = nil,
        binding: String? = nil,
        points: Int? = nil,
        suite: String? = nil,
        baseline: String? = nil,
        candidate: String? = nil,
        dryRun: Bool? = nil,
        limit: Int? = nil,
        offset: Int? = nil,
        profile: DesignBuildProfile? = nil
    ) throws {
        guard version == DesignContract.version else {
            throw DesignContractError.domain(code: .invalidInput, message: "Unsupported design contract version \(version); expected \(DesignContract.version).")
        }
        let ids: [(String, String?)] = [
            ("projectId", projectId), ("operationId", operationId), ("session", session),
            ("targetId", targetId), ("ownerId", ownerId), ("writerId", writerId),
            ("buildId", buildId), ("evidenceId", evidenceId), ("jobId", jobId),
            ("targetOperationId", targetOperationId), ("suite", suite),
            ("baseline", baseline), ("candidate", candidate),
        ]
        for (name, value) in ids {
            if let value, !DesignContract.isValidID(value) {
                throw DesignContractError.domain(code: .invalidInput, message: "Invalid \(name) '\(value)': must match ^[A-Za-z0-9][A-Za-z0-9._-]{0,95}$.")
            }
        }
        let digests: [(String, String?)] = [
            ("sceneDigest", sceneDigest), ("sourceDigest", sourceDigest),
            ("frameDigest", frameDigest), ("receiptDigest", receiptDigest),
        ]
        for (name, value) in digests {
            if let value, !DesignContract.isValidDigest(value) {
                throw DesignContractError.domain(code: .invalidInput, message: "Invalid \(name): expected 64 lowercase hex characters.")
            }
        }
        let counters: [(String, Int64?)] = [
            ("epoch", epoch), ("leaseGeneration", leaseGeneration), ("baseRevision", baseRevision),
        ]
        for (name, value) in counters {
            if let value, !DesignContract.isValidCounter(value) {
                throw DesignContractError.domain(code: .invalidInput, message: "Counter \(name) out of safe integer range [0, \(DesignContract.maxSafeCounter)].")
            }
        }
        if let ttlMs, ttlMs <= 0 || ttlMs > DesignContract.maxLeaseTTLMs {
            throw DesignContractError.domain(code: .invalidInput, message: "ttlMs must be in 1...\(DesignContract.maxLeaseTTLMs).")
        }
        if let limit, !(1...500).contains(limit) {
            throw DesignContractError.domain(code: .invalidInput, message: "limit must be in 1...500.")
        }
        if let offset, offset < 0 {
            throw DesignContractError.domain(code: .invalidInput, message: "offset must be >= 0.")
        }
        if dryRun == true, !op.supportsDryRun {
            if !op.isEnabled(in: .macDesignEnabled) {
                throw DesignContractError.domain(
                    code: .unsupported,
                    message: "Operation '\(op.rawValue)' is disabled in this build and does not support --dry-run.",
                    hint: "Inspect enabled operations with 'faber design describe --json'.",
                    operationId: operationId,
                    session: session,
                    epoch: epoch
                )
            }
            throw DesignContractError.domain(
                code: .invalidInput,
                message: "Operation '\(op.rawValue)' does not support --dry-run.",
                hint: "Dry-run is supported for: describe, open, close, capture.",
                operationId: operationId,
                session: session,
                epoch: epoch
            )
        }

        self.version = version
        self.op = op
        self.projectId = projectId
        self.operationId = operationId
        self.session = session
        self.targetId = targetId
        self.ownerId = ownerId
        self.writerId = writerId
        self.epoch = epoch
        self.leaseGeneration = leaseGeneration
        self.baseRevision = baseRevision
        self.ttlMs = ttlMs
        self.sceneDigest = sceneDigest
        self.sourceDigest = sourceDigest
        self.buildId = buildId
        self.frameDigest = frameDigest
        self.receiptDigest = receiptDigest
        self.evidenceId = evidenceId
        self.evidenceKind = evidenceKind
        self.jobId = jobId
        self.targetOperationId = targetOperationId
        self.binding = binding
        self.points = points
        self.suite = suite
        self.baseline = baseline
        self.candidate = candidate
        self.dryRun = dryRun
        self.limit = limit
        self.offset = offset
        self.profile = profile
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(
            version: c.decodeIfPresent(Int.self, forKey: .version) ?? DesignContract.version,
            op: c.decode(DesignOp.self, forKey: .op),
            projectId: c.decodeIfPresent(String.self, forKey: .projectId),
            operationId: c.decodeIfPresent(String.self, forKey: .operationId),
            session: c.decodeIfPresent(String.self, forKey: .session),
            targetId: c.decodeIfPresent(String.self, forKey: .targetId),
            ownerId: c.decodeIfPresent(String.self, forKey: .ownerId),
            writerId: c.decodeIfPresent(String.self, forKey: .writerId),
            epoch: c.decodeIfPresent(Int64.self, forKey: .epoch),
            leaseGeneration: c.decodeIfPresent(Int64.self, forKey: .leaseGeneration),
            baseRevision: c.decodeIfPresent(Int64.self, forKey: .baseRevision),
            ttlMs: c.decodeIfPresent(Int64.self, forKey: .ttlMs),
            sceneDigest: c.decodeIfPresent(String.self, forKey: .sceneDigest),
            sourceDigest: c.decodeIfPresent(String.self, forKey: .sourceDigest),
            buildId: c.decodeIfPresent(String.self, forKey: .buildId),
            frameDigest: c.decodeIfPresent(String.self, forKey: .frameDigest),
            receiptDigest: c.decodeIfPresent(String.self, forKey: .receiptDigest),
            evidenceId: c.decodeIfPresent(String.self, forKey: .evidenceId),
            evidenceKind: c.decodeIfPresent(DesignEvidenceKind.self, forKey: .evidenceKind),
            jobId: c.decodeIfPresent(String.self, forKey: .jobId),
            targetOperationId: c.decodeIfPresent(String.self, forKey: .targetOperationId),
            binding: c.decodeIfPresent(String.self, forKey: .binding),
            points: c.decodeIfPresent(Int.self, forKey: .points),
            suite: c.decodeIfPresent(String.self, forKey: .suite),
            baseline: c.decodeIfPresent(String.self, forKey: .baseline),
            candidate: c.decodeIfPresent(String.self, forKey: .candidate),
            dryRun: c.decodeIfPresent(Bool.self, forKey: .dryRun),
            limit: c.decodeIfPresent(Int.self, forKey: .limit),
            offset: c.decodeIfPresent(Int.self, forKey: .offset),
            profile: c.decodeIfPresent(DesignBuildProfile.self, forKey: .profile)
        )
    }

    public func normalizedRequestDigest() throws -> String {
        try DesignContract.canonicalDigest(self)
    }

    public func validateDryRun() throws {
        guard dryRun == true else { return }
        guard op.supportsDryRun else {
            let code: DesignFailureCode = op.isEnabled(in: .macDesignEnabled) ? .invalidInput : .unsupported
            throw DesignContractError.domain(
                code: code,
                message: "Operation '\(op.rawValue)' does not support --dry-run.",
                operationId: operationId,
                session: session,
                epoch: epoch
            )
        }
    }
}

public struct DesignResourceBudgetMetadata: Codable, Hashable, Sendable {
    public let memoryCeilingBytes: UInt64
    public let usedMemoryBytes: UInt64
    public let availableMemoryBytes: UInt64
    public let activeHeavyVMs: Int
    public let canAdmit: Bool
    public let reason: String?

    public init(
        memoryCeilingBytes: UInt64,
        usedMemoryBytes: UInt64,
        availableMemoryBytes: UInt64,
        activeHeavyVMs: Int,
        canAdmit: Bool,
        reason: String? = nil
    ) {
        self.memoryCeilingBytes = memoryCeilingBytes
        self.usedMemoryBytes = usedMemoryBytes
        self.availableMemoryBytes = availableMemoryBytes
        self.activeHeavyVMs = activeHeavyVMs
        self.canAdmit = canAdmit
        self.reason = reason
    }
}

public struct DesignWebSuiteTargetDescriptor: Codable, Hashable, Sendable {
    public let targetId: String
    public let product: String
    public let driver: String
    public let remediation: String

    public init(targetId: String, product: String, driver: String, remediation: String) {
        self.targetId = targetId
        self.product = product
        self.driver = driver
        self.remediation = remediation
    }
}

public struct DesignWebSuiteDescriptor: Codable, Hashable, Sendable {
    public let suite: String
    public let targets: [DesignWebSuiteTargetDescriptor]
    public let scenes: [String]
    public let viewportCSS: [Int]
    public let requiredCellCount: Int
    public let requiredCaptureCount: Int
    public let exitCodes: [String: Int32]
    public let recoveryHints: [String: String]

    public static let webDesktop = DesignWebSuiteDescriptor(
        suite: "web-desktop",
        targets: [
            DesignWebSuiteTargetDescriptor(
                targetId: "web-safari",
                product: "safari",
                driver: "safaridriver",
                remediation: "Inside the isolated macOS guest, enable Safari WebDriver with `safaridriver --enable`."
            ),
            DesignWebSuiteTargetDescriptor(
                targetId: "web-chrome",
                product: "chrome",
                driver: "chromedriver",
                remediation: "Install Google Chrome stable and matching `chromedriver` inside the isolated macOS guest."
            ),
            DesignWebSuiteTargetDescriptor(
                targetId: "web-firefox",
                product: "firefox",
                driver: "geckodriver",
                remediation: "Install Mozilla Firefox stable and matching `geckodriver` inside the isolated macOS guest."
            ),
        ],
        scenes: ["list", "filter-dialog"],
        viewportCSS: [1024, 720],
        requiredCellCount: 6,
        requiredCaptureCount: 12,
        exitCodes: [
            "allPass": 0,
            "confirmedFailure": 1,
            "invalidInput": 2,
            "incompleteOrMissingEnv": 3,
            "outcomeUnknown": 5,
        ],
        recoveryHints: [
            "safariPermission": "Run `safaridriver --enable` inside the isolated macOS guest; never open the host user's daily Safari.",
            "driverMissing": "Install the matching browser stable release and W3C WebDriver binary inside the isolated macOS guest.",
            "versionDrift": "Re-align browser/driver versions or freeze a new web-desktop suite baseline and re-run all 6 cells.",
            "unreachableViewport": "Increase isolated guest display resolution to reach 1024x720 CSS viewport and retry.",
            "outcomeUnknown": "Query `faber design result --job-id <id>` and reconcile before re-running.",
        ]
    )

    public init(
        suite: String,
        targets: [DesignWebSuiteTargetDescriptor],
        scenes: [String],
        viewportCSS: [Int],
        requiredCellCount: Int,
        requiredCaptureCount: Int,
        exitCodes: [String: Int32],
        recoveryHints: [String: String]
    ) {
        self.suite = suite
        self.targets = targets
        self.scenes = scenes
        self.viewportCSS = viewportCSS
        self.requiredCellCount = requiredCellCount
        self.requiredCaptureCount = requiredCaptureCount
        self.exitCodes = exitCodes
        self.recoveryHints = recoveryHints
    }
}

public struct DesignReceipt: Codable, Hashable, Sendable {
    public let version: Int
    public let op: DesignOp
    public let status: String
    public let verified: Bool
    public let exitCode: Int32
    public let operationId: String?
    public let session: String?
    public let projectId: String?
    public let targetId: String?
    public let ownerId: String?
    public let writerId: String?
    public let epoch: Int64?
    public let leaseGeneration: Int64?
    public let expiresAt: Int64?
    public let revision: Int64?
    public let jobId: String?
    public let job: DesignJobSnapshot?
    public let evidence: DesignEvidenceRecord?
    public let evidenceItems: [DesignEvidenceRecord]?
    public let operations: [DesignOpDescriptor]?
    public let profile: DesignBuildProfile?
    public let supportedMCPProtocolVersions: [String]?
    public let webSuite: DesignWebSuiteDescriptor?
    public let dryRun: Bool?
    public let resourceBudget: DesignResourceBudgetMetadata?
    public let replayed: Bool?
    public let currentSessionStatus: String?
    public let sessionValid: Bool?
    public let frozen: Bool?
    public let expired: Bool?
    public let next: [String]?
    public let code: DesignFailureCode?
    public let retry: DesignRetryPolicy?
    public let message: String?
    public let hint: String?

    public init(
        version: Int = DesignContract.version,
        op: DesignOp,
        status: String,
        verified: Bool = false,
        exitCode: Int32 = 0,
        operationId: String? = nil,
        session: String? = nil,
        projectId: String? = nil,
        targetId: String? = nil,
        ownerId: String? = nil,
        writerId: String? = nil,
        epoch: Int64? = nil,
        leaseGeneration: Int64? = nil,
        expiresAt: Int64? = nil,
        revision: Int64? = nil,
        jobId: String? = nil,
        job: DesignJobSnapshot? = nil,
        evidence: DesignEvidenceRecord? = nil,
        evidenceItems: [DesignEvidenceRecord]? = nil,
        operations: [DesignOpDescriptor]? = nil,
        profile: DesignBuildProfile? = nil,
        supportedMCPProtocolVersions: [String]? = nil,
        webSuite: DesignWebSuiteDescriptor? = nil,
        dryRun: Bool? = nil,
        resourceBudget: DesignResourceBudgetMetadata? = nil,
        replayed: Bool? = nil,
        currentSessionStatus: String? = nil,
        sessionValid: Bool? = nil,
        frozen: Bool? = nil,
        expired: Bool? = nil,
        next: [String]? = nil,
        code: DesignFailureCode? = nil,
        retry: DesignRetryPolicy? = nil,
        message: String? = nil,
        hint: String? = nil
    ) {
        // Hard contract invariant: async acceptance and preview receipts are NEVER verified=true.
        let safeVerified: Bool
        if status == "accepted" || status == "previewed" || status == "error" || dryRun == true {
            safeVerified = false
        } else {
            safeVerified = verified
        }
        self.version = version
        self.op = op
        self.status = status
        self.verified = safeVerified
        self.exitCode = exitCode
        self.operationId = operationId
        self.session = session
        self.projectId = projectId
        self.targetId = targetId
        self.ownerId = ownerId
        self.writerId = writerId
        self.epoch = epoch
        self.leaseGeneration = leaseGeneration
        self.expiresAt = expiresAt
        self.revision = revision
        self.jobId = jobId
        self.job = job
        self.evidence = evidence
        self.evidenceItems = evidenceItems
        self.operations = operations
        self.profile = profile
        self.supportedMCPProtocolVersions = supportedMCPProtocolVersions
        self.webSuite = webSuite
        self.dryRun = dryRun
        self.resourceBudget = resourceBudget
        self.replayed = replayed
        self.currentSessionStatus = currentSessionStatus
        self.sessionValid = sessionValid
        self.frozen = frozen
        self.expired = expired
        self.next = next
        self.code = code
        self.retry = retry
        self.message = message
        self.hint = hint
    }
}
