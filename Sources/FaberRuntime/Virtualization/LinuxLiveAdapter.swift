import Foundation
#if !FABER_APP_STORE && canImport(Virtualization)
import Virtualization
#endif

// MARK: - Native VZLinuxBootLoader Configuration Model

/// Declarative specification for booting a Linux guest via Apple `Virtualization.framework` (`VZLinuxBootLoader`).
public struct LinuxVMConfigurationSpec: Codable, Equatable, Hashable, Sendable {
    public let instanceName: String
    public let cpuCount: Int
    public let memoryGiB: Int
    public let kernelPath: String
    public let initrdPath: String?
    public let diskImagePath: String?
    public let kernelCommandLine: String
    public let displayWidth: Int
    public let displayHeight: Int
    public let mailboxHostPath: String?
    public let mailboxShareTag: String
    public let gvproxyConfig: GVProxyNetworkConfig?

    public init(
        instanceName: String = "faber-linux",
        cpuCount: Int = 4,
        memoryGiB: Int = 4,
        kernelPath: String,
        initrdPath: String? = nil,
        diskImagePath: String? = nil,
        kernelCommandLine: String = "console=hvc0 root=/dev/vda rw",
        displayWidth: Int = 1440,
        displayHeight: Int = 900,
        mailboxHostPath: String? = nil,
        mailboxShareTag: String = VirtioFSMailbox.defaultShareTag,
        gvproxyConfig: GVProxyNetworkConfig? = nil
    ) {
        self.instanceName = instanceName
        self.cpuCount = cpuCount
        self.memoryGiB = memoryGiB
        self.kernelPath = kernelPath
        self.initrdPath = initrdPath
        self.diskImagePath = diskImagePath
        self.kernelCommandLine = kernelCommandLine
        self.displayWidth = displayWidth
        self.displayHeight = displayHeight
        self.mailboxHostPath = mailboxHostPath
        self.mailboxShareTag = mailboxShareTag
        self.gvproxyConfig = gvproxyConfig
    }

    public func validate() throws {
        _ = try RuntimeInputSanitizer.validateDeviceIdentifier(instanceName)
        guard (1...64).contains(cpuCount) else {
            throw LiveRuntimeError.invalidInput("Linux VM cpuCount (\(cpuCount)) must be within 1...64.")
        }
        guard (1...256).contains(memoryGiB) else {
            throw LiveRuntimeError.invalidInput("Linux VM memoryGiB (\(memoryGiB)) must be within 1...256.")
        }
        guard !kernelPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LiveRuntimeError.invalidInput("Linux VM kernelPath must not be empty.")
        }
        guard displayWidth >= 640, displayHeight >= 480 else {
            throw LiveRuntimeError.invalidInput("Linux VM display dimensions must be at least 640x480.")
        }
        if let gvproxyConfig {
            try gvproxyConfig.validate()
        }
    }

    #if !FABER_APP_STORE && canImport(Virtualization)
    /// Builds a validated `VZVirtualMachineConfiguration` backed by `VZLinuxBootLoader`,
    /// `VZVirtioGraphicsDeviceConfiguration`, optional `VZVirtioBlockDeviceConfiguration`,
    /// optional `VirtioFSMailbox` shared directory, and NAT networking.
    public func makeVZConfiguration() throws -> VZVirtualMachineConfiguration {
        try validate()

        let bootLoader = VZLinuxBootLoader(kernelURL: URL(fileURLWithPath: kernelPath))
        bootLoader.commandLine = kernelCommandLine
        if let initrdPath, !initrdPath.isEmpty {
            bootLoader.initialRamdiskURL = URL(fileURLWithPath: initrdPath)
        }

        let config = VZVirtualMachineConfiguration()
        config.bootLoader = bootLoader
        config.platform = VZGenericPlatformConfiguration()
        config.cpuCount = min(max(cpuCount, VZVirtualMachineConfiguration.minimumAllowedCPUCount),
                              VZVirtualMachineConfiguration.maximumAllowedCPUCount)
        let bytes = UInt64(memoryGiB) * 1024 * 1024 * 1024
        config.memorySize = min(max(bytes, VZVirtualMachineConfiguration.minimumAllowedMemorySize),
                                VZVirtualMachineConfiguration.maximumAllowedMemorySize)

        let graphics = VZVirtioGraphicsDeviceConfiguration()
        graphics.scanouts = [
            VZVirtioGraphicsScanoutConfiguration(widthInPixels: displayWidth, heightInPixels: displayHeight),
        ]
        config.graphicsDevices = [graphics]
        config.keyboards = [VZUSBKeyboardConfiguration()]
        config.pointingDevices = [VZUSBScreenCoordinatePointingDeviceConfiguration()]
        config.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]

        let net = VZVirtioNetworkDeviceConfiguration()
        net.attachment = VZNATNetworkDeviceAttachment()
        config.networkDevices = [net]

        if let diskImagePath, !diskImagePath.isEmpty {
            let attachment = try VZDiskImageStorageDeviceAttachment(
                url: URL(fileURLWithPath: diskImagePath),
                readOnly: false
            )
            config.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: attachment)]
        }

        if let mailboxHostPath, !mailboxHostPath.isEmpty {
            let mailbox = try VirtioFSMailbox(rootDirectory: URL(fileURLWithPath: mailboxHostPath), shareTag: mailboxShareTag)
            try mailbox.initializeDirectories()
            let sharedDir = VZSharedDirectory(url: mailbox.rootDirectory, readOnly: false)
            let share = VZSingleDirectoryShare(directory: sharedDir)
            let fsDevice = VZVirtioFileSystemDeviceConfiguration(tag: mailbox.shareTag)
            fsDevice.share = share
            config.directorySharingDevices = [fsDevice]
        }

        try config.validate()
        return config
    }
    #endif
}

