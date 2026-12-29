import FaberProtocol
import FaberRust
import Darwin
import FaberConformance
import Foundation

/// Coordinates all 7 `LiveSurfaceAdapter` implementations, delegates session persistence to
/// `LiveSessionStore`, runner/adapter orchestration to `LiveRunnerRegistry`, capture matrices to
/// `CaptureMatrixRunner`, and multi-step flows to `LiveFlowRunner`.
public final class LiveSessionManager: Sendable {
    public typealias FlowAssertionContext = FaberRuntime.FlowAssertionContext

    public let executor: any RuntimeCommandExecutor
    public let adapters: [LivePlatform: any LiveSurfaceAdapter]
    public let sessionsFileURL: URL
    public let runnerRegistry: RunnerProfileRegistry
    public let liveWallStateStore: LiveWallStateStore
    public let grader: GraderBridge
    public let sessionStore: LiveSessionStore
    public let liveRunnerRegistry: LiveRunnerRegistry
    public let captureMatrixRunner: CaptureMatrixRunner
    public let flowRunner: LiveFlowRunner

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        sessionsFileURL: URL? = nil,
        customAdapters: [LivePlatform: any LiveSurfaceAdapter]? = nil,
        runnerRegistry: RunnerProfileRegistry? = nil,
        runnersConfigURL: URL? = nil,
        machinesConfigURL: URL? = nil,
        liveWallStateURL: URL? = nil,
        conformanceDirectory: URL? = nil
    ) {
        self.executor = executor
        let resolvedRunnerRegistry: RunnerProfileRegistry
        if let runnerRegistry {
            resolvedRunnerRegistry = runnerRegistry
        } else if let runnersConfigURL {
            resolvedRunnerRegistry = RunnerProfileRegistry.loadOrDefault(from: runnersConfigURL)
        } else {
            resolvedRunnerRegistry = RunnerProfileRegistry.loadOrDefault()
        }
        self.runnerRegistry = resolvedRunnerRegistry

        let resolvedGrader = GraderBridge(conformanceDirectory: conformanceDirectory)
        self.grader = resolvedGrader

        let resolvedAdapters: [LivePlatform: any LiveSurfaceAdapter] = customAdapters ?? [
            .web: WebLiveAdapter(executor: executor),
            .ios: IOSLiveAdapter(executor: executor),
            .android: AndroidLiveAdapter(executor: executor),
            .linux: LinuxLiveAdapter(executor: executor, machinesConfigURL: machinesConfigURL ?? MachinesRegistry.defaultConfigURL),
            .macos: MacOSLiveAdapter(executor: executor),
            .harmony: HarmonyOSLiveAdapter(executor: executor),
            .windows: WindowsLiveAdapter(executor: executor),
        ]
        self.adapters = resolvedAdapters

        let envWallURL = FaberPaths.envLiveWallStateFileURL
        let resolvedSessionsURL: URL
        let resolvedWallStore: LiveWallStateStore
        if let sessionsFileURL {
            resolvedSessionsURL = sessionsFileURL
            let wallURL = liveWallStateURL ?? envWallURL ?? sessionsFileURL
                .deletingLastPathComponent()
                .appendingPathComponent("live-wall-state.json", isDirectory: false)
            resolvedWallStore = LiveWallStateStore(fileURL: wallURL)
        } else if let envSessionsURL = FaberPaths.envLiveSessionsFileURL {
            resolvedSessionsURL = envSessionsURL
            let wallURL = liveWallStateURL ?? envWallURL ?? envSessionsURL
                .deletingLastPathComponent()
                .appendingPathComponent("live-wall-state.json", isDirectory: false)
            resolvedWallStore = LiveWallStateStore(fileURL: wallURL)
        } else {
            resolvedSessionsURL = FaberPaths.liveSessionsFileURL
            resolvedWallStore = LiveWallStateStore(fileURL: liveWallStateURL ?? envWallURL)
        }
        self.sessionsFileURL = resolvedSessionsURL
        self.liveWallStateStore = resolvedWallStore

        let store = LiveSessionStore(sessionsFileURL: resolvedSessionsURL, runnerRegistry: resolvedRunnerRegistry)
        self.sessionStore = store
        let registry = LiveRunnerRegistry(
            executor: executor, adapters: resolvedAdapters, runnerRegistry: resolvedRunnerRegistry,
            sessionStore: store, liveWallStateStore: resolvedWallStore
        )
        self.liveRunnerRegistry = registry
        self.captureMatrixRunner = CaptureMatrixRunner(
            registry: registry, sessionStore: store, liveWallStateStore: resolvedWallStore, grader: resolvedGrader
        )
        self.flowRunner = LiveFlowRunner(
            registry: registry, sessionStore: store, liveWallStateStore: resolvedWallStore, grader: resolvedGrader
        )
    }

    public func adapter(for platform: LivePlatform) throws -> any LiveSurfaceAdapter {
        try liveRunnerRegistry.adapter(for: platform)
    }

    // MARK: - Probe & Wall State Passthroughs

    public func status(
        host: String? = nil, platforms: [LivePlatform] = LivePlatform.allCases,
        probeAvailability: Bool = true, fast: Bool = false
    ) throws -> LiveStatusReport {
        try liveRunnerRegistry.status(host: host, platforms: platforms, probeAvailability: probeAvailability, fast: fast)
    }

    public func wallStateReport() -> LiveWallStateReport { liveWallStateStore.stateReport() }

    public func wallErrorsReport(
        platform: LivePlatform? = nil, limit: Int = LiveWallState.maxErrorHistoryCount, clear: Bool = false
    ) throws -> LiveWallErrorsReport {
        try liveWallStateStore.errorsReport(platform: platform, limit: limit, clear: clear)
    }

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
        let state = try liveWallStateStore.readIfPresent() ?? LiveWallState()
        let issue = LivePinnedIssue(
            routeId: LiveSessionStore.normalizedOptional(routeId) ?? state.selectedRouteId ?? "home",
            platform: platform,
            fixture: LiveSessionStore.normalizedOptional(fixture) ?? state.fixture ?? "Populated",
            theme: theme ?? state.appearance ?? .light,
            posture: posture ?? state.posture ?? .phone,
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
        case .json: return LivePinnedIssueExporter.exportJSON(app: app, issues: issues)
        case .markdown: return LivePinnedIssueExporter.exportMarkdown(app: app, issues: issues)
        }
    }

    // MARK: - Runners & App Install

    public func installApp(
        platform: LivePlatform,
        appPath: String,
        device: String? = nil,
        host: String? = nil,
        port: Int? = nil,
        proxyJump: String? = nil,
        sessionId: String? = nil
    ) throws -> LiveActionReceipt {
        try liveRunnerRegistry.installApp(
            platform: platform, appPath: appPath, device: device,
            host: host, port: port, proxyJump: proxyJump, sessionId: sessionId
        )
    }

    public func inspectRunners(
        probeAvailability: Bool = true,
        platforms: [LivePlatform] = LivePlatform.allCases
    ) -> LiveRunnersReport {
        liveRunnerRegistry.inspectRunners(probeAvailability: probeAvailability, platforms: platforms)
    }

    public func initRunnersConfig(force: Bool = false) throws -> LiveRunnersReport {
        let updatedRegistry = try RunnerProfileRegistry.initDefaultConfig(at: runnerRegistry.configURL, force: force)
        return LiveSessionManager(
            executor: executor, sessionsFileURL: sessionsFileURL, customAdapters: adapters,
            runnerRegistry: updatedRegistry, liveWallStateURL: liveWallStateStore.fileURL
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
            platform: platform, transport: transport, host: host, vmName: vmName,
            device: device, enabled: enabled, notes: notes, at: runnerRegistry.configURL
        )
        return LiveSessionManager(
            executor: executor, sessionsFileURL: sessionsFileURL, customAdapters: adapters,
            runnerRegistry: updatedRegistry, liveWallStateURL: liveWallStateStore.fileURL
        ).inspectRunners(probeAvailability: false)
    }

    // MARK: - Workspace & Session Lifecycle

    @discardableResult
    public func openWorkspace(
        repoURL: URL, webBaseURL: String? = nil, bundleId: String? = nil, routeId: String? = nil,
        theme: LiveTheme? = nil, fixture: String? = nil, posture: DevicePosture? = nil,
        host: String? = nil, platforms: [LivePlatform]? = nil, allowHostWindow: Bool = false,
        source: String = "cli"
    ) throws -> LiveOpenWorkspaceReceipt {
        try sessionStore.openWorkspace(
            repoURL: repoURL, webBaseURL: webBaseURL, bundleId: bundleId, routeId: routeId,
            theme: theme, fixture: fixture, posture: posture, host: host, platforms: platforms,
            allowHostWindow: allowHostWindow, source: source, liveWallStateStore: liveWallStateStore
        )
    }

    public func start(
        platform: LivePlatform,
        options: LiveStartOptions = LiveStartOptions(),
        targetId: String? = nil,
        source: String = "cli",
        windowsOwner: LocalVMManager? = nil,
        prepareRegistration: ((LiveSession) throws -> [String: String])? = nil
    ) throws -> LiveSession {
        do {
            return try startReserved(platform: platform, options: options, targetId: targetId, source: source,
                                     windowsOwner: windowsOwner, prepareRegistration: prepareRegistration)
        } catch let rollback as VerifiedGuestRollback {
            throw rollback.failure
        }
    }

    /// Only the scheduler consumes the teardown receipt. Other clients keep
    /// the original adapter error and its structured diagnostics.
    package func startReserved(
        platform: LivePlatform,
        options: LiveStartOptions = LiveStartOptions(),
        targetId: String? = nil,
        source: String = "cli",
        windowsOwner: LocalVMManager? = nil,
        allowHostFallback: Bool = true,
        allowDeviceFallback: Bool = true,
        prepareRegistration: ((LiveSession) throws -> [String: String])? = nil
    ) throws -> LiveSession {
        let adapter = try adapter(for: platform)
        // Refuse direct session writes BEFORE reserving or launching any guest/adapter while faberd owns writer.lock.
        try sessionStore.ensureDirectWriteAllowed()
        let normalizedExplicitHost = LiveSessionStore.normalizedOptional(options.host)
        let resolvedHost = allowHostFallback
            ? try runnerRegistry.resolvedHost(for: platform, explicitHost: normalizedExplicitHost)
            : normalizedExplicitHost
        let normalizedExplicitDevice = LiveSessionStore.normalizedOptional(options.device)
        let resolvedDevice = allowDeviceFallback
            ? try runnerRegistry.resolvedDevice(for: platform, explicitDevice: normalizedExplicitDevice)
            : normalizedExplicitDevice
        // Wall JSON is a recoverable projection; an unreadable projection must never block launching a session.
        let existingWall = try? liveWallStateStore.readIfPresent()
        let effectiveBaseURL = RouteManifest.normalizedWebBaseURL(options.baseURL)
            ?? (platform == .web ? RouteManifest.normalizedWebBaseURL(existingWall?.webBaseURL) : nil)
        let effectiveBundleId = LiveSessionStore.normalizedOptional(options.bundleId)
        let effectiveOptions = LiveStartOptions(
            device: resolvedDevice, posture: options.posture, host: resolvedHost, port: options.port,
            proxyJump: LiveSessionStore.normalizedOptional(options.proxyJump), baseURL: effectiveBaseURL,
            viewportWidth: options.viewportWidth, viewportHeight: options.viewportHeight,
            bundleId: effectiveBundleId, allowHostWindow: options.allowHostWindow,
            launchArgs: options.launchArgs,
            settleIgnoreRegions: options.settleIgnoreRegions,
            settleAllowLocalizedTick: options.settleAllowLocalizedTick
        )
        let startup = MobileGuestStartup()
        let session: LiveSession
        do {
            _ = try sessionStore.loadSessions()
            let owner = AdapterWorkflow.manageWindows(windows: platform == .windows,
                remote: resolvedHost != nil, owner: windowsOwner != nil) ? windowsOwner : nil
            if let owner {
                let guest = owner.probeWindowsVM(name: resolvedDevice)
                guard guest.provisioned, guest.backend == PlatformVMBackend.qemuHVF.rawValue,
                      guest.vmName == (resolvedDevice ?? LocalVMManager.defaultVMName(for: .windows)) else {
                    throw LiveRuntimeError.invalidInput("A matching managed Windows VM is required. \(FaberRemediation.instruction(for: .windows))")
                }
            }
            let started: LiveSession
            if let owner, adapter is WindowsLiveAdapter {
                started = try owner.startWindowsConsole(options: effectiveOptions, startup: startup)
            } else if let mobile = adapter as? any MobileStartupAdapter {
                started = try mobile.start(options: effectiveOptions, startup: startup)
            } else {
                started = try adapter.start(options: effectiveOptions)
            }
            guard AdapterWorkflow.registration(platform: started.platform == platform,
                identity: LiveSessionStore.normalizedOptional(started.sessionId) != nil, duplicate: false) == .persist else {
                throw LiveRuntimeError.invalidInput("Adapter returned an invalid session identity.")
            }
            var metadata = started.metadata
            if !effectiveOptions.allowHostWindow {
                metadata.removeValue(forKey: "allowHostWindow")
            }
            if let effectiveBundleId { metadata["bundleId"] = effectiveBundleId }
            if let ignoreRegions = effectiveOptions.settleIgnoreRegions, !ignoreRegions.isEmpty,
               let encoded = try? JSONEncoder().encode(ignoreRegions),
               let json = String(data: encoded, encoding: .utf8) {
                metadata["settleIgnoreRegions"] = json
            }
            if effectiveOptions.settleAllowLocalizedTick {
                metadata["settleAllowLocalizedTick"] = "1"
            }
            if let owner {
                let guest = try owner.windowsGuest(forwardedHost: started.host)
                guard guest.name == (resolvedDevice ?? LocalVMManager.defaultVMName(for: .windows)),
                      metadata["vmPID"].map({ $0 == String(guest.pid) }) ?? true else {
                    throw LiveRuntimeError.ioFailed("The Windows adapter connected to a different guest.")
                }
                metadata["vmName"] = guest.name
                metadata["vmPID"] = String(guest.pid)
            }
            metadata["targetId"] = LiveSessionStore.normalizedOptional(targetId) ?? metadata["targetId"]
                ?? [platform.rawValue, started.posture?.rawValue].compactMap { $0 }.joined(separator: "-")
            if let prepareRegistration {
                let pending = LiveSession(
                    sessionId: started.sessionId, platform: platform, device: started.device,
                    posture: started.posture, host: started.host, status: started.status,
                    startedAt: started.startedAt, metadata: metadata
                )
                metadata.merge(try prepareRegistration(pending)) { _, new in new }
            }
            session = LiveSession(
                sessionId: started.sessionId, platform: platform, device: started.device,
                posture: started.posture, host: started.host, status: started.status,
                startedAt: started.startedAt, metadata: metadata
            )
            try sessionStore.mutateSessions { current in
                guard AdapterWorkflow.registration(platform: session.platform == platform,
                    identity: !session.sessionId.isEmpty, duplicate: current.contains { $0.sessionId == session.sessionId }) == .persist else {
                    throw LiveRuntimeError.invalidInput("Adapter returned an already active session id.")
                }
                return current + [session]
            }
        } catch {
            let error = startup.rollback(error, reportStop: true)
            // Never suppress rollback failures (VerifiedGuestRollback) or non-lock errors.
            if source != "studio" && !LiveSessionStore.isWriterLockRefusal(error) {
                _ = try? liveWallStateStore.update { state in
                    state.recordError(platform: platform, source: source, action: "start", message: error.localizedDescription)
                }
            }
            throw error
        }
        // Registration committed. A wall projection write failure must never roll back
        // or misclassify a registered live session as failed.
        if source != "studio" {
            do {
                _ = try liveWallStateStore.update { state in
                    state.ensurePlatformVisible(platform)
                    if platform == .web, let effectiveBaseURL { state.webBaseURL = effectiveBaseURL }
                    if platform == .macos, let effectiveBundleId { state.targetBundleId = effectiveBundleId }
                    if let posture = options.posture { state.posture = posture }
                    state.clearPlatformError(
                        platform, actionMessage: "Started \(platform.rawValue) session '\(session.sessionId)' on \(session.host)"
                    )
                }
            } catch {
                let warning = error.localizedDescription
                var warningMeta = session.metadata
                warningMeta["wallProjectionWarning"] = warning
                try? sessionStore.updateExistingSession(
                    sessionId: session.sessionId, platform: platform,
                    synthesizedFallback: session, allowInsert: false
                ) { current in
                    var nextMeta = current.metadata
                    nextMeta["wallProjectionWarning"] = warning
                    return LiveSession(
                        sessionId: current.sessionId, platform: current.platform, device: current.device,
                        posture: current.posture, host: current.host, status: current.status,
                        startedAt: current.startedAt, metadata: nextMeta
                    )
                }
                return LiveSession(
                    sessionId: session.sessionId, platform: session.platform, device: session.device,
                    posture: session.posture, host: session.host, status: session.status,
                    startedAt: session.startedAt, metadata: warningMeta
                )
            }
        }
        return session
    }

    public func stop(
        platform: LivePlatform,
        sessionId: String? = nil,
        host: String? = nil,
        adapterOwnsSession: Bool = false,
        source: String = "cli"
    ) throws -> LiveActionReceipt {
        let adapter = try adapter(for: platform)
        // Refuse direct session removal BEFORE stopping any guest/adapter while faberd owns writer.lock.
        try sessionStore.ensureDirectWriteAllowed()
        let sessions = try sessionStore.loadSessions()
        guard let existing = try sessionStore.selectedSession(
            in: sessions, platform: platform, sessionId: sessionId, host: host
        ) else {
            throw LiveRuntimeError.sessionNotFound(platform: platform)
        }
        let resolvedSessionId = existing.sessionId
        let resolvedHost = try runnerRegistry.resolvedHost(for: platform, explicitHost: existing.host)
        do {
            let receipt: LiveActionReceipt
            switch AdapterWorkflow.stopLane(owned: adapterOwnsSession, explicit: sessionId != nil) {
            case .reject:
                throw LiveRuntimeError.invalidInput("An isolated adapter requires an explicit session id.")
            case .registry:
                let peers = sessions.filter {
                    $0.platform == platform && $0.host == existing.host && $0.sessionId != existing.sessionId
                }
                receipt = try liveRunnerRegistry.stopSession(existing, adapter: adapter, host: resolvedHost, peers: peers)
            case .adapter:
                var toolHost = resolvedHost
                if platform == .windows, existing.metadata["sshUser"] != nil {
                    let port = existing.metadata["port"].flatMap(Int.init)
                    if let host = try existing.windowsToolHost(resolvedHost, port: port, proxyJump: nil) {
                        toolHost = try SSHConnectionSpec.parse(host, explicitPort: port).canonicalHostString
                    }
                }
                receipt = try adapter.stop(sessionId: resolvedSessionId, host: toolHost)
            }
            let owner = faber_session_owner_v1(receipt.platform == platform, receipt.sessionId != nil,
                                               receipt.sessionId == resolvedSessionId)
            let result = AdapterWorkflow.stopResult(owner: owner, ok: receipt.ok, studio: source == "studio")
            switch result {
            case .foreign:
                throw LiveRuntimeError.invalidInput("Adapter acknowledged a different session.")
            case .preserve: return receipt
            case .diagnose:
                _ = try liveWallStateStore.update {
                    $0.recordError(platform: platform, source: source, action: "stop",
                                   message: receipt.detail.isEmpty ? "Stop was not acknowledged." : receipt.detail)
                }
                return receipt
            case .remove, .publish:
                try sessionStore.forgetStoppedSession(existing)
            }
            if result == .publish {
                _ = try liveWallStateStore.update { state in
                    state.clearPlatformError(platform, actionMessage: receipt.detail)
                }
            }
            return receipt
        } catch {
            if source != "studio" && !LiveSessionStore.isWriterLockRefusal(error) {
                _ = try? liveWallStateStore.update { state in
                    state.recordError(platform: platform, source: source, action: "stop", message: error.localizedDescription)
                }
            }
            throw error
        }
    }

    package func recordCheckpoint(_ live: LiveSession, suspended: Bool, pid: pid_t? = nil) throws {
        try sessionStore.recordCheckpoint(live, suspended: suspended, pid: pid)
    }

    package func forgetStoppedSession(platform: LivePlatform, sessionId: String) throws {
        try sessionStore.forgetStoppedSession(platform: platform, sessionId: sessionId)
    }

    package func loadSessions() throws -> [LiveSession] { try sessionStore.loadSessions() }

    public func activeSession(for platform: LivePlatform, sessionId: String? = nil) -> LiveSession? {
        try? sessionStore.selectedSession(in: sessionStore.loadSessions(), platform: platform, sessionId: sessionId, host: nil)
    }

    public func readActiveSessions() throws -> [LiveSession] { try sessionStore.readActiveSessions() }

    public func loadActiveSessions() -> [LiveSession] { sessionStore.loadActiveSessions() }

    public func sessionsModificationToken() -> String? { sessionStore.sessionsModificationToken() }

    // MARK: - Route Navigation & Input

    public func navigate(
        manifest: RouteManifest, routeId: String, platform: LivePlatform, theme: LiveTheme? = nil,
        fixture: String? = nil, host: String? = nil, device: String? = nil, port: Int? = nil,
        proxyJump: String? = nil, baseURL explicitBaseURL: String? = nil, repoPath: String? = nil,
        allowHostWindow: Bool = false, sessionId: String? = nil, source: String = "cli"
    ) throws -> LiveActionReceipt {
        try liveRunnerRegistry.navigate(
            manifest: manifest, routeId: routeId, platform: platform, theme: theme, fixture: fixture,
            host: host, device: device, port: port, proxyJump: proxyJump, baseURL: explicitBaseURL,
            repoPath: repoPath, allowHostWindow: allowHostWindow, sessionId: sessionId, source: source
        )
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
        let capMeta = PlatformCapabilityMetadata.descriptor(for: platform)
        do {
            let adapter = try adapter(for: platform)
            if case .posture = action {
                try sessionStore.ensureDirectWriteAllowed()
            }
            let (session, isNewlySynthesized) = try sessionStore.effectiveSession(
                for: platform, sessionId: sessionId, host: host, device: device,
                port: port, proxyJump: proxyJump, allowHostWindow: allowHostWindow
            )
            let dispatchInput: (LiveInputAction) throws -> LiveActionReceipt = { act in
                if let macAdapter = adapter as? MacOSLiveAdapter {
                    return try macAdapter.input(action: act, allowHostWindow: allowHostWindow, session: session)
                }
                return try adapter.input(action: act, session: session)
            }
            let effectiveAction: LiveInputAction
            var prefixCommands: [String] = []
            let target: String?
            let text: String?
            let coordinates: Bool
            switch action {
            case .tap(let x, let y, let value):
                (target, text, coordinates) = (value, nil, x != nil || y != nil)
            case .type(let typed, let value):
                (target, text, coordinates) = (value, typed, false)
            default:
                (target, text, coordinates) = (nil, nil, false)
            }
            let cleanTarget = target?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let path = AdapterWorkflow.inputPath(
                targeted: !cleanTarget.isEmpty, typing: text != nil,
                direct: text == nil ? capMeta.supportsDirectSemanticTap : capMeta.supportsDirectSemanticType,
                coordinates: coordinates
            )
            switch path {
            case .direct:
                effectiveAction = action
            case .tap, .focus:
                let treeReceipt = try axTree(
                    platform: platform, process: session.metadata["bundleId"], host: host, device: device,
                    port: port, proxyJump: proxyJump, allowHostWindow: allowHostWindow,
                    sessionId: isNewlySynthesized ? nil : session.sessionId
                )
                prefixCommands.append(contentsOf: treeReceipt.commands)
                guard treeReceipt.ok, treeReceipt.platform == platform,
                      let matched = treeReceipt.tree.findTarget(cleanTarget) else {
                    throw LiveRuntimeError.invalidInput("Semantic target '\(cleanTarget)' not found in live \(platform.rawValue) AX tree.")
                }
                let center = matched.bounds.centerPoint
                let tap = LiveInputAction.tap(x: center.x, y: center.y, target: nil)
                if path == .focus, let text {
                    let focusReceipt = try sessionStore.checkedReceipt(dispatchInput(tap), for: session)
                    let focus = try liveWallStateStore.acknowledge(focusReceipt, source: source)
                    guard focus == .accept || focus == .publish else { return focusReceipt }
                    prefixCommands.append(contentsOf: focusReceipt.commands)
                    effectiveAction = .type(text: text, target: nil)
                } else {
                    effectiveAction = tap
                }
            }

            let receipt = try sessionStore.checkedReceipt(
                dispatchInput(effectiveAction), for: session, prefixCommands: prefixCommands
            )
            let effect = try liveWallStateStore.acknowledge(receipt, source: source)
            guard effect == .accept || effect == .publish else { return receipt }

            if case .posture(let newPosture) = action {
                let vp = newPosture.defaultViewport
                try sessionStore.updateExistingSession(
                    sessionId: session.sessionId, platform: session.platform,
                    synthesizedFallback: session, allowInsert: isNewlySynthesized
                ) { current in
                    var mergedMeta = current.metadata
                    mergedMeta["posture"] = newPosture.rawValue
                    mergedMeta["viewportWidth"] = "\(vp.width)"
                    mergedMeta["viewportHeight"] = "\(vp.height)"
                    return LiveSession(
                        sessionId: current.sessionId, platform: current.platform, device: current.device,
                        posture: newPosture, host: current.host, status: current.status,
                        startedAt: current.startedAt, metadata: mergedMeta
                    )
                }
            }

            if effect == .publish {
                _ = try liveWallStateStore.update { state in
                    if case .posture(let newPosture) = action { state.posture = newPosture }
                    state.clearPlatformError(platform, actionMessage: receipt.detail)
                }
            }
            return receipt
        } catch {
            if source != "studio" && !LiveSessionStore.isWriterLockRefusal(error) {
                _ = try? liveWallStateStore.update { state in
                    state.recordError(platform: platform, source: source, action: action.actionName, message: error.localizedDescription)
                }
            }
            throw error
        }
    }

    @discardableResult
    public func tap(
        platform: LivePlatform, x: Int, y: Int, host: String? = nil, device: String? = nil,
        port: Int? = nil, proxyJump: String? = nil, allowHostWindow: Bool = false,
        sessionId: String? = nil, source: String = "cli"
    ) throws -> LiveActionReceipt {
        try input(
            platform: platform, action: .tap(x: Double(x), y: Double(y), target: nil),
            host: host, device: device, port: port, proxyJump: proxyJump,
            allowHostWindow: allowHostWindow, sessionId: sessionId, source: source
        )
    }

    @discardableResult
    public func sendInput(
        platform: LivePlatform, action: LiveInputAction, host: String? = nil, device: String? = nil,
        port: Int? = nil, proxyJump: String? = nil, allowHostWindow: Bool = false,
        sessionId: String? = nil, source: String = "cli"
    ) throws -> LiveActionReceipt {
        try input(
            platform: platform, action: action, host: host, device: device,
            port: port, proxyJump: proxyJump, allowHostWindow: allowHostWindow,
            sessionId: sessionId, source: source
        )
    }

    // MARK: - Capture Matrix, Snapshot, AX Tree & Flows

    public func captureMatrix(
        manifest: RouteManifest, routeSelector: String, platforms: [LivePlatform], themes: [LiveTheme],
        fixture: String? = nil, outputDirectory: URL, host: String? = nil, device: String? = nil,
        bundleId: String? = nil, settleMs: Int? = nil, port: Int? = nil, proxyJump: String? = nil,
        repoPath: String? = nil, allowHostWindow: Bool = false, verifyVisual: Bool = false,
        sessionIds: [LivePlatform: String] = [:], source: String = "cli"
    ) throws -> LiveCaptureMatrixReport {
        try captureMatrixRunner.captureMatrix(
            manifest: manifest, routeSelector: routeSelector, platforms: platforms, themes: themes,
            fixture: fixture, outputDirectory: outputDirectory, host: host, device: device,
            bundleId: bundleId, settleMs: settleMs, port: port, proxyJump: proxyJump,
            repoPath: repoPath, allowHostWindow: allowHostWindow, verifyVisual: verifyVisual,
            sessionIds: sessionIds, source: source, navigate: self.navigate
        )
    }

    public func snapshot(
        platform: LivePlatform, outputPath: String, theme: LiveTheme? = nil, waylandDisplay: String? = nil,
        host: String? = nil, device: String? = nil, bundleId: String? = nil, port: Int? = nil,
        proxyJump: String? = nil, url: String? = nil, repoPath: String? = nil,
        allowHostWindow: Bool = false, verifyVisual: Bool = false, sessionId: String? = nil, source: String = "cli"
    ) throws -> LiveCaptureReceipt {
        try captureMatrixRunner.snapshot(
            platform: platform, outputPath: outputPath, theme: theme, waylandDisplay: waylandDisplay,
            host: host, device: device, bundleId: bundleId, port: port, proxyJump: proxyJump,
            url: url, repoPath: repoPath, allowHostWindow: allowHostWindow, verifyVisual: verifyVisual,
            sessionId: sessionId, source: source
        )
    }

    public func axTree(
        platform: LivePlatform, process: String? = nil, title: String? = nil, maxDepth: Int? = nil,
        host: String? = nil, device: String? = nil, port: Int? = nil, proxyJump: String? = nil,
        allowHostWindow: Bool = false, sessionId: String? = nil
    ) throws -> LiveAXTreeReceipt {
        try liveRunnerRegistry.axTree(
            platform: platform, process: process, title: title, maxDepth: maxDepth,
            host: host, device: device, port: port, proxyJump: proxyJump,
            allowHostWindow: allowHostWindow, sessionId: sessionId
        )
    }

    public func runFlow(
        manifest: RouteManifest, flowId: String, platform: LivePlatform, outputDirectory: URL,
        theme: LiveTheme? = nil, host: String? = nil, device: String? = nil, bundleId: String? = nil,
        settleMs: Int? = nil, port: Int? = nil, proxyJump: String? = nil, repoPath: String? = nil,
        allowHostWindow: Bool = false, verifyVisual: Bool = false, assertionFacts: [String: String] = [:],
        sessionId: String? = nil, source: String = "cli"
    ) throws -> LiveFlowReport {
        try flowRunner.runFlow(
            manifest: manifest, flowId: flowId, platform: platform, outputDirectory: outputDirectory,
            theme: theme, host: host, device: device, bundleId: bundleId, settleMs: settleMs,
            port: port, proxyJump: proxyJump, repoPath: repoPath, allowHostWindow: allowHostWindow,
            verifyVisual: verifyVisual, assertionFacts: assertionFacts, sessionId: sessionId,
            source: source, navigate: self.navigate, input: self.input
        )
    }

    public static func evaluateFlowAssertion(
        _ rawExpression: String,
        context: FlowAssertionContext
    ) -> LiveFlowAssertionResult {
        LiveFlowRunner.evaluateFlowAssertion(rawExpression, context: context)
    }
}
