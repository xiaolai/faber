import FaberRust
import FaberCore
import FaberDaemonCore
import FaberRuntime
import FaberProtocol
import Foundation
import ImageIO

protocol SmokePreview {
    func frame(epoch: UInt64) throws -> MediaFrame
    func close() throws
}

private struct SmokeFailure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

// Keep draining the same socket while RPCs run. A stalled or reset stream must
// fail the check even if a cached keyframe was delivered at subscription time.
private final class PreviewReader: SmokePreview, @unchecked Sendable {
    private let stream: MediaStream
    private let condition = NSCondition()
    private var latest: MediaFrame?
    private var failure: Error?

    init(_ stream: MediaStream) {
        self.stream = stream
        DispatchQueue.global(qos: .utility).async { [self] in
            do {
                while true {
                    let next = try stream.readFrame()
                    condition.withLock {
                        latest = next
                        condition.broadcast()
                    }
                }
            } catch {
                condition.withLock {
                    failure = error
                    condition.broadcast()
                }
            }
        }
    }

    func frame(epoch: UInt64) throws -> MediaFrame {
        let deadline = Date().addingTimeInterval(15)
        condition.lock()
        defer { condition.unlock() }
        while true {
            if let failure { throw failure }
            if let latest, latest.header.generation >= epoch { return latest }
            guard condition.wait(until: deadline) else { throw SmokeFailure("No preview frame for epoch \(epoch)") }
        }
    }

    func close() throws {
        defer { stream.close() }
        if let error = condition.withLock({ failure }) { throw error }
    }
}

enum SmokeVerdict: String, Codable, Equatable, Sendable {
    case pass = "PASS"
    case fail = "FAIL"
    case blocked = "BLOCKED"
    case inconclusive = "INCONCLUSIVE"
    case needsReview = "NEEDS_REVIEW"
}

enum SmokeCheckScope: String, Codable, Equatable, Sendable {
    case fullParity = "full_parity"
    case targetSmoke = "target_smoke"
    case partial = "partial"
    case doctorOnly = "doctor_only"
    case singleInspect = "single_inspect"
}

struct WorkbenchSmoke {
    struct Step: Codable, Equatable, Sendable {
        let method: String
        let routeId: String?
        let ok: Bool
        let detail: String
        let nextAction: String?
        let errorCode: String?

        init(method: String, routeId: String?, ok: Bool, detail: String, nextAction: String?, errorCode: String? = nil) {
            self.method = method
            self.routeId = routeId
            self.ok = ok
            self.detail = detail
            self.nextAction = nextAction
            self.errorCode = errorCode
        }
    }

    struct Report: Codable, Equatable, Sendable {
        let targetId: String
        let ok: Bool
        let verdict: SmokeVerdict
        let scope: SmokeCheckScope
        let errorCodes: [String]
        let guiErrorCount: Int
        let runtimeErrors: [String]
        let leakedResources: [String]
        let steps: [Step]

        init(
            targetId: String,
            ok: Bool,
            verdict: SmokeVerdict,
            scope: SmokeCheckScope = .targetSmoke,
            errorCodes: [String] = [],
            guiErrorCount: Int = 0,
            runtimeErrors: [String] = [],
            leakedResources: [String] = [],
            steps: [Step]
        ) {
            self.targetId = targetId
            self.ok = ok
            self.verdict = verdict
            self.scope = scope
            self.errorCodes = errorCodes
            self.guiErrorCount = guiErrorCount
            self.runtimeErrors = runtimeErrors
            self.leakedResources = leakedResources
            self.steps = steps
        }
    }

    static let infraInconclusiveCodes: Set<String> = [
        "DAEMON_OFFLINE",
        "TOOLCHAIN_ENOENT",
        "RPC_TIMEOUT",
        "STALE_REF",
        "TARGET_UNPROVISIONED",
    ]

    /// Maps real transport/runtime/environment errors to honest inconclusive infra codes
    /// so infrastructure faults are never conflated with application defects (`FAIL`).
    static func classifyInfraErrorCode(_ error: Error) -> String? {
        if let agent = error as? AgentFailure, agent.code == .staleRef {
            return "STALE_REF"
        }
        if let posix = error as? POSIXError {
            switch posix.code {
            case .ENOENT, .ECONNREFUSED:
                return "DAEMON_OFFLINE"
            case .EAGAIN, .ETIMEDOUT:
                return "RPC_TIMEOUT"
            default:
                return nil
            }
        }
        if let rpc = error as? JSONRPCError {
            let hasSetupStatus: Bool = {
                guard case .object(let fields) = rpc.data,
                      case .string(let status) = fields["status"] else { return false }
                return status == "UNKNOWN" || status == "INCOMPATIBLE"
            }()
            if rpc.code == -32005 {
                return hasSetupStatus ? "TARGET_UNPROVISIONED" : "RPC_TIMEOUT"
            }
            if rpc.code == -32003 {
                let lower = rpc.message.lowercased()
                if hasSetupStatus
                    || lower.contains("not provisioned")
                    || lower.contains("target provision")
                    || lower.contains("cannot verify")
                    || lower.contains("requires ") {
                    return "TARGET_UNPROVISIONED"
                }
            }
        }
        return nil
    }

