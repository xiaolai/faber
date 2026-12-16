import Darwin
import Foundation

// MARK: - Aggregate Reports

public struct LiveStatusReport: Codable, Equatable, Hashable, Sendable {
    public let host: String
    public let timestamp: String
    public let activeSessions: [LiveSession]
    public let capabilities: [LiveCapabilityStatus]

    public init(
        host: String,
        timestamp: String = ISO8601DateFormatter().string(from: Date()),
        activeSessions: [LiveSession],
        capabilities: [LiveCapabilityStatus]
    ) {
        self.host = host
        self.timestamp = timestamp
        self.activeSessions = activeSessions
        self.capabilities = capabilities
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

    public init(
        ok: Bool,
        app: String,
        outputDirectory: String,
        routeSelector: String,
        platforms: [LivePlatform],
        themes: [LiveTheme],
        captures: [LiveCaptureReceipt],
        errors: [String]
    ) {
        self.ok = ok
        self.app = app
        self.outputDirectory = outputDirectory
        self.routeSelector = routeSelector
        self.platforms = platforms
        self.themes = themes
        self.captures = captures
        self.errors = errors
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
    private let sessionsLock = NSLock()

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        sessionsFileURL: URL? = nil,
        customAdapters: [LivePlatform: any LiveSurfaceAdapter]? = nil,
        runnerRegistry: RunnerProfileRegistry? = nil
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
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            self.sessionsFileURL = home
                .appendingPathComponent(".faber", isDirectory: true)
                .appendingPathComponent("live-sessions.json", isDirectory: false)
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
        let normalizedHost: String?
        if let host, !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, host != "local" {
            normalizedHost = try RuntimeInputSanitizer.validateRemoteHost(host)
        } else {
            normalizedHost = nil
        }

        let orderedPlatforms = LivePlatform.allCases
        let capabilities: [LiveCapabilityStatus] = orderedPlatforms.compactMap { platform in
            adapters[platform]?.probe(host: normalizedHost)
        }
        let sessions = loadSessions()
        return LiveStatusReport(
            host: normalizedHost ?? "local",
            activeSessions: sessions,
            capabilities: capabilities
        )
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

    // MARK: - Session Lifecycle

    public func start(platform: LivePlatform, options: LiveStartOptions = LiveStartOptions()) throws -> LiveSession {
        let adapter = try adapter(for: platform)
        let resolvedHost = try runnerRegistry.resolvedHost(for: platform, explicitHost: options.host)
        let resolvedDevice = try runnerRegistry.resolvedDevice(for: platform, explicitDevice: options.device)
        let effectiveOptions = LiveStartOptions(
            device: resolvedDevice,
            posture: options.posture,
            host: resolvedHost,
            baseURL: options.baseURL,
            viewportWidth: options.viewportWidth,
            viewportHeight: options.viewportHeight
        )
        let session = try adapter.start(options: effectiveOptions)
        try mutateSessions { current in
            current.filter { $0.platform != platform } + [session]
        }
        return session
    }

    public func stop(platform: LivePlatform, sessionId: String? = nil, host: String? = nil) throws -> LiveActionReceipt {
        let adapter = try adapter(for: platform)
        let existing = loadSessions().first { sess in
            if let sessionId { return sess.sessionId == sessionId }
            return sess.platform == platform
        }
        let resolvedSessionId = sessionId ?? existing?.sessionId ?? "\(platform.rawValue)-active"
        let fallbackHost = host ?? (existing?.host == "local" ? nil : existing?.host)
        let resolvedHost = try runnerRegistry.resolvedHost(for: platform, explicitHost: fallbackHost)
        let receipt = try adapter.stop(sessionId: resolvedSessionId, host: resolvedHost)
        try? mutateSessions { current in
            current.filter { $0.sessionId != resolvedSessionId }
        }
        return receipt
    }

    public func activeSession(for platform: LivePlatform) -> LiveSession? {
        loadSessions().first { $0.platform == platform }
    }

    // MARK: - Route Navigation & Input

    public func navigate(
        manifest: RouteManifest,
        routeId: String,
        platform: LivePlatform,
        theme: LiveTheme? = nil,
        fixture: String? = nil,
        host: String? = nil,
        device: String? = nil
    ) throws -> LiveActionReceipt {
        guard let route = manifest.route(id: routeId) else {
            throw LiveRuntimeError.routeNotFound(routeId)
        }
        guard route.platforms.contains(platform) else {
            throw LiveRuntimeError.platformNotSupportedForRoute(routeId: routeId, platform: platform)
        }

        let adapter = try adapter(for: platform)
        let (session, isNewlySynthesized) = try effectiveSession(for: platform, host: host, device: device)
        let baseURL = session.metadata["baseURL"]
        let deepLink = manifest.resolveDeepLink(for: route, fixture: fixture, theme: theme, baseURL: baseURL)

        let receipt = try adapter.navigate(
            route: route,
            deepLink: deepLink,
            fixture: fixture,
            theme: theme,
            session: session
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

        return receipt
    }

    public func input(
        platform: LivePlatform,
        action: LiveInputAction,
        host: String? = nil,
        device: String? = nil
    ) throws -> LiveActionReceipt {
        let adapter = try adapter(for: platform)
        let (session, isNewlySynthesized) = try effectiveSession(for: platform, host: host, device: device)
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

        return receipt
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
        device: String? = nil
    ) throws -> LiveCaptureMatrixReport {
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
        var errors: [String] = []

        for platform in platforms {
            let adapter: any LiveSurfaceAdapter
            do {
                adapter = try self.adapter(for: platform)
            } catch {
                errors.append("[\(platform.rawValue)] \(error.localizedDescription)")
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
                            device: device
                        )
                        let (session, _) = try effectiveSession(for: platform, host: host, device: device)
                        let receipt = try adapter.capture(outputPath: outFile.path, session: session)
                        captures.append(LiveCaptureReceipt(
                            ok: receipt.ok,
                            platform: platform,
                            routeId: route.id,
                            theme: theme,
                            fixture: fixture,
                            outputPath: receipt.outputPath,
                            bytes: receipt.bytes,
                            commands: receipt.commands,
                            note: receipt.note
                        ))
                    } catch {
                        errors.append("[\(platform.rawValue)/\(route.id)/\(theme.rawValue)] \(error.localizedDescription)")
                    }
                }
            }
        }

        return LiveCaptureMatrixReport(
            ok: errors.isEmpty && !captures.isEmpty,
            app: manifest.app,
            outputDirectory: outputDirectory.path,
            routeSelector: routeSelector,
            platforms: platforms,
            themes: resolvedThemes,
            captures: captures,
            errors: errors
        )
    }

