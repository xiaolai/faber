import Darwin
import Foundation
#if !FABER_APP_STORE && canImport(Virtualization)
import Virtualization
#endif

// MARK: - Apple macOS 2-VM EULA Guard

/// Enforces Apple's macOS Software License Agreement limit of at most 2 concurrent macOS VMs per host.
public enum MacOSEULAGuard {
    public static let maxConcurrentMacOSVMs = 2

    public static func validateCanStart(activeMacOSVMCount: Int) throws {
        guard activeMacOSVMCount >= 0 else {
            throw LiveRuntimeError.invalidInput("Active macOS VM count cannot be negative.")
        }
        guard activeMacOSVMCount < maxConcurrentMacOSVMs else {
            throw LiveRuntimeError.invalidInput(
                "Apple macOS EULA limit reached: at most \(maxConcurrentMacOSVMs) concurrent macOS VMs may run per Apple Silicon host (active=\(activeMacOSVMCount)). Stop an existing macOS VM or offload to a remote Mac mini via `--host <ssh>`."
            )
        }
    }
}

// MARK: - APFS Copy-on-Write Clone Helper

/// Performs instant APFS Copy-on-Write cloning (`clonefile(2)`) for macOS VM base images and bundles.
public enum APFSCoWCloner {
    public static func clone(source: URL, destination: URL) throws {
        let fm = FileManager.default
        let srcPath = source.standardizedFileURL.path
        let dstPath = destination.standardizedFileURL.path

        guard fm.fileExists(atPath: srcPath) else {
            throw LiveRuntimeError.ioFailed("APFS CoW source does not exist: '\(srcPath)'.")
        }
        var st = stat()
        if lstat(srcPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            throw LiveRuntimeError.invalidInput("APFS CoW source must not be a symlink: '\(srcPath)'.")
        }
        if fm.fileExists(atPath: dstPath) {
            throw LiveRuntimeError.ioFailed("APFS CoW destination already exists: '\(dstPath)'.")
        }

        try fm.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let rc = clonefile(srcPath, dstPath, 0)
        if rc != 0 {
            let errStr = String(cString: strerror(errno))
            throw LiveRuntimeError.ioFailed(
                "APFS clonefile('\(srcPath)' -> '\(dstPath)') failed: \(errStr)"
            )
        }
    }
}

// MARK: - Native VZMacOSVirtualMachine Configuration Model

/// Declarative configuration for a native macOS guest running on Apple Silicon `Virtualization.framework`.
public struct MacOSVMConfigurationSpec: Codable, Equatable, Hashable, Sendable {
    public let vmName: String
    public let cpuCount: Int
    public let memoryGiB: Int
    public let displayWidth: Int
    public let displayHeight: Int
    public let pixelsPerInch: Int
    public let diskImagePath: String
    public let auxiliaryStoragePath: String
    public let hardwareModelData: Data?
    public let machineIdentifierData: Data?
    public let mailboxHostPath: String?
    public let mailboxShareTag: String
    public let gvproxyConfig: GVProxyNetworkConfig?
    public let stateFilePath: String?

    public init(
        vmName: String = "faber-macos",
        cpuCount: Int = 4,
        memoryGiB: Int = 8,
        displayWidth: Int = 1512,
        displayHeight: Int = 982,
        pixelsPerInch: Int = 144,
        diskImagePath: String,
        auxiliaryStoragePath: String,
        hardwareModelData: Data? = nil,
        machineIdentifierData: Data? = nil,
        mailboxHostPath: String? = nil,
        mailboxShareTag: String = VirtioFSMailbox.defaultShareTag,
        gvproxyConfig: GVProxyNetworkConfig? = nil,
        stateFilePath: String? = nil
    ) {
        self.vmName = vmName
        self.cpuCount = cpuCount
        self.memoryGiB = memoryGiB
        self.displayWidth = displayWidth
        self.displayHeight = displayHeight
        self.pixelsPerInch = pixelsPerInch
        self.diskImagePath = diskImagePath
        self.auxiliaryStoragePath = auxiliaryStoragePath
        self.hardwareModelData = hardwareModelData
        self.machineIdentifierData = machineIdentifierData
        self.mailboxHostPath = mailboxHostPath
        self.mailboxShareTag = mailboxShareTag
        self.gvproxyConfig = gvproxyConfig
        self.stateFilePath = stateFilePath
    }