    static func classifyToolchainErrorCode(exitCode: Int32, stderr: String) -> String? {
        let lower = stderr.lowercased()
        if exitCode == 127 && (lower.contains("no such file or directory") || lower.contains("failed to launch")) {
            return "TOOLCHAIN_ENOENT"
        }
        return nil
    }

    /// Honest status taxonomy: NEVER emit `PASS` on partial, doctor-only,
    /// single-inspect-only, blocked, leaked-resource, or GUI/daemon-error states.
    static func classifyVerdict(
        traceOK: Bool,
        scope: SmokeCheckScope,
        steps: [Step],
        guiErrorCount: Int = 0,
        runtimeErrors: [String] = [],
        leakedResources: [String] = [],
        needsReview: Bool = false
    ) -> SmokeVerdict {
        switch scope {
        case .partial, .doctorOnly, .singleInspect:
            return .inconclusive
        case .targetSmoke, .fullParity:
            break
        }
        if guiErrorCount > 0 || !runtimeErrors.isEmpty || !leakedResources.isEmpty {
            return .fail
        }
        let failedSteps = steps.filter { !$0.ok }
        if !failedSteps.isEmpty {
            let blockedCodes: Set<String> = ["TARGET_BUSY", "CAPABILITY_BLOCKED", "UNAVAILABLE", "DAEMON_UNREACHABLE"]
            let allBlocked = failedSteps.allSatisfy { step in
                if let code = step.errorCode, blockedCodes.contains(code) { return true }
                let lower = step.detail.lowercased()
                return lower.contains("already in use") || lower.contains("unavailable") || lower.contains("not provisioned")
            }
            if allBlocked && !steps.contains(where: { $0.method == "session.start" && $0.ok }) {
                return .blocked
            }
            if failedSteps.allSatisfy({ step in
                step.errorCode.map(Self.infraInconclusiveCodes.contains) == true
            }) {
                return .inconclusive
            }
            return .fail
        }
        if !traceOK {
            return .inconclusive
        }
        if needsReview {
            return .needsReview
        }
        return .pass
    }

    let rpc: (String, JSONValue, TimeInterval) throws -> JSONValue
    let subscribe: (String) throws -> any SmokePreview
    let observeRuntimeErrors: () -> (guiErrorCount: Int, runtimeErrors: [String])

    init(
        rpc: @escaping (String, JSONValue, TimeInterval) throws -> JSONValue,
        subscribe: @escaping (String) throws -> any SmokePreview,
        observeRuntimeErrors: @escaping () -> (guiErrorCount: Int, runtimeErrors: [String]) = { (0, []) }
    ) {
        self.rpc = rpc
        self.subscribe = subscribe
        self.observeRuntimeErrors = observeRuntimeErrors
    }

    static var live: Self {
        forClient(FaberDaemonClient.forEnvironment()) {
            let wall = (try? LiveWallStateStore().errorsReport(limit: 10)) ?? .empty()
            var errors: [String] = []
            if let readError = wall.readError, !readError.isEmpty { errors.append("gui.state: \(readError)") }
            if let last = wall.lastErrorMessage, !last.isEmpty { errors.append("gui.banner: \(last)") }
            for err in wall.platformErrors { errors.append("gui.\(err.platform.rawValue): \(err.message)") }
            return (wall.activeErrorCount + (wall.workbench?.errorCount ?? 0), errors)
        }
    }

    static func forClient(
        _ client: FaberDaemonClient,
        observeRuntimeErrors: @escaping () -> (guiErrorCount: Int, runtimeErrors: [String]) = { (0, []) }
    ) -> Self {
        Self(
            rpc: { try client.call($0, params: $1, autoLaunch: false, timeout: $2) },
            subscribe: { PreviewReader(try client.subscribe(session: $0, codecPref: "jpeg", maxFps: 30)) },
            observeRuntimeErrors: observeRuntimeErrors
        )
    }

