import Foundation

// MARK: - Shared Daemon RPC DTOs (Protocol-level so both FaberDaemonCore and sandboxed FaberApp share them)

/// Producer/consumer shared-memory CAS transport telemetry reported by `MediaHub` and `AppDaemonBridge`.
public struct ShmTelemetrySnapshot: Codable, Equatable, Sendable {
    public let shmFramesSent: UInt64
    public let shmBytesAvoidedOnSocket: UInt64
    public let socketFallbackFrames: UInt64
    public let shmFramesRead: UInt64
    public let shmDigestMismatches: UInt64
    public let shmStaleEpochDrops: UInt64
    public let shmMissingBlobFallbacks: UInt64

    public init(
        shmFramesSent: UInt64 = 0,
        shmBytesAvoidedOnSocket: UInt64 = 0,
        socketFallbackFrames: UInt64 = 0,
        shmFramesRead: UInt64 = 0,
        shmDigestMismatches: UInt64 = 0,
        shmStaleEpochDrops: UInt64 = 0,
        shmMissingBlobFallbacks: UInt64 = 0
    ) {
        self.shmFramesSent = shmFramesSent
        self.shmBytesAvoidedOnSocket = shmBytesAvoidedOnSocket
        self.socketFallbackFrames = socketFallbackFrames
        self.shmFramesRead = shmFramesRead
        self.shmDigestMismatches = shmDigestMismatches
        self.shmStaleEpochDrops = shmStaleEpochDrops
        self.shmMissingBlobFallbacks = shmMissingBlobFallbacks
    }
}

public struct DaemonHealthStatus: Codable, Equatable, Sendable {
    public let pid: Int
    public let version: String
    public let uptimeMs: UInt64?
    public let memoryCeilingBytes: UInt64?
    public let usedMemoryBytes: UInt64?
    public let activeHeavyVMs: Int?
    public let sessionsCount: Int?
    public let shm: ShmTelemetrySnapshot?

    public init(
        pid: Int,
        version: String,
        uptimeMs: UInt64? = nil,
        memoryCeilingBytes: UInt64? = nil,
        usedMemoryBytes: UInt64? = nil,
        activeHeavyVMs: Int? = nil,
        sessionsCount: Int? = nil,
        shm: ShmTelemetrySnapshot? = nil
    ) {
        self.pid = pid
        self.version = version
        self.uptimeMs = uptimeMs
        self.memoryCeilingBytes = memoryCeilingBytes
        self.usedMemoryBytes = usedMemoryBytes
        self.activeHeavyVMs = activeHeavyVMs
        self.sessionsCount = sessionsCount
        self.shm = shm
    }
}

public struct DaemonSessionSummary: Codable, Equatable, Hashable, Sendable {
    public let session: String
    public let targetId: String
    public let platform: String
    public let posture: FaberPosture?
    public let status: String?
    public let captureKind: CaptureKind?
    public let epoch: UInt64
    public let snapshot: String?
    public let device: String?
    public let routeId, theme, linuxRefreshError: String?
    public let autoInspection: Bool?
    public let manifestPath: String?
    public let viewport: [Int]?
    public let transport: String?
    public let host: String?
    public let expectedApp: String?
    public let foregroundApp: String?
    public let foregroundWindowTitle: String?
    public let launchError: String?

    public init(
        session: String,
        targetId: String,
        platform: String,
        posture: FaberPosture? = nil,
        status: String? = nil,
        captureKind: CaptureKind? = nil,
        epoch: UInt64,
        snapshot: String? = nil,
        device: String? = nil,
        routeId: String? = nil, theme: String? = nil, linuxRefreshError: String? = nil,
        manifestPath: String? = nil,
        viewport: [Int]? = nil,
        autoInspection: Bool? = nil,
        transport: String? = nil,
        host: String? = nil,
        expectedApp: String? = nil,
        foregroundApp: String? = nil,
        foregroundWindowTitle: String? = nil,
        launchError: String? = nil
    ) {
        self.session = session
        self.targetId = targetId
        self.platform = platform
        self.posture = posture
        self.status = status
        self.captureKind = captureKind
        self.epoch = epoch
        self.snapshot = snapshot
        self.device = device
        self.routeId = routeId
        self.theme = theme
        self.linuxRefreshError = linuxRefreshError
        self.autoInspection = autoInspection
        self.manifestPath = manifestPath
        self.viewport = viewport
        self.transport = transport
        self.host = host
        self.expectedApp = expectedApp
        self.foregroundApp = foregroundApp
        self.foregroundWindowTitle = foregroundWindowTitle
        self.launchError = launchError
    }
}

public struct DaemonRuntimeCapability: Codable, Equatable, Hashable, Sendable {
    public let status: String
    public let remediation: String?
    public let quarantined: [String]
    public let checkedAt: String

    public init(
        status: String,
        remediation: String? = nil,
        quarantined: [String] = [],
        checkedAt: String = ""
    ) {
        self.status = status
        self.remediation = remediation
        self.quarantined = quarantined
        self.checkedAt = checkedAt
    }
}

public struct TargetProvisionStep: Codable, Equatable, Sendable {
    public let id: String
    public let detail: String
    public let command: String?
    public let state: String

    public init(id: String, detail: String, command: String? = nil, state: String) {
        self.id = id
        self.detail = detail
        self.command = command
        self.state = state
    }
}

public struct TargetProvisionReceipt: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let ok: Bool
    public let status: String
    public let platform: String
    public let name: String
    public let channel: String
    public let source: String
    public let steps: [TargetProvisionStep]
    public let rejections: [String]
    public let artifact: String?
    public let sha256: String?
    public let remediation: String?
    public let exitCode: Int
    public let checkedAt: String

    public init(
        schemaVersion: Int = 1,
        status: String,
        platform: String,
        name: String,
        channel: String,
        source: String,
        steps: [TargetProvisionStep],
        rejections: [String] = [],
        artifact: String? = nil,
        sha256: String? = nil,
        remediation: String? = nil,
        exitCode: Int,
        checkedAt: String
    ) {
        self.schemaVersion = schemaVersion
        self.ok = exitCode == 0
        self.status = status
        self.platform = platform
        self.name = name
        self.channel = channel
        self.source = source
        self.steps = steps
        self.rejections = rejections
        self.artifact = artifact
        self.sha256 = sha256
        self.remediation = remediation
        self.exitCode = exitCode
        self.checkedAt = checkedAt
    }
}
