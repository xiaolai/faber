import Foundation

/// Tier 3 Windows 11 remote live surface adapter via FreeRDP (`xfreerdp` / `xfreerdp3`) / WebRTC
/// paired with the lightweight DXGI/UIA remote agent command contract (`faber-win-agent` supporting
/// `start`, `stop`, `navigate`, `input`, `capture`, and Light/Dark theme switching).
public struct WindowsLiveAdapter: LiveSurfaceAdapter {
    public let platform: LivePlatform = .windows
    public let isImplemented: Bool = true
    public let executor: any RuntimeCommandExecutor

    public static let defaultViewportWidth = 1440
    public static let defaultViewportHeight = 900
    public static let agentExecutable = "faber-win-agent"

    public init(executor: any RuntimeCommandExecutor = ProcessCommandExecutor()) {
        self.executor = executor
    }

    public func probe(host: String?) -> LiveCapabilityStatus {
        let prober = ToolProber(executor: executor)
        let hostLabel = normalizedHostLabel(host)
        let rdp = prober.probeTool("xfreerdp", versionArgs: ["--version"], host: host)
        let rdp3 = prober.probeTool("xfreerdp3", versionArgs: ["--version"], host: host)
        let effectiveRDP = rdp.available ? rdp : (rdp3.available ? rdp3 : rdp)
        let agent = prober.probeTool(Self.agentExecutable, versionArgs: ["--version"], host: host)

        let note: String = {
            if effectiveRDP.available && agent.available {
                return "FreeRDP + faber-win-agent (DXGI/UIA) ready for remote Windows 11 live sessions."
            }
            if effectiveRDP.available {
                return "FreeRDP detected; deploy faber-win-agent on the Windows 11 node for DXGI capture & UIA input."
            }
            if agent.available {
                return "faber-win-agent (DXGI/UIA) ready (WebRTC/headless capture mode); install FreeRDP for desktop stream."
            }
            return "Connect a remote Windows 11 node via --host <win-node> with FreeRDP/WebRTC + faber-win-agent."
        }()

        return LiveCapabilityStatus(
            platform: .windows,
            tier: platform.tier,
            available: effectiveRDP.available || agent.available,
            implemented: true,
            host: hostLabel,
            tools: [effectiveRDP, agent],
            devices: [],
            notes: note
        )
    }

