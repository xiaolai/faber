import FaberDaemonCore
import FaberRuntime
import FaberPluginHostUI
import FaberProtocol
import Foundation

// MARK: - Shared DTO Helpers & App-Specific RPC Envelopes

extension DaemonSessionSummary {
    var resolvedPlatform: FaberPlatform? {
        FaberPlatform(rawValue: platform)
    }

    var resolvedCaptureKind: CaptureKind {
        captureKind ?? .continuousVideo
    }

    var resolvedStatus: String {
        status ?? "live"
    }
}

struct TargetSetSessionResult: Codable, Equatable, Sendable {
    let status: String
    let frameSha256: String?
    let epoch: UInt64?
    let unverifiedSettings: [String]?
    let error: String?
}

struct MediaSubscribeReceipt: Codable, Equatable, Sendable {
    let streamToken: String
    let generation: UInt64
}

struct MatrixRunCell: Codable, Equatable, Hashable, Sendable {
    let id: String?
    let target: String
    let route: String
    let scenario: String?
    let theme: String?
    let beforePath: String?
    let afterPath: String?
    let heatmapPath: String?
    /// Capture-layer status (`OBSERVED` or `SKIPPED`), strictly separate from formal verification verdict.
    let captureStatus: String?
    /// Legacy alias for `captureStatus` from `matrix.run`.
    let status: String?
    /// Formal A/B verification verdict (`PASS`, `FAIL`, or `INCOMPARABLE`). Capture-only runs emit `INCOMPARABLE`.
    let verificationVerdict: String?
    /// Legacy wire field; NEVER default `nil` to `true`, and NEVER treat as formal A/B pass without baseline A.
    let passed: Bool?
    let ssim: Double?
    let browserProduct: String?
    let browserVersion: String?
    let driverVersion: String?
    let error: String?
    let missingProductReason: String?
    let incomparableReason: String?

    init(
        id: String? = nil,
        target: String,
        route: String,
        scenario: String? = nil,
        theme: String? = nil,
        beforePath: String? = nil,
        afterPath: String? = nil,
        heatmapPath: String? = nil,
        captureStatus: String? = nil,
        status: String? = nil,
        verificationVerdict: String? = nil,
        passed: Bool? = nil,
        ssim: Double? = nil,
        browserProduct: String? = nil,
        browserVersion: String? = nil,
        driverVersion: String? = nil,
        error: String? = nil,
        missingProductReason: String? = nil,
        incomparableReason: String? = nil
    ) {
        self.id = id
        self.target = target
        self.route = route
        self.scenario = scenario
        self.theme = theme
        self.beforePath = beforePath
        self.afterPath = afterPath
        self.heatmapPath = heatmapPath
        self.captureStatus = captureStatus
        self.status = status
        self.verificationVerdict = verificationVerdict
        self.passed = passed
        self.ssim = ssim
        self.browserProduct = browserProduct
        self.browserVersion = browserVersion
        self.driverVersion = driverVersion
        self.error = error
        self.missingProductReason = missingProductReason
        self.incomparableReason = incomparableReason
    }
}

struct MatrixRunResult: Codable, Equatable, Sendable {
    let runId: String
    let cells: [MatrixRunCell]
    let artifactsDir: String?
    let captureOnly: Bool?
    let verificationVerdict: String?

    init(
        runId: String,
        cells: [MatrixRunCell],
        artifactsDir: String? = nil,
        captureOnly: Bool? = nil,
        verificationVerdict: String? = nil
    ) {
        self.runId = runId
        self.cells = cells
        self.artifactsDir = artifactsDir
        self.captureOnly = captureOnly
        self.verificationVerdict = verificationVerdict
    }
}

struct DiffRunResult: Codable, Equatable, Sendable {
    let passed: Bool
    let pixelDiffRatio: Double?
    let ssim: Double?
    let heatmapPath: String?
    let sheetPath: String?
}

enum DaemonClientError: Error, LocalizedError, Equatable, Sendable {
    case daemonUnavailable(socketPath: String, reason: String)
    case invalidResponse(String)
    case rpcError(code: Int, message: String, remediation: String? = nil)
    case agentFailure(AgentFailure)

    var errorDescription: String? {
        switch self {
        case .daemonUnavailable(let path, let reason):
            "faberd unavailable at \(path): \(reason)"
        case .invalidResponse(let detail):
            "Invalid faberd response: \(detail)"
        case .rpcError(let code, let message, _):
            "faberd RPC error (\(code)): \(message)"
        case .agentFailure(let failure):
            "\(failure.code.rawValue): \(failure.message)"
        }
    }

    var remediationMessage: String? {
        if case .rpcError(_, _, let remediation) = self {
            return remediation
        }
        return nil
    }

