import FaberProtocol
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
    public let foregroundApp: String?
    public let foregroundWindowTitle: String?

    public init(
        ok: Bool = true,
        agentVersion: String? = nil,
        osVersion: String,
        arch: String,
        dpiScale: Double,
        theme: String,
        dotnetVersion: String,
        powershellVersion: String? = nil,
        hostname: String? = nil,
        foregroundApp: String? = nil,
        foregroundWindowTitle: String? = nil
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
        self.foregroundApp = foregroundApp
        self.foregroundWindowTitle = foregroundWindowTitle
    }
}

/// Foreground process/window identity reported by `faber-win-agent.ps1 foreground`.
public struct WindowsForegroundInfo: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let foregroundApp: String?
    public let foregroundWindowTitle: String?

    public init(ok: Bool = true, foregroundApp: String? = nil, foregroundWindowTitle: String? = nil) {
        self.ok = ok
        self.foregroundApp = foregroundApp
        self.foregroundWindowTitle = foregroundWindowTitle
    }
}

/// Backward-compatible Windows AX type aliases unified in `LiveSurfaceAdapter.swift`.
public typealias WindowsAXBounds = LiveAXBounds
public typealias WindowsAXNode = LiveAXNode
public typealias WindowsAXTreeReceipt = LiveAXTreeReceipt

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
    public let activationSettleMilliseconds: Int

    public static let defaultViewportWidth = 1920
    public static let defaultViewportHeight = 1080
    public static let agentExecutable = "faber-win-agent.ps1"
    public static let defaultRemoteScriptExpression = "(Join-Path $env:USERPROFILE '.faber\\faber-win-agent.ps1')"
    private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        agentScriptPath: String? = nil,
        activationSettleMilliseconds: Int = 1200
    ) {
        self.executor = executor
        self.agentScriptPath = agentScriptPath
        self.activationSettleMilliseconds = max(0, activationSettleMilliseconds)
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
            let owner = LocalVMManager(executor: executor)
            let vmInfo = owner.probeWindowsDefaultVM()

            if AdapterWorkflow.guestStart(provisioned: vmInfo.provisioned, running: vmInfo.state == "running", allowCreate: false) == .reuse,
               let config = try? LocalWindowsVMConfig.load(name: vmInfo.vmName, root: owner.vmRootDirectory),
               config.accelerator == "hvf", port == nil || port == config.sshPort,
               proxyJump == nil, (try? config.verifiedToolsOwner(owner)) != nil,
               let status = try? health(host: config.toolsEndpoint().host, port: config.sshPort, proxyJump: nil) {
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
                    tools: [qemu, agentProbe],
                    devices: [vmInfo.vmName],
                    notes: "Local Windows 11 ARM64 VM '\(vmInfo.vmName)' (\(vmInfo.backend)) ready (\(status.osVersion))."
                )
            }

            let note: String = {
                if vmInfo.provisioned && vmInfo.state == "running" {
                    return "Windows VM is running. Check HVF, its configured SSH port, direct connection and guest agent health."
                }
                if vmInfo.provisioned {
                    return "Local Windows 11 ARM64 VM '\(vmInfo.vmName)' (\(vmInfo.backend)) \(vmInfo.state). Run 'faber vm start windows' (or pass --host <ssh>)."
                }
                if vmInfo.hypervisorInstalled {
                    return "QEMU+HVF ready; run '\(FaberRemediation.command(for: .windows)) --image <Win11_ARM64.iso>' (or pass --host <ssh> for optional remote runner)."
                }
                return "Install QEMU (`brew install qemu`) and run '\(FaberRemediation.command(for: .windows))', or pass --host <ssh>."
            }()

            return LiveCapabilityStatus(
                platform: .windows,
                tier: platform.tier,
                available: false,
                implemented: true,
                host: hostLabel,
                tools: [qemu],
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

    /// Queries `faber-win-agent.ps1 ax-tree` using target process/title hints from `session`
    /// (falling back to the deep-link URL scheme when `bundleId`/`process` are omitted).
    public func axTree(
        process: String? = nil,
        title: String? = nil,
        maxDepth: Int? = nil,
        session: LiveSession?
    ) throws -> WindowsAXTreeReceipt {
        let conn = try connectionParams(from: session)
        let explicitProcess = (process ?? session?.metadata["bundleId"] ?? session?.metadata["process"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let callerExplicitTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawTitle = (callerExplicitTitle ?? session?.metadata["windowTitle"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle: String? = (rawTitle?.isEmpty == false) ? rawTitle : nil
        // Never inject an inferred URL-scheme process filter when the caller explicitly passed --title.
        let resolvedProcess: String? = (explicitProcess?.isEmpty == false)
            ? explicitProcess
            : ((callerExplicitTitle?.isEmpty == false)
                ? nil
                : Self.inferredProcessName(fromDeepLink: session?.metadata["currentURL"]))
        return try axTree(
            process: resolvedProcess,
            title: resolvedTitle,
            maxDepth: maxDepth,
            host: conn.host,
            port: conn.port,
            proxyJump: conn.proxyJump
        )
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

    private struct LifecycleReply: Decodable {
        let ok: Bool
        let action: String
        let session: String
        let foregroundApp: String?
        let foregroundWindowTitle: String?
    }

    // A successful SSH exit only proves the process returned. Bind both
    // lifecycle acknowledgements to the requested operation and session.
    @discardableResult
    private func requireLifecycleReply(_ spec: RuntimeCommandSpec, action: String, session: String) throws -> LifecycleReply {
        let output = try executor.executeChecked(spec)
        let payload = Self.extractJSONPayload(from: output.stdout)
        let reply = try? JSONDecoder().decode(LifecycleReply.self, from: payload)
        guard let reply, AdapterWorkflow.driverContext(known: true, matching: reply.session == session,
                                                       observed: reply.action == action, ready: reply.ok == true) else {
            throw LiveRuntimeError.ioFailed("Windows agent did not confirm \(action) for this session.")
        }
        return reply
    }

    public func start(options: LiveStartOptions) throws -> LiveSession {
        guard options.launchArgs?.isEmpty != false else {
            throw LiveRuntimeError.invalidInput("Windows runner does not support custom launchArgs during session start.")
        }
        let device = try options.device.map(RuntimeInputSanitizer.validateDeviceIdentifier)
        let rawHost = normalizedRemoteHost(options.host)
        let sshSpec: SSHConnectionSpec?
        var managed: LocalWindowsVMConfig?
        var managedPID: Int32?
        if let rawHost {
            sshSpec = try SSHConnectionSpec.parse(rawHost, explicitPort: options.port, explicitProxyJump: options.proxyJump)
        } else {
            let vmManager = LocalVMManager(executor: executor)
            let vmName = device ?? LocalVMManager.defaultVMName(for: .windows)
            let vmInfo = vmManager.probeWindowsVM(name: vmName)
            let plan = AdapterWorkflow.guestStart(
                provisioned: vmInfo.provisioned, running: vmInfo.state == "running", allowCreate: false
            )
            guard plan != .unavailable else {
                throw LiveRuntimeError.unavailable(
                    "No local Windows 11 ARM64 VM provisioned — run '\(FaberRemediation.command(for: .windows)) --image <Win11_ARM64.iso>' (or pass --host <ssh> for optional remote runner)."
                )
            }
            guard let config = try? LocalWindowsVMConfig.load(name: vmName, root: vmManager.vmRootDirectory),
                  config.accelerator == "hvf", options.proxyJump == nil, options.port == nil || options.port == config.sshPort else {
                throw LiveRuntimeError.invalidInput("The selected Windows guest must use HVF and its configured port.")
            }
            if plan == .start { _ = try vmManager.start(platform: .windows, name: vmName) }
            managedPID = try config.verifiedToolsOwner(vmManager)
            managed = config
            sshSpec = try SSHConnectionSpec.parse("127.0.0.1", explicitPort: config.sshPort, explicitProxyJump: nil)
        }
        let hostLabel = sshSpec?.canonicalHostString ?? "local"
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
            host: managed?.toolsEndpoint().host ?? sshSpec?.host,
            port: sshSpec?.port,
            proxyJump: sshSpec?.proxyJump
        )
        let startReply = try requireLifecycleReply(startSpec, action: "start", session: sessionId)

        var metadata: [String: String] = [
            "transport": "ssh-win-agent",
            "agent": Self.agentExecutable,
            "viewportWidth": "\(width)",
            "viewportHeight": "\(height)",
            "startCommand": startSpec.displayString,
        ]
        if let fgApp = startReply.foregroundApp?.trimmingCharacters(in: .whitespacesAndNewlines), !fgApp.isEmpty {
            metadata["foregroundApp"] = fgApp
        }
        if let fgTitle = startReply.foregroundWindowTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !fgTitle.isEmpty {
            metadata["foregroundWindowTitle"] = fgTitle
        }
        if let managedPID {
            metadata["vmPID"] = String(managedPID)
            metadata["vmName"] = managed?.vmName
            metadata["sshUser"] = managed?.sshUser
        }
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
            device: device ?? metadata["vmName"] ?? hostLabel,
            posture: posture,
            host: hostLabel,
            status: "running",
            startedAt: ISO8601DateFormatter().string(from: Date()),
            metadata: metadata
        )
    }

    public func stop(session: LiveSession) throws -> LiveActionReceipt {
        let conn = try connectionParams(from: session)
        return try stop(sessionId: session.sessionId, host: conn.host, port: conn.port, proxyJump: conn.proxyJump)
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
        try requireLifecycleReply(spec, action: "stop", session: sessionId)
        let detail = "Stopped Windows 11 live session '\(sessionId)' via faber-win-agent.ps1."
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
        let conn = try connectionParams(from: session)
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

        let conn = try connectionParams(from: session)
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
        let conn = try connectionParams(from: session)
        let rawCurrentURL = session?.metadata["currentURL"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentURL: String? = (rawCurrentURL?.isEmpty == false) ? rawCurrentURL : nil
        let explicitProcess = (session?.metadata["bundleId"] ?? session?.metadata["process"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let processName: String? = (explicitProcess?.isEmpty == false)
            ? explicitProcess
            : Self.inferredProcessName(fromDeepLink: currentURL)
        let titleSubstr = session?.metadata["windowTitle"]
        let spec = try buildCaptureCommand(
            process: processName,
            title: titleSubstr,
            host: conn.host,
            port: conn.port,
            proxyJump: conn.proxyJump
        )

        var executedCommands: [String] = [spec.displayString]
        let out: RuntimeCommandOutput
        do {
            out = try executor.executeChecked(spec)
        } catch let initialError as LiveRuntimeError {
            // A guest exit can mean a missing app window. Launch failures and
            // cancellation must not trigger another command.
            guard case .commandFailed = initialError, let currentURL,
                  let navSpec = try? buildNavigateCommand(
                    url: currentURL, fixture: session?.metadata["fixture"],
                    host: conn.host, port: conn.port, proxyJump: conn.proxyJump
                  ) else { throw initialError }
            try Task.checkCancellation()
            executedCommands.append(navSpec.displayString)
            do {
                try executor.executeChecked(navSpec)
            } catch LiveRuntimeError.commandFailed {
                throw initialError
            }
            if activationSettleMilliseconds > 0 {
                // Event-driven 50ms readiness polling bounded by activationSettleMilliseconds.
                let deadline = ContinuousClock.now + .milliseconds(activationSettleMilliseconds)
                var retryOut: RuntimeCommandOutput?
                var lastErr: Error?
                while true {
                    try Task.checkCancellation()
                    executedCommands.append(spec.displayString)
                    do {
                        retryOut = try executor.executeChecked(spec)
                        break
                    } catch let err as LiveRuntimeError {
                        lastErr = err
                        let remaining = ContinuousClock.now.duration(to: deadline)
                        guard case .commandFailed = err, remaining > .zero else { throw err }
                        let stepMs = min(50, max(1, Int(remaining.components.seconds * 1000) + Int(remaining.components.attoseconds / 1_000_000_000_000_000)))
                        Thread.sleep(forTimeInterval: Double(stepMs) / 1000.0)
                    }
                }
                guard let resolved = retryOut else { throw lastErr ?? initialError }
                out = resolved
            } else {
                try Task.checkCancellation()
                executedCommands.append(spec.displayString)
                out = try executor.executeChecked(spec)
            }
        }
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
            commands: executedCommands
        )
    }

    /// Infers a Windows process name from a custom app deep-link scheme (e.g. `mochie://route/auth` -> `mochie`),
    /// returning `nil` for web/shell schemes (`http`, `https`, `file`, `mailto`, `shell`).
    public static func inferredProcessName(fromDeepLink url: String?) -> String? {
        guard let trimmed = url?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let schemeRange = trimmed.range(of: "://") else {
            return nil
        }
        let scheme = String(trimmed[..<schemeRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = scheme.lowercased()
        let ignoredSchemes: Set<String> = ["http", "https", "file", "mailto", "shell", "ms-settings"]
        guard !lower.isEmpty, !ignoredSchemes.contains(lower) else {
            return nil
        }
        return scheme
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

    /// Builds a `RuntimeCommandSpec` executing either `faber-win-agent.ps1` (via PowerShell `-EncodedCommand`)
    /// or a deployed native `faber-win-agent.exe` binary (`agentScriptPath` ending in `.exe`),
    /// either over SSH or locally.
    public func buildAgentCommand(
        args: [String],
        host: String?,
        port: Int? = nil,
        proxyJump: String? = nil
    ) throws -> RuntimeCommandSpec {
        let trimmedCustom = agentScriptPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exePath = trimmedCustom, exePath.lowercased().hasSuffix(".exe") {
            let local = RuntimeCommandSpec(executable: exePath, arguments: args)
            return try SSHCommandBuilder.wrap(local, host: host, port: port, proxyJump: proxyJump).redactingFailures(as: "Windows guest agent")
        }

        let psScript = buildPowerShellScriptInvocation(args: args)
        let encoded = Self.encodePowerShellCommand(psScript)

        if let rawHost = normalizedRemoteHost(host) {
            let target = try SSHConnectionSpec.parse(rawHost, explicitPort: port, explicitProxyJump: proxyJump)
            let remoteCommand = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand \(encoded)"
            return SSHCommandBuilder.wrapRawCommand(remoteCommand, target: target).redactingFailures(as: "Windows guest agent")
        }

        return RuntimeCommandSpec(
            executable: "pwsh",
            arguments: [
                "-NoProfile",
                "-NonInteractive",
                "-ExecutionPolicy", "Bypass",
                "-EncodedCommand", encoded,
            ]
        ).redactingFailures(as: "Windows guest agent")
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
        return SSHCommandBuilder.wrapRawCommand(remoteCommand, target: target).redactingFailures(as: "Windows guest agent")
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
        proxyJump: String? = nil,
        backend: String? = nil
    ) throws -> RuntimeCommandSpec {
        var args = ["capture", "--base64"]
        if let backend, !backend.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args += ["--backend", try RuntimeInputSanitizer.validateDeviceIdentifier(backend)]
        }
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

    public func buildForegroundCommand(
        host: String?,
        port: Int? = nil,
        proxyJump: String? = nil
    ) throws -> RuntimeCommandSpec {
        try buildAgentCommand(args: ["foreground"], host: host, port: port, proxyJump: proxyJump)
    }

    public func foregroundWindow(session: LiveSession) throws -> WindowsForegroundInfo {
        let conn = try connectionParams(from: session)
        return try foregroundWindow(host: conn.host, port: conn.port, proxyJump: conn.proxyJump)
    }

    public func foregroundWindow(
        host: String?,
        port: Int? = nil,
        proxyJump: String? = nil
    ) throws -> WindowsForegroundInfo {
        let spec = try buildForegroundCommand(host: host, port: port, proxyJump: proxyJump)
        let out = try executor.executeChecked(spec)
        return try Self.parseForegroundJSON(out.stdout)
    }

    /// Parses JSON stdout from `faber-win-agent.ps1 foreground`.
    public static func parseForegroundJSON(_ data: Data) throws -> WindowsForegroundInfo {
        let jsonData = extractJSONPayload(from: data)
        do {
            return try JSONDecoder().decode(WindowsForegroundInfo.self, from: jsonData)
        } catch {
            throw LiveRuntimeError.ioFailed("Failed to parse Windows foreground JSON: \(error.localizedDescription)")
        }
    }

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

    private func connectionParams(from session: LiveSession?) throws -> (host: String?, port: Int?, proxyJump: String?) {
        let host = sessionHost(session)
        let port = session?.metadata["port"].flatMap(Int.init)
        let proxyJump = session?.metadata["proxyJump"]
        return (try session?.windowsToolHost(host, port: port, proxyJump: proxyJump) ?? host, port, proxyJump)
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
