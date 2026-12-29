import FaberProtocol
import Foundation
#if canImport(Virtualization)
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
        displayWidth: Int = 1920,
        displayHeight: Int = 1080,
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

    #if canImport(Virtualization)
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
    public let machinesConfigURL: URL

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        machinesConfigURL: URL = MachinesRegistry.defaultConfigURL
    ) {
        self.executor = executor
        self.machinesConfigURL = machinesConfigURL
    }

    // MARK: - Probe

    public func probe(host: String?) -> LiveCapabilityStatus {
        let prober = ToolProber(executor: executor)
        let label = normalizedHostLabel(host)
        if let host,
           MachinesRegistry.loadOrDefault(from: machinesConfigURL).document.resolvedLinuxRemoteKind() == .bareMetalSSH {
            let ssh = prober.probeTool("ssh", versionArgs: ["-V"], host: nil)
            return LiveCapabilityStatus(
                platform: .linux,
                tier: platform.tier,
                available: ssh.available,
                implemented: true,
                host: label,
                tools: [ssh],
                devices: [host],
                notes: ssh.available
                    ? "Bare-metal SSH Linux runner ready (\(host)); local virtualization tools not required."
                    : "Install OpenSSH client (`ssh`) to reach bare-metal Linux runner '\(host)'."
            )
        }
        let lima = prober.probeTool("limactl", versionArgs: ["--version"], host: host)
        let vz = prober.probeVirtualizationFramework(host: host)
        let gvproxy = prober.probeTool("gvproxy", versionArgs: ["-version"], host: host)
        let instances = lima.available ? discoverLimaInstances(host: host) : []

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
        guard options.launchArgs?.isEmpty != false else {
            throw LiveRuntimeError.invalidInput("Linux runner does not support custom launchArgs during session start.")
        }
        let host = normalizedRemoteHost(options.host)
        if let host,
           MachinesRegistry.loadOrDefault(from: machinesConfigURL).document.resolvedLinuxRemoteKind() == .bareMetalSSH {
            let canonicalSSHHost: String
            do {
                canonicalSSHHost = try SSHConnectionSpec.parse(host).canonicalHostString
            } catch {
                canonicalSSHHost = try RuntimeInputSanitizer.validateRemoteHost(host)
            }
            let vp = (options.posture ?? .desktop).defaultViewport
            return LiveSession(
                sessionId: "linux-ssh-\(UUID().uuidString.prefix(8).lowercased())",
                platform: .linux,
                device: options.device ?? canonicalSSHHost,
                posture: options.posture ?? .desktop,
                host: canonicalSSHHost,
                status: "running",
                startedAt: ISO8601DateFormatter().string(from: Date()),
                metadata: [
                    "backend": "ssh",
                    "linuxRemoteKind": LinuxRemoteKind.bareMetalSSH.rawValue,
                    "viewportWidth": "\(options.viewportWidth ?? vp.width)",
                    "viewportHeight": "\(options.viewportHeight ?? vp.height)",
                ]
            )
        }
        let hostLabel = try host.map(RuntimeInputSanitizer.validateRemoteHost) ?? "local"
        let instance = try options.device.map(LinuxDesktopTemplate.validatedName)
            ?? LocalVMManager.defaultVMName(for: .linux)

        let guest = lookupLimaInstance(instance: instance, host: host)
        let profile = LinuxDesktopTemplate.profile(instance)
        if host == nil, profile != nil, let guest, guest.backend != "qemu" {
            throw LiveRuntimeError.ioFailed("Managed Linux desktop '\(instance)' requires a QEMU guest. Recreate it with Faber for QEMU + HVF.")
        }
        let state = guest?.status
        switch AdapterWorkflow.guestStart(
            provisioned: state != nil,
            running: state?.caseInsensitiveCompare("running") == .orderedSame,
            allowCreate: true
        ) {
        case .reuse: break
        case .unavailable:
            throw LiveRuntimeError.invalidInput("No Linux VM provisioned. \(FaberRemediation.instruction(for: .linux))")
        case .start:
            let startSpec = try buildStartCommand(instance: instance, host: host)
            let out = try executor.execute(startSpec)
            guard AdapterWorkflow.guestAck(
                success: out.exitCode == 0,
                already: out.stderrString.localizedCaseInsensitiveContains("already running")
            ) else {
                throw LiveRuntimeError.commandFailed(
                    command: startSpec.displayString,
                    exitCode: out.exitCode,
                    stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
        }

        let vp = (options.posture ?? .desktop).defaultViewport
        let display = host == nil && profile != nil && guest?.backend == "qemu"
            ? try LocalVMManager(executor: executor).linuxDisplayMetadata(name: instance) : [:]
        let prefix = profile.map { "linux-\($0.rawValue)" } ?? "linux"
        return LiveSession(
            sessionId: "\(prefix)-\(UUID().uuidString.prefix(8).lowercased())",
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
            ].merging(display) { _, new in new }
        )
    }

    public func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
        let cleanHost = try normalizedRemoteHost(host).map(RuntimeInputSanitizer.validateRemoteHost)
        if cleanHost != nil, sessionId.hasPrefix("linux-ssh-") {
            return LiveActionReceipt(
                ok: true,
                platform: .linux,
                sessionId: sessionId,
                action: "stop",
                detail: "Detached bare-metal Linux SSH session '\(sessionId)'.",
                commands: []
            )
        }
        let instance = LinuxDesktop.allCases.first { sessionId.hasPrefix("linux-\($0.rawValue)-") }?.defaultDevice
            ?? Self.defaultInstanceName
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
        if let host = sessionHost(session), Self.isBareMetalSSH(metadata: session?.metadata ?? [:]) {
            var executed: [String] = []
            if let theme {
                let themeSpec = try buildBareMetalThemeCommand(theme: theme, host: host)
                executed.append(themeSpec.displayString)
                try executor.executeChecked(themeSpec)
            }
            let openSpec = try buildBareMetalOpenURLCommand(url: deepLink, host: host)
            executed.append(openSpec.displayString)
            try executor.executeChecked(openSpec)
            return LiveActionReceipt(
                ok: true,
                platform: .linux,
                sessionId: session?.sessionId,
                action: "navigate",
                detail: "Opened '\(deepLink)' on bare-metal Linux SSH host '\(host)' (route=\(route.id)).",
                commands: executed
            )
        }
        let instance = try resolveInstance(session)
        let host = sessionHost(session)
        var executed: [String] = []

        if let theme {
            let themeSpec = try buildThemeCommand(instance: instance, theme: theme, host: host)
            executed.append(themeSpec.displayString)
            try executor.executeChecked(themeSpec)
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
        executed.append(openSpec.displayString)
        try executor.executeChecked(openSpec)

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
        if case .wait(let ms) = action {
            return executeWaitAction(milliseconds: ms, session: session, surfaceLabel: "Linux live surface")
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
        if let host = sessionHost(session), Self.isBareMetalSSH(metadata: session?.metadata ?? [:]) {
            let shouldReconcileTap: Bool
            if case .tap = action, session?.metadata["reconcileTap"] != "0" {
                shouldReconcileTap = true
            } else {
                shouldReconcileTap = false
            }
            let beforeTree: LiveAXNode? = shouldReconcileTap
                ? (try? axTree(session: session))?.tree
                : nil

            let spec = try buildBareMetalInputCommand(action: action, host: host)
            try executor.executeChecked(spec)

            var effectOutcome: String?
            var detail = "Executed Linux '\(action.actionName)' input on bare-metal SSH host '\(host)'."
            if let beforeTree {
                let reconciled = PostActionReconciler.reconcile(
                    before: beforeTree,
                    observeAfter: {
                        try self.axTree(session: session).tree
                    }
                )
                effectOutcome = reconciled.outcome.rawValue
                detail += " [\(reconciled.outcome.rawValue): \(reconciled.detail)]"
            } else if shouldReconcileTap {
                effectOutcome = PostActionEffectOutcome.outcomeUnknown.rawValue
                detail += " [OUTCOME_UNKNOWN: Pre-action AX tree could not be captured before dispatch.]"
            }

            return LiveActionReceipt(
                ok: true,
                platform: .linux,
                sessionId: session?.sessionId,
                action: action.actionName,
                detail: detail,
                commands: [spec.displayString],
                effectOutcome: effectOutcome
            )
        }
        let instance = try resolveInstance(session)
        let host = sessionHost(session)
        let shouldReconcileRemoteTap: Bool
        if case .tap = action, host != nil, session?.metadata["reconcileTap"] != "0" {
            shouldReconcileRemoteTap = true
        } else {
            shouldReconcileRemoteTap = false
        }
        let beforeTree: LiveAXNode? = shouldReconcileRemoteTap
            ? (try? axTree(session: session))?.tree
            : nil

        let spec = try buildInputCommand(instance: instance, action: action, host: host)
        let out = try executor.execute(spec)
        if out.exitCode != 0 {
            let trimmedErr = out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedErr.localizedCaseInsensitiveContains(".ydotool_socket")
                || trimmedErr.localizedCaseInsensitiveContains("ydotoold")
                || trimmedErr.localizedCaseInsensitiveContains("uinput") {
                throw LiveRuntimeError.invalidInput(
                    "Linux ydotool daemon is unavailable inside VM '\(instance)' (exit \(out.exitCode)): \(trimmedErr). Fix guest /dev/uinput permissions and restart ydotoold: 'limactl shell \(instance) -- sh -lc \"sudo chmod 0666 /dev/uinput && systemctl --user reset-failed ydotool.service && systemctl --user restart ydotool.service\"'."
                )
            }
            throw LiveRuntimeError.commandFailed(
                command: spec.displayString,
                exitCode: out.exitCode,
                stderr: trimmedErr
            )
        }

        var effectOutcome: String?
        var detail = "Executed Linux '\(action.actionName)' input on instance '\(instance)'."
        if let beforeTree {
            let reconciled = PostActionReconciler.reconcile(
                before: beforeTree,
                observeAfter: {
                    try self.axTree(session: session).tree
                }
            )
            effectOutcome = reconciled.outcome.rawValue
            detail += " [\(reconciled.outcome.rawValue): \(reconciled.detail)]"
        } else if shouldReconcileRemoteTap {
            effectOutcome = PostActionEffectOutcome.outcomeUnknown.rawValue
            detail += " [OUTCOME_UNKNOWN: Pre-action AX tree could not be captured before dispatch.]"
        }

        return LiveActionReceipt(
            ok: true,
            platform: .linux,
            sessionId: session?.sessionId,
            action: action.actionName,
            detail: detail,
            commands: [spec.displayString],
            effectOutcome: effectOutcome
        )
    }

    /// Queries Linux guest AT-SPI2 accessibility tree (`gi.repository.Atspi`) inside the Lima VM.
    public func axTree(
        process: String? = nil,
        title: String? = nil,
        maxDepth: Int? = nil,
        session: LiveSession?
    ) throws -> LiveAXTreeReceipt {
        let depth = max(1, min(16, maxDepth ?? 8))
        if let host = sessionHost(session), Self.isBareMetalSSH(metadata: session?.metadata ?? [:]) {
            let spec = try buildBareMetalAXTreeCommand(process: process, title: title, maxDepth: depth, host: host)
            let out = try executor.executeChecked(spec)
            let tree = try Self.parseAXTreeJSON(out.stdout, maxDepth: depth)
            return LiveAXTreeReceipt(
                ok: true,
                platform: .linux,
                host: host,
                process: process ?? host,
                title: title ?? session?.metadata["routeId"],
                tree: tree,
                commands: [spec.displayString]
            )
        }
        let instance = try resolveInstance(session)
        let host = sessionHost(session)
        let spec = try buildAXTreeCommand(
            instance: instance,
            process: process,
            title: title,
            maxDepth: depth,
            host: host
        )
        let out = try executor.executeChecked(spec)
        let tree = try Self.parseAXTreeJSON(out.stdout, maxDepth: depth)
        return LiveAXTreeReceipt(
            ok: true,
            platform: .linux,
            host: host ?? "local",
            process: process ?? instance,
            title: title ?? session?.metadata["routeId"],
            tree: tree,
            commands: [spec.displayString]
        )
    }

    // MARK: - Capture

    public func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
        if let host = sessionHost(session), Self.isBareMetalSSH(metadata: session?.metadata ?? [:]) {
            let outURL = URL(fileURLWithPath: outputPath)
            try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let spec = try buildBareMetalCaptureCommand(
                waylandDisplay: session?.metadata["waylandDisplay"],
                host: host
            )
            let out = try executor.executeChecked(spec)
            try out.stdout.write(to: outURL, options: .atomic)
            return LiveCaptureReceipt(
                ok: true,
                platform: .linux,
                routeId: session?.metadata["routeId"],
                theme: session?.metadata["theme"].flatMap(LiveTheme.parse),
                fixture: session?.metadata["fixture"],
                outputPath: outURL.path,
                bytes: out.stdout.count,
                commands: [spec.displayString],
                note: "Captured display frame from bare-metal Linux SSH host '\(host)'."
            )
        }
        let instance = try resolveInstance(session)
        let host = sessionHost(session)
        let outURL = URL(fileURLWithPath: outputPath)
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let explicitWaylandDisplay = session?.metadata["waylandDisplay"]
        let forceHeadless = (session?.metadata["headlessWayland"] == "1") || (explicitWaylandDisplay?.isEmpty == false)

        if let knownState = lookupLimaInstance(instance: instance, host: host)?.status,
           knownState.localizedCaseInsensitiveContains("stopped") {
            let startSpec = try buildStartCommand(instance: instance, host: host)
            let startOut = try executor.execute(startSpec)
            if startOut.exitCode != 0 && !startOut.stderrString.localizedCaseInsensitiveContains("already running") {
                throw LiveRuntimeError.commandFailed(
                    command: startSpec.displayString,
                    exitCode: startOut.exitCode,
                    stderr: startOut.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
        }

        let capSpec: RuntimeCommandSpec
        var executedCommands: [String] = []
        var out: RuntimeCommandOutput

        if forceHeadless {
            capSpec = try buildHeadlessCaptureCommand(
                instance: instance,
                waylandDisplay: explicitWaylandDisplay,
                host: host
            )
            executedCommands.append(capSpec.displayString)
            out = try executor.execute(capSpec)
        } else {
            let directSpec = try buildCaptureCommand(instance: instance, host: host)
            executedCommands.append(directSpec.displayString)
            let directOut = try executor.execute(directSpec)
            if directOut.exitCode == 0 && !directOut.stdout.isEmpty {
                capSpec = directSpec
                out = directOut
            } else {
                // Retry automatically with headless Wayland socket discovery inside Lima guest.
                let headlessSpec = try buildHeadlessCaptureCommand(
                    instance: instance,
                    waylandDisplay: nil,
                    host: host
                )
                executedCommands.append(headlessSpec.displayString)
                capSpec = headlessSpec
                out = try executor.execute(headlessSpec)
            }
        }

        if out.exitCode != 0 || out.stdout.isEmpty {
            let trimmedErr = out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            if out.exitCode == 127 || trimmedErr.localizedCaseInsensitiveContains("grim: not found") {
                throw LiveRuntimeError.missingTool(
                    platform: .linux,
                    tool: "grim",
                    detail: "Linux VM '\(instance)' does not have 'grim' / a headless Wayland compositor installed (e.g. 'limactl shell \(instance) -- sudo apt-get update && sudo apt-get install -y grim weston')."
                )
            }
            if trimmedErr.localizedCaseInsensitiveContains("failed to connect to a compositor")
                || trimmedErr.localizedCaseInsensitiveContains("wayland_display")
                || trimmedErr.localizedCaseInsensitiveContains("no compositor") {
                throw LiveRuntimeError.invalidInput(
                    "No Wayland compositor is running inside Linux VM '\(instance)'. Start a headless Wayland compositor (e.g. 'weston --backend=headless' or 'cage') before capturing."
                )
            }
            throw LiveRuntimeError.commandFailed(
                command: capSpec.displayString,
                exitCode: out.exitCode,
                stderr: trimmedErr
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
            commands: executedCommands,
            note: "Captured Wayland frame from Linux instance '\(instance)' via grim."
        )
    }

    // MARK: - Deterministic Command Builders (Testable without invoking live VMs)

    public static let desktopStartTimeoutFlag = "--timeout=20m"
    public static let desktopStartTimeoutSeconds: TimeInterval = 20 * 60
    public static let desktopStartProcessTimeoutSeconds: TimeInterval = desktopStartTimeoutSeconds + 60

    public func buildStartCommand(instance: String, host: String?) throws -> RuntimeCommandSpec {
        let cleanInstance = try LinuxDesktopTemplate.validatedName(instance)
        let isDesktop = LinuxDesktopTemplate.profile(cleanInstance) != nil
        let timeout = isDesktop ? [Self.desktopStartTimeoutFlag] : []
        let processTimeout: TimeInterval? = isDesktop ? Self.desktopStartProcessTimeoutSeconds : nil
        let local = RuntimeCommandSpec(
            executable: "limactl",
            arguments: ["start", "--tty=false"] + timeout + [cleanInstance],
            environment: host == nil ? try LocalVMManager(executor: executor).linuxDisplayEnvironment(name: cleanInstance) : [:],
            timeout: processTimeout
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildStopCommand(instance: String, host: String?) throws -> RuntimeCommandSpec {
        let cleanInstance = try LinuxDesktopTemplate.validatedName(instance)
        let local = RuntimeCommandSpec(
            executable: "limactl",
            arguments: ["stop", cleanInstance]
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    private func buildGuestWaylandShellCommand(
        instance: String,
        body: String,
        host: String?
    ) throws -> RuntimeCommandSpec {
        let cleanInstance = try LinuxDesktopTemplate.validatedName(instance)
        let prefix = """
        export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"; \
        if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && [ -S "$XDG_RUNTIME_DIR/bus" ]; then export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"; fi; \
        if [ -z "${WAYLAND_DISPLAY:-}" ]; then for s in "$XDG_RUNTIME_DIR"/wayland-*; do case "$s" in *.lock) continue;; esac; [ -S "$s" ] && export WAYLAND_DISPLAY="$(basename "$s")" && break; done; fi;
        """
        let script = "\(prefix) \(body)"
        let local = RuntimeCommandSpec(
            executable: "limactl",
            arguments: ["shell", cleanInstance, "--", "sh", "-lc", script]
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildThemeCommand(instance: String, theme: LiveTheme, host: String?) throws -> RuntimeCommandSpec {
        if try LinuxDesktopTemplate.validatedName(instance) == LinuxDesktop.kde.defaultDevice {
            let scheme = theme == .dark ? "BreezeDark" : "BreezeLight"
            let body = "plasma-apply-colorscheme \(scheme)"
            return try buildGuestWaylandShellCommand(instance: instance, body: body, host: host)
        }
        let schemeValue = (theme == .dark) ? "prefer-dark" : "default"
        let body = "gsettings set org.gnome.desktop.interface color-scheme \(SSHCommandBuilder.shellQuote(schemeValue))"
        return try buildGuestWaylandShellCommand(instance: instance, body: body, host: host)
    }

    public func buildOpenURLCommand(instance: String, url: String, host: String?) throws -> RuntimeCommandSpec {
        let cleanURL = try RuntimeInputSanitizer.validateDeepLink(url)
        let body = "xdg-open \(SSHCommandBuilder.shellQuote(cleanURL))"
        return try buildGuestWaylandShellCommand(instance: instance, body: body, host: host)
    }

    private func buildYdotoolBootstrapPrefix() -> String {
        """
        if [ -z "${YDOTOOL_SOCKET:-}" ]; then \
        if [ -S "$XDG_RUNTIME_DIR/.ydotool_socket" ]; then export YDOTOOL_SOCKET="$XDG_RUNTIME_DIR/.ydotool_socket"; \
        elif [ -S /tmp/.ydotool_socket ]; then export YDOTOOL_SOCKET="/tmp/.ydotool_socket"; \
        else export YDOTOOL_SOCKET="$XDG_RUNTIME_DIR/.ydotool_socket"; fi; fi; \
        if [ ! -S "$YDOTOOL_SOCKET" ]; then \
        if [ -e /dev/uinput ] && [ ! -w /dev/uinput ] && command -v sudo >/dev/null 2>&1; then sudo -n chmod 0666 /dev/uinput >/dev/null 2>&1 || true; fi; \
        if command -v systemctl >/dev/null 2>&1; then systemctl --user reset-failed ydotool.service faber-ydotoold.service >/dev/null 2>&1 || true; systemctl --user start ydotool.service >/dev/null 2>&1 || systemctl --user start faber-ydotoold.service >/dev/null 2>&1 || true; fi; \
        if [ ! -S "$YDOTOOL_SOCKET" ] && command -v ydotoold >/dev/null 2>&1; then nohup ydotoold --socket-path="$YDOTOOL_SOCKET" >/dev/null 2>&1 </dev/null & fi; \
        i=0; while [ ! -S "$YDOTOOL_SOCKET" ] && [ "$i" -lt 20 ]; do sleep 0.05; i=$((i + 1)); done; \
        fi;
        """
    }

    // On managed guests Sway supplies the virtual monitor. The shell owns the
    // inner socket, while capture and pointer input share the outer seat.
    private func desktopDisplay(_ desktop: LinuxDesktop) -> String {
        """
        set -eu
        export XDG_RUNTIME_DIR="/run/user/$(id -u)"
        export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
        test "$(cat /etc/faber-desktop)" = "\(desktop.rawValue)"
        test -f /etc/faber-native-shell
        systemctl --user is-active --quiet faber-sway.service
        systemctl --user is-active --quiet faber-shell.service
        test -S "$XDG_RUNTIME_DIR/wayland-faber"
        test -S "$XDG_RUNTIME_DIR/wayland-1"
        export WAYLAND_DISPLAY=wayland-1
        """
    }

    private func desktopInput(_ desktop: LinuxDesktop, instance: String, action: LiveInputAction, host: String?) throws -> RuntimeCommandSpec {
        let script = try desktopDisplay(desktop) + "\n" + desktopGesture(action)
        return try SSHCommandBuilder.wrap(RuntimeCommandSpec(
            executable: "limactl", arguments: ["shell", instance, "--", "sh", "-lc", script]
        ), host: host)
    }

    private func desktopGesture(_ action: LiveInputAction) throws -> String {
        func move(_ x: Double?, _ y: Double?) throws -> String {
            guard let x, let y, x >= 0, y >= 0, let ix = UInt32(exactly: x.rounded()), let iy = UInt32(exactly: y.rounded()) else {
                throw LiveRuntimeError.invalidInput("Desktop input requires finite, nonnegative coordinates.")
            }
            return "cursor set \(ix) \(iy)"
        }
        let pointer = LinuxPreviewGuest.pointerSetup
        switch action {
        case .tap(let x, let y, _):
            return try pointer + "\n" + move(x, y) + "\ncursor press button1\ncursor release button1"
        case .swipe(let x, let y, let endX, let endY, _):
            return try pointer + "\n" + move(x, y) +
                "\ncursor press button1\ntrap 'cursor release button1' EXIT\n" + move(endX, endY)
        case .type(let text, _):
            return LinuxPreviewGuest.keyboardSetup + "\nexec python3 -c \(SSHCommandBuilder.shellQuote(LinuxPreviewGuest.keyboard)) text \(SSHCommandBuilder.shellQuote(try RuntimeInputSanitizer.validateTextInput(text)))"
        case .key(let key):
            return LinuxPreviewGuest.keyboardSetup + "\nexec python3 -c \(SSHCommandBuilder.shellQuote(LinuxPreviewGuest.keyboard)) key \(SSHCommandBuilder.shellQuote(try RuntimeInputSanitizer.validateDeviceIdentifier(key)))"
        case .posture, .wait:
            throw LiveRuntimeError.invalidInput("Action is handled by LinuxLiveAdapter.")
        }
    }

    public func buildInputCommand(
        instance: String,
        action: LiveInputAction,
        host: String?
    ) throws -> RuntimeCommandSpec {
        let cleanInstance = try LinuxDesktopTemplate.validatedName(instance)
        if let desktop = LinuxDesktopTemplate.profile(cleanInstance) {
            return try desktopInput(desktop, instance: cleanInstance, action: action, host: host)
        }
        let body: String
        switch action {
        case .tap(let x, let y, _):
            guard let x, let y else {
                throw LiveRuntimeError.invalidInput("Linux tap requires explicit x and y coordinates.")
            }
            let ix = Int(x.rounded())
            let iy = Int(y.rounded())
            body = "\(buildYdotoolBootstrapPrefix()) ydotool mousemove --absolute -x \(ix) -y \(iy) && ydotool click 0xC0"
        case .type(let text, _):
            let clean = try RuntimeInputSanitizer.validateTextInput(text)
            body = "wtype -- \(SSHCommandBuilder.shellQuote(clean))"
        case .key(let name):
            let clean = try RuntimeInputSanitizer.validateDeviceIdentifier(name)
            body = "wtype -k \(SSHCommandBuilder.shellQuote(clean))"
        case .swipe(let x1, let y1, let x2, let y2, _):
            let sx1 = Int(x1.rounded())
            let sy1 = Int(y1.rounded())
            let sx2 = Int(x2.rounded())
            let sy2 = Int(y2.rounded())
            body = "\(buildYdotoolBootstrapPrefix()) ydotool mousemove --absolute -x \(sx1) -y \(sy1) && ydotool click 0x40 && ydotool mousemove --absolute -x \(sx2) -y \(sy2) && ydotool click 0x80"
        case .posture, .wait:
            throw LiveRuntimeError.invalidInput("'\(action.actionName)' is handled directly by LinuxLiveAdapter.")
        }

        return try buildGuestWaylandShellCommand(instance: cleanInstance, body: body, host: host)
    }

    public func buildCaptureCommand(instance: String, host: String?) throws -> RuntimeCommandSpec {
        let cleanInstance = try LinuxDesktopTemplate.validatedName(instance)
        if LinuxDesktopTemplate.profile(cleanInstance) != nil {
            return try buildHeadlessCaptureCommand(instance: cleanInstance, host: host)
        }
        let local = RuntimeCommandSpec(
            executable: "limactl",
            arguments: ["shell", cleanInstance, "--", "grim", "-"]
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    // MARK: - Bare-Metal Linux SSH (No limactl)

    public static func isBareMetalSSH(metadata: [String: String]) -> Bool {
        metadata["linuxRemoteKind"] == LinuxRemoteKind.bareMetalSSH.rawValue
    }

    private func buildBareMetalShellCommand(body: String, host: String) throws -> RuntimeCommandSpec {
        let prefix = """
        export PATH="/usr/local/bin:$PATH"; \
        export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"; \
        if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && [ -S "$XDG_RUNTIME_DIR/bus" ]; then export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"; fi; \
        if [ -z "${WAYLAND_DISPLAY:-}" ]; then for s in "$XDG_RUNTIME_DIR"/wayland-*; do case "$s" in *.lock) continue;; esac; [ -S "$s" ] && export WAYLAND_DISPLAY="$(basename "$s")" && break; done; fi;
        """
        let local = RuntimeCommandSpec(executable: "sh", arguments: ["-lc", "\(prefix) \(body)"])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildBareMetalCaptureCommand(
        waylandDisplay: String? = nil,
        host: String,
        logicalSize: Bool = false
    ) throws -> RuntimeCommandSpec {
        let grim = logicalSize ? "grim -s 1 -" : "grim -"
        let waylandOverride: String
        if let waylandDisplay, !waylandDisplay.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let clean = try RuntimeInputSanitizer.validateDeviceIdentifier(waylandDisplay)
            waylandOverride = "export WAYLAND_DISPLAY=\(SSHCommandBuilder.shellQuote(clean)); "
        } else {
            waylandOverride = ""
        }
        let body = """
        \(waylandOverride)if [ -n "${WAYLAND_DISPLAY:-}" ] && command -v grim >/dev/null 2>&1; then exec \(grim); fi; \
        if [ -n "${DISPLAY:-}" ] && command -v import >/dev/null 2>&1; then exec import -window root png:-; fi; \
        if [ -n "${DISPLAY:-}" ] && command -v scrot >/dev/null 2>&1; then tmp="$(mktemp /tmp/faber-x11-XXXXXX.png)" && trap 'rm -f "$tmp"' EXIT && scrot -o "$tmp" && cat "$tmp"; exit $?; fi; \
        echo "No remote display capture tool (grim/import/scrot) available" >&2; exit 127
        """
        return try buildBareMetalShellCommand(body: body, host: host)
    }

    public func buildBareMetalInputCommand(
        action: LiveInputAction,
        host: String
    ) throws -> RuntimeCommandSpec {
        let body: String
        switch action {
        case .tap(let x, let y, _):
            guard let x, let y else {
                throw LiveRuntimeError.invalidInput("Linux tap requires explicit x and y coordinates.")
            }
            let ix = Int(x.rounded())
            let iy = Int(y.rounded())
            body = "if command -v ydotool >/dev/null 2>&1; then \(buildYdotoolBootstrapPrefix()) ydotool mousemove --absolute -x \(ix) -y \(iy) && ydotool click 0xC0; elif command -v xdotool >/dev/null 2>&1; then xdotool mousemove \(ix) \(iy) click 1; else echo 'No remote pointer tool (ydotool/xdotool)' >&2; exit 127; fi"
        case .type(let text, _):
            let clean = try RuntimeInputSanitizer.validateTextInput(text)
            let q = SSHCommandBuilder.shellQuote(clean)
            body = "if [ -n \"${WAYLAND_DISPLAY:-}\" ] && command -v wtype >/dev/null 2>&1; then wtype -- \(q); elif command -v xdotool >/dev/null 2>&1; then xdotool type -- \(q); else echo 'No remote text tool (wtype/xdotool)' >&2; exit 127; fi"
        case .key(let name):
            let clean = try RuntimeInputSanitizer.validateDeviceIdentifier(name)
            let q = SSHCommandBuilder.shellQuote(clean)
            body = "if [ -n \"${WAYLAND_DISPLAY:-}\" ] && command -v wtype >/dev/null 2>&1; then wtype -k \(q); elif command -v xdotool >/dev/null 2>&1; then xdotool key \(q); else echo 'No remote key tool (wtype/xdotool)' >&2; exit 127; fi"
        case .swipe(let x1, let y1, let x2, let y2, _):
            let sx1 = Int(x1.rounded()), sy1 = Int(y1.rounded())
            let sx2 = Int(x2.rounded()), sy2 = Int(y2.rounded())
            body = "if command -v ydotool >/dev/null 2>&1; then \(buildYdotoolBootstrapPrefix()) ydotool mousemove --absolute -x \(sx1) -y \(sy1) && ydotool click 0x40 && ydotool mousemove --absolute -x \(sx2) -y \(sy2) && ydotool click 0x80; elif command -v xdotool >/dev/null 2>&1; then xdotool mousemove \(sx1) \(sy1) mousedown 1 mousemove \(sx2) \(sy2) mouseup 1; else echo 'No remote pointer tool (ydotool/xdotool)' >&2; exit 127; fi"
        case .posture, .wait:
            throw LiveRuntimeError.invalidInput("'\(action.actionName)' is handled directly by LinuxLiveAdapter.")
        }
        return try buildBareMetalShellCommand(body: body, host: host)
    }

    public func buildBareMetalOpenURLCommand(url: String, host: String) throws -> RuntimeCommandSpec {
        let cleanURL = try RuntimeInputSanitizer.validateDeepLink(url)
        return try buildBareMetalShellCommand(body: "xdg-open \(SSHCommandBuilder.shellQuote(cleanURL))", host: host)
    }

    public func buildBareMetalThemeCommand(theme: LiveTheme, host: String) throws -> RuntimeCommandSpec {
        let schemeValue = (theme == .dark) ? "prefer-dark" : "default"
        return try buildBareMetalShellCommand(
            body: "gsettings set org.gnome.desktop.interface color-scheme \(SSHCommandBuilder.shellQuote(schemeValue))",
            host: host
        )
    }

    public func buildBareMetalAXTreeCommand(
        process: String? = nil,
        title: String? = nil,
        maxDepth: Int = 8,
        host: String
    ) throws -> RuntimeCommandSpec {
        let clampedDepth = max(1, min(16, maxDepth))
        let cleanProcess = try process.flatMap { raw -> String? in
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : try RuntimeInputSanitizer.validateTextInput(t)
        }
        let cleanTitle = try title.flatMap { raw -> String? in
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : try RuntimeInputSanitizer.validateTextInput(t)
        }
        var envExports = ["export FABER_AX_MAX_DEPTH=\(clampedDepth)"]
        if let cleanProcess { envExports.append("export FABER_AX_PROCESS=\(SSHCommandBuilder.shellQuote(cleanProcess))") }
        if let cleanTitle { envExports.append("export FABER_AX_TITLE=\(SSHCommandBuilder.shellQuote(cleanTitle))") }
        return try buildBareMetalShellCommand(
            body: "\(envExports.joined(separator: "; ")); python3 -c \(SSHCommandBuilder.shellQuote(Self.axTreeWalkerScript))",
            host: host
        )
    }

    public func buildBareMetalLogsCommand(host: String) throws -> RuntimeCommandSpec {
        try buildBareMetalShellCommand(
            body: "journalctl --user --no-pager --no-hostname --output=short-iso-precise --lines=2000 --quiet",
            host: host
        )
    }

    public func buildBareMetalForegroundCommand(host: String) throws -> RuntimeCommandSpec {
        let script = """
        import json, subprocess
        app = None
        title = None
        def run(cmd):
            try:
                out = subprocess.check_output(cmd, stderr=subprocess.DEVNULL, timeout=2)
                return out.decode('utf-8', 'replace').strip()
            except Exception:
                return ''
        wid = run(['xdotool', 'getactivewindow'])
        if wid:
            t = run(['xdotool', 'getwindowname', wid])
            if t: title = t
            pid = run(['xdotool', 'getwindowpid', wid])
            if pid.isdigit():
                c = run(['ps', '-p', pid, '-o', 'comm='])
                if c: app = c
        if not title:
            lines = run(['wmctrl', '-lp']).splitlines()
            if lines:
                active = run(['xprop', '-root', '_NET_ACTIVE_WINDOW'])
                if '0x' in active:
                    hex_id = active.split()[-1].lower().lstrip('0x')
                    for line in lines:
                        parts = line.split(None, 4)
                        if len(parts) >= 5 and parts[0].lower().lstrip('0x') == hex_id:
                            title = parts[4].strip() or None
                            if parts[2].isdigit() and not app:
                                c = run(['ps', '-p', parts[2], '-o', 'comm='])
                                if c: app = c
                            break
        print(json.dumps({'ok': True, 'foregroundApp': app, 'foregroundWindowTitle': title}))
        """
        return try buildBareMetalShellCommand(
            body: "python3 -c \(SSHCommandBuilder.shellQuote(script))",
            host: host
        )
    }

    public func foregroundWindow(host: String) throws -> (foregroundApp: String?, foregroundWindowTitle: String?) {
        let spec = try buildBareMetalForegroundCommand(host: host)
        let out = try executor.executeChecked(spec)
        return try Self.parseForegroundJSON(out.stdout)
    }

    public static func parseForegroundJSON(_ data: Data) throws -> (foregroundApp: String?, foregroundWindowTitle: String?) {
        struct Payload: Decodable {
            let ok: Bool?
            let foregroundApp: String?
            let foregroundWindowTitle: String?
        }
        let raw = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = raw.firstIndex(of: "{"),
              let end = raw.lastIndex(of: "}"),
              start <= end else {
            throw LiveRuntimeError.ioFailed("Linux foreground output did not contain JSON.")
        }
        let decoded = try JSONDecoder().decode(Payload.self, from: Data(raw[start...end].utf8))
        let app = decoded.foregroundApp?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = decoded.foregroundWindowTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ((app?.isEmpty == false) ? app : nil, (title?.isEmpty == false) ? title : nil)
    }

    /// Builds a headless Wayland capture command for Lima guests (`limactl shell <instance>`)
    /// that ensures `XDG_RUNTIME_DIR` and `WAYLAND_DISPLAY` are exported before invoking `grim -`.
    public func buildHeadlessCaptureCommand(
        instance: String,
        waylandDisplay: String? = nil,
        host: String? = nil,
        logicalSize: Bool = false
    ) throws -> RuntimeCommandSpec {
        let cleanInstance = try LinuxDesktopTemplate.validatedName(instance)
        let grim = logicalSize ? "grim -s 1 -" : "grim -"
        let script: String
        if let desktop = LinuxDesktopTemplate.profile(cleanInstance) {
            script = desktopDisplay(desktop) + "\nexec \(grim)"
        } else if let waylandDisplay, !waylandDisplay.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let cleanDisplay = try RuntimeInputSanitizer.validateDeviceIdentifier(waylandDisplay)
            script = "export XDG_RUNTIME_DIR=\"${XDG_RUNTIME_DIR:-/run/user/$(id -u)}\"; export WAYLAND_DISPLAY=\"\(cleanDisplay)\"; exec \(grim)"
        } else {
            script = """
            export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"; \
            find_sock() { for s in "$XDG_RUNTIME_DIR"/wayland-*; do case "$s" in *.lock) continue;; esac; [ -S "$s" ] && printf '%s' "$(basename "$s")" && return 0; done; return 1; }; \
            if [ -z "${WAYLAND_DISPLAY:-}" ]; then WAYLAND_DISPLAY="$(find_sock || true)"; [ -n "$WAYLAND_DISPLAY" ] && export WAYLAND_DISPLAY; fi; \
            if [ -z "${WAYLAND_DISPLAY:-}" ] && command -v systemctl >/dev/null 2>&1; then systemctl --user start faber-sway.service >/dev/null 2>&1 && sleep 1; WAYLAND_DISPLAY="$(find_sock || true)"; [ -n "$WAYLAND_DISPLAY" ] && export WAYLAND_DISPLAY; fi; \
            exec \(grim)
            """
        }
        let local = RuntimeCommandSpec(
            executable: "limactl",
            arguments: ["shell", cleanInstance, "--", "sh", "-lc", script]
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    /// Shared AT-SPI2 desktop walker executed inside Lima guests and bare-metal Linux SSH sessions.
    private static let axTreeWalkerScript = """
        import json, math, os, subprocess, sys
        try:
            import gi
            gi.require_version('Atspi', '2.0')
            from gi.repository import Atspi, GLib
        except Exception as exc:
            sys.stderr.write(f"AT-SPI2 unavailable in guest: {exc}\\n")
            sys.exit(2)

        proc_filter = os.environ.get('FABER_AX_PROCESS', '').lower().strip()
        title_filter = os.environ.get('FABER_AX_TITLE', '').lower().strip()
        max_depth = max(1, min(16, int(os.environ.get('FABER_AX_MAX_DEPTH', '8'))))

        # Check the isolated guest, never the host. Keep inspection operable
        # when the prerequisite is absent and carry the result to the audit.
        try:
            families = subprocess.check_output(['fc-list', ':', 'family'], text=True, timeout=2)
            cjk_verified = any('Noto Sans CJK SC' == family.strip()
                               for line in families.splitlines() for family in line.split(','))
        except (OSError, subprocess.SubprocessError, UnicodeError):
            cjk_verified = False

        def rgb(value):
            parts = (value or '').split(',')
            if len(parts) == 3 and all(p.strip().isdigit() and 0 <= int(p) <= 255 for p in parts):
                return 'rgb(' + ','.join(p.strip() for p in parts) + ')'
            return None

        def measurements(acc):
            result = {}
            try:
                attrs = acc.get_attributes() or {}
                row = (attrs.get('faber-row-group') or attrs.get('row-group') or '').strip()
                if row and attrs.get('widget-type') != 'AdwWindowTitle':
                    result['rowGroup'] = row
            except Exception:
                pass
            try:
                text = acc.get_text_iface()
                count = text.get_character_count() if text is not None else 0
                if count > 0:
                    # Read style only, never the text of an entry. A single
                    # sample is representative only for a uniform text run.
                    attrs, start, end = text.get_attribute_run(0, True)
                    if start == 0 and end >= count:
                        result['fgColor'] = rgb(attrs.get('fg-color'))
                        result['bgColor'] = rgb(attrs.get('bg-color'))
                        size = float(attrs.get('size', '0'))
                        if math.isfinite(size) and size > 0:
                            result['fontSizePt'] = size
            except Exception:
                pass
            return result

        def wayland_window_offset(target_pid):
            def find_sway(node):
                if node.get('pid') == target_pid and node.get('rect'):
                    return node['rect']
                for child in (node.get('nodes') or []) + (node.get('floating_nodes') or []):
                    hit = find_sway(child)
                    if hit is not None:
                        return hit
                return None

            if os.environ.get('HYPRLAND_INSTANCE_SIGNATURE'):
                try:
                    raw = subprocess.check_output(['hyprctl', 'activewindow', '-j'], text=True, timeout=2)
                    data = json.loads(raw)
                    at = data.get('at') or []
                    if len(at) == 2 and (not target_pid or data.get('pid') == target_pid):
                        return (int(at[0]), int(at[1]))
                except Exception:
                    pass
            if os.environ.get('SWAYSOCK'):
                try:
                    raw = subprocess.check_output(['swaymsg', '-t', 'get_tree'], text=True, timeout=2)
                    rect = find_sway(json.loads(raw))
                    if rect is not None:
                        return (int(rect.get('x', 0)), int(rect.get('y', 0)))
                except Exception:
                    pass
            return (0, 0)

        _active_win_offset = [0, 0]

        def dump(acc, depth, win_offset=None):
            if win_offset is None:
                win_offset = tuple(_active_win_offset)
            name = (acc.get_name() or '').strip()
            role = (acc.get_role_name() or 'accessible').strip()
            bounds = {'x': 0, 'y': 0, 'width': 0, 'height': 0}
            try:
                comp = acc.get_component_iface()
                if comp is not None:
                    r = comp.get_extents(Atspi.CoordType.SCREEN)
                    bounds = {'x': int(r.x), 'y': int(r.y), 'width': max(0, int(r.width)), 'height': max(0, int(r.height))}
                    if bounds['x'] == 0 and bounds['y'] == 0:
                        rw = comp.get_extents(Atspi.CoordType.WINDOW)
                        if int(rw.width) > 0 and int(rw.height) > 0:
                            bounds = {
                                'x': int(rw.x + win_offset[0]),
                                'y': int(rw.y + win_offset[1]),
                                'width': max(0, int(rw.width)),
                                'height': max(0, int(rw.height)),
                            }
            except Exception:
                pass
            enabled = True
            focused = False
            offscreen = None
            try:
                st = acc.get_state_set()
                enabled = bool(st.contains(Atspi.StateType.ENABLED) or st.contains(Atspi.StateType.SENSITIVE))
                focused = bool(st.contains(Atspi.StateType.FOCUSED))
                offscreen = not st.contains(Atspi.StateType.SHOWING)
            except Exception:
                pass
            children = []
            if depth < max_depth:
                count = min(64, acc.get_child_count())
                for idx in range(count):
                    c = acc.get_child_at_index(idx)
                    if c is not None:
                        children.append(dump(c, depth + 1, win_offset))
            interactive = None
            try:
                actions = acc.get_action_iface()
                if actions is not None and actions.get_n_actions() > 0:
                    interactive = True
            except Exception:
                pass
            aid = ''
            try:
                aid = acc.get_accessible_id() or ''
            except Exception:
                pass
            return {
                'automationId': aid,
                'name': name,
                'controlType': role,
                'bounds': bounds,
                'isEnabled': enabled,
                'hasKeyboardFocus': focused,
                'isOffscreen': offscreen,
                'isInteractive': interactive,
                **measurements(acc),
                'children': children,
            }

        pid = int(os.environ.get("FABER_AX_PID", "0"))
        def snapshot():
            desktop = Atspi.get_desktop(0)
            apps = []
            for idx in range(desktop.get_child_count()):
                app = desktop.get_child_at_index(idx)
                if app is None or (pid and app.get_process_id() != pid):
                    continue
                aname = (app.get_name() or '').lower()
                if not pid and proc_filter and proc_filter not in aname:
                    continue
                app_pid = 0
                try:
                    app_pid = int(app.get_process_id())
                except Exception:
                    pass
                ox, oy = wayland_window_offset(app_pid)
                _active_win_offset[0], _active_win_offset[1] = ox, oy
                node = dump(app, 2)
                if title_filter and title_filter not in json.dumps(node).lower():
                    continue
                apps.append(node)
            return apps

        # A GTK redraw can retire an object between enumeration and reading
        # its role. Restart from the root, never grade a partial tree.
        for attempt in range(3):
            try:
                apps = snapshot()
                if apps or not pid:
                    break
                if attempt == 2:
                    sys.exit("No AT-SPI tree for the managed client")
            except GLib.Error as exc:
                if exc.domain != "atspi_error" or exc.code != 1 or attempt == 2:
                    raise
            import time
            time.sleep(0.05)

        root = apps[0] if len(apps) == 1 else {
            'automationId': 'linux-desktop',
            'name': 'Desktop',
            'controlType': 'desktop',
            'bounds': {'x': 0, 'y': 0, 'width': 1920, 'height': 1080},
            'isEnabled': True,
            'hasKeyboardFocus': False,
            'children': apps,
        }
        root['fontCJKVerified'] = cjk_verified
        print(json.dumps(root))
        """

    private static let axActionScript = """
        import os, sys, gi
        gi.require_version('Atspi', '2.0')
        from gi.repository import Atspi

        proc_filter = os.environ.get('FABER_AX_PROCESS', '').strip().lower()
        target_name = os.environ.get('FABER_AX_TARGET', '').strip()
        max_depth = int(os.environ.get('FABER_AX_MAX_DEPTH', '16'))
        preferred = ('click', 'press', 'activate', 'open')

        def match_and_act(acc, depth):
            name = (acc.get_name() or '').strip()
            aid = ''
            try:
                aid = (acc.get_accessible_id() or '').strip()
            except Exception:
                pass
            if target_name and (name == target_name or aid == target_name):
                actions = acc.get_action_iface()
                if actions is not None:
                    n = actions.get_n_actions()
                    if n > 0:
                        chosen = 0
                        for idx in range(n):
                            aname = (actions.get_name(idx) or '').strip().lower()
                            if aname in preferred:
                                chosen = idx
                                break
                        return bool(actions.do_action(chosen))
            if depth < max_depth:
                count = min(64, acc.get_child_count())
                for idx in range(count):
                    c = acc.get_child_at_index(idx)
                    if c is not None and match_and_act(c, depth + 1):
                        return True
            return False

        desktop = Atspi.get_desktop(0)
        for idx in range(desktop.get_child_count()):
            app = desktop.get_child_at_index(idx)
            if app is None:
                continue
            aname = (app.get_name() or '').lower()
            if proc_filter and proc_filter not in aname:
                continue
            if match_and_act(app, 2):
                print('ok')
                sys.exit(0)
        sys.exit('AT-SPI2 action target not found')
        """

    /// Builds an AT-SPI2 `Action.do_action` click fallback command for Wayland/GTK4 targets.
    public func buildBareMetalAXActionCommand(
        target: String,
        process: String? = nil,
        maxDepth: Int = 16,
        host: String
    ) throws -> RuntimeCommandSpec {
        let cleanTarget = try RuntimeInputSanitizer.validateTextInput(target)
        let clampedDepth = max(1, min(16, maxDepth))
        let cleanProcess = try process.flatMap { raw -> String? in
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : try RuntimeInputSanitizer.validateTextInput(t)
        }
        var envExports = [
            "export FABER_AX_MAX_DEPTH=\(clampedDepth)",
            "export FABER_AX_TARGET=\(SSHCommandBuilder.shellQuote(cleanTarget))",
        ]
        if let cleanProcess {
            envExports.append("export FABER_AX_PROCESS=\(SSHCommandBuilder.shellQuote(cleanProcess))")
        }
        return try buildBareMetalShellCommand(
            body: "\(envExports.joined(separator: "; ")); python3 -c \(SSHCommandBuilder.shellQuote(Self.axActionScript))",
            host: host
        )
    }

    /// Builds an AT-SPI2 Python accessibility tree dump command executed inside the Lima Linux guest.
    public func buildAXTreeCommand(
        instance: String,
        process: String? = nil,
        title: String? = nil,
        maxDepth: Int = 8,
        host: String? = nil
    ) throws -> RuntimeCommandSpec {
        let cleanInstance = try LinuxDesktopTemplate.validatedName(instance)
        let clampedDepth = max(1, min(16, maxDepth))
        let cleanProcess = try process.flatMap { raw -> String? in
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : try RuntimeInputSanitizer.validateTextInput(t)
        }
        let cleanTitle = try title.flatMap { raw -> String? in
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : try RuntimeInputSanitizer.validateTextInput(t)
        }

        let pyScript = Self.axTreeWalkerScript

        var envExports = ["export FABER_AX_MAX_DEPTH=\(clampedDepth)"]
        if let desktop = LinuxDesktopTemplate.profile(cleanInstance) {
            envExports += [
                "FABER_AX_PID=$(systemctl --user show faber-mochie-\(desktop.rawValue).service -p MainPID --value)",
                #"test "$FABER_AX_PID" -gt 1 || exit 1"#,
                "export FABER_AX_PID"
            ]
        }
        if let cleanProcess {
            envExports.append("export FABER_AX_PROCESS=\(SSHCommandBuilder.shellQuote(cleanProcess))")
        }
        if let cleanTitle {
            envExports.append("export FABER_AX_TITLE=\(SSHCommandBuilder.shellQuote(cleanTitle))")
        }
        let body = "\(envExports.joined(separator: "; ")); python3 -c \(SSHCommandBuilder.shellQuote(pyScript))"

        let prefix = """
        export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"; \
        if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && [ -S "$XDG_RUNTIME_DIR/bus" ]; then export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"; fi; \
        if [ -z "${WAYLAND_DISPLAY:-}" ]; then for s in "$XDG_RUNTIME_DIR"/wayland-*; do case "$s" in *.lock) continue;; esac; [ -S "$s" ] && export WAYLAND_DISPLAY="$(basename "$s")" && break; done; fi;
        """
        let local = RuntimeCommandSpec(
            executable: "limactl",
            arguments: ["shell", cleanInstance, "--", "sh", "-lc", "\(prefix) \(body)"]
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public static func parseAXTreeJSON(_ data: Data, maxDepth: Int = 8) throws -> LiveAXNode {
        let raw = String(data: data, encoding: .utf8) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}") else {
            throw LiveRuntimeError.ioFailed("Linux AT-SPI ax-tree output did not contain JSON.")
        }
        let jsonData = Data(trimmed[start...end].utf8)
        do {
            let decoded = try JSONDecoder().decode(LiveAXNode.self, from: jsonData)
            return decoded.clipped(toMaxDepth: maxDepth)
        } catch {
            throw LiveRuntimeError.ioFailed("Failed to decode Linux AT-SPI ax-tree JSON: \(error.localizedDescription)")
        }
    }

    // MARK: - Private Helpers

    private func lookupLimaInstance(instance: String, host: String?) -> (status: String, backend: String?)? {
        do {
            let spec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: "limactl", arguments: ["list", "--format", "{{.Name}}\t{{.Status}}\t{{.VMType}}"]),
                host: host
            )
            let out = try executor.execute(spec)
            guard out.exitCode == 0 else { return nil }
            for line in out.stdoutString.split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: "\t", maxSplits: 2).map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                if parts.count >= 2, parts[0] == instance {
                    return (parts[1], parts.count == 3 ? parts[2] : nil)
                }
            }
            return nil
        } catch {
            return nil
        }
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
            return try LinuxDesktopTemplate.validatedName(device)
        }
        if let meta = session?.metadata["instance"], !meta.isEmpty {
            return try LinuxDesktopTemplate.validatedName(meta)
        }
        return Self.defaultInstanceName
    }
}
