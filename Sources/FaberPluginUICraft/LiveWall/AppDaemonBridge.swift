#if DirectStudio
import FaberDaemonCore
import FaberRuntime
#endif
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
        ephemeralPassword: String?
    ) async throws -> DaemonSessionSummary
    func stopSession(session: String) async throws -> Bool
    func resumeSession(session: String) async throws -> Bool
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
    func startMediaStreamListener()
    func stopMediaStreamListener()
}

extension AppDaemonBridgeProtocol {
    func healthSnapshot() async throws -> FaberCompanionHealthSnapshot {
        let status = try await health()
        return FaberCompanionHealthSnapshot(version: status.version, sessionsCount: status.sessionsCount ?? 0)
    }

    var usesLiveDaemonSocket: Bool {
        #if DirectStudio
        self is AppDaemonBridge
        #else
        false
        #endif
    }

    var controlSocketExists: Bool {
        #if DirectStudio
        FileManager.default.fileExists(atPath: AppDaemonBridge.resolvePaths().controlURL.path)
        #else
        false
        #endif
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

#if DirectStudio
/// Thin App-side bridge delegating control RPCs and FBM1 media streams directly to `FaberDaemonCore`.
struct AppDaemonBridge: AppDaemonBridgeProtocol, Sendable {
    let daemonPaths: DaemonPaths
    var controlSocketURL: URL { daemonPaths.controlURL }
    var mediaSocketURL: URL { daemonPaths.mediaURL }
    let mediaFrames: AsyncStream<MediaFrame>

    private let coreClient: FaberDaemonCore.FaberDaemonClient
    private let asyncClient: FaberDaemonCore.FaberDaemonAsyncClient
    private let mediaHub: MediaStreamHub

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
        let client = FaberDaemonCore.FaberDaemonClient(paths: paths, timeout: timeout)
        self.coreClient = client
        self.asyncClient = FaberDaemonCore.FaberDaemonAsyncClient(client: client)

        var capturedContinuation: AsyncStream<MediaFrame>.Continuation?
        self.mediaFrames = AsyncStream<MediaFrame>(
            bufferingPolicy: .bufferingNewest(LiveWallMetrics.mediaFrameMaxBufferDepth * 8)
        ) { continuation in
            capturedContinuation = continuation
        }
        self.mediaHub = MediaStreamHub(continuation: capturedContinuation!)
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
        let value = try await call(method: "session.connect_rfb", params: .object(params), timeout: 30)
        return try decodeValue(DaemonSessionSummary.self, from: value)
    }

    func stopSession(session: String) async throws -> Bool {
        let value = try await call(method: "session.stop", params: .object(["session": .string(session)]), timeout: 180)
        struct StopResult: Codable { let ok: Bool }
        let stopped = try decodeValue(StopResult.self, from: value).ok
        if stopped { await mediaHub.detach(session: session) }
        return stopped
    }

    func resumeSession(session: String) async throws -> Bool {
        let value = try await call(method: "target.resume", params: .object(["session": .string(session)]), timeout: 180)
        if case .object(let obj) = value, case .bool(let ok) = obj["ok"] {
            return ok
        }
        return true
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
        let stream: MediaStream = try await Task.detached(priority: .userInitiated) {
            do {
                return try client.subscribe(session: session, codecPref: codecPref, maxFps: maxFps)
            } catch {
                let mapped = Self.mapClientError(error, socketPath: socketPath)
                Self.logRPCFailure(method: "media.subscribe", sessionId: session, error: mapped, logsDirectory: logsURL)
                throw mapped
            }
        }.value
        await mediaHub.attach(session: session, stream: stream, reconnect: {
            do {
                return try client.subscribe(session: session, codecPref: codecPref, maxFps: maxFps, autoLaunch: false)
            } catch let transport as POSIXError {
                throw transport
            } catch {
                throw Self.mapClientError(error, socketPath: socketPath)
            }
        }, disconnected: disconnected)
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
        let errorCode: String
        switch error {
        case .daemonUnavailable: errorCode = "DAEMON_UNAVAILABLE"
        case .invalidResponse: errorCode = "INVALID_RESPONSE"
        case .rpcError(let code, _, _): errorCode = String(code)
        case .agentFailure(let failure): errorCode = failure.code.rawValue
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
#else
/// Fallback offline daemon bridge when `DirectStudio` trait is disabled.
/// Never touches Unix sockets, `launchctl`, or external VM/CLI processes; explains companion CLI / static review mode cleanly.
struct SandboxedAppDaemonBridge: AppDaemonBridgeProtocol, Sendable {
    let mediaFrames: AsyncStream<MediaFrame>

    private static let liveRuntimeUnavailableReason =
        "Live VM & daemon streaming requires the companion Faber CLI runtime outside Mac App Store App Sandbox. Static Design-System Audits, Asset-Binary Audits, Review artifacts, Design Atlas, and App Icon work directly here."

    init() {
        self.mediaFrames = AsyncStream<MediaFrame> { continuation in
            continuation.finish()
        }
    }

    func health() async throws -> DaemonHealthStatus {
        throw DaemonClientError.daemonUnavailable(socketPath: "sandbox", reason: Self.liveRuntimeUnavailableReason)
    }

    func listSessions(targetId: String?, platform: FaberPlatform?) async throws -> [DaemonSessionSummary] {
        []
    }

    func startSession(
        targetId: String,
        platform: FaberPlatform,
        manifestPath: String?,
        posture: FaberPosture?,
        viewport: [Int]?,
        baseURL: String?,
        bundleId: String?,
        device: String?
    ) async throws -> DaemonSessionSummary {
        throw DaemonClientError.daemonUnavailable(socketPath: "sandbox", reason: Self.liveRuntimeUnavailableReason)
    }

    func stopSession(session: String) async throws -> Bool {
        false
    }

    func resumeSession(session: String) async throws -> Bool {
        false
    }

    func runtimeCapabilities() async throws -> [FaberPlatform: DaemonRuntimeCapability] {
        [:]
    }

    func provisionTarget(platform: FaberPlatform, name: String?, dryRun: Bool) async throws -> TargetProvisionReceipt {
        throw DaemonClientError.daemonUnavailable(socketPath: "sandbox", reason: Self.liveRuntimeUnavailableReason)
    }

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
    ) async throws -> [String: TargetSetSessionResult] {
        throw DaemonClientError.daemonUnavailable(socketPath: "sandbox", reason: Self.liveRuntimeUnavailableReason)
    }

    func inspect(request: InspectRequest) async throws -> InspectObservation {
        throw DaemonClientError.daemonUnavailable(socketPath: "sandbox", reason: Self.liveRuntimeUnavailableReason)
    }

    func previewInput(_ request: PreviewInputRequest) async throws {
        throw DaemonClientError.daemonUnavailable(socketPath: "sandbox", reason: Self.liveRuntimeUnavailableReason)
    }

    func act(request: ActRequest) async throws -> ActReceipt {
        throw DaemonClientError.daemonUnavailable(socketPath: "sandbox", reason: Self.liveRuntimeUnavailableReason)
    }

    func runMatrix(manifestPath: String, targets: [String]?, scenarios: [String]?, routes: [String]?) async throws -> MatrixRunResult {
        throw DaemonClientError.daemonUnavailable(socketPath: "sandbox", reason: Self.liveRuntimeUnavailableReason)
    }

    func runDiff(beforePath: String, afterPath: String) async throws -> DiffRunResult {
        throw DaemonClientError.daemonUnavailable(socketPath: "sandbox", reason: Self.liveRuntimeUnavailableReason)
    }

    func runAudit(targetPath: String?, session: String?, snapshot: String?, platform: FaberPlatform) async throws -> FaberProtocol.AuditReceipt {
        throw DaemonClientError.daemonUnavailable(socketPath: "sandbox", reason: Self.liveRuntimeUnavailableReason)
    }

    func subscribeMedia(session: String, codecPref: String, maxFps: Int,
                        disconnected: @escaping @MainActor @Sendable (String) -> Void) async throws -> MediaSubscribeReceipt {
        throw DaemonClientError.daemonUnavailable(socketPath: "sandbox", reason: Self.liveRuntimeUnavailableReason)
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
        snapshot: String?,
        epoch: UInt64?,
        measuredRuleIds: [String],
        note: String?
    ) async throws -> PinRecord {
        throw DaemonClientError.daemonUnavailable(socketPath: "sandbox", reason: Self.liveRuntimeUnavailableReason)
    }

    func listPins(projectId: String?) async throws -> [PinRecord] {
        []
    }

    func verifyPin(pinId: String) async throws -> PinRecord? {
        nil
    }

    func resolvePin(pinId: String) async throws -> PinRecord? {
        nil
    }

    func startMediaStreamListener() {}
    func stopMediaStreamListener() {}
}
#endif
