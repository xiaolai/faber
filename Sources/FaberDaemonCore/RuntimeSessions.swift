#if !FABER_APP_STORE
import Foundation
import FaberProtocol
import FaberCore
import FaberRuntime

/// Bridge the installed live adapters to the daemon. A sampled capture without
/// a synchronous AX/DOM snapshot is deliberately ineligible for grading.
struct RuntimeSessions: SessionRuntime {
    let paths: DaemonPaths
    private var sessionsURL: URL { paths.databaseURL.deletingLastPathComponent().appendingPathComponent("live-sessions.json") }

    private func manager(for session: Session? = nil) -> LiveSessionManager {
        var adapters: [LivePlatform: any LiveSurfaceAdapter]?
        if let session, session.platform == .web {
            let key = ArtifactStore.sha256(Data(session.session.utf8))
            adapters = [.web: WebLiveAdapter(daemonDirectory: paths.directory.appendingPathComponent("web/\(key)"))]
        }
        return LiveSessionManager(sessionsFileURL: sessionsURL, customAdapters: adapters)
    }

    func start(_ request: SessionStart) throws -> LiveSession {
        let target = try request.manifestPath.map { path -> FaberManifest.Target in
            let manifest = try FaberManifest.load(from: URL(fileURLWithPath: path))
            guard let target = manifest.targets[request.targetId], target.platform == request.platform else {
                throw JSONRPCError.invalid("Target and platform must match the manifest")
            }
            return target
        }
        guard let platform = LivePlatform(rawValue: request.platform.rawValue) else { throw JSONRPCError.invalid() }
        let viewport = request.viewport ?? target?.viewport
        let posture = (request.posture ?? target?.posture).flatMap { DevicePosture(rawValue: $0.rawValue) }
        let options = LiveStartOptions(
            device: request.device, posture: posture, host: "local",
            baseURL: platform == .web ? request.baseURL ?? target?.app : nil,
            viewportWidth: viewport?.first, viewportHeight: viewport?.last,
            bundleId: platform == .web ? nil : request.bundleId ?? target?.app,
            allowHostWindow: false)
        return try manager().start(platform: platform, options: options, targetId: request.targetId, source: "studio")
    }

    func discardStart(_ live: LiveSession) throws {
        // Undo only this registration. A preexisting guest may still be shared.
        try manager().forgetStoppedSession(platform: live.platform, sessionId: live.sessionId)
    }

    func stop(_ session: Session) throws -> Bool {
        let manager = manager(for: session)
        guard let platform = LivePlatform(rawValue: session.platform.rawValue),
              let live = manager.activeSession(for: platform, sessionId: session.session) else {
            throw JSONRPCError.offline("No matching runtime session to stop")
        }
        if platform == .windows, let vmName = live.metadata["vmName"] {
            let shared = manager.loadActiveSessions().contains {
                $0.sessionId != live.sessionId && $0.platform == platform && $0.metadata["vmName"] == vmName
            }
            if !shared {
                let vm = try LocalVMManager().stop(platform: .windows, name: vmName)
                guard vm.ok, vm.state == "stopped" else { throw JSONRPCError.offline("Guest still running") }
            }
            try manager.forgetStoppedSession(platform: platform, sessionId: live.sessionId)
            return !shared
        }
        let receipt = try manager.stop(platform: platform, sessionId: live.sessionId,
                                       adapterOwnsSession: platform == .web, source: "studio")
        guard receipt.ok else { throw JSONRPCError.offline("Session shutdown was not confirmed") }
        return receipt.action == "stop"
    }

    func apply(_ values: [String: JSONValue], session: Session) throws {
        struct Change: Decodable {
            let routeId, fixture: String?
            let theme: LiveTheme?
            let posture: DevicePosture?
        }
        let change = try JSONValue.object(values).decode(Change.self)
        guard values["contrast"] == nil, values["textScale"] == nil, values["locale"] == nil else {
            throw JSONRPCError.offline("This adapter cannot confirm contrast, text scale or locale.")
        }
        let manager = manager(for: session)
        guard let platform = LivePlatform(rawValue: session.platform.rawValue),
              let live = manager.activeSession(for: platform, sessionId: session.session) else {
            throw JSONRPCError.offline("Missing live session")
        }
        if let posture = change.posture, posture != live.posture {
            let receipt = try manager.input(platform: platform, action: .posture(posture),
                                            sessionId: session.session, source: "studio")
            guard receipt.ok else { throw JSONRPCError.offline("Resize failed") }
        }
        guard change.routeId != nil || change.theme != nil || change.fixture != nil else { return }
        let routeId = change.routeId ?? live.metadata["routeId"] ?? "base"
        let route: RouteDefinition
        if let path = session.manifestPath {
            let manifest = try FaberManifest.load(from: URL(fileURLWithPath: path))
            guard let declared = manifest.routes[routeId], let binding = declared.targets[session.targetId] else {
                throw JSONRPCError.invalid("The requested route is not declared for this target")
            }
            let fixtures = (binding.fixtures ?? [:]).map { name, options in
                RouteFixture(name: name, description: options.description, queryParams: options.queryParams)
            }
            route = RouteDefinition(id: routeId, title: declared.title, group: "", deepLink: binding.open,
                                    fixtures: fixtures, platforms: [platform])
        } else {
            guard platform == .web, let base = live.metadata["baseURL"] else {
                throw JSONRPCError.invalid("A manifest is required to resolve routes")
            }
            let path = change.routeId ?? live.metadata["currentURL"] ?? base
            route = RouteDefinition(id: routeId, title: routeId, group: "", deepLink: path,
                                    webPath: path, fixtures: [], platforms: [.web])
        }
        let manifest = RouteManifest(app: session.targetId, deepLinkScheme: "faber",
                                     webBaseURL: live.metadata["baseURL"], routes: [route])
        let result = try manager.navigate(manifest: manifest, routeId: routeId, platform: platform,
                                          theme: change.theme, fixture: change.fixture, sessionId: session.session,
                                          source: "studio")
        guard result.ok else { throw JSONRPCError.offline("Navigation failed") }
    }

