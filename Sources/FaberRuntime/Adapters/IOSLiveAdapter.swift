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
        let hostLabel = normalizedHostLabel(host)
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
        var executedCommands: [String] = []
        let targetDevice = try ensureBootedSimulator(
            requestedDevice: options.device,
            host: host,
            commands: &executedCommands
        )

        var metadata: [String: String] = ["simulator": targetDevice]
        if let firstCmd = executedCommands.last {
            metadata["bootCommand"] = firstCmd
        }

        return LiveSession(
            sessionId: "ios-\(UUID().uuidString.prefix(8).lowercased())",
            platform: .ios,
            device: targetDevice,
            posture: options.posture ?? .phone,
            host: hostLabel,
            status: "running",
            startedAt: ISO8601DateFormatter().string(from: Date()),
            metadata: metadata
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
        let host = sessionHost(session)
        var executed: [String] = []
        let device = try ensureBootedSimulator(
            requestedDevice: session?.device,
            host: host,
            commands: &executed
        )

        if let theme {
            let themeSpec = try buildAppearanceCommand(device: device, theme: theme, host: host)
            executed.append(themeSpec.displayString)
            try executor.executeChecked(themeSpec)
        }

        let openSpec = try buildOpenURLCommand(device: device, url: deepLink, host: host)
        executed.append(openSpec.displayString)
        try executor.executeChecked(openSpec)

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
        let host = sessionHost(session)

        if case .wait(let ms) = action {
            return executeWaitAction(milliseconds: ms, session: session, surfaceLabel: "iOS simulator")
        }

        if case .posture(let posture) = action {
            let deviceLabel = (try? resolveDevice(session)) ?? "booted"
            return LiveActionReceipt(
                ok: true,
                platform: .ios,
                sessionId: session?.sessionId,
                action: "posture",
                detail: "Recorded iOS/iPadOS posture '\(posture.rawValue)' on '\(deviceLabel)'.",
                commands: []
            )
        }

        var commands: [String] = []
        let device = try ensureBootedSimulator(
            requestedDevice: session?.device,
            host: host,
            commands: &commands
        )
        let spec = try buildIDBInputCommand(device: device, action: action, host: host)
        commands.append(spec.displayString)
        try executor.executeChecked(spec)
        return LiveActionReceipt(
            ok: true,
            platform: .ios,
            sessionId: session?.sessionId,
            action: action.actionName,
            detail: "Executed iOS '\(action.actionName)' via idb on '\(device)'.",
            commands: commands
        )
    }

    public func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
        let host = sessionHost(session)
        var commands: [String] = []
        let device = try ensureBootedSimulator(
            requestedDevice: session?.device,
            host: host,
            commands: &commands
        )
        let outURL = URL(fileURLWithPath: outputPath)
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        if let host {
            // Stream PNG directly over SSH stdout (`xcrun simctl io <dev> screenshot -`) to avoid leaving remote temp files.
            let spec = try buildScreenshotCommand(device: device, outputPath: "-", host: host)
            commands.append(spec.displayString)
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
                commands: commands,
                note: "Captured iOS simulator '\(device)' over SSH '\(host)'."
            )
        }

        let spec = try buildScreenshotCommand(device: device, outputPath: outputPath, host: nil)
        commands.append(spec.displayString)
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
            commands: commands,
            note: "Captured iOS simulator '\(device)'."
        )
    }

    // MARK: - Command Builders (Public for Deterministic Unit Tests)

    public func buildListBootedDevicesCommand(host: String?) throws -> RuntimeCommandSpec {
        let local = RuntimeCommandSpec(executable: "xcrun", arguments: ["simctl", "list", "devices", "booted", "-j"])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildListAvailableDevicesCommand(host: String?) throws -> RuntimeCommandSpec {
        let local = RuntimeCommandSpec(executable: "xcrun", arguments: ["simctl", "list", "devices", "available", "-j"])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildBootCommand(device: String, host: String?) throws -> RuntimeCommandSpec {
        let safeDevice = try RuntimeInputSanitizer.validateDeviceIdentifier(device)
        let local = RuntimeCommandSpec(executable: "xcrun", arguments: ["simctl", "boot", safeDevice])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildBootStatusCommand(device: String, host: String?) throws -> RuntimeCommandSpec {
        let safeDevice = try RuntimeInputSanitizer.validateDeviceIdentifier(device)
        let local = RuntimeCommandSpec(executable: "xcrun", arguments: ["simctl", "bootstatus", safeDevice, "-b"])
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

    public func buildInstallCommand(device: String, appPath: String, host: String?) throws -> RuntimeCommandSpec {
        let safeDevice = try RuntimeInputSanitizer.validateDeviceIdentifier(device)
        let cleanAppPath = try RuntimeInputSanitizer.validateArtifactPath(appPath)
        let local = RuntimeCommandSpec(executable: "xcrun", arguments: ["simctl", "install", safeDevice, cleanAppPath])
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

    // MARK: - Simulator Discovery & Selection Helpers (Public for Unit Tests)

    public struct BootedSimulatorDevice: Equatable, Hashable, Sendable {
        public let udid: String
        public let name: String
        public let state: String
        public let isIPhone: Bool
    }

    /// Parses `xcrun simctl list devices booted -j` output into structured booted simulator records.
    public static func parseBootedSimulators(from data: Data) -> [BootedSimulatorDevice] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let devicesMap = obj["devices"] as? [String: [[String: Any]]] else {
            return []
        }
        var found: [BootedSimulatorDevice] = []
        for (runtimeKey, runtimeDevices) in devicesMap {
            let lowerRuntime = runtimeKey.lowercased()
            let isWatchOrTVOrXR = lowerRuntime.contains("watchos") || lowerRuntime.contains("tvos") || lowerRuntime.contains("xros")
            for dev in runtimeDevices {
                guard let udid = dev["udid"] as? String, !udid.isEmpty else { continue }
                let state = (dev["state"] as? String) ?? "Booted"
                guard state.caseInsensitiveCompare("Shutdown") != .orderedSame else { continue }
                let name = (dev["name"] as? String) ?? udid
                let deviceType = (dev["deviceTypeIdentifier"] as? String) ?? ""
                let isIPhone = !isWatchOrTVOrXR && (
                    deviceType.localizedCaseInsensitiveContains("iPhone") ||
                    name.localizedCaseInsensitiveContains("iPhone")
                )
                found.append(BootedSimulatorDevice(udid: udid, name: name, state: state, isIPhone: isIPhone))
            }
        }
        return found.sorted { lhs, rhs in
            if lhs.isIPhone != rhs.isIPhone { return lhs.isIPhone }
            return lhs.name < rhs.name
        }
    }

    /// Selects the newest available iPhone simulator UDID from `xcrun simctl list devices available -j`.
    public static func selectNewestAvailableIPhoneUDID(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let devicesMap = obj["devices"] as? [String: [[String: Any]]] else {
            return nil
        }

        struct Candidate {
            let udid: String
            let runtimeVersion: [Int]
            let isSpecialtyRuntime: Bool
            let isBooted: Bool
            let isIPhone: Bool
            let isStandardIPhoneName: Bool
            let name: String
            let index: Int
        }

        var candidates: [Candidate] = []
        for (runtimeKey, runtimeDevices) in devicesMap {
            guard let parsedRuntime = parseIOSRuntimeVersion(runtimeKey) else { continue }
            for (idx, dev) in runtimeDevices.enumerated() {
                if let available = dev["isAvailable"] as? Bool, !available { continue }
                guard let udid = dev["udid"] as? String, !udid.isEmpty else { continue }
                let name = (dev["name"] as? String) ?? ""
                let deviceType = (dev["deviceTypeIdentifier"] as? String) ?? ""
                let state = (dev["state"] as? String) ?? ""
                let isIPhone = deviceType.localizedCaseInsensitiveContains("iPhone")
                    || name.localizedCaseInsensitiveContains("iPhone")
                candidates.append(Candidate(
                    udid: udid,
                    runtimeVersion: parsedRuntime.version,
                    isSpecialtyRuntime: parsedRuntime.isSpecialty,
                    isBooted: state.caseInsensitiveCompare("Booted") == .orderedSame,
                    isIPhone: isIPhone,
                    isStandardIPhoneName: name.hasPrefix("iPhone"),
                    name: name,
                    index: idx
                ))
            }
        }

        guard !candidates.isEmpty else { return nil }
        let sorted = candidates.sorted { lhs, rhs in
            if lhs.isIPhone != rhs.isIPhone { return lhs.isIPhone }
            if lhs.isBooted != rhs.isBooted { return lhs.isBooted }
            if lhs.runtimeVersion != rhs.runtimeVersion {
                return compareVersions(lhs.runtimeVersion, rhs.runtimeVersion) > 0
            }
            if lhs.isSpecialtyRuntime != rhs.isSpecialtyRuntime { return !lhs.isSpecialtyRuntime }
            if lhs.isStandardIPhoneName != rhs.isStandardIPhoneName { return lhs.isStandardIPhoneName }
            if lhs.index != rhs.index { return lhs.index < rhs.index }
            return lhs.udid < rhs.udid
        }
        return sorted.first?.udid
    }

    private static func parseIOSRuntimeVersion(_ runtimeKey: String) -> (version: [Int], isSpecialty: Bool)? {
        guard let range = runtimeKey.range(of: "SimRuntime.iOS-", options: .caseInsensitive) else {
            return nil
        }
        let suffix = String(runtimeKey[range.upperBound...])
        let parts = suffix.split(separator: "-")
        var numbers: [Int] = []
        var specialty = false
        for part in parts {
            if !specialty, let num = Int(part) {
                numbers.append(num)
            } else {
                specialty = true
            }
        }
        guard !numbers.isEmpty else { return nil }
        return (numbers, specialty)
    }

    private static func compareVersions(_ a: [Int], _ b: [Int]) -> Int {
        let count = max(a.count, b.count)
        for i in 0..<count {
            let va = i < a.count ? a[i] : 0
            let vb = i < b.count ? b[i] : 0
            if va != vb { return va < vb ? -1 : 1 }
        }
        return 0
    }

    // MARK: - Private Helpers

    /// Ensures a simulator is booted and ready (`boot` + `bootstatus -b`) before capture/navigation.
    private func ensureBootedSimulator(
        requestedDevice: String?,
        host: String?,
        commands: inout [String]
    ) throws -> String {
        let trimmedRequested = requestedDevice?.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitDevice: String? = try {
            guard let trimmedRequested, !trimmedRequested.isEmpty, trimmedRequested != "booted" else {
                return nil
            }
            return try RuntimeInputSanitizer.validateDeviceIdentifier(trimmedRequested)
        }()

        let listBootedSpec = try buildListBootedDevicesCommand(host: host)
        commands.append(listBootedSpec.displayString)
        let bootedOut = try executor.execute(listBootedSpec)
        let bootedDevices = (bootedOut.exitCode == 0) ? Self.parseBootedSimulators(from: bootedOut.stdout) : []

        if let explicitDevice {
            if let alreadyBooted = bootedDevices.first(where: { $0.udid.caseInsensitiveCompare(explicitDevice) == .orderedSame }) {
                if alreadyBooted.state.caseInsensitiveCompare("Booted") != .orderedSame {
                    let statusSpec = try buildBootStatusCommand(device: explicitDevice, host: host)
                    commands.append(statusSpec.displayString)
                    try executor.executeChecked(statusSpec)
                }
                return alreadyBooted.udid
            }
            try bootAndAwait(device: explicitDevice, host: host, commands: &commands)
            return explicitDevice
        }

        if let preferredBooted = bootedDevices.first(where: { $0.isIPhone }) ?? bootedDevices.first {
            if preferredBooted.state.caseInsensitiveCompare("Booted") != .orderedSame {
                let statusSpec = try buildBootStatusCommand(device: preferredBooted.udid, host: host)
                commands.append(statusSpec.displayString)
                try executor.executeChecked(statusSpec)
            }
            return preferredBooted.udid
        }

        // No simulator booted: discover the newest available iPhone UDID and boot it headlessly.
        let listAvailSpec = try buildListAvailableDevicesCommand(host: host)
        commands.append(listAvailSpec.displayString)
        let availOut = try executor.executeChecked(listAvailSpec)
        guard let targetUDID = Self.selectNewestAvailableIPhoneUDID(from: availOut.stdout) else {
            throw LiveRuntimeError.invalidInput(
                "No booted or available iPhone simulator found via 'xcrun simctl list devices available -j' on host '\(host ?? "local")'."
            )
        }
        try bootAndAwait(device: targetUDID, host: host, commands: &commands)
        return targetUDID
    }

    private func bootAndAwait(device: String, host: String?, commands: inout [String]) throws {
        let bootSpec = try buildBootCommand(device: device, host: host)
        commands.append(bootSpec.displayString)
        let bootOut = try executor.execute(bootSpec)
        // simctl boot exits 149 when already booted — treat that as idempotent success.
        if bootOut.exitCode != 0 && !bootOut.stderrString.localizedCaseInsensitiveContains("Booted") {
            throw LiveRuntimeError.commandFailed(
                command: bootSpec.displayString,
                exitCode: bootOut.exitCode,
                stderr: bootOut.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        let statusSpec = try buildBootStatusCommand(device: device, host: host)
        commands.append(statusSpec.displayString)
        try executor.executeChecked(statusSpec)
    }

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
            let spec = try buildListBootedDevicesCommand(host: host)
            let out = try executor.execute(spec)
            guard out.exitCode == 0 else { return [] }
            return Self.parseBootedSimulators(from: out.stdout)
                .map { "\($0.name) (\($0.udid))" }
                .sorted()
        } catch {
            return []
        }
    }

    private func resolveDevice(_ session: LiveSession?) throws -> String {
        guard let dev = session?.device, !dev.isEmpty else { return "booted" }
        return try RuntimeInputSanitizer.validateDeviceIdentifier(dev)
    }
}
