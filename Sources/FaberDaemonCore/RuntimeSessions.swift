#if !FABER_APP_STORE
import Foundation
import FaberProtocol
import FaberCore
import FaberRuntime

/// Bridge the installed live adapters to the daemon. A sampled capture without
/// a synchronous AX/DOM snapshot is deliberately ineligible for grading.
struct RuntimeSessions: SessionRuntime {
    let paths: DaemonPaths
    let windows: LocalVMManager
    private let webPool: WebDriverPool
    // Windows sessions on separate RPC lanes can share a single guest. A
    // lifecycle operation takes this lock before any short registry access.
    // Never hold a registry file lock while asking the VM owner to stop.
    private static let windowsLifecycle = NSLock()
    private static let macLifecycle = NSLock()
    private static let linuxLifecycle = NSLock()
    private static let mobileLifecycle = NSLock()

    init(
        paths: DaemonPaths,
        windows: LocalVMManager = LocalVMManager(),
        webTransportFactory: (@Sendable () throws -> any WebContextTransport)? = nil
    ) {
        self.paths = paths
        self.windows = windows
        self.webPool = WebDriverPool(artifactsURL: paths.directory.appendingPathComponent("web-driver"), factory: webTransportFactory)
    }

    /// Expose the underlying transport only when already initialized (useful for test fault injection).
    func currentWebTransportForTesting() -> (any WebContextTransport)? {
        webPool.currentTransport()
    }

    private func lifecycle<T>(_ platform: LivePlatform, _ body: () throws -> T) rethrows -> T {
        switch platform {
        case .windows: return try Self.windowsLifecycle.withLock(body)
        case .linux: return try Self.linuxLifecycle.withLock(body)
        case .macos: return try Self.macLifecycle.withLock(body)
        case .ios, .android, .harmony: return try Self.mobileLifecycle.withLock(body)
        default: return try body()
        }
    }

    private var sessionsURL: URL { paths.databaseURL.deletingLastPathComponent().appendingPathComponent("live-sessions.json") }

    private func manager(for session: Session? = nil) -> LiveSessionManager {
        var adapters: [LivePlatform: any LiveSurfaceAdapter]?
        if let session, session.platform == .web {
            let key = ArtifactStore.sha256(Data(session.session.utf8))
            adapters = [.web: WebLiveAdapter(daemonDirectory: paths.directory.appendingPathComponent("web/\(key)"))]
        }
        return LiveSessionManager(sessionsFileURL: sessionsURL, customAdapters: adapters)
    }

    func reservation(for request: SessionStart) throws -> ResourceGovernor.Reservation {
        guard let platform = LivePlatform(rawValue: request.platform.rawValue),
              LocalVMManager.supportedPlatforms.contains(platform) else {
            return .init(platform: request.platform)
        }
        let device = try manager().runnerRegistry.resolvedDevice(for: platform, explicitDevice: request.device)
        return .init(platform: request.platform, guestRAMBytes: try windows.configuredRAM(platform: platform, name: device))
    }

    private var desktop: TartLimaCheckpoint {
        TartLimaCheckpoint(executor: windows.executor, directory: paths.directory.appendingPathComponent("checkpoints"))
    }

    func checkpoint(_ operation: CheckpointOperation, session: Session, tag: String) throws {
        guard let platform = LivePlatform(rawValue: session.platform.rawValue) else { throw JSONRPCError.invalid() }
        let manager = manager(for: session)
        try lifecycle(platform) {
            let peers = try manager.loadSessions().filter { $0.platform == platform }
            guard let live = peers.first(where: { $0.sessionId == session.session }),
                  let raw = live.metadata["vmName"] ?? live.metadata["instance"],
                  !peers.contains(where: { $0.sessionId != live.sessionId &&
                      (($0.metadata["vmName"] ?? $0.metadata["instance"]) == raw || (platform == .windows && $0.host == live.host))
                  }) else { throw JSONRPCError.offline("Checkpoint requires one exclusive managed guest.") }
            let name = try RuntimeInputSanitizer.validateDeviceIdentifier(raw)
            var newPID: pid_t?
            if platform == .windows {
                newPID = try windowsCheckpoint(operation, live: live, name: name, tag: tag)
            } else {
                guard live.host == "local", live.metadata["allowHostWindow"] != "1",
                      session.device == name else { throw JSONRPCError.offline("Not an isolated local VM.") }
                try desktop.perform(operation, platform: session.platform, name: name, tag: tag)
            }
            if operation == .resume || operation == .suspend {
                do { try manager.recordCheckpoint(live, suspended: operation == .suspend, pid: newPID) }
                catch {
                    if operation == .resume { throw CheckpointFailure.resumeUnverified }
                    throw error
                }
            }
        }
    }

