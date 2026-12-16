import Foundation

/// Tier 3 HarmonyOS NEXT live surface adapter using Huawei DevEco Studio headless emulator
/// (`Emulator -start <name> -headLess true -streamOutput true`) and `hdc`
/// (`aa start -U`, `uitest uiInput click/inputText`, `snapshot_display`, dark mode setting),
/// with SSH remote-host delegation (`--host <ssh-alias>`).
public struct HarmonyOSLiveAdapter: LiveSurfaceAdapter {
    public let platform: LivePlatform = .harmony
    public let isImplemented: Bool = true
    public let executor: any RuntimeCommandExecutor
    public let emulatorBootWaitMilliseconds: Int

    public static let defaultEmulatorName = "Huawei_Phone"
    private static let remoteSnapshotPath = "/data/local/tmp/faber-harmony-capture.png"

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        emulatorBootWaitMilliseconds: Int = 2500
    ) {
        self.executor = executor
        self.emulatorBootWaitMilliseconds = max(0, emulatorBootWaitMilliseconds)
    }

    public func probe(host: String?) -> LiveCapabilityStatus {
        let prober = ToolProber(executor: executor)
        let hostLabel = normalizedHostLabel(host)
        let hdcProbe = prober.probeTool("hdc", versionArgs: ["-v"], host: host)
        let emulatorProbe = probeHarmonyEmulator(prober: prober, host: host)

        let hdcTargets = hdcProbe.available ? discoverHDCTargets(host: host) : []
        let emulators = emulatorProbe.available ? discoverEmulators(host: host) : []
        var devices: [String] = hdcTargets
        devices.append(contentsOf: emulators.map { "emulator:\($0)" })

        let note: String = {
            if !hdcProbe.available && !emulatorProbe.available {
                return "Install Huawei DevEco Studio SDK (`hdc` and `Emulator`) or delegate via --host <remote-host>."
            }
            if hdcTargets.isEmpty && emulators.isEmpty {
                return "HDC installed, but no HarmonyOS target or DevEco Emulator connected ('hdc list targets' returned [Empty])."
            }
            if hdcTargets.isEmpty && !emulators.isEmpty {
                return "DevEco Emulator available (\(emulators.joined(separator: ", "))); no HarmonyOS target currently booted ('hdc list targets' empty)."
            }
            if hdcProbe.available && emulatorProbe.available {
                return "DevEco Studio headless Emulator + HDC ready (targets: \(hdcTargets.joined(separator: ", ")))."
            }
            return "HDC ready for connected HarmonyOS NEXT targets (\(hdcTargets.joined(separator: ", ")))."
        }()

        return LiveCapabilityStatus(
            platform: .harmony,
            tier: platform.tier,
            available: !hdcTargets.isEmpty || !emulators.isEmpty,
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
        let posture = options.posture ?? .phone

        let prober = ToolProber(executor: executor)
        let hdcProbe = prober.probeTool("hdc", versionArgs: ["-v"], host: host)
        let emulatorProbe = probeHarmonyEmulator(prober: prober, host: host)
        let hdcTargets = hdcProbe.available ? discoverHDCTargets(host: host) : []

        if let requestedDevice {
            let isConnectedTarget = hdcTargets.contains(requestedDevice)
            if !isConnectedTarget && emulatorProbe.available {
                let startSpec = try buildStartEmulatorCommand(emulatorName: requestedDevice, host: host)
                try executor.executeChecked(startSpec)
                return LiveSession(
                    sessionId: "harmony-\(UUID().uuidString.prefix(8).lowercased())",
                    platform: .harmony,
                    device: requestedDevice,
                    posture: posture,
                    host: hostLabel,
                    status: "running",
                    startedAt: ISO8601DateFormatter().string(from: Date()),
                    metadata: [
                        "emulatorName": requestedDevice,
                        "headless": "true",
                        "streamOutput": "true",
                        "startCommand": startSpec.displayString,
                    ]
                )
            }
            if isConnectedTarget {
                return LiveSession(
                    sessionId: "harmony-\(UUID().uuidString.prefix(8).lowercased())",
                    platform: .harmony,
                    device: requestedDevice,
                    posture: posture,
                    host: hostLabel,
                    status: "running",
                    startedAt: ISO8601DateFormatter().string(from: Date()),
                    metadata: ["target": requestedDevice]
                )
            }
        } else if let connected = hdcTargets.first {
            return LiveSession(
                sessionId: "harmony-\(UUID().uuidString.prefix(8).lowercased())",
                platform: .harmony,
                device: connected,
                posture: posture,
                host: hostLabel,
                status: "running",
                startedAt: ISO8601DateFormatter().string(from: Date()),
                metadata: ["target": connected]
            )
        }

        guard emulatorProbe.available else {
            if !hdcProbe.available {
                throw LiveRuntimeError.missingTool(
                    platform: .harmony,
                    tool: "hdc",
                    detail: "Install Huawei DevEco Studio SDK (`hdc` and `Emulator`) or configure a remote HarmonyOS host in ~/.config/faber/runners.json."
                )
            }
            throw LiveRuntimeError.invalidInput(
                "No HarmonyOS device connected ('hdc list targets' returned [Empty]) and DevEco Emulator is unavailable on '\(hostLabel)'."
            )
        }

        let discoveredEmulators = discoverEmulators(host: host)
        guard let emulatorName = requestedDevice ?? discoveredEmulators.first, !emulatorName.isEmpty else {
            throw LiveRuntimeError.invalidInput(
                "No HarmonyOS device connected ('hdc list targets' empty) and no configured HarmonyOS emulator found ('Emulator -list' empty) on '\(hostLabel)'."
            )
        }
        let startSpec = try buildStartEmulatorCommand(emulatorName: emulatorName, host: host)
        try executor.executeChecked(startSpec)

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
        let prober = ToolProber(executor: executor)
        let emulatorProbe = probeHarmonyEmulator(prober: prober, host: cleanHost)
        if emulatorProbe.available, let emuName = discoverEmulators(host: cleanHost).first {
            let spec = try buildStopEmulatorCommand(emulatorName: emuName, host: cleanHost)
            let out = try executor.execute(spec)
            let note = out.exitCode == 0
                ? "Stopped HarmonyOS NEXT headless emulator session '\(sessionId)' (\(emuName))."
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
        return LiveActionReceipt(
            ok: true,
            platform: .harmony,
            sessionId: sessionId,
            action: "stop",
            detail: "Detached HarmonyOS NEXT live session '\(sessionId)'.",
            commands: []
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
            executed.append(themeSpec.displayString)
            try executor.executeChecked(themeSpec)
        }

        let navSpec = try buildDeepLinkCommand(target: target, url: deepLink, host: host)
        executed.append(navSpec.displayString)
        try executor.executeChecked(navSpec)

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
            return executeWaitAction(milliseconds: ms, session: session, surfaceLabel: "HarmonyOS NEXT surface")
        }

        let spec = try buildInputCommand(target: target, action: action, host: host)
        try executor.executeChecked(spec)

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
        let requestedTarget = try session?.device.map(RuntimeInputSanitizer.validateDeviceIdentifier)
        let host = sessionHost(session)
        let prober = ToolProber(executor: executor)
        let hdcProbe = prober.probeTool("hdc", versionArgs: ["-v"], host: host)
        guard hdcProbe.available else {
            throw LiveRuntimeError.missingTool(
                platform: .harmony,
                tool: "hdc",
                detail: "Install Huawei DevEco Studio SDK (`hdc` and `Emulator`) or configure a remote HarmonyOS host in ~/.config/faber/runners.json."
            )
        }

        var commands: [String] = []
        var activeTargets = discoverHDCTargets(host: host)
        var target = requestedTarget

        if activeTargets.isEmpty {
            let emulatorProbe = probeHarmonyEmulator(prober: prober, host: host)
            let emulators = emulatorProbe.available ? discoverEmulators(host: host) : []
            if emulatorProbe.available,
               let candidateEmulator = session?.metadata["emulatorName"] ?? requestedTarget ?? emulators.first,
               !candidateEmulator.isEmpty {
                let startSpec = try buildStartEmulatorCommand(emulatorName: candidateEmulator, host: host)
                commands.append(startSpec.displayString)
                try executor.executeChecked(startSpec)
                if emulatorBootWaitMilliseconds > 0 {
                    Thread.sleep(forTimeInterval: Double(emulatorBootWaitMilliseconds) / 1000.0)
                }
                activeTargets = discoverHDCTargets(host: host)
                if let firstTarget = activeTargets.first {
                    target = (requestedTarget == candidateEmulator) ? firstTarget : (requestedTarget ?? firstTarget)
                }
            }
            guard !activeTargets.isEmpty else {
                throw LiveRuntimeError.invalidInput(
                    "No HarmonyOS device or running emulator found ('hdc list targets' returned [Empty]) on '\(host ?? "local")'. Connect a HarmonyOS device or boot a DevEco Emulator."
                )
            }
        } else if let requestedTarget, !activeTargets.contains(requestedTarget) && session?.metadata["emulatorName"] == nil {
            target = activeTargets.first
        }

        let snapSpec = try buildSnapshotCommand(target: target, remotePath: Self.remoteSnapshotPath, host: host)
        commands.append(snapSpec.displayString)
        try executor.executeChecked(snapSpec)

        let pullSpec = try buildPullSnapshotCommand(target: target, remotePath: Self.remoteSnapshotPath, host: host)
        commands.append(pullSpec.displayString)
        let pullOut = try executor.executeChecked(pullSpec)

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
            commands: commands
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

    public func buildInstallCommand(target: String?, hapPath: String, host: String?) throws -> RuntimeCommandSpec {
        let cleanPath = try RuntimeInputSanitizer.validateArtifactPath(hapPath)
        return try buildHDCCommand(
            target: target,
            args: ["install", cleanPath],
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
            let clean = try RuntimeInputSanitizer.validateKeyName(name)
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

    /// Probes for Huawei DevEco Studio's `Emulator` binary while rejecting macOS APFS case-insensitive
    /// collisions with Android SDK's lowercase `emulator` binary.
    private func probeHarmonyEmulator(prober: ToolProber, host: String?) -> LiveToolProbe {
        let probe = prober.probeTool("Emulator", versionArgs: ["-version"], host: host)
        guard probe.available else { return probe }
        if let ver = probe.version, ver.localizedCaseInsensitiveContains("android emulator") {
            return LiveToolProbe(tool: "Emulator", available: false)
        }
        if let path = probe.path {
            if path.localizedCaseInsensitiveContains("/android/sdk/") {
                return LiveToolProbe(tool: "Emulator", available: false)
            }
            if host == nil, FileManager.default.fileExists(atPath: path) {
                let canonical = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.canonicalPathKey]).canonicalPath) ?? path
                if URL(fileURLWithPath: canonical).lastPathComponent != "Emulator" {
                    return LiveToolProbe(tool: "Emulator", available: false)
                }
            } else if URL(fileURLWithPath: path).lastPathComponent != "Emulator" {
                return LiveToolProbe(tool: "Emulator", available: false)
            }
        }
        return probe
    }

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
}

/// Backward-compatible alias for callers referencing `HarmonyLiveAdapter`.
public typealias HarmonyLiveAdapter = HarmonyOSLiveAdapter
