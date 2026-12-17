import CryptoKit
import Darwin
import FaberConformance
import Foundation

private final class LockedPlatformResults<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [LivePlatform: Value] = [:]

    func set(_ platform: LivePlatform, _ value: Value) {
        lock.withLock { storage[platform] = value }
    }

    func orderedValues(for platforms: [LivePlatform]) -> [Value] {
        lock.withLock { platforms.compactMap { storage[$0] } }
    }
}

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

public struct LiveFlowAssertionResult: Codable, Equatable, Hashable, Sendable {
    public let expression: String
    public let passed: Bool
    public let detail: String
    public let effect: String?

    public init(expression: String, passed: Bool, detail: String, effect: String? = nil) {
        self.effect = effect
        self.expression = expression
        self.passed = passed
        self.detail = detail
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
    public let assertionResults: [LiveFlowAssertionResult]?
    public let observedRoute: String?
    public let effect: String?
    public let visualGrade: GraderReceipt?

    public init(
        stepIndex: Int,
        fromRoute: String,
        action: String,
        toRoute: String,
        assertions: [String],
        ok: Bool,
        detail: String,
        screenshotPath: String?,
        commands: [String],
        assertionResults: [LiveFlowAssertionResult]? = nil,
        observedRoute: String? = nil,
        visualGrade: GraderReceipt? = nil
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
        self.assertionResults = assertionResults
        self.observedRoute = observedRoute
        self.effect = assertionResults?.compactMap(\.effect).first
        self.visualGrade = visualGrade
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
    public let executor: any RuntimeCommandExecutor
    public let adapters: [LivePlatform: any LiveSurfaceAdapter]
    public let sessionsFileURL: URL
    public let runnerRegistry: RunnerProfileRegistry
    public let liveWallStateStore: LiveWallStateStore
    public let grader: GraderBridge
    private let sessionsLock = NSLock()

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        sessionsFileURL: URL? = nil,
        customAdapters: [LivePlatform: any LiveSurfaceAdapter]? = nil,
        runnerRegistry: RunnerProfileRegistry? = nil,
        liveWallStateURL: URL? = nil,
        conformanceDirectory: URL? = nil
    ) {
        self.executor = executor
        if let runnerRegistry {
            self.runnerRegistry = runnerRegistry
        } else if let envRunners = ProcessInfo.processInfo.environment["FABER_RUNNERS_CONFIG_PATH"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
                  !envRunners.isEmpty {
            self.runnerRegistry = RunnerProfileRegistry.loadOrDefault(
                from: URL(fileURLWithPath: envRunners).standardizedFileURL
            )
        } else if let sessionsFileURL {
            // Isolate unit tests and explicit temp session directories from the user's real ~/.config/faber/runners.json.
            let siblingRunnersURL = sessionsFileURL
                .deletingLastPathComponent()
                .appendingPathComponent("runners.json", isDirectory: false)
            self.runnerRegistry = RunnerProfileRegistry.loadOrDefault(from: siblingRunnersURL)
        } else {
            self.runnerRegistry = RunnerProfileRegistry.loadOrDefault()
        }
        self.grader = GraderBridge(conformanceDirectory: conformanceDirectory)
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

        let envWallPath = ProcessInfo.processInfo.environment["FABER_LIVE_WALL_STATE_PATH"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let envWallURL = (envWallPath?.isEmpty == false)
            ? URL(fileURLWithPath: envWallPath!).standardizedFileURL
            : nil

        if let sessionsFileURL {
            self.sessionsFileURL = sessionsFileURL
            let resolvedWallURL = liveWallStateURL ?? envWallURL ?? sessionsFileURL
                .deletingLastPathComponent()
                .appendingPathComponent("live-wall-state.json", isDirectory: false)
            self.liveWallStateStore = LiveWallStateStore(fileURL: resolvedWallURL)
        } else if let envSessions = ProcessInfo.processInfo.environment["FABER_LIVE_SESSIONS_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !envSessions.isEmpty {
            let envURL = URL(fileURLWithPath: envSessions).standardizedFileURL
            self.sessionsFileURL = envURL
            let resolvedWallURL = liveWallStateURL ?? envWallURL ?? envURL
                .deletingLastPathComponent()
                .appendingPathComponent("live-wall-state.json", isDirectory: false)
            self.liveWallStateStore = LiveWallStateStore(fileURL: resolvedWallURL)
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            self.sessionsFileURL = home
                .appendingPathComponent(".faber", isDirectory: true)
                .appendingPathComponent("live-sessions.json", isDirectory: false)
            self.liveWallStateStore = LiveWallStateStore(fileURL: liveWallStateURL ?? envWallURL)
        }
    }

    public func adapter(for platform: LivePlatform) throws -> any LiveSurfaceAdapter {
        guard let adapter = adapters[platform] else {
            throw LiveRuntimeError.adapterNotImplemented(platform: platform, note: "No adapter registered.")
        }
        return adapter
    }

    // MARK: - Probe

    public func status(
        host: String? = nil,
        platforms: [LivePlatform] = LivePlatform.allCases,
        probeAvailability: Bool = true,
        fast: Bool = false
    ) throws -> LiveStatusReport {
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

        let orderedPlatforms = platforms.isEmpty ? LivePlatform.allCases : platforms
        var hostMap: [LivePlatform: String?] = [:]
        for platform in orderedPlatforms {
            hostMap[platform] = try runnerRegistry.resolvedHost(for: platform, explicitHost: explicitHost)
        }

        let capabilities: [LiveCapabilityStatus]
        if !probeAvailability {
            capabilities = orderedPlatforms.compactMap { platform in
                guard let adapter = adapters[platform] else { return nil }
                let platformHost = hostMap[platform] ?? nil
                return LiveCapabilityStatus(
                    platform: platform,
                    tier: platform.tier,
                    available: false,
                    implemented: adapter.isImplemented,
                    host: platformHost ?? "local",
                    tools: [],
                    devices: [],
                    notes: "Probe skipped (--no-probe)."
                )
            }
        } else {
            let results = LockedPlatformResults<LiveCapabilityStatus>()
            let group = DispatchGroup()
            let queue = DispatchQueue(label: "com.lixiaolai.faber.live.probe", attributes: .concurrent)

            for platform in orderedPlatforms {
                guard let adapter = adapters[platform] else { continue }
                let platformHost = hostMap[platform] ?? nil
                if fast && platformHost != nil {
                    results.set(platform, LiveCapabilityStatus(
                        platform: platform,
                        tier: platform.tier,
                        available: false,
                        implemented: adapter.isImplemented,
                        host: platformHost ?? "local",
                        tools: [],
                        devices: [],
                        notes: "Remote SSH probe skipped (--fast)."
                    ))
                    continue
                }
                group.enter()
                queue.async {
                    let probed = adapter.probe(host: platformHost)
                    results.set(platform, probed)
                    group.leave()
                }
            }
            group.wait()
            capabilities = results.orderedValues(for: orderedPlatforms)
        }

        let sessions = try loadSessions()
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

    // MARK: - Shared Pinned Issues (`live pins`)

    public func pinsReport(platform: LivePlatform? = nil) -> LivePinsReport {
        liveWallStateStore.pinsReport(platform: platform)
    }

    @discardableResult
    public func addPin(
        platform: LivePlatform,
        normalizedX: Double,
        normalizedY: Double,
        note: String,
        routeId: String? = nil,
        fixture: String? = nil,
        theme: LiveTheme? = nil,
        posture: DevicePosture? = nil
    ) throws -> LivePinsReport {
        let state = liveWallStateStore.load()
        let resolvedRoute = normalizedOptional(routeId) ?? state.selectedRouteId ?? "home"
        let resolvedFixture = normalizedOptional(fixture) ?? state.fixture ?? "Populated"
        let resolvedTheme = theme ?? state.appearance ?? .light
        let resolvedPosture = posture ?? state.posture ?? .phone
        let issue = LivePinnedIssue(
            routeId: resolvedRoute,
            platform: platform,
            fixture: resolvedFixture,
            theme: resolvedTheme,
            posture: resolvedPosture,
            normalizedPoint: LiveNormalizedPoint(x: normalizedX, y: normalizedY),
            note: note
        )
        return try liveWallStateStore.addPinnedIssue(issue)
    }

    @discardableResult
    public func clearPins(platform: LivePlatform? = nil) throws -> LivePinsReport {
        try liveWallStateStore.clearPinnedIssues(platform: platform)
    }

    public func exportPins(
        app: String = "Faber App",
        platform: LivePlatform? = nil,
        format: LivePinnedIssueExportFormat = .json
    ) -> String {
        let issues = liveWallStateStore.pinsReport(platform: platform).issues
        switch format {
        case .json:
            return LivePinnedIssueExporter.exportJSON(app: app, issues: issues)
        case .markdown:
            return LivePinnedIssueExporter.exportMarkdown(app: app, issues: issues)
        }
    }

    // MARK: - App Bundle / Binary Install (`live install`)

    public func installApp(
        platform: LivePlatform,
        appPath: String,
        device: String? = nil,
        host: String? = nil,
        port: Int? = nil,
        proxyJump: String? = nil,
        sessionId: String? = nil
    ) throws -> LiveActionReceipt {
        let cleanAppPath = try RuntimeInputSanitizer.validateArtifactPath(appPath)
        let explicitHost = try normalizedExplicitHost(host)
        let currentActive = try selectedSession(
            in: loadSessions(), platform: platform, sessionId: sessionId, host: host, device: device
        )
        let effectiveHost = try runnerRegistry.resolvedHost(for: platform, explicitHost: explicitHost ?? currentActive?.host)
        let resolvedDevice = try device.map(RuntimeInputSanitizer.validateDeviceIdentifier)
            ?? currentActive?.device
            ?? runnerRegistry.profile(for: platform).device

        let commandExecutor = self.executor
        let installSpec: RuntimeCommandSpec
        switch platform {
        case .ios:
            let ios = (adapters[.ios] as? IOSLiveAdapter) ?? IOSLiveAdapter(executor: commandExecutor)
            installSpec = try ios.buildInstallCommand(
                device: resolvedDevice ?? "booted",
                appPath: cleanAppPath,
                host: effectiveHost
            )
        case .android:
            let android = (adapters[.android] as? AndroidLiveAdapter) ?? AndroidLiveAdapter(executor: commandExecutor)
            let explicitOrActive: String? = {
                if let resolvedDevice, resolvedDevice.hasPrefix("avd:") { return nil }
                return resolvedDevice
            }()
            let targetDev: String?
            if let explicitOrActive {
                targetDev = explicitOrActive
            } else {
                targetDev = try android.resolveActiveTargetDevice(session: currentActive, host: effectiveHost)
            }
            installSpec = try android.buildInstallCommand(
                device: targetDev,
                apkPath: cleanAppPath,
                host: effectiveHost
            )
        case .harmony:
            let harmony = (adapters[.harmony] as? HarmonyOSLiveAdapter) ?? HarmonyOSLiveAdapter(executor: commandExecutor)
            installSpec = try harmony.buildInstallCommand(
                target: resolvedDevice,
                hapPath: cleanAppPath,
                host: effectiveHost
            )
        case .macos:
            let vmName = resolvedDevice ?? runnerRegistry.profile(for: .macos).vmName ?? MacOSLiveAdapter.defaultVMName
            guard effectiveHost == nil else {
                let local = RuntimeCommandSpec(executable: "/usr/bin/open", arguments: [cleanAppPath])
                let wrapped = try SSHCommandBuilder.wrap(local, host: effectiveHost, port: port, proxyJump: proxyJump)
                try commandExecutor.executeChecked(wrapped)
                return LiveActionReceipt(
                    ok: true,
                    platform: .macos,
                    sessionId: currentActive?.sessionId,
                    action: "install",
                    detail: "Opened '\(cleanAppPath)' on remote macOS host '\(effectiveHost!)'.",
                    commands: [wrapped.displayString]
                )
            }
            let mbRoot = LocalVMManager.defaultVMRootDirectory.appendingPathComponent("mailboxes/\(vmName)", isDirectory: true)
            let mb = try VirtioFSMailbox(rootDirectory: mbRoot)
            let reqURL = try mb.enqueueRequest(MailboxRequest(
                action: "install",
                payload: ["appPath": cleanAppPath]
            ))
            return LiveActionReceipt(
                ok: true,
                platform: .macos,
                sessionId: currentActive?.sessionId,
                action: "install",
                detail: "Enqueued app install '\(cleanAppPath)' for isolated macOS VM '\(vmName)' via VirtioFS mailbox.",
                commands: [],
                artifactPath: reqURL.path
            )
        case .linux:
            let vmName = resolvedDevice ?? runnerRegistry.profile(for: .linux).vmName ?? LinuxLiveAdapter.defaultInstanceName
            let safeInstance = try RuntimeInputSanitizer.validateDeviceIdentifier(vmName)
            let guestDir = "/tmp/faber-install"
            let cpSpec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: "limactl", arguments: ["copy", cleanAppPath, "\(safeInstance):\(guestDir)/"]),
                host: effectiveHost,
                port: port,
                proxyJump: proxyJump
            )
            let mkdirSpec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: "limactl", arguments: ["shell", safeInstance, "--", "mkdir", "-p", guestDir]),
                host: effectiveHost,
                port: port,
                proxyJump: proxyJump
            )
            try commandExecutor.executeChecked(mkdirSpec)
            try commandExecutor.executeChecked(cpSpec)
            return LiveActionReceipt(
                ok: true,
                platform: .linux,
                sessionId: currentActive?.sessionId,
                action: "install",
                detail: "Staged '\(cleanAppPath)' inside Linux VM '\(safeInstance):\(guestDir)/'.",
                commands: [mkdirSpec.displayString, cpSpec.displayString]
            )
        case .windows, .web:
            throw LiveRuntimeError.invalidInput(
                "App install via 'live install' targets native app bundles (.app, .apk, .hap, Linux binary); use 'live start' / 'live route' for \(platform.rawValue)."
            )
        }

        try commandExecutor.executeChecked(installSpec)
        return LiveActionReceipt(
            ok: true,
            platform: platform,
            sessionId: currentActive?.sessionId,
            action: "install",
            detail: "Installed '\(cleanAppPath)' onto \(platform.rawValue) target.",
            commands: [installSpec.displayString]
        )
    }

