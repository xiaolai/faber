import FaberProtocol
import Foundation

/// Tier 1 Android (Phone + Foldable AVD / Physical Device) live surface adapter using
/// `adb`, `emulator`, foldable `cmd device_state state <id>`, and `scrcpy` metadata,
/// with SSH remote-host delegation (`--host <ssh-alias>`).
public struct AndroidLiveAdapter: LiveSurfaceAdapter, MobileStartupAdapter {
    public let platform: LivePlatform = .android
    public let isImplemented: Bool = true
    public let executor: any RuntimeCommandExecutor
    public let adbExecutable: String
    public let bootTimeoutSeconds: TimeInterval
    public let bootPollIntervalMilliseconds: Int

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        adbExecutable: String? = nil,
        bootTimeoutSeconds: TimeInterval = 60.0,
        bootPollIntervalMilliseconds: Int = 500
    ) {
        self.executor = executor
        if let adbExecutable {
            self.adbExecutable = adbExecutable
        } else if executor is ProcessCommandExecutor,
                  let sdk = (try? MobileTargetInstallation.load(platform: .android))?.sdkRoot {
            self.adbExecutable = URL(fileURLWithPath: sdk).appending(path: "platform-tools/adb").path
        } else {
            self.adbExecutable = "adb"
        }
        self.bootTimeoutSeconds = max(0.05, bootTimeoutSeconds)
        self.bootPollIntervalMilliseconds = max(5, bootPollIntervalMilliseconds)
    }

    /// Returns `true` when an ADB serial identifies an Android Emulator (`emulator-*`)
    /// rather than a USB/Wi-Fi connected physical phone.
    public static func isEmulatorSerial(_ serial: String) -> Bool {
        serial.wholeMatch(of: /emulator-[1-9][0-9]{0,4}/) != nil &&
            UInt16(serial.dropFirst("emulator-".count)) != nil
    }

    /// Locates the Android SDK `emulator` binary directly so case-insensitive macOS APFS
    /// cannot shadow it with `~/.local/bin/Emulator` (HarmonyOS DevEco Studio Emulator).
    public static func locateLocalAndroidSDKEmulator(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = FaberEnvironment.systemHomeDirectory.path,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String? {
        var candidates: [String] = []
        for key in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] {
            if let root = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !root.isEmpty {
                candidates.append((root as NSString).appendingPathComponent("emulator/emulator"))
            }
        }
        candidates.append((homeDirectory as NSString).appendingPathComponent("Library/Android/sdk/emulator/emulator"))
        candidates.append("/opt/homebrew/share/android-commandlinetools/emulator/emulator")
        candidates.append("/usr/local/share/android-commandlinetools/emulator/emulator")
        return candidates.first(where: isExecutable)
    }

    private func androidEmulatorExecutable(host: String?) -> String {
        if host == nil, executor is ProcessCommandExecutor,
           let sdkEmulator = (try? MobileTargetInstallation.load(platform: .android))?.emulator
                ?? Self.locateLocalAndroidSDKEmulator() {
            return sdkEmulator
        }
        return "emulator"
    }

    private func probeAndroidEmulator(host: String?, prober: ToolProber) -> LiveToolProbe {
        let emuExec = androidEmulatorExecutable(host: host)
        if emuExec != "emulator" {
            let verSpec = RuntimeCommandSpec(executable: emuExec, arguments: ["-version"])
            let verOut = try? executor.execute(verSpec)
            let version = verOut?.stdoutString
                .split(whereSeparator: \.isNewline)
                .first
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            return LiveToolProbe(
                tool: "emulator",
                available: (verOut?.exitCode ?? 1) == 0,
                path: emuExec,
                version: version
            )
        }
        let rawProbe = prober.probeTool("emulator", versionArgs: ["-version"], host: host)
        if let ver = rawProbe.version, ver.localizedCaseInsensitiveContains("HarmonyOS") {
            return LiveToolProbe(
                tool: "emulator",
                available: false,
                path: nil,
                version: "Shadowed by HarmonyOS Emulator on PATH; install Android SDK emulator."
            )
        }
        return rawProbe
    }

    public func probe(host: String?) -> LiveCapabilityStatus {
        let prober = ToolProber(executor: executor)
        let hostLabel = normalizedHostLabel(host)
        let adbProbe = prober.probeTool("adb", versionArgs: ["version"], host: host)
        let emulatorProbe = probeAndroidEmulator(host: host, prober: prober)
        let scrcpyProbe = prober.probeTool("scrcpy", versionArgs: ["--version"], host: host)

        var devices: [String] = []
        var physicalDevices: [String] = []
        if adbProbe.available {
            let adbDevices = discoverADBDevices(host: host)
            devices.append(contentsOf: adbDevices.filter(Self.isEmulatorSerial))
            physicalDevices = adbDevices.filter { !Self.isEmulatorSerial($0) }
        }
        if emulatorProbe.available {
            devices.append(contentsOf: discoverAVDs(host: host).map { "avd:\($0)" })
        }
        // Keep connected physical phones visible at the end of probe output for explicit `--device <serial>` opt-in,
        // while keeping isolated emulators and AVDs first.
        devices.append(contentsOf: physicalDevices)

        let note: String = {
            if adbProbe.available && emulatorProbe.available {
                return "ADB + Android Emulator ready (defaults strictly to isolated AVDs/emulator-*; pass --device <serial> to opt into a physical device)."
            }
            if adbProbe.available {
                return "ADB installed (physical devices require explicit --device <serial>); install Android Emulator SDK for isolated AVDs."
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
        let startup = MobileGuestStartup()
        do { return try start(options: options, startup: startup) }
        catch { throw startup.rollback(error) }
    }

    func start(options: LiveStartOptions, startup: MobileGuestStartup) throws -> LiveSession {
        let host = normalizedRemoteHost(options.host)
        let hostLabel = try host.map(RuntimeInputSanitizer.validateRemoteHost) ?? "local"
        let launchArgs = try options.launchArgs.map(RuntimeInputSanitizer.validateLaunchArguments) ?? []
        let requestedDevice = options.device?.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitPhysical = requestedDevice?.hasPrefix("physical:") == true
        let normalizedRequest: String? = {
            guard let requestedDevice, !requestedDevice.isEmpty else { return nil }
            if explicitPhysical {
                return String(requestedDevice.dropFirst("physical:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return requestedDevice
        }()
        let isPhysicalTarget = explicitPhysical || (normalizedRequest?.contains(":") == true && normalizedRequest?.hasPrefix("avd:") == false)
        let posture = options.posture ?? .phone

        var executedCommands: [String] = []
        let resolvedDevice: String?
        var validatedBundle: String?
        if isPhysicalTarget {
            guard let serial = normalizedRequest, !serial.isEmpty, !Self.isEmulatorSerial(serial), !serial.hasPrefix("avd:") else {
                throw LiveRuntimeError.invalidInput("Cannot bind Android emulator target as a physical device.")
            }
            let safeSerial = try RuntimeInputSanitizer.validateDeviceIdentifier(serial)
            let devicesSpec = try buildADBCommand(device: nil, args: ["devices"], host: host)
            executedCommands.append(devicesSpec.displayString)
            let devicesOut: RuntimeCommandOutput
            do {
                devicesOut = try executor.execute(devicesSpec)
            } catch {
                throw LiveRuntimeError.unavailable(
                    "Cannot verify Android ADB device inventory before attaching physical device '\(safeSerial)': \(error.localizedDescription)"
                )
            }
            let rawDevicesOut = devicesOut.stdoutString
            guard AdapterWorkflow.deviceInventory(success: devicesOut.exitCode == 0, header: rawDevicesOut.hasPrefix("List of devices attached")) else {
                throw LiveRuntimeError.unavailable(
                    "Cannot verify Android ADB device inventory (adb exited \(devicesOut.exitCode))."
                )
            }
            let booted = Self.parseADBDevices(from: rawDevicesOut)
            guard booted.contains(safeSerial) else {
                throw LiveRuntimeError.unavailable("Requested physical Android device '\(safeSerial)' is not connected in 'adb devices'.")
            }
            validatedBundle = try options.bundleId.map(RuntimeInputSanitizer.validateBundleIdentifier)
            if let bundle = validatedBundle {
                try resolveAndLaunchMainActivity(serial: safeSerial, bundle: bundle, host: host, reverifyAVDName: nil, launchArgs: launchArgs)
            } else if !launchArgs.isEmpty {
                throw LiveRuntimeError.invalidInput("Android custom launchArgs require a target bundle identifier.")
            }
            resolvedDevice = safeSerial
        } else {
            guard launchArgs.isEmpty else {
                throw LiveRuntimeError.invalidInput("Android emulator custom launchArgs must be forwarded via launchInstalledApp after boot.")
            }
            resolvedDevice = try ensureBootedDevice(
                requestedDevice: normalizedRequest,
                host: host,
                commands: &executedCommands, startup: startup
            )
        }

        let scrcpy = ToolProber(executor: executor).probeTool("scrcpy", versionArgs: ["--version"], host: host)
        var metadata: [String: String] = [:]
        if isPhysicalTarget {
            metadata["deviceClass"] = "physical"
        }
        metadata["scrcpyVersion"] = scrcpy.version.flatMap(MobileObservationDriver.scrcpyPin)
        metadata["bundleId"] = try validatedBundle ?? options.bundleId.map(RuntimeInputSanitizer.validateBundleIdentifier)
        if host == nil {
            metadata["installationAgent"] = (try? MobileTargetInstallation.load(platform: .android))?.agent
            metadata["adb"] = adbExecutable
        }
        if let resolvedDevice {
            metadata["serial"] = resolvedDevice
            if Self.isEmulatorSerial(resolvedDevice) {
                let boot = try buildADBCommand(device: resolvedDevice, args: ["shell", "getprop", "sys.boot_completed"], host: host)
                guard let avd = queryRunningAVDName(serial: resolvedDevice, host: host),
                      try executor.executeChecked(boot).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "1",
                      requestedDevice?.hasPrefix("avd:") != true || requestedDevice == "avd:" + avd else {
                    throw LiveRuntimeError.ioFailed("Cannot verify the selected AVD name and boot state.")
                }
                metadata["avdName"] = avd
            }
        }
        if let firstCmd = executedCommands.last {
            metadata["bootCommand"] = firstCmd
        }
        if let postureOverride = options.posture,
           postureOverride != .phone,
           postureOverride.androidDeviceStateID != nil {
            let resolvedStateID = resolveDeviceStateID(for: postureOverride, device: resolvedDevice, host: host)
            if let resolvedStateID {
                metadata["deviceStateId"] = "\(resolvedStateID)"
            }
            let postureSpec = try buildPostureCommand(device: resolvedDevice, posture: postureOverride, host: host, stateID: resolvedStateID)
            try executor.executeChecked(postureSpec)
            try verifyPosture(postureOverride, device: resolvedDevice, host: host, expectedStateID: resolvedStateID)
        } else if let stateId = posture.androidDeviceStateID {
            metadata["deviceStateId"] = "\(stateId)"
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
        let devicesSpec = try buildADBCommand(device: nil, args: ["devices"], host: cleanHost)
        let devicesOut = try executor.execute(devicesSpec)
        let rawDevicesOut = devicesOut.stdoutString
        let adbLooksReal = rawDevicesOut.hasPrefix("List of devices attached")
        let bootedDevices = (devicesOut.exitCode == 0) ? Self.parseADBDevices(from: rawDevicesOut) : []
        let emulatorSerial = bootedDevices.first(where: Self.isEmulatorSerial)

        if !adbLooksReal || emulatorSerial == nil || bootedDevices.filter(Self.isEmulatorSerial).count != 1 {
            // Never run bare `adb emu kill` without an emulator serial (it could target a connected physical phone).
            return LiveActionReceipt(
                ok: true,
                platform: .android,
                sessionId: sessionId,
                action: "stop",
                detail: "Detached Android live session '\(sessionId)' (no running Android emulator to stop).",
                commands: []
            )
        }

        let spec = try buildADBCommand(device: emulatorSerial, args: ["emu", "kill"], host: cleanHost)
        try executor.executeChecked(spec)
        let note = "Stopped Android emulator session '\(sessionId)'."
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
        let host = sessionHost(session)
        let device = try resolveActiveTargetDevice(session: session, host: host)
        var executed: [String] = []

        if let theme {
            let themeSpec = try buildThemeCommand(device: device, theme: theme, host: host)
            executed.append(themeSpec.displayString)
            try executor.executeChecked(themeSpec)
        }

        let navSpec = try buildDeepLinkCommand(device: device, url: deepLink, host: host)
        executed.append(navSpec.displayString)
        let navResult = try executor.execute(navSpec)
        let navOutput = (navResult.stdoutString + "\n" + navResult.stderrString)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerOutput = navOutput.lowercased()
        let deliveredToTop = lowerOutput.contains("intent has been delivered")
            || lowerOutput.contains("start_delivered_to_top")
        let failureMarkers = [
            "unable to resolve intent",
            "error type ",
            "does not exist",
            "securityexception",
        ]
        if failureMarkers.contains(where: lowerOutput.contains)
            || (!deliveredToTop && lowerOutput.contains("activity not started"))
            || navResult.exitCode != 0 {
            throw LiveRuntimeError.commandFailed(
                command: navSpec.displayString,
                exitCode: navResult.exitCode == 0 ? 1 : navResult.exitCode,
                stderr: navOutput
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
        if case .wait(let ms) = action {
            return executeWaitAction(milliseconds: ms, session: session, surfaceLabel: "Android surface")
        }

        let host = sessionHost(session)
        let device = try resolveActiveTargetDevice(session: session, host: host)
        if case .posture(let posture) = action {
            let resolvedStateID = resolveDeviceStateID(for: posture, device: device, host: host)
            let spec = try buildPostureCommand(device: device, posture: posture, host: host, stateID: resolvedStateID)
            try executor.executeChecked(spec)
            try verifyPosture(posture, device: device, host: host, expectedStateID: resolvedStateID)
            return LiveActionReceipt(
                ok: true,
                platform: .android,
                sessionId: session?.sessionId,
                action: action.actionName,
                detail: "Executed Android '\(action.actionName)' command.",
                commands: [spec.displayString]
            )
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
        let host = sessionHost(session)
        let device = try resolveActiveTargetDevice(session: session, host: host)
        let displayId = session?.metadata["displayId"].flatMap(Int.init)
        let spec = try buildScreencapCommand(device: device, displayId: displayId, host: host)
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

    public func axTree(
        maxDepth: Int? = nil,
        session: LiveSession?
    ) throws -> LiveAXTreeReceipt {
        let host = sessionHost(session)
        let device = try resolveActiveTargetDevice(session: session, host: host)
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
        let local = RuntimeCommandSpec(executable: host == nil ? adbExecutable : "adb", arguments: fullArgs)
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    /// Validates a Wi-Fi ADB/HDC `host:port` endpoint strictly (no shell metacharacters, port in `1...65535`).
    public static func validateWiFiEndpoint(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.lastIndex(of: ":") else {
            throw LiveRuntimeError.invalidInput("Wireless device endpoint '\(raw)' must use host:port format.")
        }
        let hostPart = String(trimmed[..<colon])
        let portPart = String(trimmed[trimmed.index(after: colon)...])
        guard let port = Int(portPart), (1...65535).contains(port),
              !hostPart.isEmpty,
              hostPart.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]{0,127}/) != nil else {
            throw LiveRuntimeError.invalidInput("Invalid wireless device endpoint '\(raw)'.")
        }
        return "\(hostPart):\(port)"
    }

    public func buildConnectWiFiCommand(endpoint: String, host: String?) throws -> RuntimeCommandSpec {
        let safe = try Self.validateWiFiEndpoint(endpoint)
        return try buildADBCommand(device: nil, args: ["connect", safe], host: host)
    }

    public func connectWiFi(endpoint: String, host: String?) throws -> LiveActionReceipt {
        let spec = try buildConnectWiFiCommand(endpoint: endpoint, host: host)
        let out = try executor.executeChecked(spec)
        let detail = out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = "\(detail)\n\(out.stderrString)".lowercased()
        if combined.contains("failed to connect")
            || combined.contains("unable to connect")
            || combined.contains("fail") {
            let errText = detail.isEmpty ? out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines) : detail
            throw LiveRuntimeError.commandFailed(
                command: spec.displayString,
                exitCode: out.exitCode,
                stderr: errText
            )
        }
        return LiveActionReceipt(
            ok: true,
            platform: .android,
            action: "connect",
            detail: detail,
            commands: [spec.displayString]
        )
    }

    /// Parses `adb devices -l` stdout into non-emulator physical Android phones/tablets.
    public static func parsePhysicalADBDevices(from stdout: String) -> [DiscoveredPhysicalDevice] {
        stdout.split(whereSeparator: \.isNewline).compactMap { rawLine in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("List of devices") || line.hasPrefix("*") {
                return nil
            }
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 2 else { return nil }
            let serial = parts[0]
            let state = parts[1]
            if isEmulatorSerial(serial) || state != "device" { return nil }
            let model = parts.first(where: { $0.hasPrefix("model:") })
                .map { String($0.dropFirst("model:".count)).replacingOccurrences(of: "_", with: " ") }
            let transport: DeviceTransport = serial.contains(":") ? .wifiADB : .usb
            return DiscoveredPhysicalDevice(
                platform: .android,
                serial: serial,
                name: model ?? serial,
                transport: transport,
                model: model,
                state: state
            )
        }
    }

    public func discoverPhysicalDevices(host: String?) -> [DiscoveredPhysicalDevice] {
        guard let spec = try? buildADBCommand(device: nil, args: ["devices", "-l"], host: host),
              let out = try? executor.execute(spec),
              out.exitCode == 0 else {
            return []
        }
        return Self.parsePhysicalADBDevices(from: out.stdoutString)
    }

    package func resolveAndLaunchMainActivity(
        serial: String,
        bundle: String,
        host: String?,
        reverifyAVDName: String?,
        launchArgs: [String] = []
    ) throws {
        let validArgs = try RuntimeInputSanitizer.validateLaunchArguments(launchArgs)
        let intent = ["-a", "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER", "-p", bundle]
        let resolve = try buildADBCommand(device: serial,
            args: ["shell", "cmd", "package", "resolve-activity", "--brief"] + intent, host: host)
        let result = try executor.executeChecked(resolve)
        if let reverifyAVDName {
            guard queryRunningAVDName(serial: serial, host: host) == reverifyAVDName else {
                throw LiveRuntimeError.invalidInput("Android emulator changed before launch.")
            }
        }
        let resolution = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard resolution != "No activity found" else {
            throw LiveRuntimeError.unavailable("No launcher activity found for Android package '\(bundle)'.")
        }
        guard let component = resolution.split(whereSeparator: \.isNewline).last,
              component.hasPrefix(bundle + "/"),
              component.dropFirst(bundle.count + 1).wholeMatch(of: /[.]?[A-Za-z_][A-Za-z0-9_]*(?:[.][A-Za-z_][A-Za-z0-9_]*)*/) != nil else {
            throw LiveRuntimeError.ioFailed("Android resolved an unexpected launcher activity.")
        }
        var startArgs = ["shell", "am", "start", "-W", "-a", "android.intent.action.MAIN",
                         "-c", "android.intent.category.LAUNCHER", "-n", String(component)]
        if !validArgs.isEmpty {
            startArgs.append(contentsOf: validArgs.map(SSHCommandBuilder.shellQuote))
        }
        let launch = try buildADBCommand(device: serial, args: startArgs, host: host)
        let receipt = try executor.executeChecked(launch)
        guard receipt.stdoutString.split(whereSeparator: \.isNewline).contains("Status: ok") else {
            throw LiveRuntimeError.ioFailed("Android did not confirm the declared app launch.")
        }
    }

    /// Resolve only the manifest package's main activity. Android may reject
    /// implicit launcher intents, so validate the class before explicit launch.
    package func launchInstalledApp(_ live: LiveSession, selection: String, app: String, launchArgs: [String] = []) throws {
        let bundle = try RuntimeInputSanitizer.validateBundleIdentifier(app)
        guard live.platform == .android, live.host == "local", let serial = live.device,
              Self.isEmulatorSerial(serial), live.metadata["serial"] == serial,
              live.metadata["bundleId"] == bundle, let name = live.metadata["avdName"],
              selection == serial || selection == "avd:" + name,
              queryRunningAVDName(serial: serial, host: nil) == name else {
            throw LiveRuntimeError.invalidInput("Android emulator or application binding changed before launch.")
        }
        try resolveAndLaunchMainActivity(serial: serial, bundle: bundle, host: nil, reverifyAVDName: name, launchArgs: launchArgs)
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

    public func resolveDeviceStateID(for posture: DevicePosture, device: String?, host: String?) -> Int? {
        guard let fallback = posture.androidDeviceStateID else { return nil }
        guard let device, Self.isEmulatorSerial(device) else { return fallback }
        guard let spec = try? buildADBCommand(device: device, args: ["shell", "cmd", "device_state", "print-states"], host: host),
              let output = try? executor.execute(spec),
              output.exitCode == 0 else {
            return fallback
        }
        return posture.androidDeviceStateID(fromPrintStates: output.stdoutString) ?? fallback
    }

    public func buildPostureCommand(
        device: String?,
        posture: DevicePosture,
        host: String?,
        stateID: Int? = nil
    ) throws -> RuntimeCommandSpec {
        guard let resolvedID = stateID ?? posture.androidDeviceStateID else {
            throw LiveRuntimeError.invalidInput(
                "Android foldable posture '\(posture.rawValue)' is unsupported. Valid Android postures: phone, folded, half-open, unfolded."
            )
        }
        return try buildADBCommand(
            device: device,
            args: ["shell", "cmd", "device_state", "state", "\(resolvedID)"],
            host: host
        )
    }

    /// A successful override request merely queues a display transition.
    /// Only the committed state, never the pending/base value, confirms it.
    public func verifyPosture(
        _ posture: DevicePosture,
        device: String?,
        host: String?,
        expectedStateID: Int? = nil
    ) throws {
        guard let device, Self.isEmulatorSerial(device), posture != .phone,
              let expected = expectedStateID ?? resolveDeviceStateID(for: posture, device: device, host: host) else { return }
        let spec = try buildADBCommand(device: device, args: ["shell", "cmd", "device_state", "print-state"], host: host)
        let deadline = Date().addingTimeInterval(min(4, bootTimeoutSeconds))
        repeat {
            let output = try executor.executeChecked(spec).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.committedState(output) == expected { return }
            if Self.committedState(output) == nil { break }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        throw LiveRuntimeError.ioFailed("Android did not confirm the requested foldable posture.")
    }

    static func committedState(_ output: String) -> Int? {
        if let id = Int(output) { return id }
        guard let match = output.firstMatch(of: /(?:^|Current state:\s*)DeviceState\{\s*identifier\s*=\s*([0-9]+)[,}]/)
        else { return nil }
        return Int(match.1)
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
            let escaped = try RuntimeInputSanitizer.escapeForADBInputText(clean)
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
        let path = "/data/local/tmp/faber-\(UUID().uuidString).xml"
        return try buildADBCommand(device: device,
            args: ["shell", "uiautomator dump \(path) >/dev/null && cat \(path); result=$?; rm -f \(path); exit $result"],
            host: host)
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
                let isInteractive: Bool?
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
                let flags = ["clickable", "long-clickable", "scrollable", "checkable", "focusable", "editable"]
                    .compactMap { attributeDict[$0] }
                stack.append(MutableNode(
                    automationId: resId,
                    name: !text.isEmpty ? text : desc,
                    controlType: shortClass,
                    bounds: bounds,
                    isEnabled: enabled,
                    hasKeyboardFocus: focused,
                    isInteractive: flags.isEmpty ? nil : flags.contains("true")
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
                    isInteractive: top.isInteractive,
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
        guard [x1, y1, x2, y2].allSatisfy({ Int32(exactly: $0) != nil }) else {
            return LiveAXBounds(x: 0, y: 0, width: 0, height: 0)
        }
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
        let emuExec = androidEmulatorExecutable(host: host)
        let emuCmd = (emuExec == "emulator") ? "emulator" : SSHCommandBuilder.shellQuote(emuExec)
        let script = "nohup \(emuCmd) -avd \(SSHCommandBuilder.shellQuote(safeAVD)) -no-window -no-audio -no-boot-anim >/dev/null 2>&1 </dev/null &"
        let local = RuntimeCommandSpec(executable: "/bin/sh", arguments: ["-lc", script])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    /// Resolves the target ADB serial for an active operation (`navigate`, `input`, `capture`, `axTree`, `install`).
    /// - When `session?.device` is explicitly set (either an `emulator-*` session or an explicit `--device <serial>` opt-in),
    ///   it is validated and returned as-is.
    /// - When `session?.device` is `nil`, only running Android Emulators (`emulator-*`) are eligible; connected physical phones
    ///   are NEVER silently targeted without explicit opt-in.
    public func resolveActiveTargetDevice(session: LiveSession?, host: String?) throws -> String? {
        if let explicit = session?.device?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            let emulator = Self.isEmulatorSerial(explicit)
            let expected = session?.metadata["avdName"]
            let matches = emulator && expected != nil && queryRunningAVDName(serial: explicit, host: host) == expected
            guard AdapterWorkflow.guestIdentity(emulator: emulator, bound: expected != nil, matches: matches) else {
                throw LiveRuntimeError.ioFailed("The Android emulator serial was reassigned or disconnected.")
            }
            return try RuntimeInputSanitizer.validateDeviceIdentifier(explicit)
        }

        let devicesSpec = try buildADBCommand(device: nil, args: ["devices"], host: host)
        let devicesOut = try executor.execute(devicesSpec)
        let rawDevicesOut = devicesOut.stdoutString
        let adbLooksReal = rawDevicesOut.hasPrefix("List of devices attached")
        guard AdapterWorkflow.deviceInventory(success: devicesOut.exitCode == 0, header: adbLooksReal) else {
            throw LiveRuntimeError.ioFailed("Cannot verify Android emulator inventory.")
        }

        let bootedDevices = Self.parseADBDevices(from: rawDevicesOut)
        let emulator = bootedDevices.first(where: Self.isEmulatorSerial)
        switch AdapterWorkflow.connectedDevice(
            specified: false, present: false, emulator: emulator != nil, physical: !bootedDevices.isEmpty
        ) {
        case .emulator: return emulator
        case .physicalOnly:
            let physicalDevices = bootedDevices
            throw LiveRuntimeError.invalidInput(
                "No running Android emulator (`emulator-*`) found on host '\(host ?? "local")'. Refusing to target connected physical Android device(s) (\(physicalDevices.joined(separator: ", "))) without an explicit `--device <serial>`. Run `faber live start --platform android` to boot an Android Emulator, or pass `--device <serial>` to explicitly opt into a physical phone."
            )
        case .disconnected, .selected, .missing: break
        }
        throw LiveRuntimeError.invalidInput(
            "No running Android emulator (`emulator-*`) found on host '\(host ?? "local")'. Run `faber live start --platform android` to boot an Android AVD."
        )
    }

    // MARK: - Private Helpers

    private func ensureBootedDevice(
        requestedDevice: String?,
        host: String?,
        commands: inout [String], startup: MobileGuestStartup
    ) throws -> String? {
        let devicesSpec = try buildADBCommand(device: nil, args: ["devices"], host: host)
        commands.append(devicesSpec.displayString)
        let devicesOut = try executor.execute(devicesSpec)
        let rawDevicesOut = devicesOut.stdoutString
        let adbLooksReal = rawDevicesOut.hasPrefix("List of devices attached")
        let bootedDevices = (devicesOut.exitCode == 0) ? Self.parseADBDevices(from: rawDevicesOut) : []
        let bootedEmulators = bootedDevices.filter(Self.isEmulatorSerial)

        guard AdapterWorkflow.deviceInventory(success: devicesOut.exitCode == 0, header: adbLooksReal) else {
            throw LiveRuntimeError.ioFailed("Cannot verify Android emulator inventory.")
        }
        let selector = try requestedDevice.map(RuntimeInputSanitizer.validateDeviceIdentifier)
        let plan = AdapterWorkflow.mobileStart(
            specified: selector != nil, managed: selector?.hasPrefix("avd:") == true,
            present: selector.map(bootedDevices.contains) ?? false, emulator: !bootedEmulators.isEmpty
        )
        switch plan {
        case .managed:
            guard let selector, selector.count > 4 else {
                throw LiveRuntimeError.invalidInput("Android AVD identifier after 'avd:' cannot be empty.")
            }
            return try findOrBootAVD(avdName: String(selector.dropFirst(4)), bootedDevices: bootedDevices,
                                     host: host, commands: &commands, startup: startup)
        case .selected:
            guard let selector, !selector.hasPrefix("emulator-") || Self.isEmulatorSerial(selector) else {
                throw LiveRuntimeError.invalidInput("Invalid Android emulator serial.")
            }
            return selector
        case .emulator:
            return bootedEmulators.first
        case .discover:
            if let selector {
                guard discoverAVDs(host: host).contains(selector) else {
                    throw LiveRuntimeError.invalidInput("The requested Android device or AVD was not found.")
                }
                return try findOrBootAVD(avdName: selector, bootedDevices: bootedDevices, host: host,
                                         commands: &commands, startup: startup)
            }
        }
        let avds = discoverAVDs(host: host)
        guard let targetAVD = avds.first else {
            let physicalDevices = bootedDevices.filter { !Self.isEmulatorSerial($0) }
            if !physicalDevices.isEmpty {
                throw LiveRuntimeError.invalidInput(
                    "No running Android emulator (`emulator-*`) or local AVD found on host '\(host ?? "local")' (`emulator -list-avds` empty). Refusing to auto-attach to connected physical Android device(s) (\(physicalDevices.joined(separator: ", "))) by default; create an AVD or pass `--device <serial>` to explicitly target a physical phone."
                )
            }
            throw LiveRuntimeError.invalidInput(
                "No running Android emulator (`emulator-*`) or AVD found on host '\(host ?? "local")' (`adb devices` has no emulator and `emulator -list-avds` is empty)."
            )
        }
        return try findOrBootAVD(avdName: targetAVD, bootedDevices: bootedDevices, host: host, commands: &commands, startup: startup)
    }

    private func findOrBootAVD(
        avdName: String,
        bootedDevices: [String],
        host: String?,
        commands: inout [String], startup: MobileGuestStartup
    ) throws -> String {
        for serial in bootedDevices where Self.isEmulatorSerial(serial) {
            if queryRunningAVDName(serial: serial, host: host) == avdName {
                let boot = try buildADBCommand(device: serial, args: ["shell", "getprop", "sys.boot_completed"], host: host)
                guard try executor.executeChecked(boot).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
                else { throw LiveRuntimeError.ioFailed("The requested AVD is still booting.") }
                return serial
            }
        }

        let bootSpec = try buildBootAVDCommand(avdName: avdName, host: host)
        let command = RuntimeCommandSpec(executable: androidEmulatorExecutable(host: host),
            arguments: ["-avd", avdName, "-no-window", "-no-audio", "-no-boot-anim"])
        commands.append(host == nil ? command.displayString : bootSpec.displayString)
        try startup.launch(command, detached: bootSpec, host: host, executor: executor)

        let deadline = Date().addingTimeInterval(bootTimeoutSeconds)
        while Date() < deadline {
            let currentEmulators = discoverADBDevices(host: host).filter(Self.isEmulatorSerial)
            let candidate = currentEmulators.first { serial in
                queryRunningAVDName(serial: serial, host: host) == avdName
            }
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
        return Self.runningAVDName(out.stdoutString)
    }

    static func runningAVDName(_ output: String) -> String? {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let name = lines.first, name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_.-]*/) != nil,
              !["ok", "ko"].contains(name.lowercased()),
              lines.count == 1 || (lines.count == 2 && lines[1] == "OK") else { return nil }
        return name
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
            let emuExec = androidEmulatorExecutable(host: host)
            let spec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: emuExec, arguments: ["-list-avds"]),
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
