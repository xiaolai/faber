import Foundation

// MARK: - Windows Agent Structured Models

/// Health report returned by `faber-win-agent.ps1 health`.
public struct WindowsHealthStatus: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let agentVersion: String?
    public let osVersion: String
    public let arch: String
    public let dpiScale: Double
    public let theme: String
    public let dotnetVersion: String
    public let powershellVersion: String?
    public let hostname: String?

    public init(
        ok: Bool = true,
        agentVersion: String? = nil,
        osVersion: String,
        arch: String,
        dpiScale: Double,
        theme: String,
        dotnetVersion: String,
        powershellVersion: String? = nil,
        hostname: String? = nil
    ) {
        self.ok = ok
        self.agentVersion = agentVersion
        self.osVersion = osVersion
        self.arch = arch
        self.dpiScale = dpiScale
        self.theme = theme
        self.dotnetVersion = dotnetVersion
        self.powershellVersion = powershellVersion
        self.hostname = hostname
    }
}

/// Bounding rectangle in physical pixels for a Windows UIAutomation element.
public struct WindowsAXBounds: Codable, Equatable, Hashable, Sendable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Structured UIAutomation accessibility tree node returned by `faber-win-agent.ps1 ax-tree`.
public struct WindowsAXNode: Codable, Equatable, Hashable, Sendable {
    public let automationId: String
    public let name: String
    public let controlType: String
    public let bounds: WindowsAXBounds
    public let isEnabled: Bool
    public let hasKeyboardFocus: Bool
    public let children: [WindowsAXNode]

    public init(
        automationId: String,
        name: String,
        controlType: String,
        bounds: WindowsAXBounds,
        isEnabled: Bool,
        hasKeyboardFocus: Bool,
        children: [WindowsAXNode] = []
    ) {
        self.automationId = automationId
        self.name = name
        self.controlType = controlType
        self.bounds = bounds
        self.isEnabled = isEnabled
        self.hasKeyboardFocus = hasKeyboardFocus
        self.children = children
    }
}

/// Machine-readable receipt returned by `faber live ax-tree --platform windows`.
public struct WindowsAXTreeReceipt: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let platform: LivePlatform
    public let host: String
    public let process: String?
    public let title: String?
    public let tree: WindowsAXNode
    public let commands: [String]

    public init(
        ok: Bool = true,
        platform: LivePlatform = .windows,
        host: String,
        process: String? = nil,
        title: String? = nil,
        tree: WindowsAXNode,
        commands: [String] = []
    ) {
        self.ok = ok
        self.platform = platform
        self.host = host
        self.process = process
        self.title = title
        self.tree = tree
        self.commands = commands
    }
}

// MARK: - WindowsLiveAdapter

/// Tier 3 Windows 11 live surface adapter powered by `faber-win-agent.ps1` over OpenSSH
/// (`ssh -o BatchMode=yes [-p <port>] [-J <proxyJump>]`) using PowerShell `-EncodedCommand`
/// so invocations work identically regardless of whether Windows OpenSSH uses `cmd.exe` or PowerShell.
public struct WindowsLiveAdapter: LiveSurfaceAdapter {
    public let platform: LivePlatform = .windows
    public let isImplemented: Bool = true
    public let executor: any RuntimeCommandExecutor
    /// Optional explicit path to `faber-win-agent.ps1` on the target Windows machine.
    /// Defaults to `%USERPROFILE%\.faber\faber-win-agent.ps1` when `nil`.
    public let agentScriptPath: String?