// MARK: - Tier 1 Linux Live Adapter (Lima / VZLinuxBootLoader + Remote SSH)

/// Tier 1 Linux live surface adapter powered by Lima (`limactl`) and Apple `Virtualization.framework`
/// (`VZLinuxBootLoader`), with transparent remote SSH offload (`--host <ssh>`).
public struct LinuxLiveAdapter: LiveSurfaceAdapter {
    public static let defaultInstanceName = "faber-linux"

    public let platform: LivePlatform = .linux
    public let isImplemented: Bool = true
    public let executor: any RuntimeCommandExecutor

    public init(executor: any RuntimeCommandExecutor = ProcessCommandExecutor()) {
        self.executor = executor
    }

    // MARK: - Probe

    public func probe(host: String?) -> LiveCapabilityStatus {
        let prober = ToolProber(executor: executor)
        let lima = prober.probeTool("limactl", versionArgs: ["--version"], host: host)
        let vz = probeVirtualizationFramework(host: host)
        let gvproxy = prober.probeTool("gvproxy", versionArgs: ["-version"], host: host)
        let instances = lima.available ? discoverLimaInstances(host: host) : []
        let label = normalizedRemoteHost(host) ?? "local"

        let note: String = {
            if lima.available && vz.available {
                return "Lima (limactl) + Virtualization.framework (VZLinuxBootLoader) ready."
            }
            if lima.available {
                return "Lima (limactl) ready for Linux VM lifecycle, routing, input, and Wayland capture."
            }
            if vz.available {
                return "Virtualization.framework (VZLinuxBootLoader) ready; install `lima` (`brew install lima`) for managed CLI instances."
            }
            return "Install `lima` (`brew install lima`) or pass `--host <ssh-alias>` targeting an Apple Silicon host."
        }()

        return LiveCapabilityStatus(
            platform: .linux,
            tier: platform.tier,
            available: lima.available || vz.available,
            implemented: true,
            host: label,
            tools: [lima, vz, gvproxy],
            devices: instances,
            notes: note
        )
    }

    // MARK: - Lifecycle