    var isAmbiguousPostDispatchFailure: Bool {
        switch self {
        case .agentFailure(let failure):
            failure.code == .outcomeUnknown
        case .daemonUnavailable, .invalidResponse:
            true
        case .rpcError:
            false
        }
    }

    var agentFailureValue: AgentFailure? {
        if case .agentFailure(let failure) = self {
            return failure
        }
        return nil
    }
}

// MARK: - App Daemon Bridge Protocol

protocol AppDaemonBridgeProtocol: PNGReviewClient, FaberCompanionHealthProviding, FaberReviewV2Transport {
    func consoleOverlay(_ method: ConsoleOperation, _ request: ConsoleOverlayRequest) async throws -> ConsoleOverlayState
    func parity(_ request: ParityRequest) async throws -> ParityReceipt
    var mediaFrames: AsyncStream<MediaFrame> { get }
    var shmConsumerStats: ShmTelemetrySnapshot { get }
    func health() async throws -> DaemonHealthStatus
    func listSessions(targetId: String?, platform: FaberPlatform?) async throws -> [DaemonSessionSummary]
    func startSession(
        targetId: String,
        platform: FaberPlatform,
        manifestPath: String?,
        posture: FaberPosture?,
        viewport: [Int]?,
        baseURL: String?,
        bundleId: String?,
        device: String?
    ) async throws -> DaemonSessionSummary
    func connectRealMachineRFB(
        host: String,
        port: Int,
        manifestPath: String?,
        ephemeralPassword: String?,
        sshTunnelHost: String?,
        sshRemotePort: Int?,
        sshPort: Int?,
        proxyJump: String?,
        allowHostWindow: Bool
    ) async throws -> DaemonSessionSummary
    func connectRealMachineRFB(
        host: String,
        port: Int,
        manifestPath: String?,
        ephemeralPassword: String?
    ) async throws -> DaemonSessionSummary
    func stopSession(session: String) async throws -> Bool
    func snapshotTarget(session: String) async throws -> Bool
    func restoreTarget(session: String) async throws -> Bool
    func suspendTarget(session: String) async throws -> Bool
    func resumeSession(session: String) async throws -> Bool
    func design(_ request: DesignRequest) async throws -> DesignReceipt
    func runtimeCapabilities() async throws -> [FaberPlatform: DaemonRuntimeCapability]
    func provisionTarget(platform: FaberPlatform, name: String?, dryRun: Bool) async throws -> TargetProvisionReceipt
    func setTargetState(
        session: String,
        routeId: String?,
        fixture: String?,
        theme: String?,
        contrast: String?,
        textScale: Double?,
        locale: String?,
        posture: FaberPosture?,
        viewport: [Int]?,
        scope: String?
    ) async throws -> [String: TargetSetSessionResult]
    func inspect(request: InspectRequest) async throws -> InspectObservation
    func act(request: ActRequest) async throws -> ActReceipt
    func previewInput(_ request: PreviewInputRequest) async throws
    func runMatrix(manifestPath: String, targets: [String]?, scenarios: [String]?, routes: [String]?) async throws -> MatrixRunResult
    func runDiff(beforePath: String, afterPath: String) async throws -> DiffRunResult
    func runAudit(targetPath: String?, session: String?, snapshot: String?, platform: FaberPlatform) async throws -> FaberProtocol.AuditReceipt
    func subscribeMedia(session: String, codecPref: String, maxFps: Int,
                        disconnected: @escaping @MainActor @Sendable (String) -> Void) async throws -> MediaSubscribeReceipt
    func addPin(
        projectId: String,
        session: String,
        targetId: String,
        platform: FaberPlatform,
        deviceClass: PinRecord.DeviceClass,
        screenId: String,
        scenario: PinRecord.Scenario,
        nx: Double,
        ny: Double,
        node: InspectNode?,
        snapshot: String?,
        epoch: UInt64?,
        measuredRuleIds: [String],
        note: String?
    ) async throws -> PinRecord
    func listPins(projectId: String?) async throws -> [PinRecord]
    func verifyPin(pinId: String) async throws -> PinRecord?
    func resolvePin(pinId: String) async throws -> PinRecord?
    func reviewV2(_ request: ReviewV2Request) async throws -> ReviewV2Receipt
    func openWorkbenchProject(
        manifestPath: String,
        workspace: String?,
        lens: String?,
        requestId: String
    ) async throws -> (seq: UInt64, requestId: String)?
    func startMediaStreamListener()
    func stopMediaStreamListener()
}

extension AppDaemonBridgeProtocol {
    func openWorkbenchProject(
        manifestPath: String,
        workspace: String?,
        lens: String?,
        requestId: String
    ) async throws -> (seq: UInt64, requestId: String)? {
        nil
    }