    // MARK: - Direct Single-Frame Snapshot (No Route Manifest Required)

    public func snapshot(
        platform: LivePlatform,
        outputPath: String,
        theme: LiveTheme? = nil,
        waylandDisplay: String? = nil,
        host: String? = nil,
        device: String? = nil
    ) throws -> LiveCaptureReceipt {
        let adapter = try self.adapter(for: platform)
        let (baseSession, _) = try effectiveSession(for: platform, host: host, device: device)
        var meta = baseSession.metadata
        if let theme {
            meta["theme"] = theme.rawValue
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
        return try adapter.capture(outputPath: outputPath, session: captureSession)
    }

    // MARK: - Declarative Flow Execution

    public func runFlow(
        manifest: RouteManifest,
        flowId: String,
        platform: LivePlatform,
        outputDirectory: URL,
        theme: LiveTheme? = nil,
        host: String? = nil,
        device: String? = nil
    ) throws -> LiveFlowReport {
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
                        device: device
                    )
                    commands.append(contentsOf: nav.commands)
                }

                let liveAction = try step.action.toLiveInputAction()
                let actReceipt = try input(
                    platform: platform,
                    action: liveAction,
                    host: host,
                    device: device
                )
                commands.append(contentsOf: actReceipt.commands)

                let safeFlow = RuntimeInputSanitizer.sanitizeFilenameComponent(flow.id)
                let safeToRoute = RuntimeInputSanitizer.sanitizeFilenameComponent(step.toRoute)
                let candidateShot = String(format: "%@-step-%02d-%@.png", safeFlow, idx + 1, safeToRoute)
                let shotName = RuntimeInputSanitizer.boundedFilename(
                    candidate: candidateShot,
                    canonicalRawComponents: [flow.id, String(format: "%02d", idx + 1), step.toRoute],
                    fileExtension: "png"
                )
                let shotURL = outputDirectory.appendingPathComponent(shotName, isDirectory: false)
                let (session, _) = try effectiveSession(for: platform, host: host, device: device)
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

        return LiveFlowReport(
            ok: errors.isEmpty,
            flowId: flow.id,
            flowTitle: flow.title,
            platform: platform,
            outputDirectory: outputDirectory.path,
            steps: stepReceipts,
            errors: errors
        )
    }

    // MARK: - Session Persistence Helpers

    private func effectiveSession(
        for platform: LivePlatform,
        host: String?,
        device: String?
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

        let session = LiveSession(
            sessionId: existing?.sessionId ?? "\(platform.rawValue)-ephemeral-\(UUID().uuidString.prefix(8).lowercased())",
            platform: platform,
            device: resolvedDevice,
            posture: existing?.posture,
            host: resolvedHost,
            status: existing?.status ?? "ephemeral",
            startedAt: existing?.startedAt ?? ISO8601DateFormatter().string(from: Date()),
            metadata: existing?.metadata ?? [:]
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