    /// Inspects configured fleet runner profiles (`~/.config/faber/runners.json`) against
    /// live adapter availability in parallel without probing disabled SSH runners.
    public func inspectRunners(probeAvailability: Bool = true, platforms: [LivePlatform] = LivePlatform.allCases) -> LiveRunnersReport {
        let ordered = platforms.isEmpty ? LivePlatform.allCases : platforms
        let results = LockedPlatformResults<RunnerInspectionEntry>()
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "com.lixiaolai.faber.runners.probe", attributes: .concurrent)

        for platform in ordered {
            let profile = runnerRegistry.profile(for: platform)
            let explicitlyConfigured = runnerRegistry.configuredPlatforms.contains(platform)
            let configured = explicitlyConfigured || (profile.transport != .ssh && profile.enabled)
            let effectiveSSHHost: String? = (profile.enabled && profile.transport == .ssh) ? profile.host : nil
            let hostDisplay = effectiveSSHHost ?? "local"

            if probeAvailability && profile.enabled && (profile.transport != .ssh || effectiveSSHHost != nil),
               let adapter = adapters[platform] {
                group.enter()
                queue.async {
                    let cap = adapter.probe(host: effectiveSSHHost)
                    let entry = RunnerInspectionEntry(
                        platform: platform,
                        transport: profile.transport,
                        host: hostDisplay,
                        vmName: profile.vmName,
                        device: profile.device,
                        enabled: profile.enabled,
                        configured: configured,
                        available: cap.available,
                        implemented: cap.implemented,
                        notes: cap.notes ?? profile.notes
                    )
                    results.set(platform, entry)
                    group.leave()
                }
            } else {
                results.set(platform, RunnerInspectionEntry(
                    platform: platform,
                    transport: profile.transport,
                    host: hostDisplay,
                    vmName: profile.vmName,
                    device: profile.device,
                    enabled: profile.enabled,
                    configured: configured,
                    available: false,
                    implemented: adapters[platform] != nil,
                    notes: profile.notes
                ))
            }
        }
        group.wait()

