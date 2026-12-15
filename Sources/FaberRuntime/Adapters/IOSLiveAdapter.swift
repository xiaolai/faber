import Foundation

/// Tier 1 iOS / iPadOS Simulator live surface adapter using `xcrun simctl` (+ `idb` when present),
/// with graceful SSH remote-host delegation (`--host <ssh-alias>`) so Caesar's active Mac stays untouched.
public struct IOSLiveAdapter: LiveSurfaceAdapter {
    public let platform: LivePlatform = .ios
    public let isImplemented: Bool = true
    public let executor: any RuntimeCommandExecutor

    public init(executor: any RuntimeCommandExecutor = ProcessCommandExecutor()) {
        self.executor = executor
    }

    public func probe(host: String?) -> LiveCapabilityStatus {
        let prober = ToolProber(executor: executor)
        let hostLabel = host?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? host! : "local"
        let simctlProbe = probeSimctl(host: host)
        let idbProbe = prober.probeTool("idb", versionArgs: ["--version"], host: host)
        let devices = simctlProbe.available ? discoverSimulators(host: host) : []
        let note: String = {
            if !simctlProbe.available {
                return "Install Xcode Command Line Tools / CoreSimulator (or specify --host <remote-mac>)."
            }
            if idbProbe.available {
                return "CoreSimulator (simctl) + idb HID input ready."
            }
            return "CoreSimulator (simctl) ready for boot/route/appearance/screenshot; install `idb` for tap/type input."
        }()
        return LiveCapabilityStatus(
            platform: .ios,
            tier: platform.tier,
            available: simctlProbe.available,
            implemented: true,
            host: hostLabel,
            tools: [simctlProbe, idbProbe],
            devices: devices,
            notes: note
        )
    }