    private func windowsCheckpoint(_ op: CheckpointOperation, live: LiveSession, name: String, tag: String) throws -> pid_t? {
        let pidFile = windows.vmRootDirectory.appendingPathComponent("windows/\(name).pid")
        let endpoint = try windows.qmpSocket(for: pidFile)
        if op == .resume {
            guard !FileManager.default.fileExists(atPath: pidFile.path) else {
                throw CheckpointFailure.resumeUnverified
            }
            do {
                try windows.resumeWindowsQEMU(vmName: name, tag: tag)
            } catch {
                if FileManager.default.fileExists(atPath: pidFile.path) { throw CheckpointFailure.resumeUnverified }
                throw error
            }
            do {
                let owner = try windows.windowsGuest(forwardedHost: live.host)
                guard owner.name == name else { throw CheckpointFailure.resumeUnverified }
                do { try QMPCheckpoint(url: endpoint, expectedPID: owner.pid).requireRunning() }
                catch {
                    // Preserve the positively identified new process for a later
                    // verified stop, even if it did not confirm the restored state.
                    try manager().recordCheckpoint(live, suspended: false, pid: owner.pid)
                    throw CheckpointFailure.resumeUnverified
                }
                return owner.pid
            } catch { throw CheckpointFailure.resumeUnverified }
        }
        let owner = try windows.windowsGuest(forwardedHost: live.host)
        guard owner.name == name, live.metadata["vmPID"] == String(owner.pid) else {
            throw JSONRPCError.offline("Windows guest identity changed.")
        }
        do {
            try QMPCheckpoint(url: endpoint, expectedPID: owner.pid).checkpoint(save: op != .restore, tag: tag)
        } catch { throw JSONRPCError.offline("Could not verify the QEMU checkpoint.") }
        if op == .suspend {
            let receipt = try windows.stopWindowsQEMU(vmName: name, expectedPID: owner.pid)
            guard receipt.ok, receipt.state == "stopped" else { throw JSONRPCError.offline("Guest still running.") }
        }
        return nil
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
        return try lifecycle(platform) {
            let manager = manager()
            if LocalVMManager.supportedPlatforms.contains(platform) {
                let device = try manager.runnerRegistry.resolvedDevice(for: platform, explicitDevice: options.device)
                    ?? LocalVMManager.defaultVMName(for: platform)
                if try manager.loadSessions().contains(where: {
                    $0.platform == platform && $0.status == "suspended" &&
                    ($0.metadata["vmName"] ?? $0.metadata["instance"] ?? $0.device) == device
                }) { throw JSONRPCError.offline("This guest is suspended. Use target resume.") }
            }
            return try manager.start(platform: platform, options: options, targetId: request.targetId,
                                     source: "studio", windowsOwner: windows)
        }
    }

    func registrations() throws -> [LiveSession] { try manager().loadSessions() }

    func discardStart(_ live: LiveSession) throws {
        // A successful attach is not proof that this request started the VM.
        // Preserve ambiguous registrations for reconciliation on restart.
        guard live.platform == .web else {
            throw JSONRPCError.offline("Could not commit the guest session. RAM remains reserved until verified shutdown.")
        }
        try manager().forgetStoppedSession(platform: live.platform, sessionId: live.sessionId)
    }