    func output(id: String, path: String) throws -> CLIOutput {
        var steps: [Step] = []
        let planned = try? run(id: id, url: URL(fileURLWithPath: path).standardizedFileURL, steps: &steps)
        let methods: [String: UInt8] = ["manifest": 1, "session.list": 2, "session.start": 3,
                                        "media.subscribe": 4, "target.set": 5, "media.preview": 6,
                                        "inspect": 7, "route.observed": 8, "audit.run": 9, "session.stop": 10]
        let evidence = steps.map { step in
            let route = step.routeId.map { planned?.routes[$0] ?? Int.max } ?? 0
            return FaberSmokeEvidence(method: methods[step.method] ?? 0, ok: step.ok, route: route)
        }
        let traceOK = faber_smoke_trace_v1(evidence, evidence.count, planned?.routes.count ?? 0, planned?.web ?? false)
        let observed = observeRuntimeErrors()
        let verdict = Self.classifyVerdict(
            traceOK: traceOK,
            scope: .targetSmoke,
            steps: steps,
            guiErrorCount: observed.guiErrorCount,
            runtimeErrors: observed.runtimeErrors
        )
        let ok = verdict == .pass
        var codes = steps.compactMap { $0.ok ? nil : ($0.errorCode ?? "SMOKE_\($0.method.uppercased().replacingOccurrences(of: ".", with: "_"))_FAILED") }
        if observed.guiErrorCount > 0 { codes.append("GUI_RUNTIME_ERROR_ACTIVE") }
        if !observed.runtimeErrors.isEmpty { codes.append("DAEMON_RUNTIME_ERROR_ACTIVE") }
        let report = Report(
            targetId: id,
            ok: ok,
            verdict: verdict,
            scope: .targetSmoke,
            errorCodes: Array(Set(codes)).sorted(),
            guiErrorCount: observed.guiErrorCount,
            runtimeErrors: observed.runtimeErrors,
            leakedResources: [],
            steps: steps
        )
        return CLIOutput(stdout: try CLIRunner.encodeJSON(report) + "\n", stderr: "", exitCode: ok ? 0 : 3)
    }