    func snapshotTarget(session: String) async throws -> Bool { false }
    func restoreTarget(session: String) async throws -> Bool { false }
    func suspendTarget(session: String) async throws -> Bool { false }

    func design(_ request: DesignRequest) async throws -> DesignReceipt {
        DesignReceipt(
            op: request.op,
            status: "unsupported",
            verified: false,
            exitCode: 1,
            code: .unsupported,
            message: "Design Contract viewer requires Faber's companion daemon."
        )
    }

    func healthSnapshot() async throws -> FaberCompanionHealthSnapshot {
        let status = try await health()
        return FaberCompanionHealthSnapshot(version: status.version, sessionsCount: status.sessionsCount ?? 0)
    }

    var usesLiveDaemonSocket: Bool {
        self is AppDaemonBridge
    }

    var shmConsumerStats: ShmTelemetrySnapshot {
        ShmTelemetrySnapshot()
    }

    var controlSocketExists: Bool {
        FileManager.default.fileExists(atPath: AppDaemonBridge.resolvePaths().controlURL.path)
    }
    func consoleOverlay(_ method: ConsoleOperation, _ request: ConsoleOverlayRequest) async throws -> ConsoleOverlayState {
        throw DaemonClientError.invalidResponse("Live console unavailable in this build.")
    }

    func parity(_ request: ParityRequest) async throws -> ParityReceipt {
        ParityReceipt(
            ok: false,
            code: "unavailable",
            message: "Browser comparison requires Faber’s companion CLI and daemon."
        )
    }

    func review(_ request: ReviewRequest) async throws -> ReviewReceipt {
        .failure("unsupported", "This build supports PNG preview only.")
    }

    func reviewV2(_ request: ReviewV2Request) async throws -> ReviewV2Receipt {
        .failure("unsupported", "Universal Artifact Reviewer requires Faber’s companion daemon.")
    }

    func connectRealMachineRFB(
        host: String,
        port: Int,
        manifestPath: String?,
        ephemeralPassword: String?,
        sshTunnelHost: String?,
        sshRemotePort: Int?,
        sshPort: Int?,
        proxyJump: String?,
        allowHostWindow: Bool
    ) async throws -> DaemonSessionSummary {
        try await connectRealMachineRFB(
            host: host,
            port: port,
            manifestPath: manifestPath,
            ephemeralPassword: ephemeralPassword
        )
    }

    func connectRealMachineRFB(
        host: String,
        port: Int,
        manifestPath: String?,
        ephemeralPassword: String?
    ) async throws -> DaemonSessionSummary {
        throw DaemonClientError.invalidResponse("Direct RFB real-machine connections require Faber’s companion daemon.")
    }

    func addPin(
        projectId: String,
        session: String,
        targetId: String,
        platform: FaberPlatform,
        deviceClass: PinRecord.DeviceClass,
        screenId: String,
        scenario: PinRecord.Scenario,
        nx: Double,
        ny: Double,
        node: InspectNode?,
        measuredRuleIds: [String],
        note: String?
    ) async throws -> PinRecord {
        try await addPin(
            projectId: projectId,
            session: session,
            targetId: targetId,
            platform: platform,
            deviceClass: deviceClass,
            screenId: screenId,
            scenario: scenario,
            nx: nx,
            ny: ny,
            node: node,
            snapshot: nil,
            epoch: nil,
            measuredRuleIds: measuredRuleIds,
            note: note
        )
    }
}

// MARK: - Thin App Bridge over FaberDaemonCore.FaberDaemonClient / FaberDaemonAsyncClient

/// Thin App-side bridge delegating control RPCs and FBM1 media streams directly to `FaberDaemonCore`.
struct AppDaemonBridge: AppDaemonBridgeProtocol, Sendable {
    let daemonPaths: DaemonPaths
    var controlSocketURL: URL { daemonPaths.controlURL }
    var mediaSocketURL: URL { daemonPaths.mediaURL }
    let mediaFrames: AsyncStream<MediaFrame>
    var shmConsumerStats: ShmTelemetrySnapshot { mediaHub.shmConsumerStats() }

    private let coreClient: FaberDaemonCore.FaberDaemonClient
    private let asyncClient: FaberDaemonCore.FaberDaemonAsyncClient
    private let mediaHub: MediaStreamHub
    private let isLocalDaemonSocket: Bool

    func parity(_ request: ParityRequest) async throws -> ParityReceipt {
        try request.validate()
        let result = try await call(method: "parity.run", params: JSONValue(encoding: request), timeout: 100)
        return try decodeValue(ParityReceipt.self, from: result)
    }