    public func start(options: LiveStartOptions) throws -> LiveSession {
        let host = normalizedRemoteHost(options.host)
        let hostLabel = try host.map(RuntimeInputSanitizer.validateRemoteHost) ?? "local"
        let device = try options.device.map(RuntimeInputSanitizer.validateDeviceIdentifier)
        let posture = options.posture ?? .desktop
        let defaultVP = posture.defaultViewport
        let width = max(320, options.viewportWidth ?? defaultVP.width)
        let height = max(320, options.viewportHeight ?? defaultVP.height)
        let sessionId = "windows-\(UUID().uuidString.prefix(8).lowercased())"

        let startSpec = try buildAgentStartCommand(
            sessionId: sessionId,
            width: width,
            height: height,
            transport: "freerdp",
            host: host
        )
        let out = try executor.execute(startSpec)
        if out.exitCode != 0 {
            throw LiveRuntimeError.commandFailed(
                command: startSpec.displayString,
                exitCode: out.exitCode,
                stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        let rdpSpec = try buildFreeRDPCommand(
            targetHost: host ?? "127.0.0.1",
            width: width,
            height: height
        )

        let metadata: [String: String] = [
            "transport": "freerdp+webrtc",
            "agent": Self.agentExecutable,
            "viewportWidth": "\(width)",
            "viewportHeight": "\(height)",
            "rdpCommand": rdpSpec.displayString,
            "startCommand": startSpec.displayString,
        ]

        return LiveSession(
            sessionId: sessionId,
            platform: .windows,
            device: device ?? hostLabel,
            posture: posture,
            host: hostLabel,
            status: "running",
            startedAt: ISO8601DateFormatter().string(from: Date()),
            metadata: metadata
        )
    }

    public func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
        let cleanHost = try normalizedRemoteHost(host).map(RuntimeInputSanitizer.validateRemoteHost)
        let spec = try buildAgentStopCommand(sessionId: sessionId, host: cleanHost)
        let out = try executor.execute(spec)
        let detail = out.exitCode == 0
            ? "Stopped Windows 11 live session '\(sessionId)' via faber-win-agent."
            : "Detached Windows 11 live session '\(sessionId)'."
        return LiveActionReceipt(
            ok: true,
            platform: .windows,
            sessionId: sessionId,
            action: "stop",
            detail: detail,
            commands: [spec.displayString]
        )
    }

    public func navigate(
        route: RouteDefinition,
        deepLink: String,
        fixture: String?,
        theme: LiveTheme?,
        session: LiveSession?
    ) throws -> LiveActionReceipt {
        let host = sessionHost(session)
        var executed: [String] = []

        if let theme {
            let themeSpec = try buildThemeCommand(theme: theme, host: host)
            let themeOut = try executor.execute(themeSpec)
            executed.append(themeSpec.displayString)
            if themeOut.exitCode != 0 {
                throw LiveRuntimeError.commandFailed(
                    command: themeSpec.displayString,
                    exitCode: themeOut.exitCode,
                    stderr: themeOut.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
        }

        let navSpec = try buildNavigateCommand(url: deepLink, fixture: fixture, host: host)
        let navOut = try executor.execute(navSpec)
        executed.append(navSpec.displayString)
        if navOut.exitCode != 0 {
            throw LiveRuntimeError.commandFailed(
                command: navSpec.displayString,
                exitCode: navOut.exitCode,
                stderr: navOut.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        return LiveActionReceipt(
            ok: true,
            platform: .windows,
            sessionId: session?.sessionId,
            action: "navigate",
            detail: "Navigated Windows 11 surface to '\(deepLink)' (route=\(route.id)).",
            commands: executed
        )
    }

    public func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
        let host = sessionHost(session)

        if case .wait(let ms) = action {
            if ms > 0 {
                Thread.sleep(forTimeInterval: Double(min(ms, 30_000)) / 1000.0)
            }
            return LiveActionReceipt(
                ok: true,
                platform: .windows,
                sessionId: session?.sessionId,
                action: "wait",
                detail: "Waited \(ms)ms on Windows 11 surface.",
                commands: []
            )
        }

        let spec = try buildInputCommand(action: action, host: host)
        let out = try executor.execute(spec)
        if out.exitCode != 0 {
            throw LiveRuntimeError.commandFailed(
                command: spec.displayString,
                exitCode: out.exitCode,
                stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        return LiveActionReceipt(
            ok: true,
            platform: .windows,
            sessionId: session?.sessionId,
            action: action.actionName,
            detail: "Executed Windows 11 UIA '\(action.actionName)' command.",
            commands: [spec.displayString]
        )
    }

    public func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
        let host = sessionHost(session)
        let spec = try buildCaptureCommand(host: host)
        let out = try executor.execute(spec)
        if out.exitCode != 0 {
            throw LiveRuntimeError.commandFailed(
                command: spec.displayString,
                exitCode: out.exitCode,
                stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        let outURL = URL(fileURLWithPath: outputPath)
        do {
            try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try out.stdout.write(to: outURL, options: .atomic)
        } catch {
            throw LiveRuntimeError.ioFailed("Failed writing Windows 11 DXGI capture to '\(outputPath)': \(error.localizedDescription)")
        }

        return LiveCaptureReceipt(
            ok: true,
            platform: .windows,
            routeId: session?.metadata["routeId"],
            theme: session?.metadata["theme"].flatMap(LiveTheme.parse),
            fixture: session?.metadata["fixture"],
            outputPath: outputPath,
            bytes: out.stdout.count,
            commands: [spec.displayString]
        )
    }

    // MARK: - Command Builders (Public for Deterministic Unit Tests)

    /// Constructs the local FreeRDP (`xfreerdp`) viewer/stream invocation for a remote Windows 11 node.
    public func buildFreeRDPCommand(
        targetHost: String,
        width: Int = WindowsLiveAdapter.defaultViewportWidth,
        height: Int = WindowsLiveAdapter.defaultViewportHeight
    ) throws -> RuntimeCommandSpec {
        let safeHost = try RuntimeInputSanitizer.validateRemoteHost(targetHost)
        return RuntimeCommandSpec(
            executable: "xfreerdp",
            arguments: [
                "/v:\(safeHost)",
                "/size:\(max(320, width))x\(max(320, height))",
                "/dynamic-resolution",
                "/gfx:AVC444",
                "/cert:ignore",
            ]
        )
    }

    public func buildAgentCommand(args: [String], host: String?) throws -> RuntimeCommandSpec {
        let local = RuntimeCommandSpec(executable: Self.agentExecutable, arguments: args)
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildAgentStartCommand(
        sessionId: String,
        width: Int,
        height: Int,
        transport: String = "freerdp",
        host: String?
    ) throws -> RuntimeCommandSpec {
        let safeSession = try RuntimeInputSanitizer.validateDeviceIdentifier(sessionId)
        return try buildAgentCommand(
            args: [
                "start",
                "--session", safeSession,
                "--width", "\(max(320, width))",
                "--height", "\(max(320, height))",
                "--transport", transport,
            ],
            host: host
        )
    }

    public func buildAgentStopCommand(sessionId: String, host: String?) throws -> RuntimeCommandSpec {
        let safeSession = try RuntimeInputSanitizer.validateDeviceIdentifier(sessionId)
        return try buildAgentCommand(
            args: ["stop", "--session", safeSession],
            host: host
        )
    }

    public func buildThemeCommand(theme: LiveTheme, host: String?) throws -> RuntimeCommandSpec {
        try buildAgentCommand(
            args: ["theme", "--mode", theme.rawValue],
            host: host
        )
    }

    public func buildNavigateCommand(url: String, fixture: String?, host: String?) throws -> RuntimeCommandSpec {
        let safeURL = try RuntimeInputSanitizer.validateDeepLink(url)
        var args = ["navigate", "--url", safeURL]
        if let fixture, !fixture.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let safeFixture = try RuntimeInputSanitizer.validateTextInput(fixture)
            args += ["--fixture", safeFixture]
        }
        return try buildAgentCommand(args: args, host: host)
    }

    public func buildInputCommand(action: LiveInputAction, host: String?) throws -> RuntimeCommandSpec {
        switch action {
        case .tap(let x, let y, let target):
            var args = ["input", "click"]
            if let target, !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                args += ["--automation-id", try RuntimeInputSanitizer.validateTextInput(target)]
            } else if let x, let y {
                args += ["--x", "\(Int(x.rounded()))", "--y", "\(Int(y.rounded()))"]
            } else {
                throw LiveRuntimeError.invalidInput("Windows UIA tap requires --target or numeric --x and --y.")
            }
            return try buildAgentCommand(args: args, host: host)
        case .type(let text, let target):
            let clean = try RuntimeInputSanitizer.validateTextInput(text)
            var args = ["input", "type", "--text", clean]
            if let target, !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                args += ["--automation-id", try RuntimeInputSanitizer.validateTextInput(target)]
            }
            return try buildAgentCommand(args: args, host: host)
        case .key(let name):
            let clean = try RuntimeInputSanitizer.validateTextInput(name)
            return try buildAgentCommand(args: ["input", "key", "--name", clean], host: host)
        case .swipe(let x1, let y1, let x2, let y2, let durationMs):
            var args = [
                "input", "drag",
                "--x1", "\(Int(x1.rounded()))",
                "--y1", "\(Int(y1.rounded()))",
                "--x2", "\(Int(x2.rounded()))",
                "--y2", "\(Int(y2.rounded()))",
            ]
            if let durationMs {
                args += ["--duration-ms", "\(max(0, durationMs))"]
            }
            return try buildAgentCommand(args: args, host: host)
        case .posture(let posture):
            let vp = posture.defaultViewport
            return try buildAgentCommand(
                args: ["input", "resize", "--width", "\(vp.width)", "--height", "\(vp.height)"],
                host: host
            )
        case .wait:
            throw LiveRuntimeError.invalidInput("Wait action is handled natively without faber-win-agent.")
        }
    }

    public func buildCaptureCommand(host: String?) throws -> RuntimeCommandSpec {
        try buildAgentCommand(
            args: ["capture", "--backend", "dxgi", "--format", "png", "--stdout"],
            host: host
        )
    }

    // MARK: - Private Helpers

    private func normalizedRemoteHost(_ host: String?) -> String? {
        guard let host else { return nil }
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.isEmpty || trimmed == "local") ? nil : trimmed
    }

    private func normalizedHostLabel(_ host: String?) -> String {
        normalizedRemoteHost(host) ?? "local"
    }

    private func sessionHost(_ session: LiveSession?) -> String? {
        normalizedRemoteHost(session?.host)
    }
}