    public static let defaultViewportWidth = 1440
    public static let defaultViewportHeight = 900
    public static let agentExecutable = "faber-win-agent.ps1"
    public static let defaultRemoteScriptExpression = "(Join-Path $env:USERPROFILE '.faber\\faber-win-agent.ps1')"
    private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        agentScriptPath: String? = nil
    ) {
        self.executor = executor
        self.agentScriptPath = agentScriptPath
    }

    // MARK: - Probe & Health

    public func probe(host: String?) -> LiveCapabilityStatus {
        probe(host: host, port: nil, proxyJump: nil)
    }

    public func probe(host: String?, port: Int?, proxyJump: String?) -> LiveCapabilityStatus {
        let normalizedHost = normalizedRemoteHost(host)
        let hostLabel = normalizedHost ?? "local"

        if normalizedHost == nil {
            let prober = ToolProber(executor: executor)
            let qemu = prober.probeTool("qemu-system-aarch64", versionArgs: ["--version"], host: nil)
            let utm = prober.probeTool("utmctl", versionArgs: ["--version"], host: nil)
            let vmInfo = LocalVMManager(executor: executor).probeWindowsDefaultVM()

            if vmInfo.provisioned && vmInfo.state == "running",
               let status = try? health(host: "127.0.0.1", port: port ?? 2222, proxyJump: nil) {
                let agentProbe = LiveToolProbe(
                    tool: Self.agentExecutable,
                    available: status.ok,
                    path: Self.defaultRemoteScriptExpression,
                    version: "v\(status.agentVersion ?? "1") \(status.arch)"
                )
                return LiveCapabilityStatus(
                    platform: .windows,
                    tier: platform.tier,
                    available: status.ok,
                    implemented: true,
                    host: hostLabel,
                    tools: [qemu, utm, agentProbe],
                    devices: [vmInfo.vmName],
                    notes: "Local Windows 11 ARM64 VM '\(vmInfo.vmName)' (\(vmInfo.backend)) ready (\(status.osVersion))."
                )
            }

            let note: String = {
                if vmInfo.provisioned {
                    return "Local Windows 11 ARM64 VM '\(vmInfo.vmName)' (\(vmInfo.backend)) \(vmInfo.state). Run 'faber vm start windows' (or pass --host <ssh>)."
                }
                if vmInfo.hypervisorInstalled {
                    return "QEMU/UTM ready; run 'faber vm setup windows --image <Win11_ARM64.iso>' (or pass --host <ssh> for optional remote runner)."
                }
                return "Install QEMU (`brew install qemu`) or UTM and run 'faber vm setup windows', or pass --host <ssh>."
            }()

            return LiveCapabilityStatus(
                platform: .windows,
                tier: platform.tier,
                available: vmInfo.provisioned && vmInfo.state == "running",
                implemented: true,
                host: hostLabel,
                tools: [qemu, utm],
                devices: vmInfo.provisioned ? [vmInfo.vmName] : [],
                notes: note
            )
        }

        do {
            let status = try health(host: normalizedHost, port: port, proxyJump: proxyJump)
            let versionSummary = [
                status.agentVersion.map { "v\($0)" },
                status.arch,
                "dpi=\(status.dpiScale)x",
                "theme=\(status.theme)",
            ].compactMap { $0 }.joined(separator: " ")

            let agentProbe = LiveToolProbe(
                tool: Self.agentExecutable,
                available: status.ok,
                path: agentScriptPath ?? "%USERPROFILE%\\.faber\\faber-win-agent.ps1",
                version: versionSummary
            )
            return LiveCapabilityStatus(
                platform: .windows,
                tier: platform.tier,
                available: status.ok,
                implemented: true,
                host: hostLabel,
                tools: [agentProbe],
                devices: status.hostname.map { [$0] } ?? [],
                notes: "Windows 11 agent ready (\(status.osVersion), \(status.arch), .NET \(status.dotnetVersion), theme=\(status.theme))."
            )
        } catch {
            let agentProbe = LiveToolProbe(
                tool: Self.agentExecutable,
                available: false,
                path: agentScriptPath ?? "%USERPROFILE%\\.faber\\faber-win-agent.ps1",
                version: nil
            )
            return LiveCapabilityStatus(
                platform: .windows,
                tier: platform.tier,
                available: false,
                implemented: true,
                host: hostLabel,
                tools: [agentProbe],
                devices: [],
                notes: "Remote Windows 11 SSH target unreachable: \(error.localizedDescription)"
            )
        }
    }

    /// Queries `faber-win-agent.ps1 health` and decodes the structured `WindowsHealthStatus` JSON.
    public func health(
        host: String?,
        port: Int? = nil,
        proxyJump: String? = nil
    ) throws -> WindowsHealthStatus {
        let spec = try buildHealthCommand(host: host, port: port, proxyJump: proxyJump)
        let out = try executor.executeChecked(spec)
        return try Self.parseHealthJSON(out.stdout)
    }

    /// Queries `faber-win-agent.ps1 ax-tree` and decodes the structured `WindowsAXNode` tree.
    public func axTree(
        process: String? = nil,
        title: String? = nil,
        maxDepth: Int? = nil,
        host: String?,
        port: Int? = nil,
        proxyJump: String? = nil
    ) throws -> WindowsAXTreeReceipt {
        let spec = try buildAXTreeCommand(
            process: process,
            title: title,
            maxDepth: maxDepth,
            host: host,
            port: port,
            proxyJump: proxyJump
        )
        let out = try executor.executeChecked(spec)
        let node = try Self.parseAXTreeJSON(out.stdout)
        return WindowsAXTreeReceipt(
            ok: true,
            platform: .windows,
            host: normalizedHostLabel(host),
            process: process,
            title: title,
            tree: node,
            commands: [spec.displayString]
        )
    }

    // MARK: - LiveSurfaceAdapter Lifecycle

    public func start(options: LiveStartOptions) throws -> LiveSession {
        let rawHost = normalizedRemoteHost(options.host)
        let sshSpec: SSHConnectionSpec?
        if let rawHost {
            sshSpec = try SSHConnectionSpec.parse(rawHost, explicitPort: options.port, explicitProxyJump: options.proxyJump)
        } else {
            let vmManager = LocalVMManager(executor: executor)
            let vmName = options.device ?? "faber-windows"
            let vmInfo = vmManager.probeWindowsDefaultVM()
            if vmInfo.provisioned {
                if vmInfo.state != "running" {
                    _ = try vmManager.start(platform: .windows, name: vmName)
                }
                let localSSH = try SSHConnectionSpec.parse("127.0.0.1", explicitPort: options.port ?? 2222, explicitProxyJump: nil)
                sshSpec = localSSH
            } else {
                let prober = ToolProber(executor: executor)
                guard prober.probeTool("pwsh", versionArgs: ["--version"], host: nil).available else {
                    throw LiveRuntimeError.invalidInput(
                        "No local Windows 11 ARM64 VM provisioned — run 'faber vm setup windows --image <Win11_ARM64.iso>' (or pass --host <ssh> for optional remote runner)."
                    )
                }
                sshSpec = nil
            }
        }
        let hostLabel = sshSpec?.canonicalHostString ?? "local"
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
            transport: "ssh-win-agent",
            host: sshSpec?.host,
            port: sshSpec?.port,
            proxyJump: sshSpec?.proxyJump
        )
        try executor.executeChecked(startSpec)

        var metadata: [String: String] = [
            "transport": "ssh-win-agent",
            "agent": Self.agentExecutable,
            "viewportWidth": "\(width)",
            "viewportHeight": "\(height)",
            "startCommand": startSpec.displayString,
        ]
        if let port = sshSpec?.port {
            metadata["port"] = "\(port)"
        }
        if let jump = sshSpec?.proxyJump {
            metadata["proxyJump"] = jump
        }
        if let bundleId = options.bundleId?.trimmingCharacters(in: .whitespacesAndNewlines), !bundleId.isEmpty {
            metadata["bundleId"] = bundleId
        }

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
        try stop(sessionId: sessionId, host: host, port: nil, proxyJump: nil)
    }

    public func stop(
        sessionId: String,
        host: String?,
        port: Int?,
        proxyJump: String?
    ) throws -> LiveActionReceipt {
        let cleanHost = normalizedRemoteHost(host)
        let spec = try buildAgentStopCommand(sessionId: sessionId, host: cleanHost, port: port, proxyJump: proxyJump)
        let out = try executor.execute(spec)
        let detail = out.exitCode == 0
            ? "Stopped Windows 11 live session '\(sessionId)' via faber-win-agent.ps1."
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
        let conn = connectionParams(from: session)
        var executed: [String] = []

        if let theme {
            let themeSpec = try buildThemeCommand(theme: theme, host: conn.host, port: conn.port, proxyJump: conn.proxyJump)
            executed.append(themeSpec.displayString)
            try executor.executeChecked(themeSpec)
        }

        let navSpec = try buildNavigateCommand(
            url: deepLink,
            fixture: fixture,
            host: conn.host,
            port: conn.port,
            proxyJump: conn.proxyJump
        )
        executed.append(navSpec.displayString)
        try executor.executeChecked(navSpec)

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
        if case .wait(let ms) = action {
            return executeWaitAction(milliseconds: ms, session: session, surfaceLabel: "Windows 11 surface")
        }

        let conn = connectionParams(from: session)
        let processName = session?.metadata["bundleId"] ?? session?.metadata["process"]
        let spec = try buildInputCommand(
            action: action,
            process: processName,
            host: conn.host,
            port: conn.port,
            proxyJump: conn.proxyJump
        )
        try executor.executeChecked(spec)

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
        let conn = connectionParams(from: session)
        let processName = session?.metadata["bundleId"] ?? session?.metadata["process"]
        let titleSubstr = session?.metadata["windowTitle"]
        let spec = try buildCaptureCommand(
            process: processName,
            title: titleSubstr,
            host: conn.host,
            port: conn.port,
            proxyJump: conn.proxyJump
        )
        let out = try executor.executeChecked(spec)
        let pngData = try Self.decodeCapturedPNG(out.stdout)

        let outURL = URL(fileURLWithPath: outputPath)
        do {
            try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try pngData.write(to: outURL, options: .atomic)
        } catch {
            throw LiveRuntimeError.ioFailed("Failed writing Windows 11 capture to '\(outputPath)': \(error.localizedDescription)")
        }

        return LiveCaptureReceipt(
            ok: true,
            platform: .windows,
            routeId: session?.metadata["routeId"],
            theme: session?.metadata["theme"].flatMap(LiveTheme.parse),
            fixture: session?.metadata["fixture"],
            outputPath: outputPath,
            bytes: pngData.count,
            commands: [spec.displayString]
        )
    }

    // MARK: - PowerShell & SSH Command Builders (Public for Deterministic Unit Tests)

    /// Escapes a literal string for PowerShell single-quoted context (`'foo''bar'`).
    /// PowerShell single-quoted strings perform zero variable or subexpression expansion.
    public static func powerShellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
    }

    /// Encodes a PowerShell script as UTF-16LE Base64 for `-EncodedCommand`.
    public static func encodePowerShellCommand(_ script: String) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(script.utf16.count * 2)
        for unit in script.utf16 {
            bytes.append(UInt8(truncatingIfNeeded: unit & 0x00FF))
            bytes.append(UInt8(truncatingIfNeeded: (unit >> 8) & 0x00FF))
        }
        return Data(bytes).base64EncodedString()
    }

    /// Decodes a PowerShell `-EncodedCommand` UTF-16LE Base64 string (for diagnostics and tests).
    public static func decodePowerShellCommand(_ encoded: String) -> String? {
        guard let data = Data(base64Encoded: encoded), data.count % 2 == 0 else { return nil }
        return String(data: data, encoding: .utf16LittleEndian)
    }

    /// Builds the inner PowerShell invocation line: `& <scriptPath> '<arg1>' '<arg2>' ...`
    public func buildPowerShellScriptInvocation(args: [String]) -> String {
        let scriptExpr: String
        if let customPath = agentScriptPath, !customPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            scriptExpr = Self.powerShellQuote(customPath)
        } else {
            scriptExpr = Self.defaultRemoteScriptExpression
        }
        let quotedArgs = args.map(Self.powerShellQuote).joined(separator: " ")
        return quotedArgs.isEmpty ? "& \(scriptExpr)" : "& \(scriptExpr) \(quotedArgs)"
    }

    /// Builds a `RuntimeCommandSpec` executing `faber-win-agent.ps1` either over SSH
    /// (`powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand <b64>`)
    /// or locally via `pwsh`.
    public func buildAgentCommand(
        args: [String],
        host: String?,
        port: Int? = nil,
        proxyJump: String? = nil
    ) throws -> RuntimeCommandSpec {
        let psScript = buildPowerShellScriptInvocation(args: args)
        let encoded = Self.encodePowerShellCommand(psScript)

        if let rawHost = normalizedRemoteHost(host) {
            let target = try SSHConnectionSpec.parse(rawHost, explicitPort: port, explicitProxyJump: proxyJump)
            let remoteCommand = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand \(encoded)"
            return SSHCommandBuilder.wrapRawCommand(remoteCommand, target: target)
        }

        return RuntimeCommandSpec(
            executable: "pwsh",
            arguments: [
                "-NoProfile",
                "-NonInteractive",
                "-ExecutionPolicy", "Bypass",
                "-EncodedCommand", encoded,
            ]
        )
    }

    /// Builds a single SSH command that installs `faber-win-agent.ps1` at `%USERPROFILE%\.faber\faber-win-agent.ps1`.
    public func buildInstallAgentCommand(
        scriptContent: String,
        host: String,
        port: Int? = nil,
        proxyJump: String? = nil
    ) throws -> RuntimeCommandSpec {
        let target = try SSHConnectionSpec.parse(host, explicitPort: port, explicitProxyJump: proxyJump)
        let b64 = Data(scriptContent.utf8).base64EncodedString()
        let psInstall = "$dir = Join-Path $env:USERPROFILE '.faber'; New-Item -ItemType Directory -Path $dir -Force | Out-Null; $dst = Join-Path $dir 'faber-win-agent.ps1'; [System.IO.File]::WriteAllBytes($dst, [Convert]::FromBase64String('\(b64)')); Write-Output $dst"
        let encoded = Self.encodePowerShellCommand(psInstall)
        let remoteCommand = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand \(encoded)"
        return SSHCommandBuilder.wrapRawCommand(remoteCommand, target: target)
    }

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

    public func buildHealthCommand(
        host: String?,
        port: Int? = nil,
        proxyJump: String? = nil
    ) throws -> RuntimeCommandSpec {
        try buildAgentCommand(args: ["health"], host: host, port: port, proxyJump: proxyJump)
    }

    public func buildAgentStartCommand(
        sessionId: String,
        width: Int,
        height: Int,
        transport: String = "ssh-win-agent",
        host: String?,
        port: Int? = nil,
        proxyJump: String? = nil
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
            host: host,
            port: port,
            proxyJump: proxyJump
        )
    }

    public func buildAgentStopCommand(
        sessionId: String,
        host: String?,
        port: Int? = nil,
        proxyJump: String? = nil
    ) throws -> RuntimeCommandSpec {
        let safeSession = try RuntimeInputSanitizer.validateDeviceIdentifier(sessionId)
        return try buildAgentCommand(
            args: ["stop", "--session", safeSession],
            host: host,
            port: port,
            proxyJump: proxyJump
        )
    }

    public func buildThemeCommand(
        theme: LiveTheme,
        host: String?,
        port: Int? = nil,
        proxyJump: String? = nil
    ) throws -> RuntimeCommandSpec {
        try buildAgentCommand(
            args: ["theme", theme.rawValue],
            host: host,
            port: port,
            proxyJump: proxyJump
        )
    }

    public func buildNavigateCommand(
        url: String,
        fixture: String?,
        host: String?,
        port: Int? = nil,
        proxyJump: String? = nil
    ) throws -> RuntimeCommandSpec {
        let safeURL = try RuntimeInputSanitizer.validateDeepLink(url)
        var args = ["open", safeURL]
        if let fixture, !fixture.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let safeFixture = try RuntimeInputSanitizer.validateTextInput(fixture)
            args += ["--fixture", safeFixture]
        }
        return try buildAgentCommand(args: args, host: host, port: port, proxyJump: proxyJump)
    }

    public func buildInputCommand(
        action: LiveInputAction,
        process: String? = nil,
        host: String?,
        port: Int? = nil,
        proxyJump: String? = nil
    ) throws -> RuntimeCommandSpec {
        let cleanProc = try process.flatMap { raw -> String? in
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : try RuntimeInputSanitizer.validateTextInput(t)
        }

        switch action {
        case .tap(let x, let y, let target):
            var args = ["tap"]
            if let target, !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                args += ["--target", try RuntimeInputSanitizer.validateTextInput(target)]
            } else if let x, let y {
                args += ["--target", "\(Int(x.rounded())),\(Int(y.rounded()))"]
            } else {
                throw LiveRuntimeError.invalidInput("Windows UIA tap requires --target or numeric --x and --y.")
            }
            if let cleanProc {
                args += ["--process", cleanProc]
            }
            return try buildAgentCommand(args: args, host: host, port: port, proxyJump: proxyJump)

        case .type(let text, let target):
            let clean = try RuntimeInputSanitizer.validateTextInput(text)
            var args = ["type", "--text", clean]
            if let target, !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                args += ["--target", try RuntimeInputSanitizer.validateTextInput(target)]
            }
            if let cleanProc {
                args += ["--process", cleanProc]
            }
            return try buildAgentCommand(args: args, host: host, port: port, proxyJump: proxyJump)

        case .key(let name):
            let clean = try RuntimeInputSanitizer.validateKeyName(name)
            return try buildAgentCommand(args: ["key", "--name", clean], host: host, port: port, proxyJump: proxyJump)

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
            return try buildAgentCommand(args: args, host: host, port: port, proxyJump: proxyJump)

        case .posture(let posture):
            let vp = posture.defaultViewport
            var args = ["input", "resize", "--width", "\(vp.width)", "--height", "\(vp.height)"]
            if let cleanProc {
                args += ["--process", cleanProc]
            }
            return try buildAgentCommand(args: args, host: host, port: port, proxyJump: proxyJump)

        case .wait:
            throw LiveRuntimeError.invalidInput("Wait action is handled natively without faber-win-agent.ps1.")
        }
    }

    public func buildCaptureCommand(
        process: String? = nil,
        title: String? = nil,
        host: String?,
        port: Int? = nil,
        proxyJump: String? = nil
    ) throws -> RuntimeCommandSpec {
        var args = ["capture", "--base64"]
        if let process, !process.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args += ["--process", try RuntimeInputSanitizer.validateTextInput(process)]
        }
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args += ["--title", try RuntimeInputSanitizer.validateTextInput(title)]
        }
        return try buildAgentCommand(args: args, host: host, port: port, proxyJump: proxyJump)
    }

    public func buildAXTreeCommand(
        process: String? = nil,
        title: String? = nil,
        maxDepth: Int? = nil,
        host: String?,
        port: Int? = nil,
        proxyJump: String? = nil
    ) throws -> RuntimeCommandSpec {
        var args = ["ax-tree"]
        if let process, !process.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args += ["--process", try RuntimeInputSanitizer.validateTextInput(process)]
        }
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args += ["--title", try RuntimeInputSanitizer.validateTextInput(title)]
        }
        if let maxDepth {
            guard (1...16).contains(maxDepth) else {
                throw LiveRuntimeError.invalidInput("Invalid --max-depth '\(maxDepth)': expected 1...16.")
            }
            args += ["--max-depth", "\(maxDepth)"]
        }
        return try buildAgentCommand(args: args, host: host, port: port, proxyJump: proxyJump)
    }

    // MARK: - Response Parsing Helpers (Public for Unit Tests)

    /// Parses JSON stdout from `faber-win-agent.ps1 health` (tolerant of leading/trailing whitespace or BOM).
    public static func parseHealthJSON(_ data: Data) throws -> WindowsHealthStatus {
        let jsonData = extractJSONPayload(from: data)
        do {
            return try JSONDecoder().decode(WindowsHealthStatus.self, from: jsonData)
        } catch {
            throw LiveRuntimeError.ioFailed("Failed to parse Windows health JSON: \(error.localizedDescription)")
        }
    }

    /// Parses JSON stdout from `faber-win-agent.ps1 ax-tree`.
    public static func parseAXTreeJSON(_ data: Data) throws -> WindowsAXNode {
        let jsonData = extractJSONPayload(from: data)
        do {
            return try JSONDecoder().decode(WindowsAXNode.self, from: jsonData)
        } catch {
            throw LiveRuntimeError.ioFailed("Failed to parse Windows AX tree JSON: \(error.localizedDescription)")
        }
    }

    /// Decodes PNG output from `faber-win-agent.ps1 capture`, accepting either raw PNG bytes
    /// or Base64-encoded PNG (with optional CRLF/whitespace), and validates the PNG header.
    public static func decodeCapturedPNG(_ data: Data) throws -> Data {
        if data.starts(with: pngSignature) {
            return data
        }
        guard let rawText = String(data: data, encoding: .utf8) else {
            throw LiveRuntimeError.ioFailed("Windows capture output is neither valid PNG nor UTF-8 base64.")
        }
        let cleaned = rawText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        guard !cleaned.isEmpty,
              let decoded = Data(base64Encoded: cleaned),
              decoded.starts(with: pngSignature) else {
            throw LiveRuntimeError.ioFailed("Windows capture output did not contain a valid PNG payload.")
        }
        return decoded
    }

    // MARK: - Internal Helpers

    private func connectionParams(from session: LiveSession?) -> (host: String?, port: Int?, proxyJump: String?) {
        let host = sessionHost(session)
        let port = session?.metadata["port"].flatMap(Int.init)
        let proxyJump = session?.metadata["proxyJump"]
        return (host, port, proxyJump)
    }

    private static func extractJSONPayload(from data: Data) -> Data {
        guard var text = String(data: data, encoding: .utf8) else { return data }
        // Strip UTF-8 BOM if present
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}") {
            return Data(trimmed[start...end].utf8)
        }
        return Data(trimmed.utf8)
    }
}