    static var defaultDaemonDirectory: URL {
        if let envDir = ProcessInfo.processInfo.environment["FABER_DAEMON_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !envDir.isEmpty {
            return URL(fileURLWithPath: envDir, isDirectory: true).standardizedFileURL
        }
        return DaemonPaths.standard.directory
    }

    static func resolvePaths(controlSocketURL: URL? = nil, mediaSocketURL: URL? = nil) -> DaemonPaths {
        if controlSocketURL == nil && mediaSocketURL == nil {
            return DaemonPaths.fromEnvironment()
        }
        let fallbackDir = defaultDaemonDirectory
        let resolvedControl = (controlSocketURL ?? fallbackDir.appendingPathComponent("control.sock")).standardizedFileURL
        let resolvedMedia = (mediaSocketURL ?? fallbackDir.appendingPathComponent("media.sock")).standardizedFileURL
        if resolvedControl == DaemonPaths.standard.controlURL.standardizedFileURL &&
            resolvedMedia == DaemonPaths.standard.mediaURL.standardizedFileURL {
            return .standard
        }
        return DaemonPaths(controlURL: resolvedControl, mediaURL: resolvedMedia)
    }

    init(
        controlSocketURL: URL? = nil,
        mediaSocketURL: URL? = nil,
        timeout: TimeInterval = 30
    ) {
        let paths = Self.resolvePaths(controlSocketURL: controlSocketURL, mediaSocketURL: mediaSocketURL)
        self.daemonPaths = paths
        let isLocal = paths.controlURL.isFileURL && paths.mediaURL.isFileURL && paths.rootURL.path != "/"
        self.isLocalDaemonSocket = isLocal
        let client = FaberDaemonCore.FaberDaemonClient(paths: paths, timeout: timeout)
        self.coreClient = client
        self.asyncClient = FaberDaemonCore.FaberDaemonAsyncClient(client: client)

        var capturedContinuation: AsyncStream<MediaFrame>.Continuation?
        self.mediaFrames = AsyncStream<MediaFrame>(
            bufferingPolicy: .bufferingNewest(LiveSurfaceMetrics.mediaFrameMaxBufferDepth * 8)
        ) { continuation in
            capturedContinuation = continuation
        }
        let shmConsumer = isLocal
            ? ReviewShmFrameConsumer(
                rootURL: paths.rootURL.appendingPathComponent("review-shm", isDirectory: true),
                logsDirectory: paths.logsURL
            )
            : nil
        self.mediaHub = MediaStreamHub(continuation: capturedContinuation!, shmConsumer: shmConsumer)
    }

    // MARK: - Control Channel RPCs

    func review(_ request: ReviewRequest) async throws -> ReviewReceipt {
        try request.validate()
        let value = try await call(method: "review.run", params: try JSONValue(encoding: request))
        return try decodeValue(ReviewReceipt.self, from: value)
    }

    func reviewV2(_ request: ReviewV2Request) async throws -> ReviewV2Receipt {
        let value = try await call(method: "review.v2.run", params: try JSONValue(encoding: request))
        return try decodeValue(ReviewV2Receipt.self, from: value)
    }

    func loadSourcePaths() async throws -> [String: String]? {
        let value = try await call(method: "review.v2.source_paths.list", params: .object([:]))
        guard case .object(let obj) = value,
              case .object(let rawMap) = obj["sourcePaths"] else {
            return nil
        }
        var out: [String: String] = [:]
        for (k, v) in rawMap {
            if case .string(let s) = v { out[k] = s }
        }
        return out
    }

    func persistSourcePath(outputId: String, path: String) async throws -> [String: String]? {
        let value = try await call(
            method: "review.v2.source_paths.set",
            params: .object(["outputId": .string(outputId), "path": .string(path)])
        )
        guard case .object(let obj) = value,
              case .object(let rawMap) = obj["sourcePaths"] else {
            return nil
        }
        var out: [String: String] = [:]
        for (k, v) in rawMap {
            if case .string(let s) = v { out[k] = s }
        }
        return out
    }

    func verifyLocalSourcePath(
        outputId: String,
        sourceDigest: String,
        sourceBytes: Int,
        isBundle: Bool,
        candidatePath: String?
    ) async throws -> String? {
        var params: [String: JSONValue] = [
            "outputId": .string(outputId),
            "sourceDigest": .string(sourceDigest),
            "sourceBytes": .integer(Int64(sourceBytes)),
            "isBundle": .bool(isBundle),
        ]
        if let candidatePath {
            params["candidatePath"] = .string(candidatePath)
        }
        let value = try await call(method: "review.v2.verify_source", params: .object(params))
        guard case .object(let obj) = value else { return nil }
        if case .string(let verified) = obj["verifiedPath"] {
            return verified
        }
        return nil
    }

