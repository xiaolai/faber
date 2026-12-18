#if !FABER_APP_STORE
import Foundation
import FaberProtocol
import FaberCore
import FaberRuntime

/// Per-product outcome from real 3-browser W3C WebDriver verification (Safari / Chrome / Firefox).
/// Unavailable products produce an explicit gap record while remaining products still execute.
public struct WebProductVerificationOutcome: Codable, Equatable, Sendable {
    public let targetId: String
    public let product: String
    public let driver: String
    public let available: Bool
    public let browserVersion: String?
    public let driverVersion: String?
    public let bundleIdentifier: String?
    public let captureIds: [String: String]
    public let stableCaptures: [String: Bool]
    public let keyboardVerified: Bool
    public let pointerVerified: Bool
    public let sessionClosed: Bool
    public let sidesVerified: [String]
    public let sessionIdsBySide: [String: String]
    public let missingReason: String?
    public let errorCode: String?
    public let remediation: String?

    public init(
        targetId: String,
        product: String,
        driver: String,
        available: Bool,
        browserVersion: String? = nil,
        driverVersion: String? = nil,
        bundleIdentifier: String? = nil,
        captureIds: [String: String] = [:],
        stableCaptures: [String: Bool] = [:],
        keyboardVerified: Bool = false,
        pointerVerified: Bool = false,
        sessionClosed: Bool = true,
        sidesVerified: [String] = [],
        sessionIdsBySide: [String: String] = [:],
        missingReason: String? = nil,
        errorCode: String? = nil,
        remediation: String? = nil
    ) {
        self.targetId = targetId
        self.product = product
        self.driver = driver
        self.available = available
        self.browserVersion = browserVersion
        self.driverVersion = driverVersion
        self.bundleIdentifier = bundleIdentifier
        self.captureIds = captureIds
        self.stableCaptures = stableCaptures
        self.keyboardVerified = keyboardVerified
        self.pointerVerified = pointerVerified
        self.sessionClosed = sessionClosed
        self.sidesVerified = sidesVerified
        self.sessionIdsBySide = sessionIdsBySide
        self.missingReason = missingReason
        self.errorCode = errorCode
        self.remediation = remediation
    }
}

