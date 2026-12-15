import Foundation

/// Tier 3 HarmonyOS NEXT live surface adapter using Huawei DevEco Studio headless emulator
/// (`Emulator -start <name> -headLess true -streamOutput true`) and `hdc`
/// (`aa start -U`, `uitest uiInput click/inputText`, `snapshot_display`, dark mode setting),
/// with SSH remote-host delegation (`--host <ssh-alias>`).
public struct HarmonyOSLiveAdapter: LiveSurfaceAdapter {
    public let platform: LivePlatform = .harmony
    public let isImplemented: Bool = true
    public let executor: any RuntimeCommandExecutor

    public static let defaultEmulatorName = "Huawei_Phone"
    private static let remoteSnapshotPath = "/data/local/tmp/faber-harmony-capture.png"

    public init(executor: any RuntimeCommandExecutor = ProcessCommandExecutor()) {
        self.executor = executor
    }

    public func probe(host: String?) -> LiveCapabilityStatus {
        let prober = ToolProber(executor: executor)
        let hostLabel = normalizedHostLabel(host)
        let hdcProbe = prober.probeTool("hdc", versionArgs: ["-v"], host: host)
        let emulatorProbe = prober.probeTool("Emulator", versionArgs: ["-version"], host: host)

        var devices: [String] = []
        if hdcProbe.available {
            devices.append(contentsOf: discoverHDCTargets(host: host))
        }
        if emulatorProbe.available {
            devices.append(contentsOf: discoverEmulators(host: host).map { "emulator:\($0)" })
        }

        let note: String = {
            if hdcProbe.available && emulatorProbe.available {
                return "DevEco Studio headless Emulator + HDC ready (supports aa start, uitest uiInput, snapshot_display, and dark mode)."
            }
            if hdcProbe.available {
                return "HDC ready for connected HarmonyOS NEXT targets; install DevEco Studio Emulator for headless AVDs."
            }
            return "Install Huawei DevEco Studio SDK (`hdc` and `Emulator`) or delegate via --host <remote-host>."
        }()

        return LiveCapabilityStatus(
            platform: .harmony,
            tier: platform.tier,
            available: hdcProbe.available || emulatorProbe.available,
            implemented: true,
            host: hostLabel,
            tools: [hdcProbe, emulatorProbe],
            devices: devices,
            notes: note
        )
    }

    public func start(options: LiveStartOptions) throws -> LiveSession {
        let host = normalizedRemoteHost(options.host)
        let hostLabel = try host.map(RuntimeInputSanitizer.validateRemoteHost) ?? "local"
        let requestedDevice = try options.device.map(RuntimeInputSanitizer.validateDeviceIdentifier)
        let emulatorName = requestedDevice ?? Self.defaultEmulatorName
        let posture = options.posture ?? .phone

        let startSpec = try buildStartEmulatorCommand(emulatorName: emulatorName, host: host)
        let startOut = try executor.execute(startSpec)
        if startOut.exitCode != 0 {
            throw LiveRuntimeError.commandFailed(
                command: startSpec.displayString,
                exitCode: startOut.exitCode,
                stderr: startOut.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        let metadata: [String: String] = [
            "emulatorName": emulatorName,
            "headless": "true",
            "streamOutput": "true",
            "startCommand": startSpec.displayString,
        ]

        return LiveSession(
            sessionId: "harmony-\(UUID().uuidString.prefix(8).lowercased())",
            platform: .harmony,
            device: emulatorName,
            posture: posture,
            host: hostLabel,
            status: "running",
            startedAt: ISO8601DateFormatter().string(from: Date()),
            metadata: metadata
        )
    }

    public func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
        let cleanHost = try normalizedRemoteHost(host).map(RuntimeInputSanitizer.validateRemoteHost)
        let spec = try buildStopEmulatorCommand(emulatorName: Self.defaultEmulatorName, host: cleanHost)
        let out = try executor.execute(spec)
        let note = out.exitCode == 0
            ? "Stopped HarmonyOS NEXT headless emulator session '\(sessionId)'."
            : "Detached HarmonyOS NEXT live session '\(sessionId)'."
        return LiveActionReceipt(
            ok: true,
            platform: .harmony,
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
        let target = try session?.device.map(RuntimeInputSanitizer.validateDeviceIdentifier)
        let host = sessionHost(session)
        var executed: [String] = []

        if let theme {
            let themeSpec = try buildThemeCommand(target: target, theme: theme, host: host)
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

        let navSpec = try buildDeepLinkCommand(target: target, url: deepLink, host: host)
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
            platform: .harmony,
            sessionId: session?.sessionId,
            action: "navigate",
            detail: "Opened HarmonyOS NEXT deep link '\(deepLink)' (route=\(route.id)).",
            commands: executed
        )
    }

    public func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
        let target = try session?.device.map(RuntimeInputSanitizer.validateDeviceIdentifier)
        let host = sessionHost(session)

        if case .wait(let ms) = action {
            if ms > 0 {
                Thread.sleep(forTimeInterval: Double(min(ms, 30_000)) / 1000.0)
            }
            return LiveActionReceipt(
                ok: true,
                platform: .harmony,
                sessionId: session?.sessionId,
                action: "wait",
                detail: "Waited \(ms)ms on HarmonyOS NEXT surface.",
                commands: []
            )
        }

        let spec = try buildInputCommand(target: target, action: action, host: host)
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
            platform: .harmony,
            sessionId: session?.sessionId,
            action: action.actionName,
            detail: "Executed HarmonyOS NEXT '\(action.actionName)' command.",
            commands: [spec.displayString]
        )
    }