    public func start(options: LiveStartOptions) throws -> LiveSession {
        let host = normalizedRemoteHost(options.host)
        let hostLabel = try host.map(RuntimeInputSanitizer.validateRemoteHost) ?? "local"
        let instance = try options.device.map(RuntimeInputSanitizer.validateDeviceIdentifier)
            ?? Self.defaultInstanceName

        let startSpec = try buildStartCommand(instance: instance, host: host)
        let out = try executor.execute(startSpec)
        if out.exitCode != 0 && !out.stderrString.localizedCaseInsensitiveContains("already running") {
            throw LiveRuntimeError.commandFailed(
                command: startSpec.displayString,
                exitCode: out.exitCode,
                stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        let vp = (options.posture ?? .desktop).defaultViewport
        return LiveSession(
            sessionId: "linux-\(UUID().uuidString.prefix(8).lowercased())",
            platform: .linux,
            device: instance,
            posture: options.posture ?? .desktop,
            host: hostLabel,
            status: "running",
            startedAt: ISO8601DateFormatter().string(from: Date()),
            metadata: [
                "instance": instance,
                "backend": "lima",
                "viewportWidth": "\(options.viewportWidth ?? vp.width)",
                "viewportHeight": "\(options.viewportHeight ?? vp.height)",
            ]
        )
    }

    public func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
        let cleanHost = try normalizedRemoteHost(host).map(RuntimeInputSanitizer.validateRemoteHost)
        let instance = Self.defaultInstanceName
        let stopSpec = try buildStopCommand(instance: instance, host: cleanHost)
        let out = try executor.execute(stopSpec)
        if out.exitCode != 0 && !out.stderrString.localizedCaseInsensitiveContains("stopped") {
            throw LiveRuntimeError.commandFailed(
                command: stopSpec.displayString,
                exitCode: out.exitCode,
                stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return LiveActionReceipt(
            ok: true,
            platform: .linux,
            sessionId: sessionId,
            action: "stop",
            detail: "Stopped Linux live instance '\(instance)' (session '\(sessionId)').",
            commands: [stopSpec.displayString]
        )
    }

    // MARK: - Navigation

    public func navigate(
        route: RouteDefinition,
        deepLink: String,
        fixture: String?,
        theme: LiveTheme?,
        session: LiveSession?
    ) throws -> LiveActionReceipt {
        let instance = try resolveInstance(session)
        let host = sessionHost(session)
        var executed: [String] = []

        if let theme {
            let themeSpec = try buildThemeCommand(instance: instance, theme: theme, host: host)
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

        if let mailboxPath = session?.metadata["mailboxPath"], !mailboxPath.isEmpty {
            let mailbox = try VirtioFSMailbox(rootDirectory: URL(fileURLWithPath: mailboxPath))
            let req = MailboxRequest(
                action: "navigate",
                routeId: route.id,
                deepLink: deepLink,
                fixture: fixture,
                theme: theme
            )
            let reqURL = try mailbox.enqueueRequest(req)
            return LiveActionReceipt(
                ok: true,
                platform: .linux,
                sessionId: session?.sessionId,
                action: "navigate",
                detail: "Enqueued Linux mailbox navigation for route '\(route.id)' -> '\(deepLink)'.",
                commands: executed,
                artifactPath: reqURL.path
            )
        }

        let openSpec = try buildOpenURLCommand(instance: instance, url: deepLink, host: host)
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
            platform: .linux,
            sessionId: session?.sessionId,
            action: "navigate",
            detail: "Opened '\(deepLink)' inside Linux instance '\(instance)' (route=\(route.id)).",
            commands: executed
        )
    }

    // MARK: - Input

    public func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
        let instance = try resolveInstance(session)
        let host = sessionHost(session)

        if case .wait(let ms) = action {
            if ms > 0 {
                Thread.sleep(forTimeInterval: Double(min(ms, 30_000)) / 1000.0)
            }
            return LiveActionReceipt(
                ok: true,
                platform: .linux,
                sessionId: session?.sessionId,
                action: "wait",
                detail: "Waited \(ms)ms on Linux live surface.",
                commands: []
            )
        }

        if case .posture(let posture) = action {
            let vp = posture.defaultViewport
            return LiveActionReceipt(
                ok: true,
                platform: .linux,
                sessionId: session?.sessionId,
                action: "posture",
                detail: "Recorded Linux window posture '\(posture.rawValue)' (\(vp.width)x\(vp.height)).",
                commands: []
            )
        }

        let spec = try buildInputCommand(instance: instance, action: action, host: host)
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
            platform: .linux,
            sessionId: session?.sessionId,
            action: action.actionName,
            detail: "Executed Linux '\(action.actionName)' input on instance '\(instance)'.",
            commands: [spec.displayString]
        )
    }

    // MARK: - Capture

    public func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
        let instance = try resolveInstance(session)
        let host = sessionHost(session)
        let outURL = URL(fileURLWithPath: outputPath)
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let capSpec = try buildCaptureCommand(instance: instance, host: host)
        let out = try executor.execute(capSpec)
        if out.exitCode != 0 || out.stdout.isEmpty {
            throw LiveRuntimeError.commandFailed(
                command: capSpec.displayString,
                exitCode: out.exitCode,
                stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        try out.stdout.write(to: outURL, options: .atomic)
        return LiveCaptureReceipt(
            ok: true,
            platform: .linux,
            routeId: session?.metadata["routeId"],
            theme: session?.metadata["theme"].flatMap(LiveTheme.parse),
            fixture: session?.metadata["fixture"],
            outputPath: outURL.path,
            bytes: out.stdout.count,
            commands: [capSpec.displayString],
            note: "Captured Wayland frame from Linux instance '\(instance)' via grim."
        )
    }

    // MARK: - Deterministic Command Builders (Testable without invoking live VMs)

    public func buildStartCommand(instance: String, host: String?) throws -> RuntimeCommandSpec {
        let cleanInstance = try RuntimeInputSanitizer.validateDeviceIdentifier(instance)
        let local = RuntimeCommandSpec(
            executable: "limactl",
            arguments: ["start", "--tty=false", cleanInstance]
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildStopCommand(instance: String, host: String?) throws -> RuntimeCommandSpec {
        let cleanInstance = try RuntimeInputSanitizer.validateDeviceIdentifier(instance)
        let local = RuntimeCommandSpec(
            executable: "limactl",
            arguments: ["stop", cleanInstance]
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildThemeCommand(instance: String, theme: LiveTheme, host: String?) throws -> RuntimeCommandSpec {
        let cleanInstance = try RuntimeInputSanitizer.validateDeviceIdentifier(instance)
        let schemeValue = (theme == .dark) ? "prefer-dark" : "default"
        let local = RuntimeCommandSpec(
            executable: "limactl",
            arguments: [
                "shell", cleanInstance, "--",
                "gsettings", "set", "org.gnome.desktop.interface", "color-scheme", schemeValue,
            ]
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildOpenURLCommand(instance: String, url: String, host: String?) throws -> RuntimeCommandSpec {
        let cleanInstance = try RuntimeInputSanitizer.validateDeviceIdentifier(instance)
        let cleanURL = try RuntimeInputSanitizer.validateDeepLink(url)
        let local = RuntimeCommandSpec(
            executable: "limactl",
            arguments: ["shell", cleanInstance, "--", "xdg-open", cleanURL]
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildInputCommand(
        instance: String,
        action: LiveInputAction,
        host: String?
    ) throws -> RuntimeCommandSpec {
        let cleanInstance = try RuntimeInputSanitizer.validateDeviceIdentifier(instance)
        var guestArgs: [String] = ["shell", cleanInstance, "--"]

        switch action {
        case .tap(let x, let y, _):
            guard let x, let y else {
                throw LiveRuntimeError.invalidInput("Linux tap requires explicit x and y coordinates.")
            }
            guestArgs.append(contentsOf: [
                "ydotool", "mousemove", "--absolute", "-x", "\(Int(x.rounded()))", "-y", "\(Int(y.rounded()))",
            ])
        case .type(let text, _):
            let clean = try RuntimeInputSanitizer.validateTextInput(text)
            guestArgs.append(contentsOf: ["wtype", "--", clean])
        case .key(let name):
            let clean = try RuntimeInputSanitizer.validateDeviceIdentifier(name)
            guestArgs.append(contentsOf: ["wtype", "-k", clean])
        case .swipe(let x1, let y1, let x2, let y2, _):
            guestArgs.append(contentsOf: [
                "ydotool", "mousemove", "--absolute",
                "-x", "\(Int(x1.rounded()))", "-y", "\(Int(y1.rounded()))",
                "-x", "\(Int(x2.rounded()))", "-y", "\(Int(y2.rounded()))",
            ])
        case .posture, .wait:
            throw LiveRuntimeError.invalidInput("'\(action.actionName)' is handled directly by LinuxLiveAdapter.")
        }

        let local = RuntimeCommandSpec(executable: "limactl", arguments: guestArgs)
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildCaptureCommand(instance: String, host: String?) throws -> RuntimeCommandSpec {
        let cleanInstance = try RuntimeInputSanitizer.validateDeviceIdentifier(instance)
        let local = RuntimeCommandSpec(
            executable: "limactl",
            arguments: ["shell", cleanInstance, "--", "grim", "-"]
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    // MARK: - Private Helpers

    private func probeVirtualizationFramework(host: String?) -> LiveToolProbe {
        #if FABER_APP_STORE
        return LiveToolProbe(
            tool: "Virtualization.framework",
            available: false,
            path: nil,
            version: "disabled-in-app-store-sandbox"
        )
        #else
        do {
            let spec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: "sysctl", arguments: ["-n", "kern.hv_support"]),
                host: host
            )
            let out = try executor.execute(spec)
            let val = out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            let supported = (out.exitCode == 0 && val == "1")
            return LiveToolProbe(
                tool: "Virtualization.framework",
                available: supported,
                path: supported ? "/System/Library/Frameworks/Virtualization.framework" : nil,
                version: supported ? "hv_support=1" : nil
            )
        } catch {
            return LiveToolProbe(tool: "Virtualization.framework", available: false)
        }
        #endif
    }

    private func discoverLimaInstances(host: String?) -> [String] {
        do {
            let spec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: "limactl", arguments: ["list", "--format", "{{.Name}} ({{.Status}})"]),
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

    private func resolveInstance(_ session: LiveSession?) throws -> String {
        if let device = session?.device, !device.isEmpty {
            return try RuntimeInputSanitizer.validateDeviceIdentifier(device)
        }
        if let meta = session?.metadata["instance"], !meta.isEmpty {
            return try RuntimeInputSanitizer.validateDeviceIdentifier(meta)
        }
        return Self.defaultInstanceName
    }

    private func sessionHost(_ session: LiveSession?) -> String? {
        normalizedRemoteHost(session?.host)
    }

    private func normalizedRemoteHost(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "local" { return nil }
        return trimmed
    }
}