    func fetchArtifactData(digest: String) async throws -> Data? {
        guard digest.wholeMatch(of: /[a-f0-9]{64}/) != nil else { return nil }
        let maxRawBytes = 10 * 1024 * 1024
        let value = try await call(method: "artifact.read", params: .object(["digest": .string(digest)]))
        guard case .object(let obj) = value,
              case .string(let base64) = obj["dataBase64"],
              let data = Data(base64Encoded: base64),
              data.count <= maxRawBytes else {
            return nil
        }
        return data
    }

    func health() async throws -> DaemonHealthStatus {
        do {
            return try await asyncClient.health()
        } catch {
            let mapped = Self.mapClientError(error, socketPath: controlSocketURL.path)
            Self.logRPCFailure(method: "daemon.health", error: mapped, logsDirectory: daemonPaths.logsURL)
            throw mapped
        }
    }

    func listSessions(targetId: String? = nil, platform: FaberPlatform? = nil) async throws -> [DaemonSessionSummary] {
        do {
            return try await asyncClient.listSessions(targetId: targetId, platform: platform)
        } catch {
            let mapped = Self.mapClientError(error, socketPath: controlSocketURL.path)
            Self.logRPCFailure(method: "session.list", platform: platform?.rawValue, error: mapped, logsDirectory: daemonPaths.logsURL)
            throw mapped
        }
    }

    func startSession(
        targetId: String,
        platform: FaberPlatform,
        manifestPath: String? = nil,
        posture: FaberPosture? = nil,
        viewport: [Int]? = nil,
        baseURL: String? = nil,
        bundleId: String? = nil,
        device: String? = nil
    ) async throws -> DaemonSessionSummary {
        let request = WorkbenchWorkflow.Start(targetId: targetId, platform: platform, manifestPath: manifestPath,
            posture: posture, viewport: viewport, baseURL: baseURL, bundleId: bundleId, device: device)
        let value = try await call(method: "session.start", params: request.params, timeout: request.timeout)
        // Keep the daemon's identity fields so a mismatched reply can be rejected.
        return try decodeValue(DaemonSessionSummary.self, from: value)
    }

    func connectRealMachineRFB(
        host: String,
        port: Int,
        manifestPath: String?,
        ephemeralPassword: String?
    ) async throws -> DaemonSessionSummary {
        try await connectRealMachineRFB(
            host: host,
            port: port,
            manifestPath: manifestPath,
            ephemeralPassword: ephemeralPassword,
            sshTunnelHost: nil,
            sshRemotePort: nil,
            sshPort: nil,
            proxyJump: nil,
            allowHostWindow: false
        )
    }

    func connectRealMachineRFB(
        host: String,
        port: Int,
        manifestPath: String?,
        ephemeralPassword: String?,
        sshTunnelHost: String? = nil,
        sshRemotePort: Int? = nil,
        sshPort: Int? = nil,
        proxyJump: String? = nil,
        allowHostWindow: Bool = false
    ) async throws -> DaemonSessionSummary {
        var params: [String: JSONValue] = [
            "host": .string(host),
            "port": .integer(Int64(port)),
        ]
        if let manifestPath, !manifestPath.isEmpty {
            params["manifestPath"] = .string(manifestPath)
        }
        if let ephemeralPassword, !ephemeralPassword.isEmpty {
            params["ephemeralPassword"] = .string(ephemeralPassword)
        }
        if let sshTunnelHost, !sshTunnelHost.isEmpty {
            params["sshTunnelHost"] = .string(sshTunnelHost)
        }
        if let sshRemotePort {
            params["sshRemotePort"] = .integer(Int64(sshRemotePort))
        }
        if let sshPort {
            params["sshPort"] = .integer(Int64(sshPort))
        }
        if let proxyJump, !proxyJump.isEmpty {
            params["proxyJump"] = .string(proxyJump)
        }
        if allowHostWindow {
            params["allowHostWindow"] = .bool(true)
        }
        let value = try await call(method: "session.connect_rfb", params: .object(params), timeout: 30)
        return try decodeValue(DaemonSessionSummary.self, from: value)
    }

    func stopSession(session: String) async throws -> Bool {
        // Detach before invoking session.stop so EOF on media.sock never triggers
        // a reconnect retry that hits -32602 Unknown session during clean teardown.
        await mediaHub.detach(session: session)
        let value = try await call(method: "session.stop", params: .object(["session": .string(session)]), timeout: 180)
        struct StopResult: Codable { let ok: Bool }
        return try decodeValue(StopResult.self, from: value).ok
    }

    func snapshotTarget(session: String) async throws -> Bool {
        let value = try await call(method: "target.snapshot", params: .object(["session": .string(session)]), timeout: 180)
        guard case .object(let obj) = value, case .bool(let ok) = obj["ok"] else { return false }
        return ok
    }

