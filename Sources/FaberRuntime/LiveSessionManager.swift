import CryptoKit
import Darwin
import Foundation

// MARK: - Aggregate Reports

public struct LiveStatusReport: Codable, Equatable, Hashable, Sendable {
    public let host: String
    public let timestamp: String
    public let activeSessions: [LiveSession]
    public let capabilities: [LiveCapabilityStatus]
    public let liveErrors: LiveWallErrorsReport

    public init(
        host: String,
        timestamp: String = ISO8601DateFormatter().string(from: Date()),
        activeSessions: [LiveSession],
        capabilities: [LiveCapabilityStatus],
        liveErrors: LiveWallErrorsReport = LiveWallErrorsReport.empty()
    ) {
        self.host = host
        self.timestamp = timestamp
        self.activeSessions = activeSessions
        self.capabilities = capabilities
        self.liveErrors = liveErrors
    }
}

public struct StateMatrixCellReceipt: Codable, Equatable, Hashable, Sendable {
    public let cellId: String
    public let routeId: String
    public let platform: LivePlatform
    public let theme: LiveTheme
    public let fixture: String?
    public let bundleId: String?
    public let screenshotPath: String
    public let relativePath: String
    public let bytes: Int
    public let sha256: String
    public let ok: Bool
    public let note: String?

    public init(
        cellId: String,
        routeId: String,
        platform: LivePlatform,
        theme: LiveTheme,
        fixture: String?,
        bundleId: String?,
        screenshotPath: String,
        relativePath: String,
        bytes: Int,
        sha256: String,
        ok: Bool,
        note: String?
    ) {
        self.cellId = cellId
        self.routeId = routeId
        self.platform = platform
        self.theme = theme
        self.fixture = fixture
        self.bundleId = bundleId
        self.screenshotPath = screenshotPath
        self.relativePath = relativePath
        self.bytes = bytes
        self.sha256 = sha256
        self.ok = ok
        self.note = note
    }
}

public struct StateMatrixManifest: Codable, Equatable, Hashable, Sendable {
    public let schemaVersion: String
    public let generatedAt: String
    public let app: String
    public let bundleId: String?
    public let routeSelector: String
    public let settleMs: Int
    public let platforms: [LivePlatform]
    public let themes: [LiveTheme]
    public let ok: Bool
    public let cellCount: Int
    public let cells: [StateMatrixCellReceipt]
    public let errors: [String]

    public init(
        schemaVersion: String = "1.0",
        generatedAt: String = ISO8601DateFormatter().string(from: Date()),
        app: String,
        bundleId: String?,
        routeSelector: String,
        settleMs: Int,
        platforms: [LivePlatform],
        themes: [LiveTheme],
        ok: Bool,
        cells: [StateMatrixCellReceipt],
        errors: [String]
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.app = app
        self.bundleId = bundleId
        self.routeSelector = routeSelector
        self.settleMs = settleMs
        self.platforms = platforms
        self.themes = themes
        self.ok = ok
        self.cellCount = cells.count
        self.cells = cells
        self.errors = errors
    }
}

public struct LiveCaptureMatrixReport: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let app: String
    public let outputDirectory: String
    public let routeSelector: String
    public let platforms: [LivePlatform]
    public let themes: [LiveTheme]
    public let captures: [LiveCaptureReceipt]
    public let errors: [String]
    public let manifestPath: String?

    public init(
        ok: Bool,
        app: String,
        outputDirectory: String,
        routeSelector: String,
        platforms: [LivePlatform],
        themes: [LiveTheme],
        captures: [LiveCaptureReceipt],
        errors: [String],
        manifestPath: String? = nil
    ) {
        self.ok = ok
        self.app = app
        self.outputDirectory = outputDirectory
        self.routeSelector = routeSelector
        self.platforms = platforms
        self.themes = themes
        self.captures = captures
        self.errors = errors
        self.manifestPath = manifestPath
    }
}

public struct LiveFlowStepReceipt: Codable, Equatable, Hashable, Sendable {
    public let stepIndex: Int
    public let fromRoute: String
    public let action: String
    public let toRoute: String
    public let assertions: [String]
    public let ok: Bool
    public let detail: String
    public let screenshotPath: String?
    public let commands: [String]

    public init(
        stepIndex: Int,
        fromRoute: String,
        action: String,
        toRoute: String,
        assertions: [String],
        ok: Bool,
        detail: String,
        screenshotPath: String?,
        commands: [String]
    ) {
        self.stepIndex = stepIndex
        self.fromRoute = fromRoute
        self.action = action
        self.toRoute = toRoute
        self.assertions = assertions
        self.ok = ok
        self.detail = detail
        self.screenshotPath = screenshotPath
        self.commands = commands
    }
}

public struct LiveFlowReport: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let flowId: String
    public let flowTitle: String
    public let platform: LivePlatform
    public let outputDirectory: String
    public let steps: [LiveFlowStepReceipt]
    public let errors: [String]

    public init(
        ok: Bool,
        flowId: String,
        flowTitle: String,
        platform: LivePlatform,
        outputDirectory: String,
        steps: [LiveFlowStepReceipt],
        errors: [String]
    ) {
        self.ok = ok
        self.flowId = flowId
        self.flowTitle = flowTitle
        self.platform = platform
        self.outputDirectory = outputDirectory
        self.steps = steps
        self.errors = errors
    }
}

// MARK: - LiveSessionManager