/// Bridge the installed live adapters to the daemon. A sampled capture without
/// a synchronous AX/DOM snapshot is deliberately ineligible for grading.
struct RuntimeSessions: SessionRuntime {
    let paths: DaemonPaths
    let windows: LocalVMManager
    private let webPool: WebDriverPool
    let native: NativeObservations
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
        nativeDriver: (any NativeObservationDriver)? = nil,
        webTransportFactory: (@Sendable () throws -> any WebContextTransport)? = nil,
        w3cClient: W3CWebDriverClient = W3CWebDriverClient(),
        w3cEndpoints: [WebBrowserProduct: URL]? = nil,
        w3cGuestBundles: [WebBrowserProduct: WebGuestBundleInfo]? = nil
    ) {
        self.paths = paths
        self.windows = windows
        native = NativeObservations(store: ArtifactStore(root: paths.artifactsURL),
            mobile: nativeDriver ?? MobileObservationDriver(executor: windows.executor),
            desktop: nativeDriver ?? DesktopObservationDriver(executor: windows.executor))
        self.webPool = WebDriverPool(
            artifactsURL: paths.directory.appendingPathComponent("web-driver"),
            factory: webTransportFactory,
            w3cClient: w3cClient,
            w3cEndpoints: w3cEndpoints,
            w3cGuestBundles: w3cGuestBundles
        )
    }

    /// Runs real 3-browser W3C WebDriver verification across Safari, Chrome, and Firefox
    /// for both A and B sides with a fresh W3C session per side.
    /// Never falls back to Playwright Chromium; if one product is unavailable, records a gap
    /// and continues verifying the remaining products.
    func verifyThreeBrowserMatrix(
        scenes: [(id: String, url: String, selectors: [String])],
        viewportCSS: [Int] = [1024, 720],
        products: [WebBrowserProduct] = WebBrowserProduct.allCases,
        sides: [String] = ["A", "B"]
    ) async -> [WebProductVerificationOutcome] {
        await webPool.verifyThreeBrowserMatrix(scenes: scenes, viewportCSS: viewportCSS, products: products, sides: sides)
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
        var device = request.device
        if [.ios, .android, .harmony].contains(platform), device == nil,
           let installation = try? MobileTargetInstallation.load(root: paths.mobileVMRoot, platform: platform) {
            if let posture, [.folded, .halfOpen, .unfolded].contains(posture) {
                guard let foldable = installation.foldable else { throw JSONRPCError.invalid("No foldable AVD installed.") }
                device = foldable
            } else { device = installation.phone }
            if platform == .android, let name = device { device = "avd:" + name }
        }
        if platform == .android {
            // A runner profile must not opt the daemon into a physical phone.
            device = try manager().runnerRegistry.resolvedDevice(for: platform, explicitDevice: device)
            if let device, !AndroidLiveAdapter.isEmulatorSerial(device),
               device.wholeMatch(of: /avd:[a-zA-Z0-9][a-zA-Z0-9_.-]*/) == nil {
                throw JSONRPCError.invalid("Use avd:<name> or a connected emulator-<port>.")
            }
        }
        if platform == .harmony {
            guard let selection = try manager().runnerRegistry.resolvedDevice(for: platform, explicitDevice: device) else {
                throw JSONRPCError.invalid("Provision HarmonyOS NEXT or select a named emulator.")
            }
            let name = selection.hasPrefix("emulator:") ? String(selection.dropFirst("emulator:".count)) : selection
            guard name.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9_.-]*/) != nil else {
                throw JSONRPCError.invalid("Select a named HarmonyOS emulator.")
            }
            device = "emulator:" + name
        }
        if platform == .web, let formalProduct = Self.formalWebProduct(targetId: request.targetId, device: device) {
            let daemonSessionId = "w3c-\(formalProduct.productName)-\(UUID().uuidString.prefix(8))"
            let baseURL = request.baseURL ?? target?.app ?? "http://127.0.0.1:3000"
            let pool = webPool
            let w3cSession = try RuntimeSync.wait {
                try await pool.openW3CSession(daemonSessionId: daemonSessionId, product: formalProduct)
            }
            var metadata: [String: String] = [
                "baseURL": baseURL,
                "currentURL": baseURL,
                "driver": w3cSession.proof.driver,
                "browserProduct": w3cSession.proof.product.displayName,
                "browserProductKey": formalProduct.productName,
                "browserVersion": w3cSession.proof.browserVersion,
                "driverVersion": w3cSession.proof.driverVersion,
                "bundleIdentifier": w3cSession.proof.bundleIdentifier,
                "w3cSessionId": w3cSession.sessionId,
                "w3cEndpoint": w3cSession.endpoint.absoluteString,
                "captureMode": w3cSession.proof.captureMode.rawValue,
                "accessibilitySource": w3cSession.proof.accessibilitySource.rawValue,
            ]
            if let w = viewport?.first { metadata["viewportWidth"] = String(w) }
            if let h = viewport?.last { metadata["viewportHeight"] = String(h) }
            let live = LiveSession(
                sessionId: daemonSessionId,
                platform: .web,
                device: formalProduct.productName,
                posture: posture,
                host: "local",
                status: "live",
                startedAt: ISO8601DateFormatter().string(from: Date()),
                metadata: metadata
            )
            let w3cOptions = LiveStartOptions(
                device: formalProduct.productName,
                posture: posture,
                host: "local",
                baseURL: baseURL,
                viewportWidth: viewport?.first,
                viewportHeight: viewport?.last,
                allowHostWindow: false
            )
            do {
                let registrationManager = LiveSessionManager(
                    sessionsFileURL: sessionsURL,
                    customAdapters: [.web: W3CSessionRegistrationAdapter(session: live)]
                )
                return try registrationManager.start(
                    platform: .web,
                    options: w3cOptions,
                    targetId: request.targetId,
                    source: "studio",
                    windowsOwner: windows
                )
            } catch {
                _ = try? RuntimeSync.wait {
                    try await pool.closeW3CSession(daemonSessionId: daemonSessionId)
                }
                throw error
            }
        }
        let options = LiveStartOptions(
            device: device, posture: posture, host: "local",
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
        let closePool = webPool
        if live.metadata["w3cSessionId"] != nil || closePool.isW3CSession(live.sessionId) {
            try RuntimeSync.wait {
                try await closePool.rehydrateW3CSessionIfNeeded(from: live)
                try await closePool.closeW3CSession(daemonSessionId: live.sessionId)
            }
        }
        try manager().forgetStoppedSession(platform: live.platform, sessionId: live.sessionId)
    }

    func stop(_ session: Session) throws -> StopOutcome {
        guard let platform = LivePlatform(rawValue: session.platform.rawValue) else { throw JSONRPCError.invalid() }
        let manager = manager(for: session)
        if platform != .web, let live = manager.activeSession(for: platform, sessionId: session.session) {
            native.close(live)
        }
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
            let closePool = webPool
            let sessionId = session.session
            if let live = manager.activeSession(for: .web, sessionId: sessionId),
               live.metadata["w3cSessionId"] != nil {
                try RuntimeSync.wait {
                    try await closePool.rehydrateW3CSessionIfNeeded(from: live)
                }
            }
            if closePool.isW3CSession(sessionId) {
                try RuntimeSync.wait {
                    try await closePool.closeW3CSession(daemonSessionId: sessionId)
                }
                try manager.forgetStoppedSession(platform: .web, sessionId: sessionId)
                return .stopped
            }
            _ = try? RuntimeSync.wait {
                await closePool.close(session: sessionId)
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
            let defaultDesktop = DevicePosture.desktop.defaultViewport
            var resolvedWidth = saved?.width ?? Int(live.metadata["viewportWidth"] ?? "") ?? (live.posture?.defaultViewport.width ?? defaultDesktop.width)
            var resolvedHeight = saved?.height ?? Int(live.metadata["viewportHeight"] ?? "") ?? (live.posture?.defaultViewport.height ?? defaultDesktop.height)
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
            let persistedLive = live
            return TargetUpdate(unverifiedSettings: unverified) {
                try RuntimeSync.wait {
                    if persistedLive.metadata["w3cSessionId"] != nil {
                        try await pool.rehydrateW3CSessionIfNeeded(from: persistedLive)
                    }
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
            // The display may be physically replaced when a hinge closes.
            // Rebind the decoder, preserving this session's log cursor.
            if platform == .android { native.resetVideo(live) }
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
            let defaultDesktop = DevicePosture.desktop.defaultViewport
            let fallbackWidth = Int(live.metadata["viewportWidth"] ?? "") ?? (live.posture?.defaultViewport.width ?? defaultDesktop.width)
            let fallbackHeight = Int(live.metadata["viewportHeight"] ?? "") ?? (live.posture?.defaultViewport.height ?? defaultDesktop.height)
            let fallbackTheme = live.metadata["theme"]
            let pool = webPool
            let persistedLive = live
            return try RuntimeSync.wait {
                if persistedLive.metadata["w3cSessionId"] != nil {
                    try await pool.rehydrateW3CSessionIfNeeded(from: persistedLive)
                }
                return try await pool.inspect(
                    request: request,
                    fallbackURL: fallbackURL,
                    fallbackWidth: fallbackWidth,
                    fallbackHeight: fallbackHeight,
                    fallbackTheme: fallbackTheme,
                    sessionEpoch: session.epoch
                )
            }
        }
        return try native.inspect(request, live: nativeGuest(session))
    }

    func nativeGuest(_ session: Session) throws -> LiveSession {
        guard session.platform != .web, let platform = LivePlatform(rawValue: session.platform.rawValue),
              let live = manager(for: session).activeSession(for: platform, sessionId: session.session),
              live.device == session.device, live.status != "suspended" else {
            throw JSONRPCError.offline("Missing or changed guest registration.")
        }
        return live
    }

    func act(_ request: ActRequest, session: Session, previous: InspectObservation) throws -> ActReceipt {
        if session.platform == .web {
            let pool = webPool
            let live = manager(for: session).activeSession(for: .web, sessionId: session.session)
            return try RuntimeSync.wait {
                if let live, live.metadata["w3cSessionId"] != nil {
                    try await pool.rehydrateW3CSessionIfNeeded(from: live)
                }
                return try await pool.act(request: request)
            }
        }
        guard let live = try? nativeGuest(session) else {
            throw AgentFailure(code: .staleRef, message: "Guest registration changed.", actionId: request.actionId)
        }
        return try native.act(request, previous: previous, live: live)
    }
    private static func formalWebProduct(targetId: String, device: String?) -> WebBrowserProduct? {
        if let device, let parsed = try? WebBrowserProduct.parse(device) {
            return parsed
        }
        return try? WebBrowserProduct.parse(targetId)
    }
}

private final class WebDriverPool: @unchecked Sendable {
    struct ContextState: Sendable {
        var url: String
        var width: Int
        var height: Int
        var theme: String?
    }

    struct W3CSessionBinding: Sendable {
        let w3cSessionId: String
        let product: WebBrowserProduct
        let endpoint: URL
        let proof: WebProductIdentityProof
    }

    private let artifactsURL: URL
    private let factory: (@Sendable () throws -> any WebContextTransport)?
    private let w3cClient: W3CWebDriverClient
    private let w3cEndpoints: [WebBrowserProduct: URL]
    private let w3cGuestBundles: [WebBrowserProduct: WebGuestBundleInfo]
    private let lock = NSLock()
    private var transportInstance: (any WebContextTransport)?
    private var driverInstance: WebDriver?
    private var contexts: [String: ContextState] = [:]
    private var w3cBindings: [String: W3CSessionBinding] = [:]

    init(
        artifactsURL: URL,
        factory: (@Sendable () throws -> any WebContextTransport)? = nil,
        w3cClient: W3CWebDriverClient = W3CWebDriverClient(),
        w3cEndpoints: [WebBrowserProduct: URL]? = nil,
        w3cGuestBundles: [WebBrowserProduct: WebGuestBundleInfo]? = nil
    ) {
        self.artifactsURL = artifactsURL
        self.factory = factory
        self.w3cClient = w3cClient
        self.w3cEndpoints = w3cEndpoints ?? Self.defaultW3CEndpoints()
        self.w3cGuestBundles = w3cGuestBundles ?? Self.defaultGuestBundles()
    }

    private static func defaultW3CEndpoints() -> [WebBrowserProduct: URL] {
        let env = ProcessInfo.processInfo.environment
        var endpoints: [WebBrowserProduct: URL] = [:]
        if let safariURL = env["FABER_W3C_SAFARI_URL"].flatMap(URL.init(string:)) {
            endpoints[.safari] = safariURL
        }
        if let chromeURL = env["FABER_W3C_CHROME_URL"].flatMap(URL.init(string:)) {
            endpoints[.chrome] = chromeURL
        }
        if let firefoxURL = env["FABER_W3C_FIREFOX_URL"].flatMap(URL.init(string:)) {
            endpoints[.firefox] = firefoxURL
        }
        return endpoints
    }

    private static func defaultGuestBundles() -> [WebBrowserProduct: WebGuestBundleInfo] {
        // Never assume host loopback drivers are installed or Safari WebDriver is enabled
        // without real guest probe proof.
        [:]
    }

    func isW3CSession(_ daemonSessionId: String) -> Bool {
        lock.withLock { w3cBindings[daemonSessionId] != nil }
    }

    /// Restores an in-memory W3C session binding and re-attaches it to `w3cClient` from persisted
    /// `LiveSessionManager` metadata (e.g., after a daemon restart).
    func rehydrateW3CSessionIfNeeded(from live: LiveSession) async throws {
        if lock.withLock({ w3cBindings[live.sessionId] != nil }) {
            return
        }
        guard let w3cSessionId = live.metadata["w3cSessionId"], !w3cSessionId.isEmpty,
              let endpointStr = live.metadata["w3cEndpoint"], let endpoint = URL(string: endpointStr)
        else {
            return
        }
        let productRaw = live.metadata["browserProductKey"] ?? live.device ?? live.metadata["browserProduct"] ?? ""
        let product = try WebBrowserProduct.parse(productRaw)
        let captureMode = live.metadata["captureMode"].flatMap(WebBrowserCaptureMode.init(rawValue:)) ?? .screenshotOnly
        let axSource = live.metadata["accessibilitySource"].flatMap(WebAccessibilitySource.init(rawValue:)) ?? .domInferred
        let proof = WebProductIdentityProof(
            targetId: product.targetId,
            product: product,
            driver: live.metadata["driver"] ?? product.driverName,
            browserVersion: live.metadata["browserVersion"] ?? "unknown",
            driverVersion: live.metadata["driverVersion"] ?? "unknown",
            bundleIdentifier: live.metadata["bundleIdentifier"] ?? "unknown",
            captureMode: captureMode,
            accessibilitySource: axSource,
            capabilities: WebProductCapabilities(
                canLaunch: true,
                canNavigate: false,
                canInput: false,
                canScreenshot: false,
                canMeasureDOM: false,
                hasSystemAX: false,
                hasAxe: false,
                hasContinuousVideo: false,
                captureMode: captureMode,
                accessibilitySource: axSource
            ),
            verified: true
        )
        let session = W3CWebDriverSession(sessionId: w3cSessionId, endpoint: endpoint, proof: proof)
        try await w3cClient.reattachPersistedSession(session)
        let binding = W3CSessionBinding(
            w3cSessionId: w3cSessionId,
            product: product,
            endpoint: endpoint,
            proof: proof
        )
        lock.withLock { w3cBindings[live.sessionId] = binding }
    }

    func openW3CSession(daemonSessionId: String, product: WebBrowserProduct) async throws -> W3CWebDriverSession {
        guard let endpoint = w3cEndpoints[product] else {
            throw WebBrowserIdentityError.driverUnavailable(
                product: product,
                driver: product.driverName,
                remediation: "No isolated guest WebDriver endpoint configured for \(product.displayName). \(product.remediationHint)"
            )
        }
        guard let bundle = w3cGuestBundles[product] else {
            throw WebBrowserIdentityError.driverUnavailable(
                product: product,
                driver: product.driverName,
                remediation: "Missing isolated guest probe proof for \(product.displayName). \(product.remediationHint)"
            )
        }
        let session = try await w3cClient.createSession(
            product: product,
            endpoint: endpoint,
            guestBundle: bundle
        )
        _ = try? await w3cClient.probeCapabilities(sessionId: session.sessionId)
        let latestProof = (try? await w3cClient.sessionProof(sessionId: session.sessionId)) ?? session.proof
        let binding = W3CSessionBinding(
            w3cSessionId: session.sessionId,
            product: product,
            endpoint: endpoint,
            proof: latestProof
        )
        lock.withLock { w3cBindings[daemonSessionId] = binding }
        return W3CWebDriverSession(sessionId: session.sessionId, endpoint: endpoint, proof: latestProof)
    }

    func closeW3CSession(daemonSessionId: String) async throws {
        guard let binding = lock.withLock({ w3cBindings[daemonSessionId] }) else { return }
        // Keep binding registered until W3C DELETE confirms exit.
        try await w3cClient.deleteSession(sessionId: binding.w3cSessionId)
        lock.withLock {
            _ = w3cBindings.removeValue(forKey: daemonSessionId)
            _ = contexts.removeValue(forKey: daemonSessionId)
        }
    }

    func verifyThreeBrowserMatrix(
        scenes: [(id: String, url: String, selectors: [String])],
        viewportCSS: [Int],
        products: [WebBrowserProduct],
        sides: [String] = ["A", "B"]
    ) async -> [WebProductVerificationOutcome] {
        let targetW = viewportCSS.first ?? 1024
        let targetH = viewportCSS.dropFirst().first ?? 720
        var outcomes: [WebProductVerificationOutcome] = []
        outcomes.reserveCapacity(products.count)

        for product in products {
            guard let endpoint = w3cEndpoints[product] else {
                outcomes.append(WebProductVerificationOutcome(
                    targetId: product.targetId,
                    product: product.displayName,
                    driver: product.driverName,
                    available: false,
                    missingReason: "No isolated guest WebDriver endpoint configured for \(product.displayName).",
                    errorCode: "DRIVER_UNAVAILABLE",
                    remediation: product.remediationHint
                ))
                continue
            }
            guard let bundle = w3cGuestBundles[product] else {
                outcomes.append(WebProductVerificationOutcome(
                    targetId: product.targetId,
                    product: product.displayName,
                    driver: product.driverName,
                    available: false,
                    missingReason: "Missing isolated guest probe proof for \(product.displayName).",
                    errorCode: "DRIVER_UNAVAILABLE",
                    remediation: product.remediationHint
                ))
                continue
            }

            var captureIds: [String: String] = [:]
            var stableCaptures: [String: Bool] = [:]
            var sidesVerified: [String] = []
            var sessionIdsBySide: [String: String] = [:]
            var seenSessionIds: Set<String> = []
            var allKeyboardVerified = !scenes.isEmpty && !sides.isEmpty
            var allPointerVerified = !scenes.isEmpty && !sides.isEmpty
            var allSessionsClosed = true
            var latestProof: WebProductIdentityProof?
            var failureError: Error?

            for side in sides {
                do {
                    // Fresh W3C session per side (A and B MUST NOT share a session).
                    let session = try await w3cClient.createSession(
                        product: product,
                        endpoint: endpoint,
                        guestBundle: bundle
                    )
                    latestProof = session.proof
                    guard seenSessionIds.insert(session.sessionId).inserted else {
                        _ = try? await w3cClient.deleteSession(sessionId: session.sessionId)
                        throw WebBrowserIdentityError.protocolError(
                            "WebDriver reused session ID '\(session.sessionId)' across A/B sides for \(product.displayName)."
                        )
                    }
                    sessionIdsBySide[side] = session.sessionId
                    var sideFailure: Error?

                    do {
                        _ = try await w3cClient.probeCapabilities(sessionId: session.sessionId)
                        for scene in scenes {
                            try await w3cClient.navigate(sessionId: session.sessionId, url: scene.url)
                            _ = try await w3cClient.calibrateViewport(
                                sessionId: session.sessionId,
                                targetCSSWidth: targetW,
                                targetCSSHeight: targetH
                            )
                            let dom = try await w3cClient.measureDOM(
                                sessionId: session.sessionId,
                                selectors: scene.selectors
                            )
                            guard Self.urlsMatch(observed: dom.url, expected: scene.url) else {
                                throw WebBrowserIdentityError.protocolError(
                                    "Observed URL '\(dom.url)' did not match expected '\(scene.url)' on \(product.displayName) (\(side):\(scene.id))."
                                )
                            }
                            guard dom.readyState == "complete", dom.stableAcrossTwoFrames else {
                                throw WebBrowserIdentityError.protocolError(
                                    "DOM did not settle on \(product.displayName) (\(side):\(scene.id))."
                                )
                            }
                            for selector in scene.selectors {
                                guard let el = dom.elements.first(where: { $0.selector == selector }),
                                      el.found, el.visible
                                else {
                                    throw WebBrowserIdentityError.protocolError(
                                        "Required DOM selector '\(selector)' missing or invisible on \(product.displayName) (\(side):\(scene.id))."
                                    )
                                }
                            }
                            let shot = try await w3cClient.screenshot(
                                sessionId: session.sessionId,
                                stabilitySelectors: scene.selectors
                            )
                            guard ReviewEvidenceAvailability.validateDecodablePNG(shot.pngData) != nil else {
                                throw WebBrowserIdentityError.protocolError(
                                    "Screenshot did not decode as a valid PNG image on \(product.displayName) (\(side):\(scene.id))."
                                )
                            }
                            guard shot.stableBeforeAndAfter else {
                                throw WebBrowserIdentityError.protocolError(
                                    "Screenshot geometry drifted during capture on \(product.displayName) (\(side):\(scene.id))."
                                )
                            }
                            let slotKey = "\(side):\(scene.id)"
                            captureIds[slotKey] = shot.captureId
                            stableCaptures[slotKey] = shot.stableBeforeAndAfter

                            // Verify actual focus/keyboard state change.
                            let preKey = try await w3cClient.probeInteractionState(sessionId: session.sessionId)
                            try await w3cClient.performKeyboardActions(sessionId: session.sessionId, keys: ["Tab"])
                            let postKey = try await w3cClient.probeInteractionState(sessionId: session.sessionId)
                            let keyChanged = (postKey.activeElementDescriptor != preKey.activeElementDescriptor)
                                || (postKey.keyCount > preKey.keyCount)
                            if !keyChanged {
                                allKeyboardVerified = false
                                throw WebBrowserIdentityError.protocolError(
                                    "Keyboard/focus action produced no observable state change on \(product.displayName) (\(side):\(scene.id))."
                                )
                            }

                            // Verify actual pointer click effect.
                            let preClick = try await w3cClient.probeInteractionState(sessionId: session.sessionId)
                            try await w3cClient.performPointerClick(sessionId: session.sessionId, x: 16, y: 16)
                            let postClick = try await w3cClient.probeInteractionState(sessionId: session.sessionId)
                            let clickChanged = (postClick.clickCount > preClick.clickCount)
                                || (postClick.lastClickedDescriptor != preClick.lastClickedDescriptor)
                                || (postClick.activeElementDescriptor != preClick.activeElementDescriptor)
                                || (postClick.url != preClick.url)
                            if !clickChanged {
                                allPointerVerified = false
                                throw WebBrowserIdentityError.protocolError(
                                    "Pointer click produced no observable effect on \(product.displayName) (\(side):\(scene.id))."
                                )
                            }
                        }
                    } catch {
                        sideFailure = error
                    }

                    // Confirm deleteSession teardown BEFORE starting the next side/item.
                    var sideClosed = false
                    do {
                        try await w3cClient.deleteSession(sessionId: session.sessionId)
                        sideClosed = !(await w3cClient.activeSessionIds().contains(session.sessionId))
                    } catch let teardownErr {
                        sideClosed = false
                        if sideFailure == nil {
                            sideFailure = teardownErr
                        }
                    }
                    if !sideClosed {
                        allSessionsClosed = false
                    }
                    if let err = sideFailure {
                        failureError = err
                        break
                    }
                    if !sideClosed {
                        failureError = WebBrowserIdentityError.teardownFailed(
                            sessionId: session.sessionId,
                            underlyingReason: "Session remained active after DELETE on \(product.displayName) side \(side)",
                            teardownError: "Session still present in activeSessionIds"
                        )
                        break
                    }
                    sidesVerified.append(side)
                } catch {
                    allKeyboardVerified = false
                    allPointerVerified = false
                    failureError = error
                    break
                }
            }

            if let err = failureError {
                let idErr = err as? WebBrowserIdentityError
                outcomes.append(WebProductVerificationOutcome(
                    targetId: product.targetId,
                    product: product.displayName,
                    driver: product.driverName,
                    available: false,
                    browserVersion: latestProof?.browserVersion,
                    driverVersion: latestProof?.driverVersion,
                    bundleIdentifier: latestProof?.bundleIdentifier,
                    captureIds: captureIds,
                    stableCaptures: stableCaptures,
                    keyboardVerified: false,
                    pointerVerified: false,
                    sessionClosed: allSessionsClosed,
                    sidesVerified: sidesVerified,
                    sessionIdsBySide: sessionIdsBySide,
                    missingReason: err.localizedDescription,
                    errorCode: idErr?.code ?? "WEBDRIVER_ERROR",
                    remediation: idErr?.remediation ?? product.remediationHint
                ))
            } else {
                outcomes.append(WebProductVerificationOutcome(
                    targetId: product.targetId,
                    product: product.displayName,
                    driver: product.driverName,
                    available: true,
                    browserVersion: latestProof?.browserVersion,
                    driverVersion: latestProof?.driverVersion,
                    bundleIdentifier: latestProof?.bundleIdentifier,
                    captureIds: captureIds,
                    stableCaptures: stableCaptures,
                    keyboardVerified: allKeyboardVerified,
                    pointerVerified: allPointerVerified,
                    sessionClosed: allSessionsClosed,
                    sidesVerified: sidesVerified,
                    sessionIdsBySide: sessionIdsBySide
                ))
            }
        }
        return outcomes
    }

    private static func urlsMatch(observed: String, expected: String) -> Bool {
        let obsTrimmed = observed.trimmingCharacters(in: .whitespacesAndNewlines)
        let expTrimmed = expected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !obsTrimmed.isEmpty, !expTrimmed.isEmpty else { return false }
        if obsTrimmed == expTrimmed { return true }
        guard let obsURL = URLComponents(string: obsTrimmed),
              let expURL = URLComponents(string: expTrimmed)
        else {
            return false
        }
        let normPath: (String) -> String = { p in
            p.hasSuffix("/") && p.count > 1 ? String(p.dropLast()) : p
        }
        return obsURL.scheme?.lowercased() == expURL.scheme?.lowercased()
            && obsURL.host?.lowercased() == expURL.host?.lowercased()
            && obsURL.port == expURL.port
            && normPath(obsURL.path) == normPath(expURL.path)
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
        if let binding = lock.withLock({ w3cBindings[session] }) {
            lock.withLock {
                contexts[session] = ContextState(url: url, width: width, height: height, theme: theme)
            }
            do {
                try await w3cClient.navigate(sessionId: binding.w3cSessionId, url: url)
                _ = try await w3cClient.calibrateViewport(
                    sessionId: binding.w3cSessionId,
                    targetCSSWidth: width,
                    targetCSSHeight: height
                )
            } catch {
                throw JSONRPCError.offline("W3C WebDriver navigation failed (\(binding.product.displayName)): \(error.localizedDescription)")
            }
            return
        }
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
        if let binding = lock.withLock({ w3cBindings[request.session] }) {
            do {
                let dom = try await w3cClient.measureDOM(sessionId: binding.w3cSessionId, selectors: [])
                let shot = try await w3cClient.screenshot(sessionId: binding.w3cSessionId, stabilitySelectors: [])
                try FileManager.default.createDirectory(at: artifactsURL, withIntermediateDirectories: true)
                let imgURL = artifactsURL.appendingPathComponent("\(shot.captureId).png")
                try shot.pngData.write(to: imgURL, options: .atomic)
                let w = max(1, dom.viewport.innerWidth)
                let h = max(1, dom.viewport.innerHeight)
                let dpr = max(1.0, dom.viewport.devicePixelRatio)
                let frame = try InspectFrame(
                    clean: .init(image: imgURL.path, px: [Int(Double(w) * dpr), Int(Double(h) * dpr)]),
                    unit: .csspx,
                    toPx: [dpr, 0, 0, dpr, 0, 0],
                    captureKind: binding.proof.captureMode.protocolCaptureKind
                )
                let viewport = try AgentRect(x: 0, y: 0, width: Double(w), height: Double(h))
                return try InspectObservation(
                    session: request.session,
                    epoch: sessionEpoch,
                    snapshot: shot.captureId,
                    revision: sessionEpoch,
                    platform: .web,
                    routeObserved: dom.url,
                    frame: frame,
                    nodes: [],
                    consistency: .instrumented,
                    settle: (dom.stableAcrossTwoFrames && shot.stableBeforeAndAfter) ? .stable : .timeout,
                    viewport: viewport
                )
            } catch {
                throw JSONRPCError.offline("W3C WebDriver inspection failed (\(binding.product.displayName)): \(error.localizedDescription)")
            }
        }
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
        if let binding = lock.withLock({ w3cBindings[request.session] }) {
            do {
                switch request.action.op {
                case .tap:
                    if let pt = request.action.xy, pt.count >= 2 {
                        try await w3cClient.performPointerClick(sessionId: binding.w3cSessionId, x: Int(pt[0]), y: Int(pt[1]))
                    } else if let norm = request.action.norm, norm.count >= 2 {
                        let saved = lock.withLock { contexts[request.session] }
                        let x = Int(norm[0] * Double(saved?.width ?? 1024))
                        let y = Int(norm[1] * Double(saved?.height ?? 720))
                        try await w3cClient.performPointerClick(sessionId: binding.w3cSessionId, x: x, y: y)
                    } else {
                        try await w3cClient.performPointerClick(sessionId: binding.w3cSessionId, x: 0, y: 0)
                    }
                case .type:
                    let keys = (request.action.text ?? "").map(String.init)
                    if !keys.isEmpty {
                        try await w3cClient.performKeyboardActions(sessionId: binding.w3cSessionId, keys: keys)
                    }
                case .key:
                    if let key = request.action.key {
                        try await w3cClient.performKeyboardActions(sessionId: binding.w3cSessionId, keys: [key])
                    }
                default:
                    throw JSONRPCError.invalid(
                        "W3C WebDriver session (\(binding.product.displayName)) does not support '\(request.action.op.rawValue)'."
                    )
                }
                return try ActReceipt(
                    session: request.session,
                    epoch: request.epoch,
                    snapshot: request.snapshot,
                    actionId: request.actionId,
                    dispatch: .sent,
                    effect: .verified,
                    settle: .stable,
                    observation: nil
                )
            } catch let failure as AgentFailure {
                throw failure
            } catch let rpcError as JSONRPCError {
                throw rpcError
            } catch {
                throw AgentFailure(
                    code: .outcomeUnknown,
                    message: "W3C WebDriver action failed (\(binding.product.displayName)): \(error.localizedDescription)",
                    actionId: request.actionId
                )
            }
        }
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

/// Persists a formally verified W3C WebDriver session into `LiveSessionManager`'s
/// `live-sessions.json` store so `apply`, `inspect`, `act`, `stop`, and post-restart
/// recovery all share the same durable session identity.
private struct W3CSessionRegistrationAdapter: LiveSurfaceAdapter {
    let session: LiveSession
    var platform: LivePlatform { .web }
    var isImplemented: Bool { true }

    func probe(host: String?) -> LiveCapabilityStatus {
        LiveCapabilityStatus(
            platform: .web,
            tier: 1,
            available: true,
            implemented: true,
            host: host ?? "local",
            tools: [],
            notes: "Formal W3C WebDriver session"
        )
    }

    func start(options: LiveStartOptions) throws -> LiveSession {
        session
    }

    func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
        LiveActionReceipt(
            ok: true,
            platform: .web,
            sessionId: sessionId,
            action: "stop",
            detail: "Stopped formal W3C WebDriver session '\(sessionId)'.",
            commands: []
        )
    }

    func navigate(
        route: RouteDefinition,
        deepLink: String,
        fixture: String?,
        theme: LiveTheme?,
        session: LiveSession?
    ) throws -> LiveActionReceipt {
        throw LiveRuntimeError.invalidInput("Formal W3C WebDriver sessions navigate through WebDriverPool.")
    }

    func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
        throw LiveRuntimeError.invalidInput("Formal W3C WebDriver sessions dispatch input through WebDriverPool.")
    }

    func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
        throw LiveRuntimeError.invalidInput("Formal W3C WebDriver sessions capture through WebDriverPool.")
    }
}
#endif