    func restoreTarget(session: String) async throws -> Bool {
        let value = try await call(method: "target.restore", params: .object(["session": .string(session)]), timeout: 180)
        guard case .object(let obj) = value, case .bool(let ok) = obj["ok"] else { return false }
        return ok
    }

    func suspendTarget(session: String) async throws -> Bool {
        let value = try await call(method: "target.suspend", params: .object(["session": .string(session)]), timeout: 180)
        guard case .object(let obj) = value, case .bool(let ok) = obj["ok"] else { return false }
        return ok
    }

    func resumeSession(session: String) async throws -> Bool {
        let value = try await call(method: "target.resume", params: .object(["session": .string(session)]), timeout: 180)
        guard case .object(let obj) = value, case .bool(let ok) = obj["ok"] else { return false }
        return ok
    }

    func design(_ request: DesignRequest) async throws -> DesignReceipt {
        try await asyncClient.design(request, autoLaunch: false)
    }

    func runtimeCapabilities() async throws -> [FaberPlatform: DaemonRuntimeCapability] {
        let value = try await call(method: "runtime.capabilities", params: .object([:]))
        struct Envelope: Codable { let capabilities: [String: DaemonRuntimeCapability] }
        let decoded = try decodeValue(Envelope.self, from: value)
        var mapped: [FaberPlatform: DaemonRuntimeCapability] = [:]
        for (key, capability) in decoded.capabilities {
            if let platform = FaberPlatform(rawValue: key) {
                mapped[platform] = capability
            }
        }
        return mapped
    }

    func provisionTarget(platform: FaberPlatform, name: String?, dryRun: Bool = false) async throws -> TargetProvisionReceipt {
        var params: [String: JSONValue] = [
            "platform": .string(platform.rawValue),
            "dryRun": .bool(dryRun),
        ]
        if let name { params["name"] = .string(name) }
        let value = try await call(method: "target.provision", params: .object(params), timeout: 600)
        return try decodeValue(TargetProvisionReceipt.self, from: value)
    }

    func setTargetState(
        session: String,
        routeId: String? = nil,
        fixture: String? = nil,
        theme: String? = nil,
        contrast: String? = nil,
        textScale: Double? = nil,
        locale: String? = nil,
        posture: FaberPosture? = nil,
        viewport: [Int]? = nil,
        scope: String? = nil
    ) async throws -> [String: TargetSetSessionResult] {
        let request = WorkbenchWorkflow.ChangeRequest(session: session, routeId: routeId, fixture: fixture,
            theme: theme, contrast: contrast, textScale: textScale, locale: locale, posture: posture,
            viewport: viewport, scope: scope)
        let value = try await call(method: "target.set", params: request.params, timeout: request.timeout)
        struct Envelope: Codable { let resultsBySession: [String: TargetSetSessionResult] }
        return try decodeValue(Envelope.self, from: value).resultsBySession
    }

    func inspect(request: InspectRequest) async throws -> InspectObservation {
        let value = try await call(method: "inspect", params: try JSONValue(encoding: request))
        return try decodeValue(InspectObservation.self, from: value)
    }

    func consoleOverlay(_ method: ConsoleOperation, _ request: ConsoleOverlayRequest) async throws -> ConsoleOverlayState {
        let reply = try await call(method: method.rawValue, params: try JSONValue(encoding: request))
        return try decodeValue(ConsoleOverlayState.self, from: reply)
    }

    func previewInput(_ request: PreviewInputRequest) async throws {
        let result = try await call(method: "preview.input", params: try JSONValue(encoding: request))
        guard let ack = try? result.decode(PreviewInputAck.self), ack.accepts(request) else {
            throw DaemonClientError.invalidResponse("Unexpected preview input receipt. The result is unknown.")
        }
    }

    func act(request: ActRequest) async throws -> ActReceipt {
        let value = try await call(method: "act", params: try JSONValue(encoding: request))
        return try decodeValue(ActReceipt.self, from: value)
    }

    func runMatrix(
        manifestPath: String,
        targets: [String]? = nil,
        scenarios: [String]? = nil,
        routes: [String]? = nil
    ) async throws -> MatrixRunResult {
        var params: [String: JSONValue] = ["manifestPath": .string(manifestPath)]
        if let targets { params["targets"] = .array(targets.map(JSONValue.string)) }
        if let scenarios { params["scenarios"] = .array(scenarios.map(JSONValue.string)) }
        if let routes { params["routes"] = .array(routes.map(JSONValue.string)) }
        return try decodeValue(MatrixRunResult.self, from: try await call(method: "matrix.run", params: .object(params), timeout: 180))
    }