    public func validate() throws {
        _ = try RuntimeInputSanitizer.validateDeviceIdentifier(vmName)
        guard (2...32).contains(cpuCount) else {
            throw LiveRuntimeError.invalidInput("macOS VM cpuCount (\(cpuCount)) must be within 2...32.")
        }
        guard (4...128).contains(memoryGiB) else {
            throw LiveRuntimeError.invalidInput("macOS VM memoryGiB (\(memoryGiB)) must be within 4...128.")
        }
        guard displayWidth >= 800, displayHeight >= 600, (72...326).contains(pixelsPerInch) else {
            throw LiveRuntimeError.invalidInput("macOS VM display dimensions or PPI out of supported range.")
        }
        guard !diskImagePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LiveRuntimeError.invalidInput("macOS VM diskImagePath must not be empty.")
        }
        guard !auxiliaryStoragePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LiveRuntimeError.invalidInput("macOS VM auxiliaryStoragePath must not be empty.")
        }
        if let gvproxyConfig {
            try gvproxyConfig.validate()
        }
    }

    #if !FABER_APP_STORE && canImport(Virtualization) && arch(arm64)
    /// Constructs a validated `VZVirtualMachineConfiguration` backed by `VZMacOSBootLoader`,
    /// `VZMacPlatformConfiguration`, `VZMacGraphicsDeviceConfiguration`, `VirtioFSMailbox`, and NAT networking.
    public func makeVZConfiguration() throws -> VZVirtualMachineConfiguration {
        try validate()

        guard let hwData = hardwareModelData,
              let hardwareModel = VZMacHardwareModel(dataRepresentation: hwData),
              hardwareModel.isSupported else {
            throw LiveRuntimeError.invalidInput(
                "Missing or unsupported VZMacHardwareModel data representation for macOS VM '\(vmName)'."
            )
        }

        let machineIdentifier: VZMacMachineIdentifier
        if let idData = machineIdentifierData,
           let parsed = VZMacMachineIdentifier(dataRepresentation: idData) {
            machineIdentifier = parsed
        } else {
            machineIdentifier = VZMacMachineIdentifier()
        }

        let auxURL = URL(fileURLWithPath: auxiliaryStoragePath)
        let auxStorage: VZMacAuxiliaryStorage
        if FileManager.default.fileExists(atPath: auxURL.path) {
            auxStorage = VZMacAuxiliaryStorage(url: auxURL)
        } else {
            auxStorage = try VZMacAuxiliaryStorage(
                creatingStorageAt: auxURL,
                hardwareModel: hardwareModel,
                options: [.allowOverwrite]
            )
        }

        let platform = VZMacPlatformConfiguration()
        platform.hardwareModel = hardwareModel
        platform.machineIdentifier = machineIdentifier
        platform.auxiliaryStorage = auxStorage

        let config = VZVirtualMachineConfiguration()
        config.platform = platform
        config.bootLoader = VZMacOSBootLoader()
        config.cpuCount = min(max(cpuCount, VZVirtualMachineConfiguration.minimumAllowedCPUCount),
                              VZVirtualMachineConfiguration.maximumAllowedCPUCount)
        let bytes = UInt64(memoryGiB) * 1024 * 1024 * 1024
        config.memorySize = min(max(bytes, VZVirtualMachineConfiguration.minimumAllowedMemorySize),
                                VZVirtualMachineConfiguration.maximumAllowedMemorySize)

        let graphics = VZMacGraphicsDeviceConfiguration()
        graphics.displays = [
            VZMacGraphicsDisplayConfiguration(
                widthInPixels: displayWidth,
                heightInPixels: displayHeight,
                pixelsPerInch: pixelsPerInch
            ),
        ]
        config.graphicsDevices = [graphics]
        config.keyboards = [VZMacKeyboardConfiguration()]
        config.pointingDevices = [VZMacTrackpadConfiguration()]
        config.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]

        let net = VZVirtioNetworkDeviceConfiguration()
        net.attachment = VZNATNetworkDeviceAttachment()
        config.networkDevices = [net]

        let diskAttachment = try VZDiskImageStorageDeviceAttachment(
            url: URL(fileURLWithPath: diskImagePath),
            readOnly: false
        )
        config.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: diskAttachment)]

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

    /// Saves a paused `VZVirtualMachine` state snapshot to `stateURL` for fast warm resume.
    @MainActor
    public static func saveMachineState(vm: VZVirtualMachine, to stateURL: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            vm.saveMachineStateTo(url: stateURL) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    /// Restores a `VZVirtualMachine` from a previously saved state snapshot.
    @MainActor
    public static func restoreMachineState(vm: VZVirtualMachine, from stateURL: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            vm.restoreMachineStateFrom(url: stateURL) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }
    #endif
}

