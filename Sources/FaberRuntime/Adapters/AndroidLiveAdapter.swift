import Foundation

/// Tier 1 Android (Phone + Foldable AVD / Physical Device) live surface adapter using
/// `adb`, `emulator`, foldable `cmd device_state state <id>`, and `scrcpy` metadata,
/// with SSH remote-host delegation (`--host <ssh-alias>`).
public struct AndroidLiveAdapter: LiveSurfaceAdapter {
    public let platform: LivePlatform = .android
    public let isImplemented: Bool = true
    public let executor: any RuntimeCommandExecutor

    public init(executor: any RuntimeCommandExecutor = ProcessCommandExecutor()) {
        self.executor = executor
    }

    public func probe(host: String?) -> LiveCapabilityStatus {
        let prober = ToolProber(executor: executor)
        let hostLabel = host?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? host! : "local"
        let adbProbe = prober.probeTool("adb", versionArgs: ["version"], host: host)
        let emulatorProbe = prober.probeTool("emulator", versionArgs: ["-version"], host: host)
        let scrcpyProbe = prober.probeTool("scrcpy", versionArgs: ["--version"], host: host)

        var devices: [String] = []
        if adbProbe.available {
            devices.append(contentsOf: discoverADBDevices(host: host))
        }
        if emulatorProbe.available {
            devices.append(contentsOf: discoverAVDs(host: host).map { "avd:\($0)" })
        }

        let note: String = {
            if adbProbe.available && emulatorProbe.available {
                return "ADB + Android Emulator ready (supports foldable posture transitions and screencap)."
            }
            if adbProbe.available {
                return "ADB ready for physical/connected Android devices; install Android Emulator SDK for headless AVDs."
            }
            return "Install Android platform-tools (`adb`) and ARM64 AVD emulator (or use --host <remote-host>)."
        }()

        return LiveCapabilityStatus(
            platform: .android,
            tier: platform.tier,
            available: adbProbe.available,
            implemented: true,
            host: hostLabel,
            tools: [adbProbe, emulatorProbe, scrcpyProbe],
            devices: devices,
            notes: note
        )
    }

    public func start(options: LiveStartOptions) throws -> LiveSession {
        let host = normalizedRemoteHost(options.host)
        let hostLabel = try host.map(RuntimeInputSanitizer.validateRemoteHost) ?? "local"
        let device = try options.device.map(RuntimeInputSanitizer.validateDeviceIdentifier)
        let posture = options.posture ?? .phone

        var metadata: [String: String] = [
            "scrcpyStreamAvailable": ToolProber(executor: executor).probeTool("scrcpy", versionArgs: [], host: host).available ? "true" : "false",
        ]
        if let device {
            metadata["serial"] = device
        }
        if let stateId = posture.androidDeviceStateID {
            metadata["deviceStateId"] = "\(stateId)"
        }

        if let postureOverride = options.posture {
            let postureSpec = try buildPostureCommand(device: device, posture: postureOverride, host: host)
            let out = try executor.execute(postureSpec)
            if out.exitCode != 0 {
                throw LiveRuntimeError.commandFailed(
                    command: postureSpec.displayString,
                    exitCode: out.exitCode,
                    stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
        }

        return LiveSession(
            sessionId: "android-\(UUID().uuidString.prefix(8).lowercased())",
            platform: .android,
            device: device,
            posture: posture,
            host: hostLabel,
            status: "running",
            startedAt: ISO8601DateFormatter().string(from: Date()),
            metadata: metadata
        )
    }

    public func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
        let cleanHost = try normalizedRemoteHost(host).map(RuntimeInputSanitizer.validateRemoteHost)
        let spec = try buildADBCommand(device: nil, args: ["emu", "kill"], host: cleanHost)
        let out = try executor.execute(spec)
        // Physical devices don't support `emu kill`; detach gracefully.
        let note = out.exitCode == 0
            ? "Stopped Android emulator session '\(sessionId)'."
            : "Detached Android live session '\(sessionId)'."
        return LiveActionReceipt(
            ok: true,
            platform: .android,
            sessionId: sessionId,
            action: "stop",
            detail: note,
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
        let device = try session?.device.map(RuntimeInputSanitizer.validateDeviceIdentifier)
        let host = sessionHost(session)
        var executed: [String] = []

        if let theme {
            let themeSpec = try buildThemeCommand(device: device, theme: theme, host: host)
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

        let navSpec = try buildDeepLinkCommand(device: device, url: deepLink, host: host)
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
            platform: .android,
            sessionId: session?.sessionId,
            action: "navigate",
            detail: "Opened Android deep link '\(deepLink)' (route=\(route.id)).",
            commands: executed
        )
    }

    public func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
        let device = try session?.device.map(RuntimeInputSanitizer.validateDeviceIdentifier)
        let host = sessionHost(session)

        if case .wait(let ms) = action {
            if ms > 0 {
                Thread.sleep(forTimeInterval: Double(min(ms, 30_000)) / 1000.0)
            }
            return LiveActionReceipt(
                ok: true,
                platform: .android,
                sessionId: session?.sessionId,
                action: "wait",
                detail: "Waited \(ms)ms on Android surface.",
                commands: []
            )
        }

        let spec = try buildInputCommand(device: device, action: action, host: host)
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
            platform: .android,
            sessionId: session?.sessionId,
            action: action.actionName,
            detail: "Executed Android '\(action.actionName)' command.",
            commands: [spec.displayString]
        )
    }