    func runDiff(beforePath: String, afterPath: String) async throws -> DiffRunResult {
        let params: JSONValue = .object([
            "beforePath": .string(beforePath),
            "afterPath": .string(afterPath),
        ])
        return try decodeValue(DiffRunResult.self, from: try await call(method: "diff.run", params: params))
    }

    func runAudit(
        targetPath: String? = nil,
        session: String? = nil,
        snapshot: String? = nil,
        platform: FaberPlatform
    ) async throws -> FaberProtocol.AuditReceipt {
        var params: [String: JSONValue] = [
            "platform": .string(platform.rawValue),
            "static": .bool(targetPath != nil),
            "live": .bool(session != nil),
        ]
        if let targetPath { params["targetPath"] = .string(targetPath) }
        if let session { params["session"] = .string(session) }
        if let snapshot { params["snapshot"] = .string(snapshot) }
        return try decodeValue(FaberProtocol.AuditReceipt.self, from: try await call(method: "audit.run", params: .object(params)))
    }

    func subscribeMedia(session: String, codecPref: String = "jpeg", maxFps: Int = 30,
                        disconnected: @escaping @MainActor @Sendable (String) -> Void) async throws -> MediaSubscribeReceipt {
        let client = coreClient
        let socketPath = controlSocketURL.path
        let logsURL = daemonPaths.logsURL
        let shmCapable = isLocalDaemonSocket
        let stream: MediaStream = try await Task.detached(priority: .userInitiated) {
            do {
                return try client.subscribe(session: session, codecPref: codecPref, maxFps: maxFps,
                                            shmCapable: shmCapable)
            } catch {
                let mapped = Self.mapClientError(error, socketPath: socketPath)
                Self.logRPCFailure(method: "media.subscribe", sessionId: session, error: mapped, logsDirectory: logsURL)
                throw mapped
            }
        }.value
        let reconnectInline: @Sendable () throws -> MediaStream = {
            do {
                return try client.subscribe(session: session, codecPref: codecPref, maxFps: maxFps,
                                            shmCapable: false, autoLaunch: false)
            } catch let transport as POSIXError {
                throw transport
            } catch {
                throw Self.mapClientError(error, socketPath: socketPath)
            }
        }
        await mediaHub.attach(session: session, stream: stream, reconnect: {
            do {
                return try client.subscribe(session: session, codecPref: codecPref, maxFps: maxFps,
                                            shmCapable: shmCapable, autoLaunch: false)
            } catch let transport as POSIXError {
                throw transport
            } catch {
                throw Self.mapClientError(error, socketPath: socketPath)
            }
        }, reconnectInline: reconnectInline, disconnected: disconnected)
        return MediaSubscribeReceipt(streamToken: "token-bound", generation: stream.generation)
    }

    func addPin(
        projectId: String,
        session: String,
        targetId: String,
        platform: FaberPlatform,
        deviceClass: PinRecord.DeviceClass,
        screenId: String,
        scenario: PinRecord.Scenario,
        nx: Double,
        ny: Double,
        node: InspectNode?,
        snapshot: String? = nil,
        epoch: UInt64? = nil,
        measuredRuleIds: [String],
        note: String?
    ) async throws -> PinRecord {
        var params: [String: JSONValue] = [
            "op": .string("add"),
            "projectId": .string(projectId),
            "session": .string(session),
            "targetId": .string(targetId),
            "platform": .string(platform.rawValue),
            "deviceClass": .string(deviceClass.rawValue),
            "screenId": .string(screenId),
            "scenario": try JSONValue(encoding: scenario),
            "nx": .number(nx),
            "ny": .number(ny),
            "measuredRuleIds": .array(measuredRuleIds.map(JSONValue.string)),
        ]
        if let node {
            params["node"] = try JSONValue(encoding: node)
            if let ref = node.ref { params["ref"] = .string(ref) }
        }
        if let snapshot { params["snapshot"] = .string(snapshot) }
        if let epoch { params["epoch"] = .unsigned(epoch) }
        if let note { params["note"] = .string(note) }
        let value = try await call(method: "pins.op", params: .object(params))
        if case .object(let obj) = value, let pinVal = obj["pin"] {
            return try decodeValue(PinRecord.self, from: pinVal)
        }
        return try decodeValue(PinRecord.self, from: value)
    }

    func listPins(projectId: String? = nil) async throws -> [PinRecord] {
        var params: [String: JSONValue] = ["op": .string("list")]
        if let projectId { params["projectId"] = .string(projectId) }
        struct Envelope: Codable { let pins: [PinRecord] }
        return try decodeValue(Envelope.self, from: try await call(method: "pins.op", params: .object(params))).pins
    }