    func stop(_ session: Session) throws -> StopOutcome {
        guard let platform = LivePlatform(rawValue: session.platform.rawValue) else { throw JSONRPCError.invalid() }
        let manager = manager(for: session)
        if [.ios, .android, .harmony].contains(platform) {
            return try lifecycle(platform) { try stopMobile(session, manager: manager, platform: platform) }
        }
        if session.status == "suspended", platform == .windows {
            try lifecycle(platform) { try manager.forgetStoppedSession(platform: platform, sessionId: session.session) }
            return .stopped
        }
        if platform == .macos || platform == .linux {
            return try lifecycle(platform) {
                let peers = try manager.loadSessions().filter { $0.platform == platform }
                guard let live = peers.first(where: { $0.sessionId == session.session }), live.host == "local",
                      live.metadata["allowHostWindow"] != "1", let name = live.metadata["vmName"] ?? live.metadata["instance"],
                      name == session.device else { throw JSONRPCError.offline("No managed local guest identity.") }
                let shared = peers.contains { $0.sessionId != live.sessionId && $0.device == name }
                if !shared { try desktop.stop(platform: session.platform, name: name) }
                try manager.forgetStoppedSession(platform: platform, sessionId: live.sessionId)
                return shared ? .detached : .stopped
            }
        }
        if platform == .windows {
            return try lifecycle(platform) {
                let registered = try manager.loadSessions()
                let matches = registered.filter { $0.sessionId == session.session && $0.platform == platform }
                guard matches.count == 1, let live = matches.first, let name = live.metadata["vmName"],
                      let pid = live.metadata["vmPID"].flatMap(pid_t.init) else {
                    throw JSONRPCError.offline("Missing Windows guest ownership information.")
                }
                let shared = registered.contains {
                    $0.sessionId != live.sessionId && $0.platform == platform &&
                        ($0.metadata["vmName"] == name || $0.host == live.host)
                }
                if !shared {
                    let owner = try windows.windowsGuest(forwardedHost: live.host)
                    guard owner.name == name, owner.pid == pid else {
                        throw JSONRPCError.offline("The Windows guest identity changed.")
                    }
                    let vm = try windows.stopWindowsQEMU(vmName: owner.name, expectedPID: owner.pid)
                    guard vm.ok, vm.state == "stopped" else { throw JSONRPCError.offline("Guest still running") }
                }
                try manager.forgetStoppedSession(platform: platform, sessionId: live.sessionId)
                return shared ? .detached : .stopped
            }
        }
        if platform == .web {
            _ = try? RuntimeSync.wait {
                await webPool.close(session: session.session)
            }
        }
        let receipt = try manager.stop(platform: platform, sessionId: session.session,
                                       adapterOwnsSession: platform == .web, source: "studio")
        guard receipt.ok else { throw JSONRPCError.offline("Session shutdown was not confirmed") }
        switch receipt.action {
        // An adapter acknowledgment confirms detachment, not process exit.
        case "stop", "detach": return .detached
        default: throw JSONRPCError.offline("Unexpected session shutdown response")
        }
    }

