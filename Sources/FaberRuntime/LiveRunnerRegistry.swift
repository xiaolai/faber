import Foundation
import Synchronization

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

/// Coordinates adapter lookup, parallel capability/runner probing, app installation,
/// accessibility tree queries, and legacy per-adapter session stop dispatch.
public struct LiveRunnerRegistry: Sendable {
    public let executor: any RuntimeCommandExecutor
    public let adapters: [LivePlatform: any LiveSurfaceAdapter]
    public let runnerRegistry: RunnerProfileRegistry
    public let sessionStore: LiveSessionStore
    public let liveWallStateStore: LiveWallStateStore

    public init(
        executor: any RuntimeCommandExecutor,
        adapters: [LivePlatform: any LiveSurfaceAdapter],
        runnerRegistry: RunnerProfileRegistry,
        sessionStore: LiveSessionStore,
        liveWallStateStore: LiveWallStateStore
    ) {
        self.executor = executor
        self.adapters = adapters
        self.runnerRegistry = runnerRegistry
        self.sessionStore = sessionStore
        self.liveWallStateStore = liveWallStateStore
    }

    public func adapter(for platform: LivePlatform) throws -> any LiveSurfaceAdapter {
        guard let adapter = adapters[platform] else {
            throw LiveRuntimeError.adapterNotImplemented(platform: platform, note: "No adapter registered.")
        }
        return adapter
    }

    // MARK: - Probe & Runner Inspection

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
            let results = Mutex<[LivePlatform: LiveCapabilityStatus]>([:])
            let group = DispatchGroup()
            let queue = DispatchQueue(label: "com.lixiaolai.faber.live.probe", attributes: .concurrent)