    public func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
        let target = try session?.device.map(RuntimeInputSanitizer.validateDeviceIdentifier)
        let host = sessionHost(session)
        let snapSpec = try buildSnapshotCommand(target: target, remotePath: Self.remoteSnapshotPath, host: host)
        let snapOut = try executor.execute(snapSpec)
        if snapOut.exitCode != 0 {
            throw LiveRuntimeError.commandFailed(
                command: snapSpec.displayString,
                exitCode: snapOut.exitCode,
                stderr: snapOut.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        let pullSpec = try buildPullSnapshotCommand(target: target, remotePath: Self.remoteSnapshotPath, host: host)
        let pullOut = try executor.execute(pullSpec)
        if pullOut.exitCode != 0 {
            throw LiveRuntimeError.commandFailed(
                command: pullSpec.displayString,
                exitCode: pullOut.exitCode,
                stderr: pullOut.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        let outURL = URL(fileURLWithPath: outputPath)
        do {
            try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try pullOut.stdout.write(to: outURL, options: .atomic)
        } catch {
            throw LiveRuntimeError.ioFailed("Failed writing HarmonyOS NEXT screenshot to '\(outputPath)': \(error.localizedDescription)")
        }

        return LiveCaptureReceipt(
            ok: true,
            platform: .harmony,
            routeId: session?.metadata["routeId"],
            theme: session?.metadata["theme"].flatMap(LiveTheme.parse),
            fixture: session?.metadata["fixture"],
            outputPath: outputPath,
            bytes: pullOut.stdout.count,
            commands: [snapSpec.displayString, pullSpec.displayString]
        )
    }

    // MARK: - Command Builders (Public for Deterministic Unit Tests)

    public func buildStartEmulatorCommand(emulatorName: String, host: String?) throws -> RuntimeCommandSpec {
        let safeName = try RuntimeInputSanitizer.validateDeviceIdentifier(emulatorName)
        let local = RuntimeCommandSpec(
            executable: "Emulator",
            arguments: ["-start", safeName, "-headLess", "true", "-streamOutput", "true"]
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildStopEmulatorCommand(emulatorName: String, host: String?) throws -> RuntimeCommandSpec {
        let safeName = try RuntimeInputSanitizer.validateDeviceIdentifier(emulatorName)
        let local = RuntimeCommandSpec(
            executable: "Emulator",
            arguments: ["-stop", safeName]
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildHDCCommand(target: String?, args: [String], host: String?) throws -> RuntimeCommandSpec {
        var fullArgs: [String] = []
        if let target, !target.isEmpty {
            let safeTarget = try RuntimeInputSanitizer.validateDeviceIdentifier(target)
            fullArgs += ["-t", safeTarget]
        }
        fullArgs.append(contentsOf: args)
        let local = RuntimeCommandSpec(executable: "hdc", arguments: fullArgs)
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildDeepLinkCommand(target: String?, url: String, host: String?) throws -> RuntimeCommandSpec {
        let safeURL = try RuntimeInputSanitizer.validateDeepLink(url)
        return try buildHDCCommand(
            target: target,
            args: ["shell", "aa", "start", "-U", safeURL],
            host: host
        )
    }

    public func buildThemeCommand(target: String?, theme: LiveTheme, host: String?) throws -> RuntimeCommandSpec {
        let modeValue = theme == .dark ? "dark" : "light"
        return try buildHDCCommand(
            target: target,
            args: ["shell", "param", "set", "persist.sys.darkmode", modeValue],
            host: host
        )
    }

    public func buildInputCommand(target: String?, action: LiveInputAction, host: String?) throws -> RuntimeCommandSpec {
        switch action {
        case .tap(let x, let y, _):
            guard let x, let y else {
                throw LiveRuntimeError.invalidInput("HarmonyOS tap requires numeric --x and --y coordinates.")
            }
            return try buildHDCCommand(
                target: target,
                args: ["shell", "uitest", "uiInput", "click", "\(Int(x.rounded()))", "\(Int(y.rounded()))"],
                host: host
            )
        case .type(let text, _):
            let clean = try RuntimeInputSanitizer.validateTextInput(text)
            return try buildHDCCommand(
                target: target,
                args: ["shell", "uitest", "uiInput", "inputText", "0", "0", clean],
                host: host
            )
        case .key(let name):
            let clean = try RuntimeInputSanitizer.validateTextInput(name)
            return try buildHDCCommand(
                target: target,
                args: ["shell", "uitest", "uiInput", "keyEvent", clean],
                host: host
            )
        case .swipe(let x1, let y1, let x2, let y2, let durationMs):
            var args = [
                "shell", "uitest", "uiInput", "swipe",
                "\(Int(x1.rounded()))", "\(Int(y1.rounded()))",
                "\(Int(x2.rounded()))", "\(Int(y2.rounded()))",
            ]
            if let durationMs {
                let speed = max(200, min(40_000, durationMs))
                args.append("\(speed)")
            }
            return try buildHDCCommand(target: target, args: args, host: host)
        case .posture(let posture):
            let foldMode: String = switch posture {
            case .phone, .folded: "2"
            case .halfOpen: "3"
            case .unfolded, .tablet, .desktop: "1"
            }
            return try buildHDCCommand(
                target: target,
                args: ["shell", "hidumper", "-s", "DisplayManagerService", "-a", "-foldmode", foldMode],
                host: host
            )
        case .wait:
            throw LiveRuntimeError.invalidInput("Wait action is handled natively without HDC.")
        }
    }

    public func buildSnapshotCommand(target: String?, remotePath: String, host: String?) throws -> RuntimeCommandSpec {
        try buildHDCCommand(
            target: target,
            args: ["shell", "snapshot_display", "-f", remotePath],
            host: host
        )
    }

    public func buildPullSnapshotCommand(target: String?, remotePath: String, host: String?) throws -> RuntimeCommandSpec {
        try buildHDCCommand(
            target: target,
            args: ["shell", "cat", remotePath],
            host: host
        )
    }

    // MARK: - Private Helpers

    private func discoverHDCTargets(host: String?) -> [String] {
        do {
            let spec = try buildHDCCommand(target: nil, args: ["list", "targets"], host: host)
            let out = try executor.execute(spec)
            guard out.exitCode == 0 else { return [] }
            return out.stdoutString
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0 != "[Empty]" }
        } catch {
            return []
        }
    }

    private func discoverEmulators(host: String?) -> [String] {
        do {
            let spec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: "Emulator", arguments: ["-list"]),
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

    private func normalizedHostLabel(_ host: String?) -> String {
        normalizedRemoteHost(host) ?? "local"
    }

    private func sessionHost(_ session: LiveSession?) -> String? {
        normalizedRemoteHost(session?.host)
    }
}

/// Backward-compatible alias for callers referencing `HarmonyLiveAdapter`.
public typealias HarmonyLiveAdapter = HarmonyOSLiveAdapter