    public func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
        let device = try session?.device.map(RuntimeInputSanitizer.validateDeviceIdentifier)
        let host = sessionHost(session)
        let spec = try buildScreencapCommand(device: device, host: host)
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
            throw LiveRuntimeError.ioFailed("Failed writing Android screenshot to '\(outputPath)': \(error.localizedDescription)")
        }

        return LiveCaptureReceipt(
            ok: true,
            platform: .android,
            routeId: session?.metadata["routeId"],
            theme: session?.metadata["theme"].flatMap(LiveTheme.parse),
            fixture: session?.metadata["fixture"],
            outputPath: outputPath,
            bytes: out.stdout.count,
            commands: [spec.displayString]
        )
    }

    // MARK: - Command Builders (Public for Deterministic Unit Tests)

    public func buildADBCommand(device: String?, args: [String], host: String?) throws -> RuntimeCommandSpec {
        var fullArgs: [String] = []
        if let device, !device.isEmpty {
            let safeDevice = try RuntimeInputSanitizer.validateDeviceIdentifier(device)
            fullArgs += ["-s", safeDevice]
        }
        fullArgs.append(contentsOf: args)
        let local = RuntimeCommandSpec(executable: "adb", arguments: fullArgs)
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildDeepLinkCommand(device: String?, url: String, host: String?) throws -> RuntimeCommandSpec {
        let safeURL = try RuntimeInputSanitizer.validateDeepLink(url)
        return try buildADBCommand(
            device: device,
            args: ["shell", "am", "start", "-W", "-a", "android.intent.action.VIEW", "-d", safeURL],
            host: host
        )
    }

    public func buildThemeCommand(device: String?, theme: LiveTheme, host: String?) throws -> RuntimeCommandSpec {
        let nightMode = theme == .dark ? "yes" : "no"
        return try buildADBCommand(
            device: device,
            args: ["shell", "cmd", "uimode", "night", nightMode],
            host: host
        )
    }

    public func buildPostureCommand(device: String?, posture: DevicePosture, host: String?) throws -> RuntimeCommandSpec {
        guard let stateID = posture.androidDeviceStateID else {
            throw LiveRuntimeError.invalidInput(
                "Android foldable posture '\(posture.rawValue)' is unsupported. Valid Android postures: phone, folded, half-open, unfolded."
            )
        }
        return try buildADBCommand(
            device: device,
            args: ["shell", "cmd", "device_state", "state", "\(stateID)"],
            host: host
        )
    }

    public func buildInputCommand(device: String?, action: LiveInputAction, host: String?) throws -> RuntimeCommandSpec {
        switch action {
        case .tap(let x, let y, _):
            guard let x, let y else {
                throw LiveRuntimeError.invalidInput("Android tap requires numeric --x and --y coordinates.")
            }
            return try buildADBCommand(
                device: device,
                args: ["shell", "input", "tap", "\(Int(x.rounded()))", "\(Int(y.rounded()))"],
                host: host
            )
        case .type(let text, _):
            let clean = try RuntimeInputSanitizer.validateTextInput(text)
            let escaped = RuntimeInputSanitizer.escapeForADBInputText(clean)
            return try buildADBCommand(
                device: device,
                args: ["shell", "input", "text", escaped],
                host: host
            )
        case .key(let name):
            let clean = try RuntimeInputSanitizer.validateTextInput(name)
            return try buildADBCommand(
                device: device,
                args: ["shell", "input", "keyevent", clean],
                host: host
            )
        case .swipe(let x1, let y1, let x2, let y2, let durationMs):
            var args = [
                "shell", "input", "swipe",
                "\(Int(x1.rounded()))", "\(Int(y1.rounded()))",
                "\(Int(x2.rounded()))", "\(Int(y2.rounded()))",
            ]
            if let durationMs {
                args.append("\(max(0, durationMs))")
            }
            return try buildADBCommand(device: device, args: args, host: host)
        case .posture(let posture):
            return try buildPostureCommand(device: device, posture: posture, host: host)
        case .wait:
            throw LiveRuntimeError.invalidInput("Wait action is handled natively without ADB.")
        }
    }

    public func buildScreencapCommand(device: String?, host: String?) throws -> RuntimeCommandSpec {
        try buildADBCommand(device: device, args: ["exec-out", "screencap", "-p"], host: host)
    }

    // MARK: - Private Helpers

    private func discoverADBDevices(host: String?) -> [String] {
        do {
            let spec = try buildADBCommand(device: nil, args: ["devices"], host: host)
            let out = try executor.execute(spec)
            guard out.exitCode == 0 else { return [] }
            return out.stdoutString
                .split(whereSeparator: \.isNewline)
                .dropFirst()
                .compactMap { line -> String? in
                    let parts = line.split(whereSeparator: \.isWhitespace)
                    guard parts.count >= 2, parts[1] == "device" else { return nil }
                    return String(parts[0])
                }
        } catch {
            return []
        }
    }

    private func discoverAVDs(host: String?) -> [String] {
        do {
            let spec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: "emulator", arguments: ["-list-avds"]),
                host: host
            )
            let out = try executor.execute(spec)
            guard out.exitCode == 0 else { return [] }
            return out.stdoutString
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        } catch {
            return []
        }
    }

    private func normalizedRemoteHost(_ host: String?) -> String? {
        guard let host else { return nil }
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.isEmpty || trimmed == "local") ? nil : trimmed
    }

    private func sessionHost(_ session: LiveSession?) -> String? {
        normalizedRemoteHost(session?.host)
    }
}