    func inspect(_ request: InspectRequest, session: Session) throws -> InspectObservation {
        guard let platform = LivePlatform(rawValue: session.platform.rawValue) else { throw JSONRPCError.invalid() }
        let manager = manager(for: session)
        let staging = paths.directory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: staging) }
        let capture = try manager.snapshot(platform: platform, outputPath: staging.path,
                                           sessionId: session.session, source: "studio")
        guard capture.ok else { throw JSONRPCError.offline("Capture failed") }
        let bytes = try Data(contentsOf: staging)
        let image = try LayerNormalizer.cgImage(from: bytes)
        let store = ArtifactStore(root: paths.artifactsURL)
        let url = try store.url(for: store.put(bytes))
        let units: InspectFrame.Unit = switch platform {
        case .web: .csspx
        case .macos, .ios: .pt
        case .android: .dp
        case .windows, .linux: .dip
        case .harmony: .vp
        }
        let frame = try InspectFrame(clean: .init(image: url.path, px: [image.width, image.height]),
                                     unit: units, toPx: [1, 0, 0, 1, 0, 0], captureKind: .sampledPreview)
        return try InspectObservation(session: request.session, epoch: request.epoch,
            snapshot: "p" + UUID().uuidString, revision: DispatchTime.now().uptimeNanoseconds,
            platform: session.platform, frame: frame, nodes: [], consistency: .unstable, settle: .timeout)
    }

    func act(_ request: ActRequest, session: Session, previous: InspectObservation) throws -> ActReceipt {
        // A pixels-only fallback never invents @e references or reports an
        // effect as verified. Refuse any operation that cannot be sent once.
        guard request.action.ref == nil, let platform = LivePlatform(rawValue: session.platform.rawValue) else {
            throw AgentFailure(code: .staleRef, message: "No matching element.", actionId: request.actionId)
        }
        let input: LiveInputAction
        let action = request.action
        let width = Double(previous.frame.clean.px[0])
        let height = Double(previous.frame.clean.px[1])
        let validCoordinates = [action.xy, action.endXY].compactMap { $0 }.allSatisfy {
            (0..<width).contains($0[0]) && (0..<height).contains($0[1])
        }
        guard validCoordinates, (action.durationMs ?? 0) <= min(request.timeoutMs, 30_000),
              platform != .web || action.op == .wait else {
            // The legacy web adapter may retry dispatched input internally.
            // Only a driver providing a single-dispatch contract may send it.
            return try ActReceipt(session: session.session, epoch: request.epoch, snapshot: request.snapshot,
                actionId: request.actionId, dispatch: .rejected, effect: .unverified, settle: .timeout)
        }
        switch action.op {
        case .wait:
            input = .wait(durationMs: Int(clamping: action.durationMs ?? 0))
        case .tap:
            let point = action.xy ?? action.norm.map {
                [min(width - 1, $0[0] * width), min(height - 1, $0[1] * height)]
            }
            input = .tap(x: point?.first, y: point?.last, target: action.target)
        case .key: input = .key(name: action.key!)
        case .type: input = .type(text: action.text!, target: action.target)
        case .swipe:
            input = .swipe(x1: action.xy![0], y1: action.xy![1], x2: action.endXY![0], y2: action.endXY![1],
                           durationMs: action.durationMs.map(Int.init(clamping:)))
        case .back, .scroll:
            return try ActReceipt(session: session.session, epoch: request.epoch, snapshot: request.snapshot,
                actionId: request.actionId, dispatch: .rejected, effect: .unverified, settle: .timeout)
        }
        let result = try manager(for: session).input(platform: platform, action: input,
            sessionId: session.session, source: "studio")
        let observation = try request.thenInspect == true
            ? inspect(InspectRequest(session: request.session, epoch: request.epoch, timeoutMs: request.timeoutMs),
                      session: session)
            : nil
        return try ActReceipt(session: session.session, epoch: request.epoch, snapshot: request.snapshot,
                              actionId: request.actionId, dispatch: .sent, effect: result.ok ? .unverified : .failed,
                              settle: .timeout, observation: observation)
    }
}
#endif