        let entries = results.orderedValues(for: ordered)
        return LiveRunnersReport(
            configPath: runnerRegistry.configURL.path,
            configExists: runnerRegistry.configExists,
            source: runnerRegistry.source,
            runners: entries
        )
    }

    public func initRunnersConfig(force: Bool = false) throws -> LiveRunnersReport {
        let updatedRegistry = try RunnerProfileRegistry.initDefaultConfig(
            at: runnerRegistry.configURL,
            force: force
        )
        return LiveSessionManager(
            executor: self.executor,
            sessionsFileURL: sessionsFileURL,
            customAdapters: adapters,
            runnerRegistry: updatedRegistry,
            liveWallStateURL: liveWallStateStore.fileURL
        ).inspectRunners(probeAvailability: false)
    }

    public func setRunnerProfile(
        platform: LivePlatform,
        transport: RunnerTransport? = nil,
        host: String? = nil,
        vmName: String? = nil,
        device: String? = nil,
        enabled: Bool? = nil,
        notes: String? = nil
    ) throws -> LiveRunnersReport {
        let updatedRegistry = try RunnerProfileRegistry.setProfile(
            platform: platform,
            transport: transport,
            host: host,
            vmName: vmName,
            device: device,
            enabled: enabled,
            notes: notes,
            at: runnerRegistry.configURL
        )
        return LiveSessionManager(
            executor: self.executor,
            sessionsFileURL: sessionsFileURL,
            customAdapters: adapters,
            runnerRegistry: updatedRegistry,
            liveWallStateURL: liveWallStateStore.fileURL
        ).inspectRunners(probeAvailability: false)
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
        targetId: String? = nil,
        source: String = "cli",
        windowsOwner: LocalVMManager? = nil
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
        // Keep the owned process available for rollback until registration commits.
        let startup = MobileGuestStartup()
        do {
            // Detect a damaged registry before asking an adapter to launch a guest.
            // Re-read under the exclusive lock when inserting, since peers may start meanwhile.
            _ = try loadSessions()
            // Only a caller assuming responsibility for VM power-off needs
            // a managed QEMU binding. Other clients may attach to UTM or SSH.
            let owner = platform == .windows && resolvedHost == nil ? windowsOwner : nil
            if let owner {
                let guest = owner.probeWindowsDefaultVM()
                guard guest.provisioned, guest.backend == "qemu-hvf",
                      guest.vmName == (resolvedDevice ?? LocalVMManager.defaultVMName(for: .windows)) else {
                    throw LiveRuntimeError.invalidInput("A matching managed Windows VM is required. Run faber vm setup windows.")
                }
            }
            let started: LiveSession
            if let mobile = adapter as? any MobileStartupAdapter {
                started = try mobile.start(options: effectiveOptions, startup: startup)
            } else {
                started = try adapter.start(options: effectiveOptions)
            }
            guard started.platform == platform, normalizedOptional(started.sessionId) != nil else {
                throw LiveRuntimeError.invalidInput("Adapter returned an invalid session identity.")
            }
            var metadata = started.metadata
            if let effectiveBundleId { metadata["bundleId"] = effectiveBundleId }
            if let owner {
                let guest = try owner.windowsGuest(forwardedHost: started.host)
                guard guest.name == (resolvedDevice ?? LocalVMManager.defaultVMName(for: .windows)) else {
                    throw LiveRuntimeError.ioFailed("The Windows adapter connected to a different guest.")
                }
                metadata["vmName"] = guest.name
                metadata["vmPID"] = String(guest.pid)
            }
            metadata["targetId"] = normalizedOptional(targetId) ?? metadata["targetId"]
                ?? [platform.rawValue, started.posture?.rawValue].compactMap { $0 }.joined(separator: "-")
            let session = LiveSession(
                sessionId: started.sessionId, platform: platform, device: started.device,
                posture: started.posture, host: started.host, status: started.status,
                startedAt: started.startedAt, metadata: metadata
            )
            try mutateSessions { current in
                guard !current.contains(where: { $0.sessionId == session.sessionId }) else {
                    throw LiveRuntimeError.invalidInput("Adapter returned an already active session id.")
                }
                return current + [session]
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
            let error = startup.rollback(error)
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
        adapterOwnsSession: Bool = false,
        source: String = "cli"
    ) throws -> LiveActionReceipt {
        let adapter = try adapter(for: platform)
        let sessions = try loadSessions()
        guard let existing = try selectedSession(in: sessions, platform: platform, sessionId: sessionId, host: host) else {
            throw LiveRuntimeError.sessionNotFound(platform: platform)
        }
        let resolvedSessionId = existing.sessionId
        let resolvedHost = try runnerRegistry.resolvedHost(for: platform, explicitHost: existing.host)
        do {
            guard !adapterOwnsSession || sessionId != nil else {
                throw LiveRuntimeError.invalidInput("An isolated adapter requires an explicit session id.")
            }
            let receipt: LiveActionReceipt
            if !adapterOwnsSession {
                let peers = sessions.filter {
                    $0.platform == platform && $0.host == existing.host && $0.sessionId != existing.sessionId
                }
                receipt = try stopSession(existing, adapter: adapter, host: resolvedHost, peers: peers)
            } else {
                receipt = try adapter.stop(sessionId: resolvedSessionId, host: resolvedHost)
            }
            guard receipt.ok else { return receipt }
            guard receipt.platform == platform, receipt.sessionId == nil || receipt.sessionId == resolvedSessionId else {
                throw LiveRuntimeError.invalidInput("Adapter acknowledged a different session.")
            }
            try forgetStoppedSession(platform: platform, sessionId: resolvedSessionId)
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

    /// Replace the exact driver registration we verified before checkpointing.
    /// Never revive a session removed or rebound while the hypervisor was busy.
    package func recordCheckpoint(_ live: LiveSession, suspended: Bool, pid: pid_t? = nil) throws {
        try mutateSessions { current in
            guard let index = current.firstIndex(of: live) else {
                throw LiveRuntimeError.sessionNotFound(platform: live.platform)
            }
            var metadata = live.metadata
            if let pid { metadata["vmPID"] = String(pid) }
            var next = current
            next[index] = LiveSession(sessionId: live.sessionId, platform: live.platform, device: live.device,
                posture: live.posture, host: live.host, status: suspended ? "suspended" : "running",
                startedAt: live.startedAt, metadata: metadata)
            return next
        }
    }

    /// The daemon also calls this after the VM owner has verified shutdown.
    /// At that point the in-guest adapter is no longer reachable.
    package func forgetStoppedSession(platform: LivePlatform, sessionId: String) throws {
        try mutateSessions { current in
            current.filter { $0.platform != platform || $0.sessionId != sessionId }
        }
    }

    /// Legacy adapters often act on the first booted device or a default VM.
    /// Use the persisted device, and leave a shared guest running for its peers.
    private func stopSession(
        _ session: LiveSession, adapter: any LiveSurfaceAdapter, host: String?, peers: [LiveSession]
    ) throws -> LiveActionReceipt {
        func detach() -> LiveActionReceipt {
            LiveActionReceipt(ok: true, platform: session.platform, sessionId: session.sessionId,
                              action: "detach", detail: "Detached session '\(session.sessionId)' without stopping the guest.")
        }
        let shared = peers.contains { $0.device == session.device || $0.device == nil || session.device == nil }
        let spec: RuntimeCommandSpec
        let stopExecutor: any RuntimeCommandExecutor
        switch adapter {
        case is WebLiveAdapter where !peers.isEmpty:
            return detach()
        case let android as AndroidLiveAdapter where session.device != nil:
            guard !shared, let device = session.device, AndroidLiveAdapter.isEmulatorSerial(device) else { return detach() }
            stopExecutor = android.executor
            spec = try android.buildADBCommand(device: device, args: ["emu", "kill"], host: host)
        case let ios as IOSLiveAdapter:
            guard !shared, let device = session.device, device != "booted" || peers.isEmpty else { return detach() }
            stopExecutor = ios.executor
            spec = try ios.buildShutdownCommand(device: device, host: host)
        case let linux as LinuxLiveAdapter:
            guard !shared, let device = session.device else { return detach() }
            stopExecutor = linux.executor
            spec = try linux.buildStopCommand(instance: device, host: host)
        case let mac as MacOSLiveAdapter:
            guard !shared, session.metadata["mode"] == "vz-vm", let device = session.device else { return detach() }
            stopExecutor = mac.executor
            spec = try mac.buildStopCommand(vmName: device, host: host)
        case let harmony as HarmonyOSLiveAdapter:
            guard !shared, let emulator = session.metadata["emulatorName"] else { return detach() }
            stopExecutor = harmony.executor
            spec = try harmony.buildStopEmulatorCommand(emulatorName: emulator, host: host)
        case let windows as WindowsLiveAdapter:
            stopExecutor = windows.executor
            spec = try windows.buildAgentStopCommand(sessionId: session.sessionId, host: host,
                port: session.metadata["port"].flatMap(Int.init), proxyJump: session.metadata["proxyJump"])
        case is AndroidLiveAdapter where shared:
            return detach()
        default:
            return try adapter.stop(sessionId: session.sessionId, host: host)
        }
        try stopExecutor.executeChecked(spec)
        return LiveActionReceipt(ok: true, platform: session.platform, sessionId: session.sessionId,
                                 action: "stop", detail: "Stopped session '\(session.sessionId)'.", commands: [spec.displayString])
    }

    public func activeSession(for platform: LivePlatform, sessionId: String? = nil) -> LiveSession? {
        try? selectedSession(in: loadSessions(), platform: platform, sessionId: sessionId, host: nil)
    }

    public func loadActiveSessions() -> [LiveSession] {
        (try? loadSessions()) ?? []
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
        sessionId: String? = nil,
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
            sessionId: sessionId,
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
            let rawReceipt = try adapter.navigate(
                route: route,
                deepLink: deepLink,
                fixture: fixture,
                theme: theme,
                session: effectiveSessionForNav
            )
            let receipt = try checkedReceipt(rawReceipt, for: session)
            guard receipt.ok else { return receipt }

            try updateExistingSession(
                sessionId: session.sessionId,
                platform: session.platform,
                synthesizedFallback: session,
                allowInsert: isNewlySynthesized
            ) { current in
                var mergedMeta = current.metadata
                // The prior page's observation cannot verify the next action.
                mergedMeta.removeValue(forKey: "observedRoute")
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
        sessionId: String? = nil,
        source: String = "cli"
    ) throws -> LiveActionReceipt {
        do {
            let adapter = try adapter(for: platform)
            let (session, isNewlySynthesized) = try effectiveSession(
                for: platform,
                sessionId: sessionId,
                host: host,
                device: device,
                port: port,
                proxyJump: proxyJump,
                allowHostWindow: allowHostWindow
            )
            let effectiveAction: LiveInputAction
            var prefixCommands: [String] = []
            switch action {
            case .tap(let x, let y, let target?) where x == nil && y == nil && platform != .web && platform != .windows:
                let cleanTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
                if cleanTarget.isEmpty {
                    effectiveAction = action
                } else {
                    let treeReceipt = try axTree(
                        platform: platform,
                        process: session.metadata["bundleId"],
                        host: host,
                        device: device,
                        port: port,
                        proxyJump: proxyJump,
                        allowHostWindow: allowHostWindow,
                        sessionId: isNewlySynthesized ? nil : session.sessionId
                    )
                    prefixCommands.append(contentsOf: treeReceipt.commands)
                    guard let matched = treeReceipt.tree.findTarget(cleanTarget) else {
                        throw LiveRuntimeError.invalidInput(
                            "Semantic target '\(cleanTarget)' not found in live \(platform.rawValue) AX tree."
                        )
                    }
                    let center = matched.bounds.centerPoint
                    effectiveAction = .tap(x: center.x, y: center.y, target: nil)
                }
            case .type(let text, let target?) where platform != .web && platform != .windows && platform != .harmony:
                let cleanTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
                if cleanTarget.isEmpty {
                    effectiveAction = action
                } else {
                    let treeReceipt = try axTree(
                        platform: platform,
                        process: session.metadata["bundleId"],
                        host: host,
                        device: device,
                        port: port,
                        proxyJump: proxyJump,
                        allowHostWindow: allowHostWindow,
                        sessionId: isNewlySynthesized ? nil : session.sessionId
                    )
                    prefixCommands.append(contentsOf: treeReceipt.commands)
                    guard let matched = treeReceipt.tree.findTarget(cleanTarget) else {
                        throw LiveRuntimeError.invalidInput(
                            "Semantic target '\(cleanTarget)' not found in live \(platform.rawValue) AX tree."
                        )
                    }
                    let center = matched.bounds.centerPoint
                    let focusReceipt = try checkedReceipt(
                        adapter.input(action: .tap(x: center.x, y: center.y, target: nil), session: session),
                        for: session)
                    guard focusReceipt.ok else { return focusReceipt }
                    prefixCommands.append(contentsOf: focusReceipt.commands)
                    effectiveAction = .type(text: text, target: nil)
                }
            default:
                effectiveAction = action
            }

            let receipt = try checkedReceipt(
                adapter.input(action: effectiveAction, session: session), for: session, prefixCommands: prefixCommands)
            guard receipt.ok else { return receipt }

            if case .posture(let newPosture) = action {
                let vp = newPosture.defaultViewport
                try updateExistingSession(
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
        sessionId: String? = nil,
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
            sessionId: sessionId,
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
        sessionId: String? = nil,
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
            sessionId: sessionId,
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
        verifyVisual: Bool = false,
        sessionIds: [LivePlatform: String] = [:],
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
                        let navigation = try navigate(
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
                            sessionId: sessionIds[platform],
                            source: source
                        )
                        guard navigation.ok else { throw LiveRuntimeError.ioFailed(navigation.detail) }
                        if resolvedSettleMs > 0 {
                            Thread.sleep(forTimeInterval: Double(resolvedSettleMs) / 1000.0)
                        }
                        let (baseSession, _) = try effectiveSession(
                            for: platform,
                            sessionId: navigation.sessionId ?? sessionIds[platform],
                            host: host,
                            device: device,
                            port: port,
                            proxyJump: proxyJump,
                            allowHostWindow: allowHostWindow
                        )
                        let session = sessionWithBundleId(baseSession, bundleId: cleanBundleId)
                        let receipt = try adapter.capture(outputPath: outFile.path, session: session)
                        let cellId = "\(route.id)-\(platform.rawValue)-\(theme.rawValue)\(fixture.map { "-\($0.lowercased())" } ?? "")"
                        var visualGrade: GraderReceipt?
                        if verifyVisual {
                            let grade = try grader.gradeCapture(
                                imageURL: URL(fileURLWithPath: receipt.outputPath),
                                platform: platform.rawValue,
                                cellId: cellId
                            )
                            visualGrade = grade
                            if grade.failed {
                                let detail = grade.findings.first?.message ?? "Visual grader verdict: \(grade.verdict)"
                                errors.append("[\(platform.rawValue)/\(route.id)/\(theme.rawValue)] \(detail)")
                                platformFailureDetails.append((platform, detail))
                            }
                        }
                        let normalizedReceipt = LiveCaptureReceipt(
                            ok: receipt.ok && !(visualGrade?.failed ?? false),
                            platform: platform,
                            routeId: route.id,
                            theme: theme,
                            fixture: fixture,
                            outputPath: receipt.outputPath,
                            bytes: receipt.bytes,
                            commands: receipt.commands,
                            note: receipt.note,
                            visualGrade: visualGrade
                        )
                        captures.append(normalizedReceipt)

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
        verifyVisual: Bool = false,
        sessionId: String? = nil,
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
            sessionId: sessionId,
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
            let rawReceipt = try adapter.capture(outputPath: outputPath, session: captureSession)
            guard rawReceipt.ok && rawReceipt.bytes > 0 else {
                throw LiveRuntimeError.ioFailed("Snapshot on '\(platform.rawValue)' produced an empty frame at '\(outputPath)'.")
            }
            var visualGrade: GraderReceipt?
            if verifyVisual {
                let grade = try grader.gradeCapture(
                    imageURL: URL(fileURLWithPath: rawReceipt.outputPath),
                    platform: platform.rawValue,
                    cellId: "snapshot-\(platform.rawValue)"
                )
                visualGrade = grade
                if grade.failed {
                    let detail = grade.findings.first?.message ?? "Visual grader returned \(grade.verdict)"
                    throw LiveRuntimeError.ioFailed("Visual grading failed for '\(platform.rawValue)': \(detail)")
                }
            }
            let receipt = LiveCaptureReceipt(
                ok: rawReceipt.ok,
                platform: rawReceipt.platform,
                routeId: rawReceipt.routeId,
                theme: rawReceipt.theme,
                fixture: rawReceipt.fixture,
                outputPath: rawReceipt.outputPath,
                bytes: rawReceipt.bytes,
                commands: rawReceipt.commands,
                note: rawReceipt.note,
                visualGrade: visualGrade
            )
            if source != "studio" {
                if !isNewlySynthesized || cleanURL != nil {
                    try updateExistingSession(
                        sessionId: baseSession.sessionId,
                        platform: platform,
                        synthesizedFallback: captureSession,
                        allowInsert: isNewlySynthesized && cleanURL != nil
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

    /// Queries the live UI accessibility tree across all 7 Faber platforms.
    public func axTree(
        platform: LivePlatform,
        process: String? = nil,
        title: String? = nil,
        maxDepth: Int? = nil,
        host: String? = nil,
        device: String? = nil,
        port: Int? = nil,
        proxyJump: String? = nil,
        allowHostWindow: Bool = false,
        sessionId: String? = nil
    ) throws -> LiveAXTreeReceipt {
        let (session, _) = try effectiveSession(
            for: platform,
            sessionId: sessionId,
            host: host,
            device: device,
            port: port,
            proxyJump: proxyJump,
            allowHostWindow: allowHostWindow
        )
        let resolvedHost = session.host == "local" ? nil : session.host
        let resolvedPort = port ?? session.metadata["port"].flatMap(Int.init)
        let resolvedJump = proxyJump ?? session.metadata["proxyJump"]
        let resolvedProcess = process ?? session.metadata["bundleId"]
        let resolvedTitle = title ?? session.metadata["routeId"]
        let clampedDepth = maxDepth ?? 8

        switch platform {
        case .windows:
            guard let winAdapter = adapters[.windows] as? WindowsLiveAdapter else {
                throw LiveRuntimeError.adapterNotImplemented(platform: .windows, note: "Registered Windows adapter does not support axTree.")
            }
            return try winAdapter.axTree(
                process: resolvedProcess,
                title: resolvedTitle,
                maxDepth: clampedDepth,
                host: resolvedHost,
                port: resolvedPort,
                proxyJump: resolvedJump
            )
        case .web:
            guard let webAdapter = adapters[.web] as? WebLiveAdapter else {
                throw LiveRuntimeError.adapterNotImplemented(platform: .web, note: "Registered Web adapter does not support axTree.")
            }
            return try webAdapter.axTree(maxDepth: clampedDepth, session: session)
        case .ios:
            guard let iosAdapter = adapters[.ios] as? IOSLiveAdapter else {
                throw LiveRuntimeError.adapterNotImplemented(platform: .ios, note: "Registered iOS adapter does not support axTree.")
            }
            return try iosAdapter.axTree(maxDepth: clampedDepth, allowHostWindow: allowHostWindow, session: session)
        case .android:
            guard let androidAdapter = adapters[.android] as? AndroidLiveAdapter else {
                throw LiveRuntimeError.adapterNotImplemented(platform: .android, note: "Registered Android adapter does not support axTree.")
            }
            return try androidAdapter.axTree(maxDepth: clampedDepth, session: session)
        case .linux:
            guard let linuxAdapter = adapters[.linux] as? LinuxLiveAdapter else {
                throw LiveRuntimeError.adapterNotImplemented(platform: .linux, note: "Registered Linux adapter does not support axTree.")
            }
            return try linuxAdapter.axTree(process: resolvedProcess, title: resolvedTitle, maxDepth: clampedDepth, session: session)
        case .macos:
            guard let macAdapter = adapters[.macos] as? MacOSLiveAdapter else {
                throw LiveRuntimeError.adapterNotImplemented(platform: .macos, note: "Registered macOS adapter does not support axTree.")
            }
            return try macAdapter.axTree(bundleId: resolvedProcess, title: resolvedTitle, maxDepth: clampedDepth, session: session)
        case .harmony:
            guard let harmonyAdapter = adapters[.harmony] as? HarmonyOSLiveAdapter else {
                throw LiveRuntimeError.adapterNotImplemented(platform: .harmony, note: "Registered HarmonyOS adapter does not support axTree.")
            }
            return try harmonyAdapter.axTree(maxDepth: clampedDepth, session: session)
        }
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
        verifyVisual: Bool = false,
        assertionFacts: [String: String] = [:],
        sessionId: String? = nil,
        source: String = "cli"
    ) throws -> LiveFlowReport {
        let cleanBundleId = try normalizedBundleId(bundleId)
        let resolvedSettleMs = try validatedSettleMs(settleMs)

        guard let flow = manifest.flow(id: flowId) else {
            throw LiveRuntimeError.flowNotFound(flowId)
        }
        let adapter = try self.adapter(for: platform)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        var flowSessionId = sessionId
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
                        sessionId: flowSessionId,
                        source: source
                    )
                    commands.append(contentsOf: nav.commands)
                    guard nav.ok else { throw LiveRuntimeError.ioFailed(nav.detail) }
                    flowSessionId = nav.sessionId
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
                    sessionId: flowSessionId,
                    source: source
                )
                commands.append(contentsOf: actReceipt.commands)
                guard actReceipt.ok else { throw LiveRuntimeError.ioFailed(actReceipt.detail) }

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
                    sessionId: flowSessionId,
                    host: host,
                    device: device,
                    port: port,
                    proxyJump: proxyJump,
                    allowHostWindow: allowHostWindow
                )
                let session = sessionWithBundleId(baseSession, bundleId: cleanBundleId)
                let cap = try adapter.capture(outputPath: shotURL.path, session: session)
                commands.append(contentsOf: cap.commands)
                guard cap.ok && cap.bytes > 0 else {
                    throw LiveRuntimeError.ioFailed("Flow step capture on '\(platform.rawValue)' produced an empty frame at '\(shotURL.path)'.")
                }

                let needsVisualGrade = verifyVisual || step.assertions.contains { expr in
                    let trimmed = expr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    return trimmed.hasPrefix("visual.") || trimmed.hasPrefix("entropy")
                }
                var visualGrade: GraderReceipt?
                if needsVisualGrade {
                    visualGrade = try grader.gradeCapture(
                        imageURL: shotURL,
                        platform: platform.rawValue,
                        cellId: shotName
                    )
                }

                let builtinAssertionKeys: Set<String> = [
                    "route", "currentroute", "observedroute", "fromroute", "toroute", "platform",
                    "action", "posture", "layout", "theme", "appearance",
                    "bytes", "capture.bytes", "screenshot.bytes",
                    "screenshot.exists", "capture.exists",
                    "screenshot.nonempty", "capture.nonempty",
                    "visual.verdict", "visual.grade", "visual.entropy", "entropy", "visual.findingcount",
                ]
                let needsAXTree = step.assertions.contains { expr in
                    let lhs = expr
                        .split(whereSeparator: { $0 == "=" || $0 == "!" || $0 == "<" || $0 == ">" })
                        .first?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .components(separatedBy: " contains ")
                        .first?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    guard !lhs.isEmpty else { return false }
                    if assertionFacts[lhs] != nil { return false }
                    return !builtinAssertionKeys.contains(lhs.lowercased())
                }
                let liveAXTree: LiveAXTreeReceipt? = needsAXTree
                    ? (try? axTree(
                        platform: platform,
                        process: cleanBundleId,
                        host: host,
                        device: device,
                        port: port,
                        proxyJump: proxyJump,
                        allowHostWindow: allowHostWindow,
                        sessionId: session.sessionId
                    ))
                    : nil

                let effectiveTheme = theme ?? session.metadata["theme"].flatMap(LiveTheme.parse)
                let context = FlowAssertionContext(
                    platform: platform,
                    fromRoute: step.fromRoute,
                    toRoute: step.toRoute,
                    actionKind: step.action.kind,
                    session: session,
                    theme: effectiveTheme,
                    screenshotPath: cap.outputPath,
                    captureBytes: cap.bytes,
                    visualGrade: visualGrade,
                    windowsAXTree: liveAXTree,
                    facts: assertionFacts
                )

                var assertionResults: [LiveFlowAssertionResult] = []
                var stepFailures: [String] = []
                for expr in step.assertions {
                    let evaluated = Self.evaluateFlowAssertion(expr, context: context)
                    assertionResults.append(evaluated)
                    if !evaluated.passed {
                        stepFailures.append(evaluated.detail)
                    }
                }
                if verifyVisual, let visualGrade, visualGrade.failed {
                    let gradeDetail = visualGrade.findings.first?.message
                        ?? "Visual grader returned \(visualGrade.verdict)."
                    stepFailures.append("Visual grade failed: \(gradeDetail)")
                }

                let stepOK = stepFailures.isEmpty
                if !stepOK {
                    for failure in stepFailures {
                        errors.append("Step \(idx) (\(step.fromRoute) -> \(step.toRoute)): \(failure)")
                    }
                }

                stepReceipts.append(LiveFlowStepReceipt(
                    stepIndex: idx,
                    fromRoute: step.fromRoute,
                    action: step.action.kind.rawValue,
                    toRoute: step.toRoute,
                    assertions: step.assertions,
                    ok: stepOK,
                    detail: stepOK ? actReceipt.detail : stepFailures.joined(separator: "; "),
                    screenshotPath: cap.outputPath,
                    commands: commands,
                    assertionResults: assertionResults,
                    observedRoute: context.observedRoute,
                    visualGrade: visualGrade
                ))
                if !stepOK {
                    break
                }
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
                    commands: commands,
                    assertionResults: nil,
                    visualGrade: nil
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
                        routeId: stepReceipts.last?.observedRoute,
                        theme: theme ?? state.appearance,
                        fixture: state.fixture
                    )
                } else if let lastShot = stepReceipts.compactMap(\.screenshotPath).last {
                    state.recordCapturedFrame(
                        LiveWallCapturedFrame(
                            platform: platform,
                            path: lastShot,
                            routeId: stepReceipts.last?.observedRoute,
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

    /// Older adapters can omit the id. Always pin subsequent flow actions to the
    /// selected session and reject a receipt that explicitly identifies a peer.
    private func checkedReceipt(
        _ receipt: LiveActionReceipt, for session: LiveSession, prefixCommands: [String] = []
    ) throws -> LiveActionReceipt {
        guard receipt.platform == session.platform, receipt.sessionId == nil || receipt.sessionId == session.sessionId else {
            throw LiveRuntimeError.invalidInput("Adapter acknowledged a different session.")
        }
        return LiveActionReceipt(ok: receipt.ok, platform: receipt.platform, sessionId: session.sessionId,
                                 action: receipt.action, detail: receipt.detail,
                                 commands: prefixCommands + receipt.commands, artifactPath: receipt.artifactPath)
    }

    /// An explicit id is never a hint. In particular, a stale id must never target a peer.
    private func selectedSession(
        in sessions: [LiveSession], platform: LivePlatform, sessionId: String?, host: String?, device: String? = nil
    ) throws -> LiveSession? {
        let requestedHost = try normalizedExplicitHost(host)
        let requestedDevice = try normalizedOptional(device).map(RuntimeInputSanitizer.validateDeviceIdentifier)
        let matches = sessions.filter { session in
            session.platform == platform && (sessionId == nil || session.sessionId == sessionId)
                && (requestedHost == nil || session.host == requestedHost)
                && (requestedDevice == nil || session.device == requestedDevice)
        }
        guard matches.count <= 1 else {
            throw LiveRuntimeError.invalidInput("Multiple active \(platform.rawValue) sessions. Specify a session id.")
        }
        if matches.isEmpty, sessionId != nil || sessions.contains(where: { $0.platform == platform }) {
            throw LiveRuntimeError.sessionNotFound(platform: platform)
        }
        return matches.first
    }

    private func effectiveSession(
        for platform: LivePlatform,
        sessionId: String? = nil,
        host: String?,
        device: String?,
        port: Int? = nil,
        proxyJump: String? = nil,
        allowHostWindow: Bool = false
    ) throws -> (session: LiveSession, isNewlySynthesized: Bool) {
        let existing = try selectedSession(
            in: loadSessions(), platform: platform, sessionId: sessionId, host: host, device: device
        )
        let resolvedHost: String = try {
            if let host, !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return try runnerRegistry.resolvedHost(for: platform, explicitHost: host) ?? "local"
            }
            if let existingHost = existing?.host, !existingHost.isEmpty {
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

    package func loadSessions() throws -> [LiveSession] {
        sessionsLock.lock()
        defer { sessionsLock.unlock() }
        return try withFileLock(exclusive: false) { try loadSessionsUnlocked() }
    }

    private func loadSessionsUnlocked() throws -> [LiveSession] {
        do {
            return try JSONDecoder().decode([LiveSession].self, from: Data(contentsOf: sessionsFileURL))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        } catch {
            throw LiveRuntimeError.ioFailed("Could not read the live session registry. Existing sessions were left intact.")
        }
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
        let fd = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else {
            throw LiveRuntimeError.ioFailed("Could not open the live session registry lock.")
        }
        defer { _ = close(fd) }
        let lockOp = exclusive ? LOCK_EX : LOCK_SH
        while flock(fd, lockOp) != 0 {
            if errno != EINTR { throw LiveRuntimeError.ioFailed("Could not lock the live session registry.") }
        }
        defer { _ = flock(fd, LOCK_UN) }
        return try body()
    }

    private func mutateSessions(_ transform: ([LiveSession]) throws -> [LiveSession]) throws {
        sessionsLock.lock()
        defer { sessionsLock.unlock() }
        try withFileLock(exclusive: true) {
            let updated = try transform(loadSessionsUnlocked())
            try saveSessionsUnlocked(updated)
        }
    }

    /// Merges field-level updates into a persisted session strictly by `sessionId` so concurrent
    /// `start()` calls, `posture` / `navigate` updates, and `stop()` calls never clobber
    /// or resurrect each other. Insertion is permitted only for newly synthesized sessions.
    private func updateExistingSession(
        sessionId: String,
        platform: LivePlatform,
        synthesizedFallback: LiveSession,
        allowInsert: Bool = false,
        merge: (LiveSession) -> LiveSession
    ) throws {
        try mutateSessions { current in
            if let idx = current.firstIndex(where: { $0.sessionId == sessionId && $0.platform == platform }) {
                var next = current
                next[idx] = merge(current[idx])
                return next
            }
            if allowInsert, !current.contains(where: { $0.sessionId == sessionId }) {
                return current + [merge(synthesizedFallback)]
            }
            return current
        }
    }

    // MARK: - Declarative Assertion Evaluation

    public struct FlowAssertionContext: Sendable {
        public let platform: LivePlatform
        public let fromRoute: String
        public let toRoute: String
        public let actionKind: RouteFlowActionKind
        public let session: LiveSession
        public let theme: LiveTheme?
        public let screenshotPath: String
        public let captureBytes: Int
        public let visualGrade: GraderReceipt?
        public let windowsAXTree: WindowsAXTreeReceipt?
        public let facts: [String: String]

        var observedRoute: String? {
            let value = facts["observedRoute"] ?? session.metadata["observedRoute"]
            guard let route = value?.trimmingCharacters(in: .whitespacesAndNewlines), !route.isEmpty else { return nil }
            return route
        }

        public init(
            platform: LivePlatform,
            fromRoute: String,
            toRoute: String,
            actionKind: RouteFlowActionKind,
            session: LiveSession,
            theme: LiveTheme?,
            screenshotPath: String,
            captureBytes: Int,
            visualGrade: GraderReceipt? = nil,
            windowsAXTree: WindowsAXTreeReceipt? = nil,
            facts: [String: String] = [:]
        ) {
            self.platform = platform
            self.fromRoute = fromRoute
            self.toRoute = toRoute
            self.actionKind = actionKind
            self.session = session
            self.theme = theme
            self.screenshotPath = screenshotPath
            self.captureBytes = captureBytes
            self.visualGrade = visualGrade
            self.windowsAXTree = windowsAXTree
            self.facts = facts
        }
    }

    public static func evaluateFlowAssertion(
        _ rawExpression: String,
        context: FlowAssertionContext
    ) -> LiveFlowAssertionResult {
        let expr = rawExpression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expr.isEmpty else {
            return LiveFlowAssertionResult(expression: rawExpression, passed: false, detail: "Empty assertion expression.")
        }

        let operators = ["==", "!=", ">=", "<=", ">", "<", " contains "]
        var matchedOp: String?
        var splitRange: Range<String.Index>?
        for op in operators {
            if let range = expr.range(of: op) {
                matchedOp = op.trimmingCharacters(in: .whitespaces)
                splitRange = range
                break
            }
        }

        guard let op = matchedOp, let range = splitRange else {
            return LiveFlowAssertionResult(
                expression: expr,
                passed: false,
                detail: "Unsupported assertion syntax '\(expr)'."
            )
        }

        let lhs = expr[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        let rawRHS = expr[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let rhs = stripOuterQuotes(rawRHS)

        guard let actualRaw = resolveAssertionValue(for: lhs, context: context) else {
            return LiveFlowAssertionResult(
                expression: expr,
                passed: false,
                detail: "Assertion '\(expr)' unverified: unable to verify '\(lhs)' from live runtime or AX state on \(context.platform.rawValue).",
                effect: "unverified"
            )
        }

        let actual = stripOuterQuotes(actualRaw)
        let passed: Bool
        switch op {
        case "==":
            passed = (actual.caseInsensitiveCompare(rhs) == .orderedSame)
        case "!=":
            passed = (actual.caseInsensitiveCompare(rhs) != .orderedSame)
        case "contains":
            passed = actual.localizedCaseInsensitiveContains(rhs)
        case ">=", "<=", ">", "<":
            guard let lhsNum = Double(actual), let rhsNum = Double(rhs) else {
                return LiveFlowAssertionResult(
                    expression: expr,
                    passed: false,
                    detail: "Assertion '\(expr)' failed: expected numeric comparison, got '\(actual)' vs '\(rhs)'."
                )
            }
            switch op {
            case ">=": passed = lhsNum >= rhsNum
            case "<=": passed = lhsNum <= rhsNum
            case ">": passed = lhsNum > rhsNum
            case "<": passed = lhsNum < rhsNum
            default: passed = false
            }
        default:
            passed = false
        }

        let detail = passed
            ? "Assertion '\(expr)' passed (actual='\(actual)')."
            : "Assertion '\(expr)' failed: expected \(op) '\(rhs)', got '\(actual)'."
        return LiveFlowAssertionResult(expression: expr, passed: passed, detail: detail)
    }

    private static func stripOuterQuotes(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2,
           ((trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
            || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'"))) {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    private static func resolveAssertionValue(for key: String, context: FlowAssertionContext) -> String? {
        let lowerKey = key.lowercased()
        if lowerKey == "route" || lowerKey == "currentroute" || lowerKey == "observedroute" {
            return context.observedRoute
        }
        if let explicit = context.facts[key] { return explicit }
        switch lowerKey {
        case "fromroute":
            return context.fromRoute
        case "toroute":
            return context.toRoute
        case "platform":
            return context.platform.rawValue
        case "action":
            return context.actionKind.rawValue
        case "posture":
            return context.session.posture?.rawValue
        case "layout":
            guard let posture = context.session.posture else { return nil }
            switch posture {
            case .unfolded, .tablet, .desktop, .halfOpen:
                return "two-pane"
            case .phone, .folded:
                return "single-pane"
            }
        case "theme", "appearance":
            return context.theme?.rawValue
        case "bytes", "capture.bytes", "screenshot.bytes":
            return String(context.captureBytes)
        case "screenshot.exists", "capture.exists":
            return FileManager.default.fileExists(atPath: context.screenshotPath) ? "true" : "false"
        case "screenshot.nonempty", "capture.nonempty":
            return context.captureBytes > 8 ? "true" : "false"
        case "visual.verdict", "visual.grade":
            return context.visualGrade?.verdict.lowercased()
        case "visual.entropy", "entropy":
            return context.visualGrade?.minFrameEntropy.map { String($0) }
        case "visual.findingcount":
            return context.visualGrade?.summary.map { String($0.findingCount) }
        default:
            if let axTree = context.windowsAXTree {
                return resolveAXAssertionValue(key: key, tree: axTree.tree)
            }
            return nil
        }
    }

    private static func resolveAXAssertionValue(key: String, tree: WindowsAXNode) -> String? {
        let components = key.split(separator: ".").map(String.init)
        guard !components.isEmpty else { return nil }

        let targetId: String
        let property: String
        if components.count >= 2 {
            property = components.last!.lowercased()
            targetId = components.dropLast().joined(separator: ".")
        } else {
            targetId = components[0]
            property = "visible"
        }

        guard let node = findAXNode(matching: targetId, in: tree) else {
            return (property == "visible") ? "false" : nil
        }

        switch property {
        case "visible":
            return (node.bounds.width > 0 && node.bounds.height > 0) ? "true" : "false"
        case "enabled":
            return node.isEnabled ? "true" : "false"
        case "name", "text", "title":
            return node.name
        case "controltype", "role":
            return node.controlType
        default:
            return nil
        }
    }

    private static func findAXNode(matching target: String, in node: WindowsAXNode) -> WindowsAXNode? {
        let lowerTarget = target.lowercased()
        if node.automationId.lowercased() == lowerTarget || node.name.lowercased() == lowerTarget {
            return node
        }
        for child in node.children {
            if let found = findAXNode(matching: target, in: child) {
                return found
            }
        }
        return nil
    }
}