            for platform in orderedPlatforms {
                guard let adapter = adapters[platform] else { continue }
                let platformHost = hostMap[platform] ?? nil
                if fast && platformHost != nil {
                    results.withLock {
                        $0[platform] = LiveCapabilityStatus(
                            platform: platform,
                            tier: platform.tier,
                            available: false,
                            implemented: adapter.isImplemented,
                            host: platformHost ?? "local",
                            tools: [],
                            devices: [],
                            notes: "Remote SSH probe skipped (--fast)."
                        )
                    }
                    continue
                }
                group.enter()
                queue.async {
                    let probed = adapter.probe(host: platformHost)
                    results.withLock { $0[platform] = probed }
                    group.leave()
                }
            }
            group.wait()
            capabilities = results.withLock { storage in orderedPlatforms.compactMap { storage[$0] } }
        }

        let sessions = try sessionStore.loadSessions()
        let liveErrors = (try? liveWallStateStore.errorsReport())
            ?? LiveWallErrorsReport.empty(stateFilePath: liveWallStateStore.fileURL.path)
        return LiveStatusReport(
            host: normalizedHost ?? "local",
            activeSessions: sessions,
            capabilities: capabilities,
            liveErrors: liveErrors
        )
    }

    public func inspectRunners(
        probeAvailability: Bool = true,
        platforms: [LivePlatform] = LivePlatform.allCases
    ) -> LiveRunnersReport {
        let ordered = platforms.isEmpty ? LivePlatform.allCases : platforms
        let results = Mutex<[LivePlatform: RunnerInspectionEntry]>([:])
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
                    results.withLock { $0[platform] = entry }
                    group.leave()
                }
            } else {
                results.withLock {
                    $0[platform] = RunnerInspectionEntry(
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
                    )
                }
            }
        }
        group.wait()

        let entries = results.withLock { storage in ordered.compactMap { storage[$0] } }
        return LiveRunnersReport(
            configPath: runnerRegistry.configURL.path,
            configExists: runnerRegistry.configExists,
            source: runnerRegistry.source,
            runners: entries
        )
    }

    // MARK: - App Bundle / Binary Install

    public func installApp(
        platform: LivePlatform,
        appPath: String,
        device: String? = nil,
        host: String? = nil,
        port: Int? = nil,
        proxyJump: String? = nil,
        sessionId: String? = nil
    ) throws -> LiveActionReceipt {
        let meta = PlatformCapabilityMetadata.descriptor(for: platform)
        let cleanAppPath = try RuntimeInputSanitizer.validateArtifactPath(appPath)
        guard meta.installSupported else {
            throw LiveRuntimeError.invalidInput(
                "App install via 'live install' targets native app bundles (.app, .apk, .hap, Linux binary); use 'live start' / 'live route' for \(platform.rawValue)."
            )
        }
        let explicitHost = try LiveSessionStore.normalizedExplicitHost(host)
        let currentActive = try sessionStore.selectedSession(
            in: sessionStore.loadSessions(), platform: platform, sessionId: sessionId, host: host, device: device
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
                device: resolvedDevice ?? "booted", appPath: cleanAppPath, host: effectiveHost
            )
        case .android:
            let android = (adapters[.android] as? AndroidLiveAdapter) ?? AndroidLiveAdapter(executor: commandExecutor)
            let explicitOrActive: String? = (resolvedDevice?.hasPrefix("avd:") == true) ? nil : resolvedDevice
            let targetDev: String?
            if let explicitOrActive {
                targetDev = explicitOrActive
            } else {
                targetDev = try android.resolveActiveTargetDevice(session: currentActive, host: effectiveHost)
            }
            installSpec = try android.buildInstallCommand(device: targetDev, apkPath: cleanAppPath, host: effectiveHost)
        case .harmony:
            let harmony = (adapters[.harmony] as? HarmonyOSLiveAdapter) ?? HarmonyOSLiveAdapter(executor: commandExecutor)
            installSpec = try harmony.buildInstallCommand(target: resolvedDevice, hapPath: cleanAppPath, host: effectiveHost)
        case .macos:
            let vmName = resolvedDevice ?? runnerRegistry.profile(for: .macos).vmName ?? meta.defaultVMName
            guard effectiveHost == nil else {
                let local = RuntimeCommandSpec(executable: "/usr/bin/open", arguments: [cleanAppPath])
                let wrapped = try SSHCommandBuilder.wrap(local, host: effectiveHost, port: port, proxyJump: proxyJump)
                try commandExecutor.executeChecked(wrapped)
                return LiveActionReceipt(
                    ok: true, platform: .macos, sessionId: currentActive?.sessionId, action: "install",
                    detail: "Opened '\(cleanAppPath)' on remote macOS host '\(effectiveHost!)'.",
                    commands: [wrapped.displayString]
                )
            }
            let mbRoot = FaberPaths.mailboxDirectory(vmName: vmName)
            let mb = try VirtioFSMailbox(rootDirectory: mbRoot)
            let reqURL = try mb.enqueueRequest(MailboxRequest(action: "install", payload: ["appPath": cleanAppPath]))
            return LiveActionReceipt(
                ok: true, platform: .macos, sessionId: currentActive?.sessionId, action: "install",
                detail: "Enqueued app install '\(cleanAppPath)' for isolated macOS VM '\(vmName)' via VirtioFS mailbox.",
                commands: [], artifactPath: reqURL.path
            )
        case .linux:
            let vmName = resolvedDevice ?? runnerRegistry.profile(for: .linux).vmName ?? meta.defaultVMName
            let safeInstance = try RuntimeInputSanitizer.validateDeviceIdentifier(vmName)
            let guestDir = "/tmp/faber-install"
            let cpSpec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: "limactl", arguments: ["copy", cleanAppPath, "\(safeInstance):\(guestDir)/"]),
                host: effectiveHost, port: port, proxyJump: proxyJump
            )
            let mkdirSpec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: "limactl", arguments: ["shell", safeInstance, "--", "mkdir", "-p", guestDir]),
                host: effectiveHost, port: port, proxyJump: proxyJump
            )
            try commandExecutor.executeChecked(mkdirSpec)
            try commandExecutor.executeChecked(cpSpec)
            return LiveActionReceipt(
                ok: true, platform: .linux, sessionId: currentActive?.sessionId, action: "install",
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
            ok: true, platform: platform, sessionId: currentActive?.sessionId, action: "install",
            detail: "Installed '\(cleanAppPath)' onto \(platform.rawValue) target.",
            commands: [installSpec.displayString]
        )
    }

    // MARK: - Stop & Accessibility Tree Dispatch

    /// Legacy adapters often act on the first booted device or a default VM.
    /// Use the persisted device, and leave a shared guest running for its peers.
    package func stopSession(
        _ session: LiveSession,
        adapter: any LiveSurfaceAdapter,
        host: String?,
        peers: [LiveSession]
    ) throws -> LiveActionReceipt {
        func detach() -> LiveActionReceipt {
            LiveActionReceipt(
                ok: true, platform: session.platform, sessionId: session.sessionId,
                action: "detach", detail: "Detached session '\(session.sessionId)' without stopping the guest."
            )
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
            spec = try windows.buildAgentStopCommand(
                sessionId: session.sessionId, host: host,
                port: session.metadata["port"].flatMap(Int.init), proxyJump: session.metadata["proxyJump"]
            )
        case is AndroidLiveAdapter where shared:
            return detach()
        default:
            return try adapter.stop(sessionId: session.sessionId, host: host)
        }
        try stopExecutor.executeChecked(spec)
        return LiveActionReceipt(
            ok: true, platform: session.platform, sessionId: session.sessionId,
            action: "stop", detail: "Stopped session '\(session.sessionId)'.", commands: [spec.displayString]
        )
    }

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
        let (session, _) = try sessionStore.effectiveSession(
            for: platform, sessionId: sessionId, host: host, device: device,
            port: port, proxyJump: proxyJump, allowHostWindow: allowHostWindow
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
                process: resolvedProcess, title: resolvedTitle, maxDepth: clampedDepth,
                host: resolvedHost, port: resolvedPort, proxyJump: resolvedJump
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

    // MARK: - Route Navigation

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
        guard let route = manifest.route(id: routeId) else { throw LiveRuntimeError.routeNotFound(routeId) }
        guard route.platforms.contains(platform) else {
            throw LiveRuntimeError.platformNotSupportedForRoute(routeId: routeId, platform: platform)
        }

        let adapter = try adapter(for: platform)
        let (session, isNewlySynthesized) = try sessionStore.effectiveSession(
            for: platform, sessionId: sessionId, host: host, device: device,
            port: port, proxyJump: proxyJump, allowHostWindow: allowHostWindow
        )
        let wallState = liveWallStateStore.loadIfExists()
        let baseURL = RouteManifest.normalizedWebBaseURL(explicitBaseURL)
            ?? LiveSessionStore.normalizedOptional(session.metadata["baseURL"])
            ?? manifest.effectiveDefaultWebBaseURL
            ?? (platform == .web ? LiveSessionStore.normalizedOptional(wallState?.webBaseURL) : nil)
        let deepLink = manifest.resolveDeepLink(for: route, fixture: fixture, theme: theme, baseURL: baseURL)

        var effectiveSessionForNav = session
        if let baseURL, session.metadata["baseURL"] != baseURL {
            var meta = session.metadata
            meta["baseURL"] = baseURL
            effectiveSessionForNav = LiveSession(
                sessionId: session.sessionId, platform: session.platform, device: session.device,
                posture: session.posture, host: session.host, status: session.status,
                startedAt: session.startedAt, metadata: meta
            )
        }

        do {
            let rawReceipt = try adapter.navigate(
                route: route, deepLink: deepLink, fixture: fixture, theme: theme, session: effectiveSessionForNav
            )
            let receipt = try sessionStore.checkedReceipt(rawReceipt, for: session)
            guard receipt.ok else { return receipt }

            try sessionStore.updateExistingSession(
                sessionId: session.sessionId, platform: session.platform,
                synthesizedFallback: session, allowInsert: isNewlySynthesized
            ) { current in
                var mergedMeta = current.metadata
                mergedMeta.removeValue(forKey: "observedRoute")
                mergedMeta["routeId"] = route.id
                mergedMeta["currentURL"] = deepLink
                if let baseURL { mergedMeta["baseURL"] = baseURL }
                if let theme { mergedMeta["theme"] = theme.rawValue }
                if let fixture { mergedMeta["fixture"] = fixture }
                return LiveSession(
                    sessionId: current.sessionId, platform: current.platform, device: current.device,
                    posture: current.posture, host: current.host, status: current.status,
                    startedAt: current.startedAt, metadata: mergedMeta
                )
            }

            if source != "studio" {
                _ = try? liveWallStateStore.update { state in
                    state.ensurePlatformVisible(platform)
                    if let repo = LiveSessionStore.normalizedOptional(repoPath) { state.repoPath = repo }
                    state.selectedRouteId = route.id
                    if let theme { state.appearance = theme }
                    if let fixture = LiveSessionStore.normalizedOptional(fixture) { state.fixture = fixture }
                    if let baseURL, platform == .web { state.webBaseURL = baseURL }
                    state.clearPlatformError(platform, actionMessage: receipt.detail)
                }
            }
            return receipt
        } catch {
            if source != "studio" {
                _ = try? liveWallStateStore.update { state in
                    state.recordError(
                        platform: platform, source: source, action: "navigate",
                        message: error.localizedDescription, routeId: route.id, theme: theme, fixture: fixture
                    )
                }
            }
            throw error
        }
    }
}