/// Coordinates all 7 `LiveSurfaceAdapter` implementations, persists active session state across
/// stateless CLI invocations, and orchestrates route navigation, input, capture matrices, and flows.
public final class LiveSessionManager: @unchecked Sendable {
    public let adapters: [LivePlatform: any LiveSurfaceAdapter]
    public let sessionsFileURL: URL
    public let runnerRegistry: RunnerProfileRegistry
    public let liveWallStateStore: LiveWallStateStore
    private let sessionsLock = NSLock()

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        sessionsFileURL: URL? = nil,
        customAdapters: [LivePlatform: any LiveSurfaceAdapter]? = nil,
        runnerRegistry: RunnerProfileRegistry? = nil,
        liveWallStateURL: URL? = nil
    ) {
        self.runnerRegistry = runnerRegistry ?? RunnerProfileRegistry.loadOrDefault()
        if let customAdapters {
            self.adapters = customAdapters
        } else {
            self.adapters = [
                .web: WebLiveAdapter(executor: executor),
                .ios: IOSLiveAdapter(executor: executor),
                .android: AndroidLiveAdapter(executor: executor),
                .linux: LinuxLiveAdapter(executor: executor),
                .macos: MacOSLiveAdapter(executor: executor),
                .harmony: HarmonyOSLiveAdapter(executor: executor),
                .windows: WindowsLiveAdapter(executor: executor),
            ]
        }
        if let sessionsFileURL {
            self.sessionsFileURL = sessionsFileURL
            let resolvedWallURL = liveWallStateURL ?? sessionsFileURL
                .deletingLastPathComponent()
                .appendingPathComponent("live-wall-state.json", isDirectory: false)
            self.liveWallStateStore = LiveWallStateStore(fileURL: resolvedWallURL)
        } else if let envSessions = ProcessInfo.processInfo.environment["FABER_LIVE_SESSIONS_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !envSessions.isEmpty {
            let envURL = URL(fileURLWithPath: envSessions).standardizedFileURL
            self.sessionsFileURL = envURL
            let resolvedWallURL = liveWallStateURL ?? envURL
                .deletingLastPathComponent()
                .appendingPathComponent("live-wall-state.json", isDirectory: false)
            self.liveWallStateStore = LiveWallStateStore(fileURL: resolvedWallURL)
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            self.sessionsFileURL = home
                .appendingPathComponent(".faber", isDirectory: true)
                .appendingPathComponent("live-sessions.json", isDirectory: false)
            self.liveWallStateStore = LiveWallStateStore(fileURL: liveWallStateURL)
        }
    }

    public func adapter(for platform: LivePlatform) throws -> any LiveSurfaceAdapter {
        guard let adapter = adapters[platform] else {
            throw LiveRuntimeError.adapterNotImplemented(platform: platform, note: "No adapter registered.")
        }
        return adapter
    }

    // MARK: - Probe

    public func status(host: String? = nil) throws -> LiveStatusReport {
        let explicitHost: String?
        let normalizedHost: String?
        if let host {
            let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                explicitHost = nil
                normalizedHost = nil
            } else if trimmed == "local" {
                explicitHost = "local"
                normalizedHost = nil
            } else {
                let canonical = try SSHConnectionSpec.parse(trimmed).canonicalHostString
                explicitHost = canonical
                normalizedHost = canonical
            }
        } else {
            explicitHost = nil
            normalizedHost = nil
        }

        let orderedPlatforms = LivePlatform.allCases
        let capabilities: [LiveCapabilityStatus] = try orderedPlatforms.compactMap { platform in
            let platformHost = try runnerRegistry.resolvedHost(for: platform, explicitHost: explicitHost)
            return adapters[platform]?.probe(host: platformHost)
        }
        let sessions = loadSessions()
        let liveErrors = (try? liveWallStateStore.errorsReport()) ?? LiveWallErrorsReport.empty(stateFilePath: liveWallStateStore.fileURL.path)
        return LiveStatusReport(
            host: normalizedHost ?? "local",
            activeSessions: sessions,
            capabilities: capabilities,
            liveErrors: liveErrors
        )
    }

    /// Reads the local Live Wall state file directly without probing remotes.
    public func wallStateReport() -> LiveWallStateReport {
        liveWallStateStore.stateReport()
    }

    /// Reads or clears persisted Live Wall errors directly from local disk without probing remotes.
    public func wallErrorsReport(
        platform: LivePlatform? = nil,
        limit: Int = LiveWallState.maxErrorHistoryCount,
        clear: Bool = false
    ) throws -> LiveWallErrorsReport {
        try liveWallStateStore.errorsReport(platform: platform, limit: limit, clear: clear)
    }

    /// Inspects configured fleet runner profiles (`~/.config/faber/runners.json`) against
    /// live adapter availability without probing disabled SSH runners.
    public func inspectRunners(probeAvailability: Bool = true) -> LiveRunnersReport {
        var entries: [RunnerInspectionEntry] = []
        for platform in LivePlatform.allCases {
            let profile = runnerRegistry.profile(for: platform)
            let explicitlyConfigured = runnerRegistry.configuredPlatforms.contains(platform)
            let configured = explicitlyConfigured || (profile.transport != .ssh && profile.enabled)
            let effectiveSSHHost: String? = (profile.enabled && profile.transport == .ssh) ? profile.host : nil
            let hostDisplay = effectiveSSHHost ?? "local"

            let available: Bool
            let implemented: Bool
            if probeAvailability && profile.enabled && (profile.transport != .ssh || effectiveSSHHost != nil),
               let cap = adapters[platform]?.probe(host: effectiveSSHHost) {
                available = cap.available
                implemented = cap.implemented
            } else {
                available = false
                implemented = adapters[platform] != nil
            }

            entries.append(RunnerInspectionEntry(
                platform: platform,
                transport: profile.transport,
                host: hostDisplay,
                vmName: profile.vmName,
                device: profile.device,
                enabled: profile.enabled,
                configured: configured,
                available: available,
                implemented: implemented,
                notes: profile.notes
            ))
        }

        return LiveRunnersReport(
            configPath: runnerRegistry.configURL.path,
            configExists: runnerRegistry.configExists,
            source: runnerRegistry.source,
            runners: entries
        )
    }

    // MARK: - Session Lifecycle & Workspace Sync

    @discardableResult
    public func openWorkspace(
        repoURL: URL,
        webBaseURL: String? = nil,
        bundleId: String? = nil,
        routeId: String? = nil,
        theme: LiveTheme? = nil,
        fixture: String? = nil,
        posture: DevicePosture? = nil,
        host: String? = nil,
        platforms: [LivePlatform]? = nil,
        allowHostWindow: Bool = false,
        source: String = "cli"
    ) throws -> LiveOpenWorkspaceReceipt {
        let manifestURL: URL
        let resolvedRepoURL: URL
        if repoURL.pathExtension.lowercased() == "json" {
            manifestURL = repoURL.standardizedFileURL
            resolvedRepoURL = manifestURL.deletingLastPathComponent().deletingLastPathComponent()
        } else {
            resolvedRepoURL = repoURL.standardizedFileURL
            manifestURL = RouteManifest.manifestURL(inRepo: resolvedRepoURL)
        }

        do {
            let manifest = try RouteManifest.load(from: manifestURL)
            let resolvedRoute: RouteDefinition? = try {
                if let routeId = normalizedOptional(routeId) {
                    guard let match = manifest.route(id: routeId) else {
                        throw LiveRuntimeError.routeNotFound(routeId)
                    }
                    return match
                }
                return manifest.routes.first
            }()
            let resolvedBaseURL = RouteManifest.normalizedWebBaseURL(webBaseURL)
                ?? manifest.effectiveDefaultWebBaseURL
            let resolvedBundleId = try normalizedBundleId(bundleId)
                ?? manifest.effectiveDefaultMacOSBundleID
            let resolvedHostValue = try normalizedExplicitHost(host)

            let existing = liveWallStateStore.loadIfExists()
            let isSameRepo = existing?.repoPath == resolvedRepoURL.path

            let finalBaseURL = resolvedBaseURL ?? (isSameRepo ? existing?.webBaseURL : nil)
            let finalBundleId = resolvedBundleId ?? (isSameRepo ? existing?.targetBundleId : nil)
            let finalPlatforms: [LivePlatform] = {
                if let platforms, !platforms.isEmpty {
                    return platforms
                }
                let routePlatforms = resolvedRoute?.platforms ?? manifest.routes.flatMap(\.platforms)
                var deduped: [LivePlatform] = []
                for p in routePlatforms where !deduped.contains(p) {
                    deduped.append(p)
                }
                return deduped.isEmpty ? LivePlatform.allCases : deduped
            }()

            if source != "studio" {
                _ = try? liveWallStateStore.update { state in
                    state.repoPath = resolvedRepoURL.path
                    state.selectedRouteId = resolvedRoute?.id
                    state.selectedFlowId = manifest.flows.first?.id
                    if let theme { state.appearance = theme }
                    if let fixture = normalizedOptional(fixture) { state.fixture = fixture }
                    if let posture { state.posture = posture }
                    if let finalBaseURL { state.webBaseURL = finalBaseURL }
                    if let finalBundleId { state.targetBundleId = finalBundleId }
                    state.allowHostWindow = allowHostWindow
                    if let resolvedHostValue { state.remoteHost = resolvedHostValue == "local" ? "" : resolvedHostValue }
                    state.activePlatforms = finalPlatforms
                    state.clearBannerErrorIfMatching(platform: nil)
                    state.lastActionMessage = "Opened workspace '\(manifest.app)' (\(manifest.routes.count) routes)"
                }
            }

            return LiveOpenWorkspaceReceipt(
                ok: true,
                repoPath: resolvedRepoURL.path,
                manifestPath: manifestURL.path,
                app: manifest.app,
                stateFilePath: liveWallStateStore.fileURL.path,
                selectedRouteId: resolvedRoute?.id,
                webBaseURL: finalBaseURL,
                targetBundleId: finalBundleId,
                platforms: finalPlatforms
            )
        } catch {
            if source != "studio" {
                _ = try? liveWallStateStore.update { state in
                    state.recordError(
                        platform: nil,
                        source: source,
                        action: "open",
                        message: error.localizedDescription,
                        updateFrameError: false
                    )
                }
            }
            throw error
        }
    }

    public func start(
        platform: LivePlatform,
        options: LiveStartOptions = LiveStartOptions(),
        source: String = "cli"
    ) throws -> LiveSession {
        let adapter = try adapter(for: platform)
        let normalizedHostInput = normalizedOptional(options.host)
        let resolvedHost = try runnerRegistry.resolvedHost(for: platform, explicitHost: normalizedHostInput)
        let resolvedDevice = try runnerRegistry.resolvedDevice(for: platform, explicitDevice: normalizedOptional(options.device))
        let existingWall = liveWallStateStore.loadIfExists()
        let effectiveBaseURL = RouteManifest.normalizedWebBaseURL(options.baseURL)
            ?? (platform == .web ? RouteManifest.normalizedWebBaseURL(existingWall?.webBaseURL) : nil)
        let effectiveBundleId = normalizedOptional(options.bundleId)
        let effectiveOptions = LiveStartOptions(
            device: resolvedDevice,
            posture: options.posture,
            host: resolvedHost,
            port: options.port,
            proxyJump: normalizedOptional(options.proxyJump),
            baseURL: effectiveBaseURL,
            viewportWidth: options.viewportWidth,
            viewportHeight: options.viewportHeight,
            bundleId: effectiveBundleId,
            allowHostWindow: options.allowHostWindow
        )
        do {
            let session = try adapter.start(options: effectiveOptions)
            try mutateSessions { current in
                current.filter { $0.platform != platform } + [session]
            }
            if source != "studio" {
                _ = try? liveWallStateStore.update { state in
                    state.ensurePlatformVisible(platform)
                    if platform == .web, let effectiveBaseURL {
                        state.webBaseURL = effectiveBaseURL
                    }
                    if platform == .macos, let effectiveBundleId {
                        state.targetBundleId = effectiveBundleId
                    }
                    if let posture = options.posture {
                        state.posture = posture
                    }
                    state.clearPlatformError(
                        platform,
                        actionMessage: "Started \(platform.rawValue) session '\(session.sessionId)' on \(session.host)"
                    )
                }
            }
            return session
        } catch {
            if source != "studio" {
                _ = try? liveWallStateStore.update { state in
                    state.recordError(
                        platform: platform,
                        source: source,
                        action: "start",
                        message: error.localizedDescription
                    )
                }
            }
            throw error
        }
    }

    public func stop(
        platform: LivePlatform,
        sessionId: String? = nil,
        host: String? = nil,
        source: String = "cli"
    ) throws -> LiveActionReceipt {
        let adapter = try adapter(for: platform)
        let existing = loadSessions().first { sess in
            if let sessionId { return sess.sessionId == sessionId }
            return sess.platform == platform
        }
        let resolvedSessionId = sessionId ?? existing?.sessionId ?? "\(platform.rawValue)-active"
        let explicitHost = normalizedOptional(host)
        let existingHost = normalizedOptional(existing?.host)
        let fallbackHost = explicitHost ?? (existingHost == "local" ? nil : existingHost)
        let resolvedHost = try runnerRegistry.resolvedHost(for: platform, explicitHost: fallbackHost)
        do {
            let receipt = try adapter.stop(sessionId: resolvedSessionId, host: resolvedHost)
            try? mutateSessions { current in
                current.filter { $0.sessionId != resolvedSessionId }
            }
            if source != "studio" {
                _ = try? liveWallStateStore.update { state in
                    state.clearPlatformError(platform, actionMessage: receipt.detail)
                }
            }
            return receipt
        } catch {
            if source != "studio" {
                _ = try? liveWallStateStore.update { state in
                    state.recordError(
                        platform: platform,
                        source: source,
                        action: "stop",
                        message: error.localizedDescription
                    )
                }
            }
            throw error
        }
    }

    public func activeSession(for platform: LivePlatform) -> LiveSession? {
        loadSessions().first { $0.platform == platform }
    }

    public func loadActiveSessions() -> [LiveSession] {
        loadSessions()
    }

    public func sessionsModificationToken() -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: sessionsFileURL.path) else {
            return nil
        }
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        return "\(mtime):\(size)"
    }

    // MARK: - Route Navigation & Input

    public func navigate(
        manifest: RouteManifest,
        routeId: String,
        platform: LivePlatform,
        theme: LiveTheme? = nil,
        fixture: String? = nil,
        host: String? = nil,
        device: String? = nil,
        port: Int? = nil,
        proxyJump: String? = nil,
        baseURL explicitBaseURL: String? = nil,
        repoPath: String? = nil,
        allowHostWindow: Bool = false,
        source: String = "cli"
    ) throws -> LiveActionReceipt {
        guard let route = manifest.route(id: routeId) else {
            throw LiveRuntimeError.routeNotFound(routeId)
        }
        guard route.platforms.contains(platform) else {
            throw LiveRuntimeError.platformNotSupportedForRoute(routeId: routeId, platform: platform)
        }

        let adapter = try adapter(for: platform)
        let (session, isNewlySynthesized) = try effectiveSession(
            for: platform,
            host: host,
            device: device,
            port: port,
            proxyJump: proxyJump,
            allowHostWindow: allowHostWindow
        )
        let wallState = liveWallStateStore.loadIfExists()
        let baseURL = RouteManifest.normalizedWebBaseURL(explicitBaseURL)
            ?? normalizedOptional(session.metadata["baseURL"])
            ?? manifest.effectiveDefaultWebBaseURL
            ?? (platform == .web ? normalizedOptional(wallState?.webBaseURL) : nil)
        let deepLink = manifest.resolveDeepLink(for: route, fixture: fixture, theme: theme, baseURL: baseURL)

        var effectiveSessionForNav = session
        if let baseURL, session.metadata["baseURL"] != baseURL {
            var meta = session.metadata
            meta["baseURL"] = baseURL
            effectiveSessionForNav = LiveSession(
                sessionId: session.sessionId,
                platform: session.platform,
                device: session.device,
                posture: session.posture,
                host: session.host,
                status: session.status,
                startedAt: session.startedAt,
                metadata: meta
            )
        }

        do {
            let receipt = try adapter.navigate(
                route: route,
                deepLink: deepLink,
                fixture: fixture,
                theme: theme,
                session: effectiveSessionForNav
            )

            updateExistingSession(
                sessionId: session.sessionId,
                platform: session.platform,
                synthesizedFallback: session,
                allowInsert: isNewlySynthesized
            ) { current in
                var mergedMeta = current.metadata
                mergedMeta["routeId"] = route.id
                mergedMeta["currentURL"] = deepLink
                if let baseURL { mergedMeta["baseURL"] = baseURL }
                if let theme { mergedMeta["theme"] = theme.rawValue }
                if let fixture { mergedMeta["fixture"] = fixture }
                return LiveSession(
                    sessionId: current.sessionId,
                    platform: current.platform,
                    device: current.device,
                    posture: current.posture,
                    host: current.host,
                    status: current.status,
                    startedAt: current.startedAt,
                    metadata: mergedMeta
                )
            }

            if source != "studio" {
                _ = try? liveWallStateStore.update { state in
                    state.ensurePlatformVisible(platform)
                    if let repo = normalizedOptional(repoPath) {
                        state.repoPath = repo
                    }
                    state.selectedRouteId = route.id
                    if let theme { state.appearance = theme }
                    if let fixture = normalizedOptional(fixture) { state.fixture = fixture }
                    if let baseURL, platform == .web { state.webBaseURL = baseURL }
                    state.clearPlatformError(platform, actionMessage: receipt.detail)
                }
            }

            return receipt
        } catch {
            if source != "studio" {
                _ = try? liveWallStateStore.update { state in
                    state.recordError(
                        platform: platform,
                        source: source,
                        action: "navigate",
                        message: error.localizedDescription,
                        routeId: route.id,
                        theme: theme,
                        fixture: fixture
                    )
                }
            }
            throw error
        }
    }

    public func input(
        platform: LivePlatform,
        action: LiveInputAction,
        host: String? = nil,
        device: String? = nil,
        port: Int? = nil,
        proxyJump: String? = nil,
        allowHostWindow: Bool = false,
        source: String = "cli"
    ) throws -> LiveActionReceipt {
        do {
            let adapter = try adapter(for: platform)
            let (session, isNewlySynthesized) = try effectiveSession(
                for: platform,
                host: host,
                device: device,
                port: port,
                proxyJump: proxyJump,
                allowHostWindow: allowHostWindow
            )
            let receipt = try adapter.input(action: action, session: session)

            if case .posture(let newPosture) = action {
                let vp = newPosture.defaultViewport
                updateExistingSession(
                    sessionId: session.sessionId,
                    platform: session.platform,
                    synthesizedFallback: session,
                    allowInsert: isNewlySynthesized
                ) { current in
                    var mergedMeta = current.metadata
                    mergedMeta["posture"] = newPosture.rawValue
                    mergedMeta["viewportWidth"] = "\(vp.width)"
                    mergedMeta["viewportHeight"] = "\(vp.height)"
                    return LiveSession(
                        sessionId: current.sessionId,
                        platform: current.platform,
                        device: current.device,
                        posture: newPosture,
                        host: current.host,
                        status: current.status,
                        startedAt: current.startedAt,
                        metadata: mergedMeta
                    )
                }
            }

            if source != "studio" {
                _ = try? liveWallStateStore.update { state in
                    if case .posture(let newPosture) = action {
                        state.posture = newPosture
                    }
                    state.clearPlatformError(platform, actionMessage: receipt.detail)
                }
            }

            return receipt
        } catch {
            if source != "studio" {
                _ = try? liveWallStateStore.update { state in
                    state.recordError(
                        platform: platform,
                        source: source,
                        action: action.actionName,
                        message: error.localizedDescription
                    )
                }
            }
            throw error
        }
    }

    /// Convenience wrapper forwarding an explicit pixel tap `(x, y)` to `platform`.
    @discardableResult
    public func tap(
        platform: LivePlatform,
        x: Int,
        y: Int,
        host: String? = nil,
        device: String? = nil,
        port: Int? = nil,
        proxyJump: String? = nil,
        allowHostWindow: Bool = false,
        source: String = "cli"
    ) throws -> LiveActionReceipt {
        try input(
            platform: platform,
            action: .tap(x: Double(x), y: Double(y), target: nil),
            host: host,
            device: device,
            port: port,
            proxyJump: proxyJump,
            allowHostWindow: allowHostWindow,
            source: source
        )
    }

    /// Convenience wrapper forwarding any `LiveInputAction` to `platform`.
    @discardableResult
    public func sendInput(
        platform: LivePlatform,
        action: LiveInputAction,
        host: String? = nil,
        device: String? = nil,
        port: Int? = nil,
        proxyJump: String? = nil,
        allowHostWindow: Bool = false,
        source: String = "cli"
    ) throws -> LiveActionReceipt {
        try input(
            platform: platform,
            action: action,
            host: host,
            device: device,
            port: port,
            proxyJump: proxyJump,
            allowHostWindow: allowHostWindow,
            source: source
        )
    }

    // MARK: - Capture Matrix

    public func captureMatrix(
        manifest: RouteManifest,
        routeSelector: String,
        platforms: [LivePlatform],
        themes: [LiveTheme],
        fixture: String? = nil,
        outputDirectory: URL,
        host: String? = nil,
        device: String? = nil,
        bundleId: String? = nil,
        settleMs: Int? = nil,
        port: Int? = nil,
        proxyJump: String? = nil,
        repoPath: String? = nil,
        allowHostWindow: Bool = false,
        source: String = "cli"
    ) throws -> LiveCaptureMatrixReport {
        let cleanBundleId = try normalizedBundleId(bundleId)
        let resolvedSettleMs = try validatedSettleMs(settleMs)

        let targetRoutes: [RouteDefinition]
        if routeSelector.lowercased() == "all" {
            targetRoutes = manifest.routes
        } else {
            guard let matched = manifest.route(id: routeSelector) else {
                throw LiveRuntimeError.routeNotFound(routeSelector)
            }
            targetRoutes = [matched]
        }

        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let resolvedThemes = themes.isEmpty ? [LiveTheme.light] : themes

        var captures: [LiveCaptureReceipt] = []
        var matrixCells: [StateMatrixCellReceipt] = []
        var errors: [String] = []
        var platformFailureDetails: [(platform: LivePlatform, message: String)] = []

        for platform in platforms {
            let adapter: any LiveSurfaceAdapter
            do {
                adapter = try self.adapter(for: platform)
            } catch {
                let errText = error.localizedDescription
                errors.append("[\(platform.rawValue)] \(errText)")
                platformFailureDetails.append((platform, errText))
                continue
            }

            let platformRoutes = targetRoutes.filter { $0.platforms.contains(platform) }
            for route in platformRoutes {
                for theme in resolvedThemes {
                    let safeRoute = RuntimeInputSanitizer.sanitizeFilenameComponent(route.id)
                    let fixtureSuffix = fixture.map { "-\(RuntimeInputSanitizer.sanitizeFilenameComponent($0.lowercased()))" } ?? ""
                    let candidateName = "\(safeRoute)-\(platform.rawValue)-\(theme.rawValue)\(fixtureSuffix).png"
                    let fileName = RuntimeInputSanitizer.boundedFilename(
                        candidate: candidateName,
                        canonicalRawComponents: [route.id, platform.rawValue, theme.rawValue, fixture?.lowercased() ?? ""],
                        fileExtension: "png"
                    )
                    let outFile = outputDirectory.appendingPathComponent(fileName, isDirectory: false)

                    do {
                        _ = try navigate(
                            manifest: manifest,
                            routeId: route.id,
                            platform: platform,
                            theme: theme,
                            fixture: fixture,
                            host: host,
                            device: device,
                            port: port,
                            proxyJump: proxyJump,
                            repoPath: repoPath,
                            allowHostWindow: allowHostWindow,
                            source: source
                        )
                        if resolvedSettleMs > 0 {
                            Thread.sleep(forTimeInterval: Double(resolvedSettleMs) / 1000.0)
                        }
                        let (baseSession, _) = try effectiveSession(
                            for: platform,
                            host: host,
                            device: device,
                            port: port,
                            proxyJump: proxyJump,
                            allowHostWindow: allowHostWindow
                        )
                        let session = sessionWithBundleId(baseSession, bundleId: cleanBundleId)
                        let receipt = try adapter.capture(outputPath: outFile.path, session: session)
                        let normalizedReceipt = LiveCaptureReceipt(
                            ok: receipt.ok,
                            platform: platform,
                            routeId: route.id,
                            theme: theme,
                            fixture: fixture,
                            outputPath: receipt.outputPath,
                            bytes: receipt.bytes,
                            commands: receipt.commands,
                            note: receipt.note
                        )
                        captures.append(normalizedReceipt)

                        let cellId = "\(route.id)-\(platform.rawValue)-\(theme.rawValue)\(fixture.map { "-\($0.lowercased())" } ?? "")"
                        let fileSHA = Self.sha256Hex(ofFileAtPath: normalizedReceipt.outputPath)
                        let effectiveBundleId = cleanBundleId ?? session.metadata["bundleId"]
                        matrixCells.append(StateMatrixCellReceipt(
                            cellId: cellId,
                            routeId: route.id,
                            platform: platform,
                            theme: theme,
                            fixture: fixture,
                            bundleId: effectiveBundleId,
                            screenshotPath: normalizedReceipt.outputPath,
                            relativePath: fileName,
                            bytes: normalizedReceipt.bytes,
                            sha256: fileSHA,
                            ok: normalizedReceipt.ok,
                            note: normalizedReceipt.note
                        ))
                    } catch {
                        let msg = "[\(platform.rawValue)/\(route.id)/\(theme.rawValue)] \(error.localizedDescription)"
                        errors.append(msg)
                        platformFailureDetails.append((platform, error.localizedDescription))
                    }
                }
            }
        }

        let matrixOK = errors.isEmpty && !captures.isEmpty
        let matrixManifest = StateMatrixManifest(
            app: manifest.app,
            bundleId: cleanBundleId,
            routeSelector: routeSelector,
            settleMs: resolvedSettleMs,
            platforms: platforms,
            themes: resolvedThemes,
            ok: matrixOK,
            cells: matrixCells,
            errors: errors
        )
        let manifestURL = outputDirectory.appendingPathComponent("state-matrix.json", isDirectory: false)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let manifestData = try encoder.encode(matrixManifest)
        try manifestData.write(to: manifestURL, options: .atomic)

        if source != "studio" {
            _ = try? liveWallStateStore.update { state in
                if let repo = normalizedOptional(repoPath) { state.repoPath = repo }
                if let lastTheme = resolvedThemes.last { state.appearance = lastTheme }
                if let fixture = normalizedOptional(fixture) { state.fixture = fixture }
                if let cleanBundleId { state.targetBundleId = cleanBundleId }
                for cap in captures where cap.ok && cap.bytes > 0 {
                    if let rid = cap.routeId { state.selectedRouteId = rid }
                    state.recordCapturedFrame(
                        LiveWallCapturedFrame(
                            platform: cap.platform,
                            path: cap.outputPath,
                            routeId: cap.routeId,
                            theme: cap.theme,
                            fixture: cap.fixture,
                            bytes: cap.bytes,
                            source: source,
                            error: nil
                        ),
                        actionMessage: "Captured \(captures.count) live matrix frame(s)"
                    )
                }
                for failure in platformFailureDetails {
                    state.recordError(
                        platform: failure.platform,
                        source: source,
                        action: "capture",
                        message: failure.message
                    )
                }
            }
        }

        return LiveCaptureMatrixReport(
            ok: matrixOK,
            app: manifest.app,
            outputDirectory: outputDirectory.path,
            routeSelector: routeSelector,
            platforms: platforms,
            themes: resolvedThemes,
            captures: captures,
            errors: errors,
            manifestPath: manifestURL.path
        )
    }

    // MARK: - Direct Single-Frame Snapshot (No Route Manifest Required)

    public func snapshot(
        platform: LivePlatform,
        outputPath: String,
        theme: LiveTheme? = nil,
        waylandDisplay: String? = nil,
        host: String? = nil,
        device: String? = nil,
        bundleId: String? = nil,
        port: Int? = nil,
        proxyJump: String? = nil,
        url: String? = nil,
        repoPath: String? = nil,
        allowHostWindow: Bool = false,
        source: String = "cli"
    ) throws -> LiveCaptureReceipt {
        let cleanBundleId = try normalizedBundleId(bundleId)
        let cleanURL: String? = try {
            guard let raw = normalizedOptional(url) else { return nil }
            let normalized = (platform == .web && !raw.contains("://"))
                ? (RouteManifest.normalizedWebBaseURL(raw) ?? raw)
                : raw
            return try RuntimeInputSanitizer.validateDeepLink(normalized)
        }()
        let adapter = try self.adapter(for: platform)
        let (baseSession, isNewlySynthesized) = try effectiveSession(
            for: platform,
            host: host,
            device: device,
            port: port,
            proxyJump: proxyJump,
            allowHostWindow: allowHostWindow
        )
        var meta = baseSession.metadata
        if let theme {
            meta["theme"] = theme.rawValue
        }
        if let cleanBundleId {
            meta["bundleId"] = cleanBundleId
        }
        let wallState = liveWallStateStore.loadIfExists()
        if let cleanURL {
            meta["currentURL"] = cleanURL
            let lowerURL = cleanURL.lowercased()
            if platform == .web && (lowerURL.hasPrefix("http://") || lowerURL.hasPrefix("https://")) {
                if let origin = Self.webOrigin(from: cleanURL) {
                    meta["baseURL"] = meta["baseURL"] ?? origin
                }
            }
        } else if platform == .web,
                  normalizedOptional(meta["currentURL"]) == nil,
                  normalizedOptional(meta["baseURL"]) == nil,
                  let wallBase = normalizedOptional(wallState?.webBaseURL) {
            meta["baseURL"] = wallBase
        }
        if platform == .linux {
            meta["headlessWayland"] = "1"
            if let waylandDisplay, !waylandDisplay.isEmpty {
                meta["waylandDisplay"] = waylandDisplay
            }
        }
        let captureSession = LiveSession(
            sessionId: baseSession.sessionId,
            platform: baseSession.platform,
            device: baseSession.device,
            posture: baseSession.posture,
            host: baseSession.host,
            status: baseSession.status,
            startedAt: baseSession.startedAt,
            metadata: meta
        )

        do {
            let receipt = try adapter.capture(outputPath: outputPath, session: captureSession)
            guard receipt.ok && receipt.bytes > 0 else {
                throw LiveRuntimeError.ioFailed("Snapshot on '\(platform.rawValue)' produced an empty frame at '\(outputPath)'.")
            }
            if source != "studio" {
                if !isNewlySynthesized || cleanURL != nil {
                    updateExistingSession(
                        sessionId: baseSession.sessionId,
                        platform: platform,
                        synthesizedFallback: captureSession,
                        allowInsert: cleanURL != nil
                    ) { current in
                        var nextMeta = current.metadata
                        if let cleanURL { nextMeta["currentURL"] = cleanURL }
                        if let baseURL = meta["baseURL"] { nextMeta["baseURL"] = baseURL }
                        if let theme { nextMeta["theme"] = theme.rawValue }
                        if let cleanBundleId { nextMeta["bundleId"] = cleanBundleId }
                        return LiveSession(
                            sessionId: current.sessionId,
                            platform: current.platform,
                            device: current.device,
                            posture: current.posture,
                            host: current.host,
                            status: current.status,
                            startedAt: current.startedAt,
                            metadata: nextMeta
                        )
                    }
                }
                _ = try? liveWallStateStore.update { state in
                    if let repo = normalizedOptional(repoPath) { state.repoPath = repo }
                    if let theme { state.appearance = theme }
                    if platform == .web {
                        if let cleanURL {
                            let lower = cleanURL.lowercased()
                            if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                                state.webBaseURL = Self.webOrigin(from: cleanURL) ?? cleanURL
                            }
                        } else if let baseURL = meta["baseURL"] {
                            state.webBaseURL = state.webBaseURL ?? baseURL
                        }
                    }
                    if platform == .macos, let cleanBundleId {
                        state.targetBundleId = cleanBundleId
                    }
                    state.recordCapturedFrame(
                        LiveWallCapturedFrame(
                            platform: platform,
                            path: receipt.outputPath,
                            routeId: receipt.routeId ?? state.selectedRouteId,
                            theme: receipt.theme ?? theme,
                            fixture: receipt.fixture ?? state.fixture,
                            bytes: receipt.bytes,
                            source: source,
                            error: nil
                        ),
                        actionMessage: "Captured \(platform.rawValue) frame (\(receipt.bytes) bytes)"
                    )
                }
            }
            return receipt
        } catch {
            if source != "studio" {
                _ = try? liveWallStateStore.update { state in
                    state.recordError(
                        platform: platform,
                        source: source,
                        action: "snapshot",
                        message: error.localizedDescription,
                        routeId: state.selectedRouteId,
                        theme: theme ?? state.appearance,
                        fixture: state.fixture
                    )
                }
            }
            throw error
        }
    }

    /// Queries the live UI accessibility tree on platforms supporting structured AX inspection.
    public func axTree(
        platform: LivePlatform,
        process: String? = nil,
        title: String? = nil,
        maxDepth: Int? = nil,
        host: String? = nil,
        port: Int? = nil,
        proxyJump: String? = nil
    ) throws -> WindowsAXTreeReceipt {
        guard platform == .windows else {
            throw LiveRuntimeError.adapterNotImplemented(
                platform: platform,
                note: "Structured 'live ax-tree' is currently implemented for --platform windows."
            )
        }
        guard let winAdapter = adapters[.windows] as? WindowsLiveAdapter else {
            throw LiveRuntimeError.adapterNotImplemented(
                platform: .windows,
                note: "Registered Windows adapter does not support axTree."
            )
        }
        let (session, _) = try effectiveSession(
            for: .windows,
            host: host,
            device: nil,
            port: port,
            proxyJump: proxyJump
        )
        let resolvedHost = session.host == "local" ? nil : session.host
        let resolvedPort = port ?? session.metadata["port"].flatMap(Int.init)
        let resolvedJump = proxyJump ?? session.metadata["proxyJump"]
        let resolvedProcess = process ?? session.metadata["bundleId"]
        return try winAdapter.axTree(
            process: resolvedProcess,
            title: title,
            maxDepth: maxDepth,
            host: resolvedHost,
            port: resolvedPort,
            proxyJump: resolvedJump
        )
    }

    // MARK: - Declarative Flow Execution

    public func runFlow(
        manifest: RouteManifest,
        flowId: String,
        platform: LivePlatform,
        outputDirectory: URL,
        theme: LiveTheme? = nil,
        host: String? = nil,
        device: String? = nil,
        bundleId: String? = nil,
        settleMs: Int? = nil,
        port: Int? = nil,
        proxyJump: String? = nil,
        repoPath: String? = nil,
        allowHostWindow: Bool = false,
        source: String = "cli"
    ) throws -> LiveFlowReport {
        let cleanBundleId = try normalizedBundleId(bundleId)
        let resolvedSettleMs = try validatedSettleMs(settleMs)

        guard let flow = manifest.flow(id: flowId) else {
            throw LiveRuntimeError.flowNotFound(flowId)
        }
        let adapter = try self.adapter(for: platform)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        var stepReceipts: [LiveFlowStepReceipt] = []
        var errors: [String] = []

        for (idx, step) in flow.steps.enumerated() {
            var commands: [String] = []
            do {
                if idx == 0 {
                    let nav = try navigate(
                        manifest: manifest,
                        routeId: step.fromRoute,
                        platform: platform,
                        theme: theme,
                        fixture: nil,
                        host: host,
                        device: device,
                        port: port,
                        proxyJump: proxyJump,
                        repoPath: repoPath,
                        allowHostWindow: allowHostWindow,
                        source: source
                    )
                    commands.append(contentsOf: nav.commands)
                }

                let liveAction = try step.action.toLiveInputAction()
                let actReceipt = try input(
                    platform: platform,
                    action: liveAction,
                    host: host,
                    device: device,
                    port: port,
                    proxyJump: proxyJump,
                    allowHostWindow: allowHostWindow,
                    source: source
                )
                commands.append(contentsOf: actReceipt.commands)

                if resolvedSettleMs > 0 {
                    Thread.sleep(forTimeInterval: Double(resolvedSettleMs) / 1000.0)
                }

                let safeFlow = RuntimeInputSanitizer.sanitizeFilenameComponent(flow.id)
                let safeToRoute = RuntimeInputSanitizer.sanitizeFilenameComponent(step.toRoute)
                let candidateShot = String(format: "%@-step-%02d-%@.png", safeFlow, idx + 1, safeToRoute)
                let shotName = RuntimeInputSanitizer.boundedFilename(
                    candidate: candidateShot,
                    canonicalRawComponents: [flow.id, String(format: "%02d", idx + 1), step.toRoute],
                    fileExtension: "png"
                )
                let shotURL = outputDirectory.appendingPathComponent(shotName, isDirectory: false)
                let (baseSession, _) = try effectiveSession(
                    for: platform,
                    host: host,
                    device: device,
                    port: port,
                    proxyJump: proxyJump,
                    allowHostWindow: allowHostWindow
                )
                let session = sessionWithBundleId(baseSession, bundleId: cleanBundleId)
                let cap = try adapter.capture(outputPath: shotURL.path, session: session)
                commands.append(contentsOf: cap.commands)

                stepReceipts.append(LiveFlowStepReceipt(
                    stepIndex: idx,
                    fromRoute: step.fromRoute,
                    action: step.action.kind.rawValue,
                    toRoute: step.toRoute,
                    assertions: step.assertions,
                    ok: true,
                    detail: actReceipt.detail,
                    screenshotPath: cap.outputPath,
                    commands: commands
                ))
            } catch {
                errors.append("Step \(idx) (\(step.fromRoute) -> \(step.toRoute)): \(error.localizedDescription)")
                stepReceipts.append(LiveFlowStepReceipt(
                    stepIndex: idx,
                    fromRoute: step.fromRoute,
                    action: step.action.kind.rawValue,
                    toRoute: step.toRoute,
                    assertions: step.assertions,
                    ok: false,
                    detail: error.localizedDescription,
                    screenshotPath: nil,
                    commands: commands
                ))
                break
            }
        }

        let flowReport = LiveFlowReport(
            ok: errors.isEmpty,
            flowId: flow.id,
            flowTitle: flow.title,
            platform: platform,
            outputDirectory: outputDirectory.path,
            steps: stepReceipts,
            errors: errors
        )
        if source != "studio" {
            _ = try? liveWallStateStore.update { state in
                state.ensurePlatformVisible(platform)
                if let repo = normalizedOptional(repoPath) { state.repoPath = repo }
                state.selectedFlowId = flow.id
                if let err = errors.first {
                    state.recordError(
                        platform: platform,
                        source: source,
                        action: "flow",
                        message: err,
                        routeId: stepReceipts.last?.toRoute ?? state.selectedRouteId,
                        theme: theme ?? state.appearance,
                        fixture: state.fixture
                    )
                } else if let lastShot = stepReceipts.compactMap(\.screenshotPath).last {
                    state.recordCapturedFrame(
                        LiveWallCapturedFrame(
                            platform: platform,
                            path: lastShot,
                            routeId: stepReceipts.last?.toRoute ?? state.selectedRouteId,
                            theme: theme ?? state.appearance,
                            fixture: state.fixture,
                            bytes: (try? FileManager.default.attributesOfItem(atPath: lastShot)[.size] as? NSNumber)?.intValue ?? 0,
                            source: source,
                            error: nil
                        ),
                        actionMessage: "Flow '\(flow.id)' passed on \(platform.rawValue)"
                    )
                } else {
                    state.clearPlatformError(platform, actionMessage: "Flow '\(flow.id)' passed on \(platform.rawValue)")
                }
            }
        }
        return flowReport
    }

    // MARK: - Capture Helpers

    private func normalizedOptional(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func normalizedExplicitHost(_ raw: String?) throws -> String? {
        guard let trimmed = normalizedOptional(raw) else { return nil }
        if trimmed == "local" { return "local" }
        return try SSHConnectionSpec.parse(trimmed).canonicalHostString
    }

    private static func webOrigin(from urlString: String) -> String? {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host else {
            return nil
        }
        if let port = url.port {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }

    private func normalizedBundleId(_ raw: String?) throws -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return try RuntimeInputSanitizer.validateBundleIdentifier(trimmed)
    }

    private func validatedSettleMs(_ raw: Int?) throws -> Int {
        guard let raw else { return 0 }
        guard raw >= 0, raw <= 30_000 else {
            throw LiveRuntimeError.invalidInput("Invalid --settle-ms '\(raw)': expected an integer in 0...30000.")
        }
        return raw
    }

    private func sessionWithBundleId(_ session: LiveSession, bundleId: String?) -> LiveSession {
        guard let bundleId else { return session }
        var meta = session.metadata
        meta["bundleId"] = bundleId
        return LiveSession(
            sessionId: session.sessionId,
            platform: session.platform,
            device: session.device,
            posture: session.posture,
            host: session.host,
            status: session.status,
            startedAt: session.startedAt,
            metadata: meta
        )
    }

    private static func sha256Hex(ofFileAtPath path: String) -> String {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return "" }
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Session Persistence Helpers

    private func effectiveSession(
        for platform: LivePlatform,
        host: String?,
        device: String?,
        port: Int? = nil,
        proxyJump: String? = nil,
        allowHostWindow: Bool = false
    ) throws -> (session: LiveSession, isNewlySynthesized: Bool) {
        let existing = activeSession(for: platform)
        let resolvedHost: String = try {
            if let host, !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return try runnerRegistry.resolvedHost(for: platform, explicitHost: host) ?? "local"
            }
            if let existingHost = existing?.host, !existingHost.isEmpty, existingHost != "local" {
                return existingHost
            }
            return try runnerRegistry.resolvedHost(for: platform, explicitHost: nil) ?? "local"
        }()
        let resolvedDevice: String? = try {
            if let device, !device.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return try RuntimeInputSanitizer.validateDeviceIdentifier(device)
            }
            if let existingDevice = existing?.device, !existingDevice.isEmpty {
                return existingDevice
            }
            return try runnerRegistry.resolvedDevice(for: platform, explicitDevice: nil)
        }()

        var meta = existing?.metadata ?? [:]
        if allowHostWindow {
            meta["allowHostWindow"] = "1"
        }
        if let port {
            guard (1...65535).contains(port) else {
                throw LiveRuntimeError.invalidInput("Invalid SSH port '\(port)': expected 1...65535.")
            }
            meta["port"] = "\(port)"
        }
        if let proxyJump, !proxyJump.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            meta["proxyJump"] = try RuntimeInputSanitizer.validateRemoteHost(proxyJump)
        }

        let session = LiveSession(
            sessionId: existing?.sessionId ?? "\(platform.rawValue)-ephemeral-\(UUID().uuidString.prefix(8).lowercased())",
            platform: platform,
            device: resolvedDevice,
            posture: existing?.posture,
            host: resolvedHost,
            status: existing?.status ?? "ephemeral",
            startedAt: existing?.startedAt ?? ISO8601DateFormatter().string(from: Date()),
            metadata: meta
        )
        return (session, existing == nil)
    }

    private func loadSessions() -> [LiveSession] {
        sessionsLock.lock()
        defer { sessionsLock.unlock() }
        return (try? withFileLock(exclusive: false) { loadSessionsUnlocked() }) ?? loadSessionsUnlocked()
    }

    private func loadSessionsUnlocked() -> [LiveSession] {
        guard let data = try? Data(contentsOf: sessionsFileURL),
              let decoded = try? JSONDecoder().decode([LiveSession].self, from: data) else {
            return []
        }
        return decoded
    }

    private func saveSessionsUnlocked(_ sessions: [LiveSession]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: sessionsFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(sessions)
        try data.write(to: sessionsFileURL, options: .atomic)
    }

    private func withFileLock<T>(exclusive: Bool, _ body: () throws -> T) throws -> T {
        let fm = FileManager.default
        let dir = sessionsFileURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let lockPath = sessionsFileURL.path + ".lock"
        let fd = open(lockPath, O_CREAT | O_RDWR, mode_t(0o600))
        guard fd >= 0 else {
            return try body()
        }
        defer { _ = close(fd) }
        let lockOp = exclusive ? LOCK_EX : LOCK_SH
        while flock(fd, lockOp) != 0 {
            if errno != EINTR { break }
        }
        defer { _ = flock(fd, LOCK_UN) }
        return try body()
    }

    private func mutateSessions(_ transform: ([LiveSession]) -> [LiveSession]) throws {
        sessionsLock.lock()
        defer { sessionsLock.unlock() }
        try withFileLock(exclusive: true) {
            let updated = transform(loadSessionsUnlocked())
            try saveSessionsUnlocked(updated)
        }
    }

    /// Merges field-level updates into a persisted session strictly by `sessionId` so concurrent
    /// `start()` replacements, `posture` / `navigate` updates, and `stop()` calls never clobber
    /// or resurrect each other. Insertion is permitted only for newly synthesized sessions.
    private func updateExistingSession(
        sessionId: String,
        platform: LivePlatform,
        synthesizedFallback: LiveSession,
        allowInsert: Bool = false,
        merge: (LiveSession) -> LiveSession
    ) {
        try? mutateSessions { current in
            if let idx = current.firstIndex(where: { $0.sessionId == sessionId }) {
                var next = current
                next[idx] = merge(current[idx])
                return next
            }
            if allowInsert, !current.contains(where: { $0.platform == platform }) {
                return current + [merge(synthesizedFallback)]
            }
            return current
        }
    }
}