    public func start(options: LiveStartOptions) throws -> LiveSession {
        let host = normalizedRemoteHost(options.host)
        let hostLabel = try host.map(RuntimeInputSanitizer.validateRemoteHost) ?? "local"
        let targetDevice = try options.device.map(RuntimeInputSanitizer.validateDeviceIdentifier) ?? "booted"

        if targetDevice != "booted" {
            let bootSpec = try buildBootCommand(device: targetDevice, host: host)
            let out = try executor.execute(bootSpec)
            // simctl boot exits 149 when already booted — treat that as idempotent success.
            if out.exitCode != 0 && !out.stderrString.localizedCaseInsensitiveContains("Booted") {
                throw LiveRuntimeError.commandFailed(
                    command: bootSpec.displayString,
                    exitCode: out.exitCode,
                    stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
        }

        return LiveSession(
            sessionId: "ios-\(UUID().uuidString.prefix(8).lowercased())",
            platform: .ios,
            device: targetDevice,
            posture: options.posture ?? .phone,
            host: hostLabel,
            status: "running",
            startedAt: ISO8601DateFormatter().string(from: Date()),
            metadata: ["simulator": targetDevice]
        )
    }

    public func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
        let cleanHost = try normalizedRemoteHost(host).map(RuntimeInputSanitizer.validateRemoteHost)
        let spec = try buildShutdownCommand(device: "booted", host: cleanHost)
        let out = try executor.execute(spec)
        if out.exitCode != 0 && !out.stderrString.localizedCaseInsensitiveContains("Shutdown") {
            throw LiveRuntimeError.commandFailed(
                command: spec.displayString,
                exitCode: out.exitCode,
                stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return LiveActionReceipt(
            ok: true,
            platform: .ios,
            sessionId: sessionId,
            action: "stop",
            detail: "Stopped iOS Simulator session '\(sessionId)'.",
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
        let device = try resolveDevice(session)
        let host = sessionHost(session)
        var executed: [String] = []

        if let theme {
            let themeSpec = try buildAppearanceCommand(device: device, theme: theme, host: host)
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

        let openSpec = try buildOpenURLCommand(device: device, url: deepLink, host: host)
        let openOut = try executor.execute(openSpec)
        executed.append(openSpec.displayString)
        if openOut.exitCode != 0 {
            throw LiveRuntimeError.commandFailed(
                command: openSpec.displayString,
                exitCode: openOut.exitCode,
                stderr: openOut.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        return LiveActionReceipt(
            ok: true,
            platform: .ios,
            sessionId: session?.sessionId,
            action: "navigate",
            detail: "Opened '\(deepLink)' on iOS simulator '\(device)' (route=\(route.id)).",
            commands: executed
        )
    }

    public func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
        let device = try resolveDevice(session)
        let host = sessionHost(session)

        if case .wait(let ms) = action {
            if ms > 0 {
                Thread.sleep(forTimeInterval: Double(min(ms, 30_000)) / 1000.0)
            }
            return LiveActionReceipt(
                ok: true,
                platform: .ios,
                sessionId: session?.sessionId,
                action: "wait",
                detail: "Waited \(ms)ms on iOS simulator.",
                commands: []
            )
        }

        if case .posture(let posture) = action {
            return LiveActionReceipt(
                ok: true,
                platform: .ios,
                sessionId: session?.sessionId,
                action: "posture",
                detail: "Recorded iOS/iPadOS posture '\(posture.rawValue)' on '\(device)'.",
                commands: []
            )
        }

        let spec = try buildIDBInputCommand(device: device, action: action, host: host)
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
            platform: .ios,
            sessionId: session?.sessionId,
            action: action.actionName,
            detail: "Executed iOS '\(action.actionName)' via idb on '\(device)'.",
            commands: [spec.displayString]
        )
    }

    public func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
        let device = try resolveDevice(session)
        let host = sessionHost(session)
        let outURL = URL(fileURLWithPath: outputPath)
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        if let host {
            // Stream PNG directly over SSH stdout (`xcrun simctl io <dev> screenshot -`) to avoid leaving remote temp files.
            let spec = try buildScreenshotCommand(device: device, outputPath: "-", host: host)
            let out = try executor.execute(spec)
            if out.exitCode != 0 {
                throw LiveRuntimeError.commandFailed(
                    command: spec.displayString,
                    exitCode: out.exitCode,
                    stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
            do {
                try out.stdout.write(to: outURL, options: .atomic)
            } catch {
                throw LiveRuntimeError.ioFailed("Failed writing remote iOS screenshot to '\(outputPath)': \(error.localizedDescription)")
            }
            return LiveCaptureReceipt(
                ok: true,
                platform: .ios,
                routeId: session?.metadata["routeId"],
                theme: session?.metadata["theme"].flatMap(LiveTheme.parse),
                fixture: session?.metadata["fixture"],
                outputPath: outputPath,
                bytes: out.stdout.count,
                commands: [spec.displayString]
            )
        }

        let spec = try buildScreenshotCommand(device: device, outputPath: outputPath, host: nil)
        let out = try executor.execute(spec)
        if out.exitCode != 0 {
            throw LiveRuntimeError.commandFailed(
                command: spec.displayString,
                exitCode: out.exitCode,
                stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: outputPath)
        let bytes = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        return LiveCaptureReceipt(
            ok: true,
            platform: .ios,
            routeId: session?.metadata["routeId"],
            theme: session?.metadata["theme"].flatMap(LiveTheme.parse),
            fixture: session?.metadata["fixture"],
            outputPath: outputPath,
            bytes: bytes,
            commands: [spec.displayString]
        )
    }

    // MARK: - Command Builders (Public for Deterministic Unit Tests)

    public func buildBootCommand(device: String, host: String?) throws -> RuntimeCommandSpec {
        let safeDevice = try RuntimeInputSanitizer.validateDeviceIdentifier(device)
        let local = RuntimeCommandSpec(executable: "xcrun", arguments: ["simctl", "boot", safeDevice])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildShutdownCommand(device: String, host: String?) throws -> RuntimeCommandSpec {
        let safeDevice = try RuntimeInputSanitizer.validateDeviceIdentifier(device)
        let local = RuntimeCommandSpec(executable: "xcrun", arguments: ["simctl", "shutdown", safeDevice])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildAppearanceCommand(device: String, theme: LiveTheme, host: String?) throws -> RuntimeCommandSpec {
        let safeDevice = try RuntimeInputSanitizer.validateDeviceIdentifier(device)
        let local = RuntimeCommandSpec(executable: "xcrun", arguments: ["simctl", "ui", safeDevice, "appearance", theme.rawValue])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildOpenURLCommand(device: String, url: String, host: String?) throws -> RuntimeCommandSpec {
        let safeDevice = try RuntimeInputSanitizer.validateDeviceIdentifier(device)
        let safeURL = try RuntimeInputSanitizer.validateDeepLink(url)
        let local = RuntimeCommandSpec(executable: "xcrun", arguments: ["simctl", "openurl", safeDevice, safeURL])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildScreenshotCommand(device: String, outputPath: String, host: String?) throws -> RuntimeCommandSpec {
        let safeDevice = try RuntimeInputSanitizer.validateDeviceIdentifier(device)
        let local = RuntimeCommandSpec(executable: "xcrun", arguments: ["simctl", "io", safeDevice, "screenshot", outputPath])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildIDBInputCommand(device: String, action: LiveInputAction, host: String?) throws -> RuntimeCommandSpec {
        let safeDevice = try RuntimeInputSanitizer.validateDeviceIdentifier(device)
        var args = ["ui"]
        switch action {
        case .tap(let x, let y, _):
            guard let x, let y else {
                throw LiveRuntimeError.invalidInput("iOS idb tap requires numeric --x and --y coordinates.")
            }
            args += ["tap", "\(Int(x.rounded()))", "\(Int(y.rounded()))"]
        case .type(let text, _):
            let clean = try RuntimeInputSanitizer.validateTextInput(text)
            args += ["text", clean]
        case .key(let name):
            let clean = try RuntimeInputSanitizer.validateTextInput(name)
            args += ["key", clean]
        case .swipe(let x1, let y1, let x2, let y2, _):
            args += [
                "swipe",
                "\(Int(x1.rounded()))", "\(Int(y1.rounded()))",
                "\(Int(x2.rounded()))", "\(Int(y2.rounded()))",
            ]
        case .posture, .wait:
            throw LiveRuntimeError.invalidInput("Action '\(action.actionName)' is not an idb HID command.")
        }
        if safeDevice != "booted" {
            args += ["--udid", safeDevice]
        }
        let local = RuntimeCommandSpec(executable: "idb", arguments: args)
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    // MARK: - Private Helpers

    private func probeSimctl(host: String?) -> LiveToolProbe {
        do {
            let spec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: "xcrun", arguments: ["--find", "simctl"]),
                host: host
            )
            let out = try executor.execute(spec)
            let path = out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard out.exitCode == 0, !path.isEmpty else {
                return LiveToolProbe(tool: "xcrun simctl", available: false)
            }
            return LiveToolProbe(tool: "xcrun simctl", available: true, path: path)
        } catch {
            return LiveToolProbe(tool: "xcrun simctl", available: false)
        }
    }

    private func discoverSimulators(host: String?) -> [String] {
        do {
            let spec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: "xcrun", arguments: ["simctl", "list", "devices", "booted", "-j"]),
                host: host
            )
            let out = try executor.execute(spec)
            guard out.exitCode == 0,
                  let obj = try? JSONSerialization.jsonObject(with: out.stdout) as? [String: Any],
                  let devicesMap = obj["devices"] as? [String: [[String: Any]]] else {
                return []
            }
            var found: [String] = []
            for runtimeDevices in devicesMap.values {
                for dev in runtimeDevices {
                    if let name = dev["name"] as? String, let udid = dev["udid"] as? String {
                        found.append("\(name) (\(udid))")
                    }
                }
            }
            return found.sorted()
        } catch {
            return []
        }
    }

    private func resolveDevice(_ session: LiveSession?) throws -> String {
        guard let dev = session?.device, !dev.isEmpty else { return "booted" }
        return try RuntimeInputSanitizer.validateDeviceIdentifier(dev)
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