// MARK: - Tier 2 macOS Live Adapter (Virtualization.framework + Remote Build Mini Offload)

/// Tier 2 macOS live surface adapter supporting native Apple Silicon `Virtualization.framework`
/// (`VZMacOSVirtualMachine` + `VirtioFSMailbox` + 2-VM EULA guard + APFS CoW clones) and
/// remote macOS build mini offload (`--host <ssh>`) using `/usr/bin/open`, appearance AppleScript,
/// and `screencapture` / `ScreenCaptureKit`.
public struct MacOSLiveAdapter: LiveSurfaceAdapter {
    public static let defaultVMName = "faber-macos"

    public let platform: LivePlatform = .macos
    public let isImplemented: Bool = true
    public let executor: any RuntimeCommandExecutor

    public init(executor: any RuntimeCommandExecutor = ProcessCommandExecutor()) {
        self.executor = executor
    }

    // MARK: - Probe

    public func probe(host: String?) -> LiveCapabilityStatus {
        let prober = ToolProber(executor: executor)
        let vz = probeVirtualizationFramework(host: host)
        let tart = prober.probeTool("tart", versionArgs: ["--version"], host: host)
        let gvproxy = prober.probeTool("gvproxy", versionArgs: ["-version"], host: host)
        let screencapture = prober.probeTool("screencapture", versionArgs: [], host: host)
        let vms = tart.available ? discoverTartVMs(host: host) : []
        let label = normalizedRemoteHost(host) ?? "local"

        let note: String = {
            if vz.available && tart.available {
                return "Virtualization.framework (VZMacOSBootLoader, 2-VM EULA guard) + Tart + screencapture ready."
            }
            if vz.available {
                return "Virtualization.framework (VZMacOSBootLoader + VirtioFSMailbox) & remote macOS ScreenCaptureKit/open offload ready."
            }
            if screencapture.available {
                return "Remote macOS host offload (open + screencapture) ready via --host <ssh>."
            }
            return "Requires Apple Silicon macOS host (Virtualization.framework) or --host <remote-mac-mini>."
        }()

        return LiveCapabilityStatus(
            platform: .macos,
            tier: platform.tier,
            available: vz.available || tart.available || screencapture.available,
            implemented: true,
            host: label,
            tools: [vz, tart, gvproxy, screencapture],
            devices: vms,
            notes: note
        )
    }

    // MARK: - Lifecycle

