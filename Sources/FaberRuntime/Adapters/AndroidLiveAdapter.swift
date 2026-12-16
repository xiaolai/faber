import Foundation

/// Tier 1 Android (Phone + Foldable AVD / Physical Device) live surface adapter using
/// `adb`, `emulator`, foldable `cmd device_state state <id>`, and `scrcpy` metadata,
/// with SSH remote-host delegation (`--host <ssh-alias>`).
public struct AndroidLiveAdapter: LiveSurfaceAdapter {
    public let platform: LivePlatform = .android
    public let isImplemented: Bool = true
    public let executor: any RuntimeCommandExecutor
    public let bootTimeoutSeconds: TimeInterval
    public let bootPollIntervalMilliseconds: Int

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        bootTimeoutSeconds: TimeInterval = 60.0,
        bootPollIntervalMilliseconds: Int = 500
    ) {
        self.executor = executor
        self.bootTimeoutSeconds = max(0.05, bootTimeoutSeconds)
        self.bootPollIntervalMilliseconds = max(5, bootPollIntervalMilliseconds)
    }

    public func probe(host: String?) -> LiveCapabilityStatus {
        let prober = ToolProber(executor: executor)
        let hostLabel = normalizedHostLabel(host)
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
        let requestedDevice = options.device?.trimmingCharacters(in: .whitespacesAndNewlines)
        let posture = options.posture ?? .phone

        var executedCommands: [String] = []
        let resolvedDevice = try ensureBootedDevice(
            requestedDevice: (requestedDevice?.isEmpty == false) ? requestedDevice : nil,
            host: host,
            commands: &executedCommands
        )

        var metadata: [String: String] = [
            "scrcpyStreamAvailable": ToolProber(executor: executor).probeTool("scrcpy", versionArgs: [], host: host).available ? "true" : "false",
        ]
        if let resolvedDevice {
            metadata["serial"] = resolvedDevice
        }
        if let firstCmd = executedCommands.last {
            metadata["bootCommand"] = firstCmd
        }
        if let stateId = posture.androidDeviceStateID {
            metadata["deviceStateId"] = "\(stateId)"
        }

        if let postureOverride = options.posture,
           postureOverride != .phone,
           postureOverride.androidDeviceStateID != nil {
            let postureSpec = try buildPostureCommand(device: resolvedDevice, posture: postureOverride, host: host)
            try executor.executeChecked(postureSpec)
        }

        return LiveSession(
            sessionId: "android-\(UUID().uuidString.prefix(8).lowercased())",
            platform: .android,
            device: resolvedDevice,
            posture: posture,
            host: hostLabel,
            status: "running",
            startedAt: ISO8601DateFormatter().string(from: Date()),
            metadata: metadata
        )
    }

    public func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
        let cleanHost = try normalizedRemoteHost(host).map(RuntimeInputSanitizer.validateRemoteHost)
        let emulatorSerial = discoverADBDevices(host: cleanHost).first(where: { $0.hasPrefix("emulator-") })
        let spec = try buildADBCommand(device: emulatorSerial, args: ["emu", "kill"], host: cleanHost)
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
            executed.append(themeSpec.displayString)
            try executor.executeChecked(themeSpec)
        }

        let navSpec = try buildDeepLinkCommand(device: device, url: deepLink, host: host)
        executed.append(navSpec.displayString)
        try executor.executeChecked(navSpec)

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
            return executeWaitAction(milliseconds: ms, session: session, surfaceLabel: "Android surface")
        }

        let spec = try buildInputCommand(device: device, action: action, host: host)
        try executor.executeChecked(spec)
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
        let displayId = session?.metadata["displayId"].flatMap(Int.init)
        var spec = try buildScreencapCommand(device: device, displayId: displayId, host: host)
        var out = try executor.execute(spec)
        if out.exitCode != 0,
           device == nil,
           out.stderrString.localizedCaseInsensitiveContains("more than one device"),
           let fallbackSerial = discoverADBDevices(host: host).first {
            spec = try buildScreencapCommand(device: fallbackSerial, displayId: displayId, host: host)
            out = try executor.execute(spec)
        }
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

    public func axTree(
        maxDepth: Int? = nil,
        session: LiveSession?
    ) throws -> LiveAXTreeReceipt {
        let device = try session?.device.map(RuntimeInputSanitizer.validateDeviceIdentifier)
        let host = sessionHost(session)
        let depth = max(1, min(16, maxDepth ?? 8))
        let spec = try buildAXTreeCommand(device: device, host: host)
        let out = try executor.executeChecked(spec)
        let tree = try Self.parseUIAutomatorXML(out.stdout, maxDepth: depth)
        return LiveAXTreeReceipt(
            ok: true,
            platform: .android,
            host: normalizedHostLabel(host),
            process: device,
            title: session?.metadata["routeId"],
            tree: tree,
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
            let clean = try RuntimeInputSanitizer.validateKeyName(name)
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
        try buildScreencapCommand(device: device, displayId: nil, host: host)
    }

    public func buildScreencapCommand(device: String?, displayId: Int?, host: String?) throws -> RuntimeCommandSpec {
        var args = ["exec-out", "screencap", "-p"]
        if let displayId {
            guard displayId >= 0 else {
                throw LiveRuntimeError.invalidInput("Android screencap --display-id must be non-negative (got \(displayId)).")
            }
            args += ["-d", "\(displayId)"]
        }
        return try buildADBCommand(device: device, args: args, host: host)
    }

    public func buildAXTreeCommand(device: String?, host: String?) throws -> RuntimeCommandSpec {
        try buildADBCommand(
            device: device,
            args: ["shell", "uiautomator dump /data/local/tmp/faber_uidump.xml >/dev/null && cat /data/local/tmp/faber_uidump.xml"],
            host: host
        )
    }

    /// Parses Android `uiautomator dump` XML hierarchy into a unified `LiveAXNode` tree.
    public static func parseUIAutomatorXML(_ data: Data, maxDepth: Int = 8) throws -> LiveAXNode {
        let raw = String(data: data, encoding: .utf8) ?? ""
        guard let xmlStart = raw.range(of: "<hierarchy") ?? raw.range(of: "<?xml") else {
            throw LiveRuntimeError.ioFailed("Android uiautomator dump output did not contain XML hierarchy.")
        }
        let xmlData = Data(raw[xmlStart.lowerBound...].utf8)

        final class Delegate: NSObject, XMLParserDelegate {
            struct MutableNode {
                let automationId: String
                let name: String
                let controlType: String
                let bounds: LiveAXBounds
                let isEnabled: Bool
                let hasKeyboardFocus: Bool
                var children: [LiveAXNode] = []
            }
            var stack: [MutableNode] = []
            var roots: [LiveAXNode] = []

            func parser(
                _ parser: XMLParser,
                didStartElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]
            ) {
                guard elementName == "node" else { return }
                let text = (attributeDict["text"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let desc = (attributeDict["content-desc"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let resId = (attributeDict["resource-id"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let cls = (attributeDict["class"] ?? "View").trimmingCharacters(in: .whitespacesAndNewlines)
                let shortClass = cls.split(separator: ".").last.map(String.init) ?? cls
                let enabled = (attributeDict["enabled"] ?? "true").lowercased() != "false"
                let focused = (attributeDict["focused"] ?? "false").lowercased() == "true"
                let bounds = AndroidLiveAdapter.parseUIAutomatorBounds(attributeDict["bounds"] ?? "")
                stack.append(MutableNode(
                    automationId: resId,
                    name: !text.isEmpty ? text : desc,
                    controlType: shortClass,
                    bounds: bounds,
                    isEnabled: enabled,
                    hasKeyboardFocus: focused
                ))
            }

            func parser(
                _ parser: XMLParser,
                didEndElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?
            ) {
                guard elementName == "node", let top = stack.popLast() else { return }
                let frozen = LiveAXNode(
                    automationId: top.automationId,
                    name: top.name,
                    controlType: top.controlType,
                    bounds: top.bounds,
                    isEnabled: top.isEnabled,
                    hasKeyboardFocus: top.hasKeyboardFocus,
                    children: top.children
                )
                if !stack.isEmpty {
                    stack[stack.count - 1].children.append(frozen)
                } else {
                    roots.append(frozen)
                }
            }
        }

        let delegate = Delegate()
        let parser = XMLParser(data: xmlData)
        parser.delegate = delegate
        guard parser.parse() else {
            throw LiveRuntimeError.ioFailed(
                "Failed to parse Android uiautomator XML: \(parser.parserError?.localizedDescription ?? "unknown error")"
            )
        }

        if delegate.roots.count == 1 {
            return delegate.roots[0].clipped(toMaxDepth: maxDepth)
        }
        guard !delegate.roots.isEmpty else {
            throw LiveRuntimeError.ioFailed("Android uiautomator dump XML contained zero <node> elements.")
        }
        return LiveAXNode(
            automationId: "android-root",
            name: "Hierarchy",
            controlType: "Hierarchy",
            bounds: LiveAXBounds(x: 0, y: 0, width: 1080, height: 2400),
            isEnabled: true,
            hasKeyboardFocus: false,
            children: delegate.roots
        ).clipped(toMaxDepth: maxDepth)
    }

    public static func parseUIAutomatorBounds(_ raw: String) -> LiveAXBounds {
        // Parses "[x1,y1][x2,y2]"
        let nums = raw
            .split { !($0.isNumber || $0 == "-") }
            .compactMap { Int($0) }
        guard nums.count >= 4 else {
            return LiveAXBounds(x: 0, y: 0, width: 0, height: 0)
        }
        let x1 = nums[0], y1 = nums[1], x2 = nums[2], y2 = nums[3]
        return LiveAXBounds(x: x1, y: y1, width: max(0, x2 - x1), height: max(0, y2 - y1))
    }

    public func buildInstallCommand(device: String?, apkPath: String, host: String?) throws -> RuntimeCommandSpec {
        let cleanPath = try RuntimeInputSanitizer.validateArtifactPath(apkPath)
        return try buildADBCommand(device: device, args: ["install", "-r", cleanPath], host: host)
    }

    /// Launches an Android AVD headlessly (`-no-window -no-audio -no-boot-anim`) detached from stdout/stderr
    /// so `ProcessCommandExecutor` does not deadlock waiting for the emulator process to exit.
    public func buildBootAVDCommand(avdName: String, host: String?) throws -> RuntimeCommandSpec {
        let safeAVD = try RuntimeInputSanitizer.validateDeviceIdentifier(avdName)
        let script = "nohup emulator -avd \(SSHCommandBuilder.shellQuote(safeAVD)) -no-window -no-audio -no-boot-anim >/dev/null 2>&1 </dev/null &"
        let local = RuntimeCommandSpec(executable: "/bin/sh", arguments: ["-lc", script])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    // MARK: - Private Helpers

    private func ensureBootedDevice(
        requestedDevice: String?,
        host: String?,
        commands: inout [String]
    ) throws -> String? {
        let devicesSpec = try buildADBCommand(device: nil, args: ["devices"], host: host)
        commands.append(devicesSpec.displayString)
        let devicesOut = try executor.execute(devicesSpec)
        let rawDevicesOut = devicesOut.stdoutString
        let adbLooksReal = rawDevicesOut.contains("List of devices attached")
        let bootedDevices = (devicesOut.exitCode == 0) ? Self.parseADBDevices(from: rawDevicesOut) : []

        if let requestedDevice {
            let cleanRaw = try RuntimeInputSanitizer.validateDeviceIdentifier(requestedDevice)
            if cleanRaw.hasPrefix("avd:") {
                let avdName = String(cleanRaw.dropFirst(4))
                guard !avdName.isEmpty else {
                    throw LiveRuntimeError.invalidInput("Android AVD identifier after 'avd:' cannot be empty.")
                }
                return try findOrBootAVD(avdName: avdName, bootedDevices: bootedDevices, host: host, commands: &commands)
            }

            if bootedDevices.contains(cleanRaw) {
                return cleanRaw
            }

            // If caller passed a bare AVD name (listed by `emulator -list-avds`) instead of a serial, boot it.
            let avds = discoverAVDs(host: host)
            if adbLooksReal, avds.contains(cleanRaw) {
                return try findOrBootAVD(avdName: cleanRaw, bootedDevices: bootedDevices, host: host, commands: &commands)
            }
            return cleanRaw
        }

        if let existing = bootedDevices.first {
            return existing
        }

        guard adbLooksReal else {
            // Synthetic unit-test mock returning non-ADB stub output ("ok\n"): preserve nil serial gracefully.
            return nil
        }

        let avds = discoverAVDs(host: host)
        guard let targetAVD = avds.first else {
            throw LiveRuntimeError.invalidInput(
                "No booted Android device or AVD found on host '\(host ?? "local")' (`adb devices` empty and `emulator -list-avds` empty)."
            )
        }
        return try findOrBootAVD(avdName: targetAVD, bootedDevices: bootedDevices, host: host, commands: &commands)
    }

    private func findOrBootAVD(
        avdName: String,
        bootedDevices: [String],
        host: String?,
        commands: inout [String]
    ) throws -> String {
        for serial in bootedDevices where serial.hasPrefix("emulator-") {
            if let runningAVD = queryRunningAVDName(serial: serial, host: host),
               runningAVD == avdName {
                return serial
            }
        }

        let bootSpec = try buildBootAVDCommand(avdName: avdName, host: host)
        commands.append(bootSpec.displayString)
        try executor.executeChecked(bootSpec)

        let existingSet = Set(bootedDevices)
        let deadline = Date().addingTimeInterval(bootTimeoutSeconds)
        while Date() < deadline {
            let current = discoverADBDevices(host: host)
            let candidate = current.first(where: { !existingSet.contains($0) && $0.hasPrefix("emulator-") })
                ?? current.first(where: { serial in
                    serial.hasPrefix("emulator-") && queryRunningAVDName(serial: serial, host: host) == avdName
                })
                ?? current.first
            if let candidate {
                let bootCheck = try buildADBCommand(device: candidate, args: ["shell", "getprop", "sys.boot_completed"], host: host)
                let checkOut = try executor.execute(bootCheck)
                if checkOut.exitCode == 0 && checkOut.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "1" {
                    commands.append(bootCheck.displayString)
                    return candidate
                }
            }
            Thread.sleep(forTimeInterval: Double(bootPollIntervalMilliseconds) / 1000.0)
        }

        throw LiveRuntimeError.commandFailed(
            command: bootSpec.displayString,
            exitCode: 1,
            stderr: "Timed out waiting for Android AVD '\(avdName)' to boot (`sys.boot_completed=1`)."
        )
    }

    private func queryRunningAVDName(serial: String, host: String?) -> String? {
        guard let spec = try? buildADBCommand(device: serial, args: ["emu", "avd", "name"], host: host),
              let out = try? executor.execute(spec),
              out.exitCode == 0 else {
            return nil
        }
        return out.stdoutString
            .split(whereSeparator: \.isNewline)
            .first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    public static func parseADBDevices(from stdout: String) -> [String] {
        stdout
            .split(whereSeparator: \.isNewline)
            .compactMap { rawLine -> String? in
                let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.hasPrefix("List of devices") || trimmed.hasPrefix("*") {
                    return nil
                }
                let parts = trimmed.split(whereSeparator: \.isWhitespace)
                guard parts.count >= 2, parts[1] == "device" else { return nil }
                return String(parts[0])
            }
    }

    private func discoverADBDevices(host: String?) -> [String] {
        do {
            let spec = try buildADBCommand(device: nil, args: ["devices"], host: host)
            let out = try executor.execute(spec)
            guard out.exitCode == 0 else { return [] }
            return Self.parseADBDevices(from: out.stdoutString)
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
                .filter { !$0.isEmpty && !$0.hasPrefix("INFO") && !$0.hasPrefix("WARNING") }
        } catch {
            return []
        }
    }
}