    func prepareTarget(_ values: [String: JSONValue], session: Session) throws -> TargetUpdate {
        struct Change: Decodable {
            let routeId, fixture, contrast, locale: String?
            let textScale: Double?
            let theme: LiveTheme?
            let posture: DevicePosture?
        }
        let change = try JSONValue.object(values).decode(Change.self)
        // Workbench includes its baseline preferences on every route change.
        // Legacy adapters can preview this state but cannot certify those values.
        guard (change.contrast ?? "normal") == "normal", (change.textScale ?? 1) == 1,
              (change.locale ?? "en-US") == "en-US" else {
            throw JSONRPCError.offline("This adapter cannot confirm contrast, text scale or locale.")
        }
        let manager = manager(for: session)
        guard let platform = LivePlatform(rawValue: session.platform.rawValue),
              let live = manager.activeSession(for: platform, sessionId: session.session) else {
            throw JSONRPCError.offline("Missing live session")
        }
        // A fixture query parameter alone proves neither seeding nor readiness.
        let unverified = ["contrast", "textScale", "locale", "fixture"].filter { values[$0] != nil }

        if platform == .web {
            let saved = webPool.savedState(for: session.session)
            var resolvedURL = saved?.url ?? live.metadata["currentURL"] ?? live.metadata["baseURL"] ?? "http://127.0.0.1:3000"
            var resolvedWidth = saved?.width ?? Int(live.metadata["viewportWidth"] ?? "") ?? (live.posture?.defaultViewport.width ?? 1440)
            var resolvedHeight = saved?.height ?? Int(live.metadata["viewportHeight"] ?? "") ?? (live.posture?.defaultViewport.height ?? 900)
            if let posture = change.posture, posture != live.posture {
                resolvedWidth = posture.defaultViewport.width
                resolvedHeight = posture.defaultViewport.height
            }
            if let routeId = change.routeId ?? live.metadata["routeId"] {
                if let path = session.manifestPath {
                    let manifest = try FaberManifest.load(from: URL(fileURLWithPath: path))
                    guard let declared = manifest.routes[routeId], let binding = declared.targets[session.targetId] else {
                        throw JSONRPCError.invalid("The requested route is not declared for this target")
                    }
                    let base = manifest.targets[session.targetId]?.app ?? resolvedURL
                    resolvedURL = WebControlPlane.join(app: base, open: binding.open)
                    if let fixture = change.fixture,
                       let params = binding.fixtures?[fixture]?.queryParams,
                       !params.isEmpty,
                       var components = URLComponents(string: resolvedURL) {
                        var query = components.queryItems ?? []
                        for (k, v) in params.sorted(by: { $0.key < $1.key }) {
                            query.append(URLQueryItem(name: k, value: v))
                        }
                        components.queryItems = query
                        resolvedURL = components.string ?? resolvedURL
                    }
                } else if let base = live.metadata["baseURL"], let requested = change.routeId {
                    let normalized = (requested.hasPrefix("/") || requested.hasPrefix("http://") || requested.hasPrefix("https://"))
                        ? requested
                        : "/" + requested
                    resolvedURL = WebControlPlane.join(app: base, open: normalized)
                }
            }
            let targetURL = resolvedURL
            let targetWidth = resolvedWidth
            let targetHeight = resolvedHeight
            let targetTheme = change.theme?.rawValue ?? saved?.theme ?? live.metadata["theme"]
            let targetEpoch = session.epoch + 1
            let sessionId = session.session
            let pool = webPool
            return TargetUpdate(unverifiedSettings: unverified) {
                try RuntimeSync.wait {
                    try await pool.navigate(
                        session: sessionId,
                        url: targetURL,
                        width: targetWidth,
                        height: targetHeight,
                        theme: targetTheme,
                        epoch: targetEpoch
                    )
                }
            }
        }

        func resize() throws {
            guard let posture = change.posture, posture != live.posture else { return }
            let receipt = try manager.input(platform: platform, action: .posture(posture),
                                            sessionId: session.session, source: "studio")
            guard receipt.ok else { throw JSONRPCError.offline("Resize failed") }
        }
        guard change.routeId != nil || change.theme != nil || change.fixture != nil else {
            return TargetUpdate(unverifiedSettings: unverified, perform: resize)
        }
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
            guard let base = live.metadata["baseURL"] else {
                throw JSONRPCError.invalid("A manifest is required to resolve routes")
            }
            let path = change.routeId ?? live.metadata["currentURL"] ?? base
            route = RouteDefinition(id: routeId, title: routeId, group: "", deepLink: path,
                                    webPath: path, fixtures: [], platforms: [.web])
        }
        let manifest = RouteManifest(app: session.targetId, deepLinkScheme: "faber",
                                     webBaseURL: live.metadata["baseURL"], routes: [route])
        return TargetUpdate(unverifiedSettings: unverified) {
            try resize()
            let result = try manager.navigate(manifest: manifest, routeId: routeId, platform: platform,
                                              theme: change.theme, fixture: change.fixture, sessionId: session.session,
                                              source: "studio")
            guard result.ok else { throw JSONRPCError.offline("Navigation failed") }
        }
    }

    func inspect(_ request: InspectRequest, session: Session) throws -> InspectObservation {
        guard let platform = LivePlatform(rawValue: session.platform.rawValue) else { throw JSONRPCError.invalid() }
        let manager = manager(for: session)
        if platform == .web {
            guard let live = manager.activeSession(for: .web, sessionId: session.session) else {
                throw JSONRPCError.offline("Missing live web session")
            }
            let fallbackURL = live.metadata["currentURL"] ?? live.metadata["baseURL"] ?? "http://127.0.0.1:3000"
            let fallbackWidth = Int(live.metadata["viewportWidth"] ?? "") ?? (live.posture?.defaultViewport.width ?? 1440)
            let fallbackHeight = Int(live.metadata["viewportHeight"] ?? "") ?? (live.posture?.defaultViewport.height ?? 900)
            let fallbackTheme = live.metadata["theme"]
            let pool = webPool
            return try RuntimeSync.wait {
                try await pool.inspect(
                    request: request,
                    fallbackURL: fallbackURL,
                    fallbackWidth: fallbackWidth,
                    fallbackHeight: fallbackHeight,
                    fallbackTheme: fallbackTheme,
                    sessionEpoch: session.epoch
                )
            }
        }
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
        if session.platform == .web {
            let pool = webPool
            return try RuntimeSync.wait {
                try await pool.act(request: request)
            }
        }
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
        guard validCoordinates, action.op != .type || (action.xy == nil && action.norm == nil),
              (action.durationMs ?? 0) <= min(request.timeoutMs, 30_000),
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

private final class WebDriverPool: @unchecked Sendable {
    struct ContextState: Sendable {
        var url: String
        var width: Int
        var height: Int
        var theme: String?
    }

    private let artifactsURL: URL
    private let factory: (@Sendable () throws -> any WebContextTransport)?
    private let lock = NSLock()
    private var transportInstance: (any WebContextTransport)?
    private var driverInstance: WebDriver?
    private var contexts: [String: ContextState] = [:]

    init(artifactsURL: URL, factory: (@Sendable () throws -> any WebContextTransport)? = nil) {
        self.artifactsURL = artifactsURL
        self.factory = factory
    }

    func currentTransport() -> (any WebContextTransport)? {
        lock.withLock { transportInstance }
    }

    func savedState(for session: String) -> ContextState? {
        lock.withLock { contexts[session] }
    }

    private func ensureDriver() throws -> WebDriver {
        try lock.withLock {
            if let driverInstance { return driverInstance }
            let transport: any WebContextTransport
            if let factory {
                transport = try factory()
            } else {
                let mode = ProcessInfo.processInfo.environment["FABER_WEB_TRANSPORT"]?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased() ?? "playwright"
                if mode == "memory" {
                    transport = InMemoryWebTransport()
                } else {
                    transport = try PlaywrightBridge()
                }
            }
            let driver = WebDriver(transport: transport, artifacts: artifactsURL)
            self.transportInstance = transport
            self.driverInstance = driver
            return driver
        }
    }

    func navigate(
        session: String,
        url: String,
        width: Int,
        height: Int,
        theme: String?,
        epoch: UInt64
    ) async throws {
        let driver = try ensureDriver()
        lock.withLock {
            contexts[session] = ContextState(url: url, width: width, height: height, theme: theme)
        }
        do {
            try await driver.navigate(session: session, url: url, width: width, height: height, theme: theme, epoch: epoch)
        } catch let failure as AgentFailure {
            throw failure
        } catch {
            throw JSONRPCError.offline("Web navigation failed: \(error.localizedDescription)")
        }
    }

    func inspect(
        request: InspectRequest,
        fallbackURL: String,
        fallbackWidth: Int,
        fallbackHeight: Int,
        fallbackTheme: String?,
        sessionEpoch: UInt64
    ) async throws -> InspectObservation {
        let driver = try ensureDriver()
        let activeEpoch = await driver.epoch(of: request.session)
        if activeEpoch == nil {
            let saved = lock.withLock { contexts[request.session] }
            let url = saved?.url ?? fallbackURL
            let width = saved?.width ?? fallbackWidth
            let height = saved?.height ?? fallbackHeight
            let theme = saved?.theme ?? fallbackTheme
            do {
                try await driver.navigate(session: request.session, url: url, width: width, height: height, theme: theme, epoch: sessionEpoch)
            } catch let failure as AgentFailure {
                throw failure
            } catch {
                throw JSONRPCError.offline("Web session open failed: \(error.localizedDescription)")
            }
        }
        do {
            return try await driver.inspect(request)
        } catch let failure as AgentFailure {
            throw failure
        } catch {
            throw JSONRPCError.offline("Web inspection failed: \(error.localizedDescription)")
        }
    }

    func act(request: ActRequest) async throws -> ActReceipt {
        let driver = try ensureDriver()
        return try await driver.act(request)
    }

    func close(session: String) async {
        let driver = lock.withLock {
            _ = contexts.removeValue(forKey: session)
            return driverInstance
        }
        await driver?.close(session: session)
    }
}

private enum RuntimeSync {
    private final class Box<T>: @unchecked Sendable {
        var result: Result<T, Error>?
    }

    static func wait<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) throws -> T {
        let sem = DispatchSemaphore(value: 0)
        let box = Box<T>()
        Task.detached {
            do {
                box.result = .success(try await operation())
            } catch {
                box.result = .failure(error)
            }
            sem.signal()
        }
        sem.wait()
        guard let result = box.result else {
            throw JSONRPCError.offline("Runtime execution produced no result")
        }
        return try result.get()
    }
}
#endif