    public func start(options: LiveStartOptions) throws -> LiveSession {
        let host = normalizedRemoteHost(options.host)
        let hostLabel = try host.map(RuntimeInputSanitizer.validateRemoteHost) ?? "local"
        let vmName = try options.device.map(RuntimeInputSanitizer.validateDeviceIdentifier)
            ?? Self.defaultVMName

        if let host {
            // Remote macOS build mini offload: verify reachability via `sw_vers -productVersion`.
            let pingSpec = try buildRemoteAttachCommand(host: host)
            let out = try executor.execute(pingSpec)
            if out.exitCode != 0 {
                throw LiveRuntimeError.commandFailed(
                    command: pingSpec.displayString,
                    exitCode: out.exitCode,
                    stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
            let osVersion = out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            return LiveSession(
                sessionId: "macos-\(UUID().uuidString.prefix(8).lowercased())",
                platform: .macos,
                device: vmName,
                posture: options.posture ?? .desktop,
                host: hostLabel,
                status: "running",
                startedAt: ISO8601DateFormatter().string(from: Date()),
                metadata: [
                    "mode": "remote-host",
                    "vmName": vmName,
                    "macosVersion": osVersion.isEmpty ? "unknown" : osVersion,
                ]
            )
        }

        // Local VM start: enforce 2-VM Apple EULA guard before launching.
        let runningVMs = countRunningTartVMs(host: nil)
        try MacOSEULAGuard.validateCanStart(activeMacOSVMCount: runningVMs)

        let startSpec = try buildStartCommand(vmName: vmName, host: nil)
        let out = try executor.execute(startSpec)
        if out.exitCode != 0 && !out.stderrString.localizedCaseInsensitiveContains("already running") {
            throw LiveRuntimeError.commandFailed(
                command: startSpec.displayString,
                exitCode: out.exitCode,
                stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        return LiveSession(
            sessionId: "macos-\(UUID().uuidString.prefix(8).lowercased())",
            platform: .macos,
            device: vmName,
            posture: options.posture ?? .desktop,
            host: hostLabel,
            status: "running",
            startedAt: ISO8601DateFormatter().string(from: Date()),
            metadata: [
                "mode": "vz-vm",
                "vmName": vmName,
            ]
        )
    }

    public func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
        let cleanHost = try normalizedRemoteHost(host).map(RuntimeInputSanitizer.validateRemoteHost)
        if let cleanHost {
            return LiveActionReceipt(
                ok: true,
                platform: .macos,
                sessionId: sessionId,
                action: "stop",
                detail: "Detached remote macOS session '\(sessionId)' on host '\(cleanHost)'.",
                commands: []
            )
        }

        let stopSpec = try buildStopCommand(vmName: Self.defaultVMName, host: nil)
        let out = try executor.execute(stopSpec)
        if out.exitCode != 0 && !out.stderrString.localizedCaseInsensitiveContains("not running") {
            throw LiveRuntimeError.commandFailed(
                command: stopSpec.displayString,
                exitCode: out.exitCode,
                stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return LiveActionReceipt(
            ok: true,
            platform: .macos,
            sessionId: sessionId,
            action: "stop",
            detail: "Stopped macOS VM session '\(sessionId)'.",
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
        let host = sessionHost(session)
        var executed: [String] = []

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
                platform: .macos,
                sessionId: session?.sessionId,
                action: "navigate",
                detail: "Enqueued macOS VirtioFS mailbox navigation for route '\(route.id)' -> '\(deepLink)'.",
                commands: [],
                artifactPath: reqURL.path
            )
        }

        if let theme {
            let themeSpec = try buildThemeCommand(theme: theme, host: host)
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

        let openSpec = try buildOpenURLCommand(url: deepLink, host: host)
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
            platform: .macos,
            sessionId: session?.sessionId,
            action: "navigate",
            detail: "Opened '\(deepLink)' on macOS target '\(host ?? "local")' (route=\(route.id)).",
            commands: executed
        )
    }

    // MARK: - Input

    public func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
        let host = sessionHost(session)

        if case .wait(let ms) = action {
            if ms > 0 {
                Thread.sleep(forTimeInterval: Double(min(ms, 30_000)) / 1000.0)
            }
            return LiveActionReceipt(
                ok: true,
                platform: .macos,
                sessionId: session?.sessionId,
                action: "wait",
                detail: "Waited \(ms)ms on macOS live surface.",
                commands: []
            )
        }

        if case .posture(let posture) = action {
            let vp = posture.defaultViewport
            return LiveActionReceipt(
                ok: true,
                platform: .macos,
                sessionId: session?.sessionId,
                action: "posture",
                detail: "Recorded macOS window posture '\(posture.rawValue)' (\(vp.width)x\(vp.height)).",
                commands: []
            )
        }

        if let mailboxPath = session?.metadata["mailboxPath"], !mailboxPath.isEmpty {
            let mailbox = try VirtioFSMailbox(rootDirectory: URL(fileURLWithPath: mailboxPath))
            let req = MailboxRequest(action: action.actionName, payload: mailboxPayload(for: action))
            let reqURL = try mailbox.enqueueRequest(req)
            return LiveActionReceipt(
                ok: true,
                platform: .macos,
                sessionId: session?.sessionId,
                action: action.actionName,
                detail: "Enqueued macOS mailbox '\(action.actionName)' input.",
                commands: [],
                artifactPath: reqURL.path
            )
        }

        let spec = try buildInputCommand(action: action, host: host)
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
            platform: .macos,
            sessionId: session?.sessionId,
            action: action.actionName,
            detail: "Executed macOS '\(action.actionName)' input on '\(host ?? "local")'.",
            commands: [spec.displayString]
        )
    }

    // MARK: - Capture

    public func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
        let host = sessionHost(session)
        let outURL = URL(fileURLWithPath: outputPath)
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        if let host {
            let remoteTmp = "/tmp/faber-macos-cap-\(UUID().uuidString.lowercased()).png"
            let capSpec = try buildCaptureCommand(outputPath: remoteTmp, host: host)
            let capOut = try executor.execute(capSpec)
            if capOut.exitCode != 0 {
                throw LiveRuntimeError.commandFailed(
                    command: capSpec.displayString,
                    exitCode: capOut.exitCode,
                    stderr: capOut.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
            let catSpec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: "/bin/cat", arguments: [remoteTmp]),
                host: host
            )
            let catOut = try executor.execute(catSpec)
            let rmSpec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: "/bin/rm", arguments: ["-f", remoteTmp]),
                host: host
            )
            _ = try? executor.execute(rmSpec)

            if catOut.exitCode != 0 || catOut.stdout.isEmpty {
                throw LiveRuntimeError.commandFailed(
                    command: catSpec.displayString,
                    exitCode: catOut.exitCode,
                    stderr: catOut.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
            try catOut.stdout.write(to: outURL, options: .atomic)
            return LiveCaptureReceipt(
                ok: true,
                platform: .macos,
                routeId: session?.metadata["routeId"],
                theme: session?.metadata["theme"].flatMap(LiveTheme.parse),
                fixture: session?.metadata["fixture"],
                outputPath: outURL.path,
                bytes: catOut.stdout.count,
                commands: [capSpec.displayString, catSpec.displayString],
                note: "Captured macOS frame via remote host '\(host)' screencapture."
            )
        }

        let localSpec = try buildCaptureCommand(outputPath: outURL.path, host: nil)
        let out = try executor.execute(localSpec)
        if out.exitCode != 0 {
            throw LiveRuntimeError.commandFailed(
                command: localSpec.displayString,
                exitCode: out.exitCode,
                stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        let bytes = (try? Data(contentsOf: outURL).count) ?? out.stdout.count
        return LiveCaptureReceipt(
            ok: true,
            platform: .macos,
            routeId: session?.metadata["routeId"],
            theme: session?.metadata["theme"].flatMap(LiveTheme.parse),
            fixture: session?.metadata["fixture"],
            outputPath: outURL.path,
            bytes: bytes,
            commands: [localSpec.displayString],
            note: "Captured macOS frame via screencapture."
        )
    }

    // MARK: - Deterministic Command Builders (Testable without invoking live VMs)

    public func buildRemoteAttachCommand(host: String) throws -> RuntimeCommandSpec {
        let local = RuntimeCommandSpec(executable: "/usr/bin/sw_vers", arguments: ["-productVersion"])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildStartCommand(vmName: String, host: String?) throws -> RuntimeCommandSpec {
        let cleanName = try RuntimeInputSanitizer.validateDeviceIdentifier(vmName)
        let local = RuntimeCommandSpec(
            executable: "tart",
            arguments: ["run", "--no-graphics", cleanName]
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildStopCommand(vmName: String, host: String?) throws -> RuntimeCommandSpec {
        let cleanName = try RuntimeInputSanitizer.validateDeviceIdentifier(vmName)
        let local = RuntimeCommandSpec(
            executable: "tart",
            arguments: ["stop", cleanName]
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildThemeCommand(theme: LiveTheme, host: String?) throws -> RuntimeCommandSpec {
        let darkBool = (theme == .dark) ? "true" : "false"
        let script = "tell application \"System Events\" to tell appearance preferences to set dark mode to \(darkBool)"
        let local = RuntimeCommandSpec(executable: "/usr/bin/osascript", arguments: ["-e", script])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildOpenURLCommand(url: String, host: String?) throws -> RuntimeCommandSpec {
        let cleanURL = try RuntimeInputSanitizer.validateDeepLink(url)
        let local = RuntimeCommandSpec(executable: "/usr/bin/open", arguments: [cleanURL])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildInputCommand(action: LiveInputAction, host: String?) throws -> RuntimeCommandSpec {
        let local: RuntimeCommandSpec
        switch action {
        case .tap(let x, let y, _):
            guard let x, let y else {
                throw LiveRuntimeError.invalidInput("macOS tap requires explicit x and y coordinates.")
            }
            local = RuntimeCommandSpec(
                executable: "cliclick",
                arguments: ["c:\(Int(x.rounded())),\(Int(y.rounded()))"]
            )
        case .type(let text, _):
            let clean = try RuntimeInputSanitizer.validateTextInput(text)
            local = RuntimeCommandSpec(
                executable: "cliclick",
                arguments: ["t:\(clean)"]
            )
        case .key(let name):
            let clean = try RuntimeInputSanitizer.validateDeviceIdentifier(name)
            local = RuntimeCommandSpec(
                executable: "cliclick",
                arguments: ["kp:\(clean)"]
            )
        case .swipe(let x1, let y1, let x2, let y2, _):
            local = RuntimeCommandSpec(
                executable: "cliclick",
                arguments: [
                    "dd:\(Int(x1.rounded())),\(Int(y1.rounded()))",
                    "du:\(Int(x2.rounded())),\(Int(y2.rounded()))",
                ]
            )
        case .posture, .wait:
            throw LiveRuntimeError.invalidInput("'\(action.actionName)' is handled directly by MacOSLiveAdapter.")
        }
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildCaptureCommand(outputPath: String, host: String?) throws -> RuntimeCommandSpec {
        let local = RuntimeCommandSpec(
            executable: "/usr/sbin/screencapture",
            arguments: ["-x", "-t", "png", outputPath]
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    // MARK: - Private Helpers

    private func mailboxPayload(for action: LiveInputAction) -> [String: String] {
        switch action {
        case .tap(let x, let y, let target):
            var dict: [String: String] = [:]
            if let x { dict["x"] = "\(x)" }
            if let y { dict["y"] = "\(y)" }
            if let target { dict["target"] = target }
            return dict
        case .type(let text, let target):
            var dict = ["text": text]
            if let target { dict["target"] = target }
            return dict
        case .key(let name):
            return ["key": name]
        case .swipe(let x1, let y1, let x2, let y2, let durationMs):
            var dict = ["x1": "\(x1)", "y1": "\(y1)", "x2": "\(x2)", "y2": "\(y2)"]
            if let durationMs { dict["durationMs"] = "\(durationMs)" }
            return dict
        case .posture(let posture):
            return ["posture": posture.rawValue]
        case .wait(let durationMs):
            return ["durationMs": "\(durationMs)"]
        }
    }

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

    private func discoverTartVMs(host: String?) -> [String] {
        do {
            let spec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: "tart", arguments: ["list", "--format", "name"]),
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

    private func countRunningTartVMs(host: String?) -> Int {
        do {
            let spec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: "tart", arguments: ["list"]),
                host: host
            )
            let out = try executor.execute(spec)
            guard out.exitCode == 0 else { return 0 }
            return out.stdoutString
                .split(whereSeparator: \.isNewline)
                .filter { $0.localizedCaseInsensitiveContains("running") }
                .count
        } catch {
            return 0
        }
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