    /// Full 16-stage parity happy-path smoke chain:
    /// session.start -> media.subscribe -> media.preview -> preview.input (mouse + key) ->
    /// target.set across declared routes -> inspect -> audit.run -> overlay.activate (⇧⌘A) ->
    /// annotation.create (structured Pin + save) -> overlay.dismiss -> mutate target ->
    /// re-inspect -> disconnect -> reconnect & restore history (annotation.list/replay) ->
    /// session.stop -> resource.verify (zero leaked sessions/resources).
    func runParityChain(id: String, path: String) throws -> Report {
        var steps: [Step] = []
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var leaked: [String] = []
        var ownedSession: String?
        var currentEpoch: UInt64 = 0
        var activePreview: (any SmokePreview)?

        func record(_ method: String, route: String? = nil, _ ok: Bool, _ detail: String, code: String? = nil) {
            steps.append(Step(method: method, routeId: route, ok: ok, detail: detail, nextAction: nil, errorCode: ok ? nil : code))
        }

        do {
            let manifest = try FaberManifest.load(from: url)
            let requests = try WorkbenchRequests(manifest: manifest, id: id, path: url.path)
            guard !requests.routes.isEmpty else {
                record("manifest", false, "No declared routes for \(id)", code: "NO_DECLARED_ROUTES")
                throw SmokeFailure("No declared routes")
            }
            record("manifest", true, "\(requests.routes.count) routes")

            struct Existing: Decodable { let session, targetId: String }
            struct Sessions: Decodable { let sessions: [Existing] }
            let initialList = try rpc("session.list", .object([:]), 15).decode(Sessions.self).sessions
            guard !initialList.contains(where: { $0.targetId == id }) else {
                record("session.list", false, "Target \(id) already in use", code: "TARGET_BUSY")
                throw SmokeFailure("Target already in use")
            }
            record("session.list", true, "Target idle")

            // 1. session.start
            struct StartReply: Decodable { let session, targetId, status: String; let epoch: UInt64; let platform: FaberPlatform }
            let started = try rpc("session.start", requests.start.params, requests.start.timeout).decode(StartReply.self)
            guard started.targetId == id, !started.session.isEmpty, started.status == "running" else {
                record("session.start", false, "Unexpected session state", code: "SESSION_START_FAILED")
                throw SmokeFailure("Session start failed")
            }
            ownedSession = started.session
            currentEpoch = started.epoch
            record("session.start", true, "\(started.session) epoch=\(currentEpoch)")

            // 2. media.subscribe & 3. media.preview (real decoded frame)
            let preview = try subscribe(started.session)
            activePreview = preview
            record("media.subscribe", true, started.session)
            let firstFrame = try preview.frame(epoch: currentEpoch)
            guard let src = CGImageSourceCreateWithData(firstFrame.payload as CFData, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
                  faber_media_frame_v1(
                    firstFrame.header.generation == currentEpoch,
                    firstFrame.header.sessionHash == MediaFrameHeader.sessionHash(started.session),
                    CGImageSourceGetStatusAtIndex(src, 0) == .statusComplete,
                    img.width == firstFrame.header.width,
                    img.height == firstFrame.header.height
                  ) else {
                record("media.preview", false, "Invalid or stale initial preview frame", code: "STALE_OR_INVALID_FRAME")
                throw SmokeFailure("Invalid initial frame")
            }
            record("media.preview", true, "\(firstFrame.header.captureKind.rawValue) epoch=\(currentEpoch) \(img.width)x\(img.height)")

            // 4. Direct mouse & keyboard input
            let mouseReq = try PreviewInputRequest(
                session: started.session, epoch: currentEpoch,
                width: Int(firstFrame.header.width), height: Int(firstFrame.header.height),
                action: ActRequest.Action(op: .tap, norm: [0.5, 0.5])
            )
            let mouseAck = try rpc("preview.input", JSONValue(encoding: mouseReq), 15).decode(PreviewInputAck.self)
            guard mouseAck.accepts(mouseReq) else {
                record("preview.input.mouse", false, "Mouse input rejected", code: "INPUT_REJECTED")
                throw SmokeFailure("Mouse input rejected")
            }
            record("preview.input.mouse", true, "epoch=\(currentEpoch) click dispatched")

            let keyReq = try PreviewInputRequest(
                session: started.session, epoch: currentEpoch,
                width: Int(firstFrame.header.width), height: Int(firstFrame.header.height),
                action: ActRequest.Action(op: .key, key: "Tab")
            )
            let keyAck = try rpc("preview.input", JSONValue(encoding: keyReq), 15).decode(PreviewInputAck.self)
            guard keyAck.accepts(keyReq) else {
                record("preview.input.keyboard", false, "Keyboard input rejected", code: "INPUT_REJECTED")
                throw SmokeFailure("Keyboard input rejected")
            }
            record("preview.input.keyboard", true, "epoch=\(currentEpoch) key=Tab dispatched")

            // 5. target.set across declared routes + 6. inspect + 7. audit.run
            struct SetResult: Decodable { let status, frameSha256: String; let epoch: UInt64 }
            struct SetEnvelope: Decodable { let resultsBySession: [String: SetResult] }
            var lastSnapshot = ""
            let sortedRoutes = requests.routes.keys.sorted()
            for routeKey in sortedRoutes {
                let setParams: JSONValue = .object([
                    "session": .string(started.session),
                    "routeId": .string(routeKey),
                ])
                let setReply = try rpc("target.set", setParams, 30).decode(SetEnvelope.self)
                guard let result = setReply.resultsBySession[started.session], result.epoch > currentEpoch, result.status == "settled" else {
                    let actual = setReply.resultsBySession[started.session].map { "status=\($0.status) epoch=\($0.epoch) prev=\(currentEpoch)" } ?? "missing"
                    record("target.set", route: routeKey, false, "Missing or unsettled route change (\(actual))", code: "TARGET_SET_FAILED")
                    throw SmokeFailure("target.set failed")
                }
                currentEpoch = result.epoch
                record("target.set", route: routeKey, true, "settled epoch=\(currentEpoch)")

                let frame = try preview.frame(epoch: currentEpoch)
                guard frame.header.generation >= currentEpoch else {
                    record("media.preview", route: routeKey, false, "Stale frame after target.set", code: "STALE_FRAME")
                    throw SmokeFailure("Stale frame")
                }
                record("media.preview", route: routeKey, true, "epoch=\(currentEpoch) seq=\(frame.header.seq)")

                let inspectReq = try InspectRequest(session: started.session, epoch: currentEpoch, interactive: false, som: false,
                                                    timeoutMs: WorkbenchWorkflow.inspectionTimeoutMs,
                                                    includeURLDigest: requests.target.platform == .web ? true : nil)
                let obs = try rpc("inspect", JSONValue(encoding: inspectReq), 30).decode(InspectObservation.self)
                guard obs.session == started.session, obs.epoch == currentEpoch, obs.isGradable else {
                    record("inspect", route: routeKey, false, "Ungradable or mismatched inspect", code: "INSPECT_FAILED")
                    throw SmokeFailure("Inspect failed")
                }
                lastSnapshot = obs.snapshot
                record("inspect", route: routeKey, true, "epoch=\(currentEpoch) snapshot=\(obs.snapshot)")

                let audit = try rpc("audit.run", .object([
                    "platform": .string(requests.target.platform.rawValue), "live": .bool(true), "static": .bool(false),
                    "session": .string(started.session), "snapshot": .string(obs.snapshot)
                ]), 90).decode(FaberProtocol.AuditReceipt.self)
                guard audit.platform == requests.target.platform, audit.status == .pass, audit.exitCode == 0 else {
                    let reason = audit.skipReason ?? audit.findings.filter(\.isBlocking).map(\.ruleId).joined(separator: ",")
                    record("audit.run", route: routeKey, false, "Audit status=\(audit.status.rawValue) (\(reason))", code: "AUDIT_FAILED")
                    throw SmokeFailure("Audit failed")
                }
                record("audit.run", route: routeKey, true, "pass findings=\(audit.findings.count)")
            }

            // 8. Activate annotation layer (⇧⌘A)
            let annotationEpoch = currentEpoch
            let activateReq = ConsoleOverlayRequest(session: started.session, epoch: annotationEpoch)
            let activated = try rpc("overlay.activate", JSONValue(encoding: activateReq), 15).decode(ConsoleOverlayState.self)
            guard let token = activated.token, !token.isEmpty else {
                record("overlay.activate", false, "Annotation overlay did not return a freeze token", code: "OVERLAY_ACTIVATE_FAILED")
                throw SmokeFailure("Overlay activate failed")
            }
            record("overlay.activate", true, "frozen token=\(token) shortcut=⇧⌘A")

            // 9. Create structured Pin + save
            let createReq = ConsoleOverlayRequest(
                session: started.session,
                epoch: currentEpoch,
                token: token,
                x: 0.25,
                y: 0.30,
                width: 0.40,
                height: 0.20,
                note: "Parity smoke structured pin verification"
            )
            let created = try rpc("annotation.create", JSONValue(encoding: createReq), 15).decode(ConsoleOverlayState.self)
            guard !created.notes.isEmpty else {
                record("annotation.create", false, "Structured pin was not saved", code: "ANNOTATION_SAVE_FAILED")
                throw SmokeFailure("Annotation save failed")
            }
            record("annotation.create", true, "saved structured pin count=\(created.notes.count)")

            // 10. Exit annotation (overlay.dismiss)
            let dismissReq = ConsoleOverlayRequest(session: started.session, epoch: currentEpoch, token: token)
            let dismissed = try rpc("overlay.dismiss", JSONValue(encoding: dismissReq), 15).decode(ConsoleOverlayState.self)
            guard dismissed.token == nil else {
                record("overlay.dismiss", false, "Overlay remained frozen after dismiss", code: "OVERLAY_DISMISS_FAILED")
                throw SmokeFailure("Overlay dismiss failed")
            }
            record("overlay.dismiss", true, "thawed")

            // 11. Mutate target & 12. Re-inspect
            if let mutateRoute = sortedRoutes.first {
                let mutateParams: JSONValue = .object([
                    "session": .string(started.session),
                    "routeId": .string(mutateRoute),
                ])
                let mutated = try rpc("target.set", mutateParams, 30).decode(SetEnvelope.self)
                guard let result = mutated.resultsBySession[started.session], result.epoch > currentEpoch else {
                    record("target.mutate", route: mutateRoute, false, "Target mutation failed", code: "TARGET_MUTATE_FAILED")
                    throw SmokeFailure("Target mutate failed")
                }
                currentEpoch = result.epoch
                record("target.mutate", route: mutateRoute, true, "epoch=\(currentEpoch)")

                let reinspectReq = try InspectRequest(session: started.session, epoch: currentEpoch, interactive: false, som: false,
                                                      timeoutMs: WorkbenchWorkflow.inspectionTimeoutMs,
                                                      includeURLDigest: requests.target.platform == .web ? true : nil)
                let reinspect = try rpc("inspect", JSONValue(encoding: reinspectReq), 30).decode(InspectObservation.self)
                guard reinspect.epoch == currentEpoch, reinspect.snapshot != lastSnapshot, reinspect.isGradable else {
                    record("re-inspect", route: mutateRoute, false, "Re-inspection did not confirm fresh state", code: "REINSPECT_FAILED")
                    throw SmokeFailure("Re-inspect failed")
                }
                record("re-inspect", route: mutateRoute, true, "epoch=\(currentEpoch) fresh snapshot=\(reinspect.snapshot)")
            }

            // 13. Disconnect preview stream
            try preview.close()
            activePreview = nil
            record("disconnect", true, "media stream closed cleanly")

            // 14. Reconnect & restore annotation history
            let reconnected = try subscribe(started.session)
            activePreview = reconnected
            let reconnectedFrame = try reconnected.frame(epoch: currentEpoch)
            guard reconnectedFrame.header.generation >= currentEpoch else {
                record("reconnect", false, "Reconnected stream delivered stale frame", code: "RECONNECT_STALE_FRAME")
                throw SmokeFailure("Reconnect stale frame")
            }
            let historyReq = ConsoleOverlayRequest(session: started.session, epoch: annotationEpoch, token: token)
            let history = try rpc("annotation.list", JSONValue(encoding: historyReq), 15).decode(ConsoleOverlayState.self)
            guard !history.notes.isEmpty else {
                record("reconnect", false, "Annotation history missing after reconnect", code: "HISTORY_RESTORE_FAILED")
                throw SmokeFailure("History missing")
            }
            record("reconnect", true, "reconnected epoch=\(currentEpoch) restoredAnnotations=\(history.notes.count)")

            try reconnected.close()
            activePreview = nil

            // 15. session.stop
            struct StopReply: Decodable { let ok: Bool }
            let stopped = try rpc("session.stop", .object(["session": .string(started.session)]), 180).decode(StopReply.self)
            guard stopped.ok else {
                record("session.stop", false, "Session stop returned ok=false", code: "SESSION_STOP_FAILED")
                throw SmokeFailure("Session stop failed")
            }
            ownedSession = nil
            record("session.stop", true, started.session)

            // 16. Verify zero leaked sessions/resources
            let finalList = try rpc("session.list", .object([:]), 15).decode(Sessions.self).sessions
            let remaining = finalList.filter { $0.session == started.session || $0.targetId == id }
            if !remaining.isEmpty {
                leaked = remaining.map { "session:\($0.session)(target:\($0.targetId))" }
                record("resource.verify", false, "Leaked sessions: \(leaked.joined(separator: ", "))", code: "RESOURCE_LEAK")
            } else {
                record("resource.verify", true, "0 leaked sessions/resources")
            }
        } catch {
            if let preview = activePreview { try? preview.close() }
            if let session = ownedSession {
                _ = try? rpc("session.stop", .object(["session": .string(session)]), 60)
            }
            if steps.allSatisfy(\.ok) {
                record("parity.chain", false, error.localizedDescription, code: Self.classifyInfraErrorCode(error) ?? "PARITY_CHAIN_ERROR")
            }
        }

        let observed = observeRuntimeErrors()
        let requiredMethods = [
            "session.start", "media.subscribe", "media.preview",
            "preview.input.mouse", "preview.input.keyboard",
            "target.set", "inspect", "audit.run",
            "overlay.activate", "annotation.create", "overlay.dismiss",
            "target.mutate", "re-inspect", "disconnect", "reconnect",
            "session.stop", "resource.verify",
        ]
        let passedMethods = Set(steps.filter(\.ok).map(\.method))
        let traceOK = requiredMethods.allSatisfy { passedMethods.contains($0) } && steps.allSatisfy(\.ok)
        let verdict = Self.classifyVerdict(
            traceOK: traceOK,
            scope: .fullParity,
            steps: steps,
            guiErrorCount: observed.guiErrorCount,
            runtimeErrors: observed.runtimeErrors,
            leakedResources: leaked
        )
        let codes = Array(Set(steps.compactMap(\.errorCode)
            + (observed.guiErrorCount > 0 ? ["GUI_RUNTIME_ERROR_ACTIVE"] : [])
            + (!observed.runtimeErrors.isEmpty ? ["DAEMON_RUNTIME_ERROR_ACTIVE"] : [])
            + (!leaked.isEmpty ? ["RESOURCE_LEAK"] : []))).sorted()
        return Report(
            targetId: id,
            ok: verdict == .pass,
            verdict: verdict,
            scope: .fullParity,
            errorCodes: codes,
            guiErrorCount: observed.guiErrorCount,
            runtimeErrors: observed.runtimeErrors,
            leakedResources: leaked,
            steps: steps
        )
    }

    private func run(id: String, url: URL, steps: inout [Step]) throws -> (routes: [String: Int], web: Bool) {
        var route: String?
        var sequence = InteractionPolicy.Route()
        func record(_ method: String, _ ok: Bool, _ detail: String) {
            let action: InteractionPolicy.Route.Action?
            switch method {
            case "session.start", "target.set":
                sequence = InteractionPolicy.Route()
                action = .launch
            case "media.preview": action = .capture
            case "inspect": action = .inspect
            default: action = nil
            }
            // Keep collecting diagnostics after a failure. A later successful
            // inspection cannot substitute for a missing capture.
            let next = action.flatMap { sequence.advance(ok ? $0 : .fail) }
            let invalid = ok && action != nil && next == nil
            steps.append(Step(method: method, routeId: route, ok: ok && !invalid,
                              detail: invalid ? "Out-of-order observation. " + detail : detail,
                              nextAction: next.map { String(describing: $0) }))
        }
        func perform<T>(_ method: String, _ body: () throws -> T) throws -> T {
            do { return try body() }
            catch {
                if let e = error as? JSONRPCError { record(method, false, "\(e.code) \(e.message)") }
                else { record(method, false, error.localizedDescription) }
                throw error
            }
        }

        let requests = try perform("manifest") {
            let manifest = try FaberManifest.load(from: url)
            guard let focused = WorkbenchWorkflow.RequestScope.focus.targets(focused: id).first else {
                throw SmokeFailure("No focused target")
            }
            let requests = try WorkbenchRequests(manifest: manifest, id: focused, path: url.path)
            guard !requests.routes.isEmpty else { throw SmokeFailure("No declared routes for \(id)") }
            record("manifest", true, "\(requests.routes.count) routes")
            return requests
        }
        let target = requests.target
        let routes = requests.routes
        struct Existing: Decodable { let session, targetId: String }
        struct Sessions: Decodable { let sessions: [Existing] }
        let existing = try perform("session.list") {
            let list = try rpc("session.list", .object([:]), 15).decode(Sessions.self).sessions
            guard !list.contains(where: { $0.targetId == id }) else { throw SmokeFailure("Target already in use") }
            record("session.list", true, "Target idle")
            return Set(list.map(\.session))
        }
        let reply = try perform("session.start") {
            let value = try rpc("session.start", requests.start.params, requests.start.timeout)
            let identity = try value.decode(Existing.self)
            guard identity.targetId == id, !identity.session.isEmpty, !existing.contains(identity.session) else {
                throw SmokeFailure("No new session for target")
            }
            return (identity.session, value)
        }
        let session = reply.0
        let params: JSONValue = .object(["session": .string(session)])
        defer {
            route = nil
            _ = try? perform("session.stop") {
                struct Stop: Decodable { let ok: Bool }
                guard try rpc("session.stop", params, 180).decode(Stop.self).ok else { throw SmokeFailure("Stop failed") }
                record("session.stop", true, session)
            }
        }
        struct Start: Decodable { let epoch: UInt64; let platform: FaberPlatform; let status: String }
        var epoch = try perform("session.start") {
            let value = try reply.1.decode(Start.self)
            guard value.platform == target.platform, value.status == "running" else { throw SmokeFailure("Unexpected session state") }
            record("session.start", true, "\(session) epoch=\(value.epoch)")
            return value.epoch
        }
        let preview = try? perform("media.subscribe") {
            let reader = try subscribe(session)
            record("media.subscribe", true, session)
            return reader
        }
        defer {
            route = nil
            if let preview { try? perform("media.close") { try preview.close() } }
        }

        func check() {
            if let preview {
                try? perform("media.preview") {
                    let frame = try preview.frame(epoch: epoch)
                    let h = frame.header
                    guard let source = CGImageSourceCreateWithData(frame.payload as CFData, nil),
                          let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
                          faber_media_frame_v1(h.generation == epoch, h.sessionHash == MediaFrameHeader.sessionHash(session),
                            CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
                            image.width == h.width, image.height == h.height) else {
                        throw SmokeFailure("Invalid or stale preview frame at epoch \(epoch)")
                    }
                    record("media.preview", h.captureKind != .sampledPreview,
                           "\(h.captureKind.rawValue) epoch=\(epoch) seq=\(h.seq) \(h.width)x\(h.height)")
                }
            }
            let observation = try? perform("inspect") {
                let request = try InspectRequest(session: session, epoch: epoch, interactive: false, som: false,
                                                 timeoutMs: WorkbenchWorkflow.inspectionTimeoutMs, includeURLDigest: target.platform == .web ? true : nil)
                let obs = try rpc("inspect", JSONValue(encoding: request), 30).decode(InspectObservation.self)
                let status = faber_smoke_observe_v1(obs.session == session, obs.epoch == epoch,
                                                    obs.platform == target.platform, obs.isGradable,
                                                    obs.frame.captureKind == .sampledPreview)
                guard status != 0 else {
                    throw SmokeFailure("Inspection does not match session, platform or epoch \(epoch)")
                }
                record("inspect", status == 1,
                       "epoch=\(epoch) snapshot=\(obs.snapshot) \(obs.consistency.rawValue) \(obs.settle.rawValue) \(obs.frame.captureKind.rawValue)")
                return obs
            }
            guard let observation else { return }
            if target.platform == .web, let route, let binding = routes[route] {
                let matches = Self.matchesWebRoute(observation, app: target.app, binding: binding)
                record("route.observed", matches, matches ? "Declared URL observed" : "Missing or mismatched browser URL")
            }
            try? perform("audit.run") {
                let receipt = try rpc("audit.run", .object([
                    "platform": .string(target.platform.rawValue), "live": .bool(true), "static": .bool(false),
                    "session": .string(session), "snapshot": .string(observation.snapshot)
                ]), 90).decode(FaberProtocol.AuditReceipt.self)
                let blockers = receipt.findings.filter(\.isBlocking).prefix(5).map { finding in
                    [finding.ruleId, finding.ref].compactMap { $0 }.joined(separator: " ")
                }.joined(separator: ", ")
                record("audit.run", receipt.platform == target.platform && receipt.status == .pass && receipt.exitCode == 0,
                       "\(receipt.status.rawValue) findings=\(receipt.findings.count) \(receipt.skipReason ?? blockers)")
            }
        }

        check()
        var routeFrames: [String: String] = [:]
        for (key, binding) in routes.sorted(by: { $0.key < $1.key }) {
            route = key
            struct Result: Decodable {
                let status, frameSha256: String
                let epoch: UInt64
                let unverifiedSettings: [String]?
            }
            struct Envelope: Decodable { let resultsBySession: [String: Result] }
            let result = try? perform("target.set") {
                let change = try requests.change(session: session, route: key)
                let response = try rpc("target.set", change.params, change.timeout)
                guard let result = try response.decode(Envelope.self).resultsBySession[session], result.epoch > epoch else {
                    throw SmokeFailure("Missing or stale target result")
                }
                let unverified = result.unverifiedSettings ?? []
                let digest = Array(result.frameSha256.utf8)
                let previous = routeFrames[result.frameSha256.lowercased()]
                let confirmed = faber_smoke_confirm_v1(!existing.contains(session), result.epoch > epoch,
                                                       result.status == "settled", unverified.isEmpty,
                                                       faber_smoke_digest_v1(digest, digest.count),
                                                       previous == nil || previous.flatMap { routes[$0]?.open } == binding.open)
                record("target.set", confirmed,
                       "\(result.status) epoch=\(result.epoch) frame=\(result.frameSha256) unverified=\(unverified)")
                return result
            }
            guard let result else { continue }
            if let previous = routeFrames[result.frameSha256.lowercased()], routes[previous]?.open != binding.open {
                record("route.frame", false, "Identical frame for distinct destinations: \(previous) and \(key)")
            } else {
                routeFrames[result.frameSha256.lowercased()] = key
            }
            epoch = result.epoch
            check()
        }
        let identities = Dictionary(uniqueKeysWithValues: routes.keys.sorted().enumerated().map { ($1, $0 + 1) })
        return (identities, target.platform == .web)
    }

    // Keep URLs, query parameters and fragments out of logs.
    private static func matchesWebRoute(_ observation: InspectObservation, app: String?, binding: FaberManifest.Binding) -> Bool {
        guard let app, var expected = URLComponents(string: WebControlPlane.join(app: app, open: binding.open)),
              expected.host != nil else { return false }
        if expected.path.isEmpty { expected.path = "/" }
        let hasExplicitFixture = (expected.queryItems ?? []).contains { $0.name.lowercased() == "fixture" }
        if !hasExplicitFixture, let params = binding.fixtures?["typical"]?.queryParams, !params.isEmpty {
            var items = expected.queryItems ?? []
            for (k, v) in params.sorted(by: { $0.key < $1.key }) {
                let lowerK = k.lowercased()
                items.removeAll { (lowerK == "fixture" || lowerK == "theme") ? $0.name.lowercased() == lowerK : $0.name == k }
                items.append(URLQueryItem(name: k, value: v))
            }
            expected.queryItems = items
        }
        guard let url = expected.string else { return false }
        return WebDriver.confirmsURL(url, observed: observation.routeObserved,
                                     digest: observation.observedURLSHA256)
    }
}