    func verifyPin(pinId: String) async throws -> PinRecord? {
        let value = try await call(method: "pins.op", params: .object(["op": .string("verify"), "pinId": .string(pinId)]))
        if case .object(let obj) = value, let pinVal = obj["pin"] {
            return try? pinVal.decode(PinRecord.self)
        }
        return try? value.decode(PinRecord.self)
    }

    func resolvePin(pinId: String) async throws -> PinRecord? {
        let value = try await call(method: "pins.op", params: .object(["op": .string("resolve"), "pinId": .string(pinId)]))
        if case .object(let obj) = value, let pinVal = obj["pin"] {
            return try? pinVal.decode(PinRecord.self)
        }
        return try? value.decode(PinRecord.self)
    }

    func openWorkbenchProject(
        manifestPath: String,
        workspace: String?,
        lens: String?,
        requestId: String
    ) async throws -> (seq: UInt64, requestId: String)? {
        var obj: [String: JSONValue] = [
            "manifestPath": .string(manifestPath),
            "source": .string("gui"),
            "requestId": .string(requestId),
        ]
        if let workspace { obj["workspace"] = .string(workspace) }
        if let lens { obj["lens"] = .string(lens) }
        let response = try await call(method: "workbench.open", params: .object(obj))
        guard case .object(let reply) = response else { return nil }
        let seq: UInt64
        if case .unsigned(let u) = reply["seq"] {
            seq = u
        } else if case .integer(let i) = reply["seq"], i >= 0 {
            seq = UInt64(i)
        } else {
            return nil
        }
        let echoedId: String
        if case .string(let s) = reply["requestId"], !s.isEmpty {
            echoedId = s
        } else {
            echoedId = requestId
        }
        return (seq: seq, requestId: echoedId)
    }

    func startMediaStreamListener() {
        let hub = mediaHub
        Task { await hub.start() }
    }

    func stopMediaStreamListener() {
        let hub = mediaHub
        Task { await hub.stop() }
    }

    // MARK: - Helpers

    private func call(method: String, params: JSONValue, timeout: TimeInterval? = nil) async throws -> JSONValue {
        do {
            return try await asyncClient.call(method, params: params, timeout: timeout)
        } catch {
            let mapped = Self.mapClientError(error, socketPath: controlSocketURL.path)
            var platform: String?
            var sessionId: String?
            if case .object(let obj) = params {
                if case .string(let p) = obj["platform"] { platform = p }
                if case .string(let s) = obj["session"] { sessionId = s }
            }
            Self.logRPCFailure(
                method: method,
                platform: platform,
                sessionId: sessionId,
                error: mapped,
                logsDirectory: daemonPaths.logsURL
            )
            throw mapped
        }
    }

    private nonisolated static func logRPCFailure(
        method: String,
        platform: String? = nil,
        sessionId: String? = nil,
        error: DaemonClientError,
        logsDirectory: URL
    ) {
        // Single-owner logging: faberd already logs daemon-originated RPC errors and AgentFailures
        // once with correlation ID in faberd.jsonl. Log here ONLY transport/local failures where
        // faberd was unreachable or returned invalid wire framing.
        let errorCode: String
        switch error {
        case .daemonUnavailable:
            errorCode = "DAEMON_UNAVAILABLE"
        case .invalidResponse:
            errorCode = "INVALID_RESPONSE"
        case .rpcError, .agentFailure:
            return
        }
        FaberErrorLog.log(
            level: .error,
            source: .app,
            component: "daemon.rpc",
            platform: platform,
            sessionId: sessionId,
            rpcMethod: method,
            errorCode: errorCode,
            message: error.localizedDescription,
            remediation: error.remediationMessage,
            directory: logsDirectory
        )
    }

    private func decodeValue<T: Decodable>(_ type: T.Type, from value: JSONValue) throws -> T {
        do {
            return try value.decode(type)
        } catch {
            throw DaemonClientError.invalidResponse(error.localizedDescription)
        }
    }

    private nonisolated static func mapClientError(_ error: Error, socketPath: String) -> DaemonClientError {
        if let clientError = error as? DaemonClientError { return clientError }
        if let failure = error as? AgentFailure { return .agentFailure(failure) }
        if let rpcError = error as? JSONRPCError {
            var remediation: String?
            if (rpcError.code == -32003 || rpcError.code == -32005),
               case .object(let dataObj) = rpcError.data,
               case .string(let rem) = dataObj["remediation"],
               !rem.isEmpty {
                remediation = rem
            }
            return .rpcError(code: rpcError.code, message: rpcError.message, remediation: remediation)
        }
        if let posix = error as? POSIXError { return .daemonUnavailable(socketPath: socketPath, reason: posix.localizedDescription) }
        if let wire = error as? WireCodecError { return .invalidResponse("\(wire)") }
        return .invalidResponse(error.localizedDescription)
    }
}
