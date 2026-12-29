#if canImport(AppKit)
import AppKit
#endif
#if canImport(ApplicationServices)
import ApplicationServices
#endif
import CoreGraphics
import Darwin
import FaberProtocol
import Foundation
#if canImport(Virtualization)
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
        displayWidth: Int = 1920,
        displayHeight: Int = 1080,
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

    #if canImport(Virtualization) && arch(arm64)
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
    public static let noLocalVMProvisionedMessage =
        "No local macOS VM provisioned — run '\(FaberRemediation.command(for: .macos))' (or pass --allow-host-window to explicitly target your host desktop)."

    public let platform: LivePlatform = .macos
    public let isImplemented: Bool = true
    public let executor: any RuntimeCommandExecutor
    public let activationSettleMilliseconds: Int
    public let localWindowIDResolver: (@Sendable (String) -> Int?)?
    let tartLauncher: (@Sendable (RuntimeCommandSpec) throws -> TartLaunchHandle)?
    let tartLaunchTimeout: TimeInterval
    let tartLaunchPollInterval: TimeInterval

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        activationSettleMilliseconds: Int = 600,
        localWindowIDResolver: (@Sendable (String) -> Int?)? = nil
    ) {
        self.executor = executor
        self.activationSettleMilliseconds = max(0, activationSettleMilliseconds)
        self.localWindowIDResolver = localWindowIDResolver
        self.tartLauncher = nil
        self.tartLaunchTimeout = 60
        self.tartLaunchPollInterval = 0.2
    }

    package init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        activationSettleMilliseconds: Int = 600,
        localWindowIDResolver: (@Sendable (String) -> Int?)? = nil,
        tartLauncher: (@Sendable (RuntimeCommandSpec) throws -> TartLaunchHandle)?,
        tartLaunchTimeout: TimeInterval = 60,
        tartLaunchPollInterval: TimeInterval = 0.2
    ) {
        self.executor = executor
        self.activationSettleMilliseconds = max(0, activationSettleMilliseconds)
        self.localWindowIDResolver = localWindowIDResolver
        self.tartLauncher = tartLauncher
        self.tartLaunchTimeout = max(0, tartLaunchTimeout)
        self.tartLaunchPollInterval = max(0.005, tartLaunchPollInterval)
    }

    // MARK: - Probe

    public func probe(host: String?) -> LiveCapabilityStatus {
        let prober = ToolProber(executor: executor)
        let vz = prober.probeVirtualizationFramework(host: host)
        let tart = prober.probeTool("tart", versionArgs: ["--version"], host: host)
        let gvproxy = prober.probeTool("gvproxy", versionArgs: ["-version"], host: host)
        let screencapture = prober.probeTool("screencapture", versionArgs: [], host: host)
        let vms = tart.available ? discoverTartVMs(host: host) : []
        let label = normalizedHostLabel(host)
        let isRemote = (host != nil)

        let note: String = {
            if isRemote {
                if screencapture.available {
                    return "Remote macOS host offload (open + screencapture) ready via --host."
                }
                return "Remote macOS host requires screencapture."
            }
            if tart.available && !vms.isEmpty {
                return "Isolated macOS VM(s) ready via Tart / Virtualization.framework (\(vms.joined(separator: ", ")))."
            }
            if tart.available {
                return "Tart installed; run '\(FaberRemediation.command(for: .macos))' to provision '\(Self.defaultVMName)' (or pass --allow-host-window to target host desktop)."
            }
            if vz.available {
                return Self.noLocalVMProvisionedMessage
            }
            return "Requires Apple Silicon host (Virtualization.framework + Tart) or optional --host <ssh>."
        }()

        return LiveCapabilityStatus(
            platform: .macos,
            tier: platform.tier,
            available: isRemote ? screencapture.available : (tart.available && !vms.isEmpty),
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
        let cleanBundleId: String? = try options.bundleId
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
            .map(RuntimeInputSanitizer.validateBundleIdentifier)
        let launchArgs = try options.launchArgs.map(RuntimeInputSanitizer.validateLaunchArguments) ?? []

        let hostDecision = SessionAuthorityKernel.hostAuthorityDecision(
            opMutates: false,
            targetKind: host != nil ? .remote : (options.allowHostWindow ? .hostBound : .guest),
            sessionMetaAllowHost: false,
            reqExplicitHostConsent: InteractionPolicy.allowsHost(optedIn: options.allowHostWindow)
        )
        let target = AdapterWorkflow.macTarget(
            remote: hostDecision == .remote,
            permitted: hostDecision == .host
        )
        if target == .remote, let host {
            guard launchArgs.isEmpty else {
                throw LiveRuntimeError.invalidInput("Remote macOS attach does not support custom launchArgs.")
            }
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
            var metadata: [String: String] = [
                "mode": "remote-host",
                "vmName": vmName,
                "macosVersion": osVersion.isEmpty ? "unknown" : osVersion,
            ]
            if let cleanBundleId {
                metadata["bundleId"] = cleanBundleId
            }
            return LiveSession(
                sessionId: "macos-\(UUID().uuidString.prefix(8).lowercased())",
                platform: .macos,
                device: vmName,
                posture: options.posture ?? .desktop,
                host: hostLabel,
                status: "running",
                startedAt: ISO8601DateFormatter().string(from: Date()),
                metadata: metadata
            )
        }

        // Explicit opt-in ONLY: allowHostWindow (--allow-host-window) targets local host desktop windows.
        if target == .host {
            if !launchArgs.isEmpty {
                guard let cleanBundleId else {
                    throw LiveRuntimeError.invalidInput("macOS custom launchArgs require a target bundle identifier.")
                }
                #if canImport(AppKit)
                let processRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: cleanBundleId).isEmpty
                #else
                let processRunning = false
                #endif
                guard !processRunning, (try? resolveWindowID(bundleId: cleanBundleId, host: nil)) == nil else {
                    throw LiveRuntimeError.invalidInput("Target app '\(cleanBundleId)' is already running; quit it before launching with custom launchArgs.")
                }
                let activateSpec = try buildActivateBundleCommand(bundleId: cleanBundleId, host: nil, launchArgs: launchArgs)
                try executor.executeChecked(activateSpec)
            } else if let cleanBundleId {
                if (try? resolveWindowID(bundleId: cleanBundleId, host: nil)) == nil,
                   let activateSpec = try? buildActivateBundleCommand(bundleId: cleanBundleId, host: nil) {
                    _ = try? executor.execute(activateSpec)
                }
            }
            var localWindowMeta: [String: String] = [
                "mode": "local-window",
                "allowHostWindow": "1",
                "vmName": cleanBundleId ?? "local-macos",
            ]
            if let cleanBundleId {
                localWindowMeta["bundleId"] = cleanBundleId
            }
            return LiveSession(
                sessionId: "macos-\(UUID().uuidString.prefix(8).lowercased())",
                platform: .macos,
                device: cleanBundleId ?? "local-macos",
                posture: options.posture ?? .desktop,
                host: hostLabel,
                status: "running",
                startedAt: ISO8601DateFormatter().string(from: Date()),
                metadata: localWindowMeta
            )
        }

        // Default local-first isolated macOS VM (`tart` / Virtualization.framework); NEVER hijack host desktop.
        guard launchArgs.isEmpty else {
            throw LiveRuntimeError.invalidInput("macOS guest VM startup requires RuntimeSessions cleanLaunch to forward custom launchArgs.")
        }
        let prober = ToolProber(executor: executor)
        guard prober.probeTool("tart", versionArgs: ["--version"], host: nil).available else {
            throw LiveRuntimeError.invalidInput(Self.noLocalVMProvisionedMessage)
        }

        let runningVMs = countRunningTartVMs(host: nil)
        try MacOSEULAGuard.validateCanStart(activeMacOSVMCount: runningVMs)

        let existingVMs = discoverTartVMs(host: nil)
        guard existingVMs.contains(vmName) else {
            throw LiveRuntimeError.invalidInput(Self.noLocalVMProvisionedMessage)
        }

        let isAlreadyRunning = isTartVMRunning(vmName: vmName, host: nil)
        if !isAlreadyRunning {
            let startSpec = try buildStartCommand(vmName: vmName, host: nil)
            if executor is ProcessCommandExecutor || tartLauncher != nil {
                // Tart stays attached for the VM lifetime. Return only when
                // the named headless guest is observed running; terminate and
                // reap our launched child if confirmation fails or times out.
                let launch = tartLauncher ?? ProcessCommandExecutor.launchTartHandle
                let handle = try launch(startSpec)
                let deadline = ContinuousClock.now + .milliseconds(Int((tartLaunchTimeout * 1000).rounded()))
                var confirmedRunning = isTartVMRunning(vmName: vmName, host: nil)
                while handle.isRunning() && !confirmedRunning && ContinuousClock.now < deadline {
                    Thread.sleep(forTimeInterval: tartLaunchPollInterval)
                    confirmedRunning = isTartVMRunning(vmName: vmName, host: nil)
                }
                guard handle.isRunning(), confirmedRunning else {
                    _ = handle.stop()
                    throw LiveRuntimeError.ioFailed("Tart did not confirm the guest launch.")
                }
            } else {
                try executor.executeChecked(startSpec)
            }
        }

        var localMeta: [String: String] = [
            "mode": "vz-vm",
            "vmName": vmName,
        ]
        if let cleanBundleId {
            localMeta["bundleId"] = cleanBundleId
        }
        return LiveSession(
            sessionId: "macos-\(UUID().uuidString.prefix(8).lowercased())",
            platform: .macos,
            device: vmName,
            posture: options.posture ?? .desktop,
            host: hostLabel,
            status: "running",
            startedAt: ISO8601DateFormatter().string(from: Date()),
            metadata: localMeta
        )
    }

    public func stop(session: LiveSession) throws -> LiveActionReceipt {
        let cleanHost = try sessionHost(session).map(RuntimeInputSanitizer.validateRemoteHost)
        if let cleanHost {
            return LiveActionReceipt(
                ok: true,
                platform: .macos,
                sessionId: session.sessionId,
                action: "stop",
                detail: "Detached remote macOS session '\(session.sessionId)' on host '\(cleanHost)'.",
                commands: []
            )
        }

        let mode = session.metadata["mode"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if mode == "local-window" {
            return LiveActionReceipt(
                ok: true,
                platform: .macos,
                sessionId: session.sessionId,
                action: "stop",
                detail: "Stopped local macOS window capture session '\(session.sessionId)' without invoking tart.",
                commands: []
            )
        }

        guard mode == "vz-vm" else {
            return LiveActionReceipt(
                ok: true,
                platform: .macos,
                sessionId: session.sessionId,
                action: "stop",
                detail: "Detached local macOS session '\(session.sessionId)' (mode=\(mode ?? "unknown")); no VM stopped.",
                commands: []
            )
        }

        let rawVMName = [session.metadata["vmName"], session.device]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        guard let rawVMName else {
            throw LiveRuntimeError.invalidInput(
                "Cannot stop macOS vz-vm session '\(session.sessionId)': missing vmName."
            )
        }
        let vmName = try RuntimeInputSanitizer.validateDeviceIdentifier(rawVMName)

        let prober = ToolProber(executor: executor)
        guard prober.probeTool("tart", versionArgs: ["--version"], host: nil).available else {
            throw LiveRuntimeError.missingTool(
                platform: .macos,
                tool: "tart",
                detail: "Cannot stop macOS vz-vm session '\(session.sessionId)' ('\(vmName)'): 'tart' is unavailable."
            )
        }

        let stopSpec = try buildStopCommand(vmName: vmName, host: nil)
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
            sessionId: session.sessionId,
            action: "stop",
            detail: "Stopped macOS VM session '\(session.sessionId)' ('\(vmName)').",
            commands: [stopSpec.displayString]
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
        return LiveActionReceipt(
            ok: true,
            platform: .macos,
            sessionId: sessionId,
            action: "stop",
            detail: "Detached local macOS session '\(sessionId)' without stopping any VM (use stop(session:) with mode='vz-vm' and vmName to stop a specific VM).",
            commands: []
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
        try navigate(
            route: route,
            deepLink: deepLink,
            fixture: fixture,
            theme: theme,
            allowHostWindow: false,
            session: session
        )
    }

    public func navigate(
        route: RouteDefinition,
        deepLink: String,
        fixture: String?,
        theme: LiveTheme?,
        allowHostWindow: Bool,
        session: LiveSession?
    ) throws -> LiveActionReceipt {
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
                detail: "Dispatched (unobserved) macOS VirtioFS mailbox navigation for route '\(route.id)' -> '\(deepLink)'.",
                commands: [],
                artifactPath: reqURL.path
            )
        }

        let effectiveTargetHost = try resolveIsolatedTargetHost(session: session, allowHostWindow: allowHostWindow)

        if let theme {
            let themeSpec = try buildThemeCommand(
                theme: theme,
                bundleId: session?.metadata["bundleId"],
                host: effectiveTargetHost
            )
            executed.append(themeSpec.displayString)
            // Best-effort defaults update: never fail navigation on unsupported SSH appearance toggles
            // (and `defaults delete` exits 1 when AppleInterfaceStyle is already absent in Light mode).
            _ = try? executor.execute(themeSpec)
        }

        let openSpec = try buildOpenURLCommand(url: deepLink, host: effectiveTargetHost)
        executed.append(openSpec.displayString)
        try executor.executeChecked(openSpec)

        return LiveActionReceipt(
            ok: true,
            platform: .macos,
            sessionId: session?.sessionId,
            action: "navigate",
            detail: "Opened '\(deepLink)' on macOS target '\(effectiveTargetHost ?? "local")' (route=\(route.id)).",
            commands: executed
        )
    }

    // MARK: - Input

    public func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
        try input(action: action, allowHostWindow: false, session: session)
    }

    public func input(
        action: LiveInputAction,
        allowHostWindow: Bool,
        session: LiveSession?
    ) throws -> LiveActionReceipt {
        if case .wait(let ms) = action {
            return executeWaitAction(milliseconds: ms, session: session, surfaceLabel: "macOS live surface")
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

        let effectiveTargetHost = try resolveIsolatedTargetHost(session: session, allowHostWindow: allowHostWindow)
        let shouldReconcileTap: Bool
        if case .tap = action, effectiveTargetHost != nil, session?.metadata["reconcileTap"] != "0" {
            shouldReconcileTap = true
        } else {
            shouldReconcileTap = false
        }
        let beforeTree: LiveAXNode? = shouldReconcileTap
            ? (try? axTree(allowHostWindow: allowHostWindow, session: session))?.tree
            : nil

        let spec = try buildInputCommand(action: action, host: effectiveTargetHost)
        try executor.executeChecked(spec)

        var effectOutcome: String?
        var detail = "Executed macOS '\(action.actionName)' input on '\(effectiveTargetHost ?? "local")'."
        if let beforeTree {
            let reconciled = PostActionReconciler.reconcile(
                before: beforeTree,
                observeAfter: {
                    try self.axTree(allowHostWindow: allowHostWindow, session: session).tree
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
            platform: .macos,
            sessionId: session?.sessionId,
            action: action.actionName,
            detail: detail,
            commands: [spec.displayString],
            effectOutcome: effectOutcome
        )
    }

    /// Queries macOS Accessibility tree (`AXUIElement`) strictly from isolated Tart/remote SSH host,
    /// VirtioFS mailbox guest runner, or explicit `--allow-host-window`.
    public func axTree(
        bundleId: String? = nil,
        title: String? = nil,
        maxDepth: Int? = nil,
        session: LiveSession?
    ) throws -> LiveAXTreeReceipt {
        try axTree(
            bundleId: bundleId,
            title: title,
            maxDepth: maxDepth,
            allowHostWindow: false,
            session: session
        )
    }

    public func axTree(
        bundleId: String? = nil,
        title: String? = nil,
        maxDepth: Int? = nil,
        allowHostWindow: Bool,
        session: LiveSession?
    ) throws -> LiveAXTreeReceipt {
        let clampedDepth = max(1, min(16, maxDepth ?? 8))
        let resolvedBundleId = bundleId ?? session?.metadata["bundleId"]
        if let mailboxPath = session?.metadata["mailboxPath"], !mailboxPath.isEmpty {
            let mailbox = try VirtioFSMailbox(rootDirectory: URL(fileURLWithPath: mailboxPath))
            let req = MailboxRequest(
                action: "ax-tree",
                payload: [
                    "bundleId": resolvedBundleId ?? "",
                    "title": title ?? "",
                    "maxDepth": "\(clampedDepth)",
                ]
            )
            let reqURL = try mailbox.enqueueRequest(req)
            if let resp = try? mailbox.waitForResponse(requestId: req.id, timeoutSeconds: 5.0),
               resp.ok {
                let rawOut: String? = resp.metadata["stdout"] ?? resp.artifactRelativePath.flatMap { rel in
                    (try? mailbox.readFileSafely(relativePath: rel)).flatMap { String(data: $0, encoding: .utf8) }
                }
                if let rawOut,
                   let parsed = try? Self.parseAXTreeJSON(Data(rawOut.utf8), maxDepth: clampedDepth) {
                    return LiveAXTreeReceipt(
                        ok: true,
                        platform: .macos,
                        host: "vm://\(session?.device ?? Self.defaultVMName)",
                        process: resolvedBundleId,
                        title: title,
                        tree: parsed,
                        commands: ["VirtioFSMailbox(ax-tree -> \(reqURL.lastPathComponent))"]
                    )
                }
            }
            throw LiveRuntimeError.ioFailed(
                "Enqueued macOS guest mailbox ax-tree request at '\(reqURL.path)', but faber-macos-guest did not respond within timeout."
            )
        }

        let targetHost = try resolveIsolatedTargetHost(session: session, allowHostWindow: allowHostWindow)
        if targetHost == nil {
            guard let localTree = Self.nativeLocalAXTree(bundleId: resolvedBundleId, title: title, maxDepth: clampedDepth) else {
                throw LiveRuntimeError.invalidInput(
                    "Unable to inspect macOS AXUIElement hierarchy for '\(resolvedBundleId ?? "frontmost app")' on local host (ensure Accessibility permission is granted and window is visible)."
                )
            }
            return LiveAXTreeReceipt(
                ok: true,
                platform: .macos,
                host: "local",
                process: resolvedBundleId,
                title: title,
                tree: localTree,
                commands: ["AXUIElementCopyAttributeValue(bundleId=\(resolvedBundleId ?? "frontmost"))"]
            )
        }

        let spec = try buildAXTreeCommand(
            bundleId: resolvedBundleId,
            title: title,
            maxDepth: clampedDepth,
            host: targetHost
        )
        let out = try executor.executeChecked(spec)
        let tree = try Self.parseAXTreeJSON(out.stdout, maxDepth: clampedDepth)
        return LiveAXTreeReceipt(
            ok: true,
            platform: .macos,
            host: targetHost ?? "local",
            process: resolvedBundleId,
            title: title,
            tree: tree,
            commands: [spec.displayString]
        )
    }

    // MARK: - Capture

    public func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
        try capture(outputPath: outputPath, allowHostWindow: false, session: session)
    }

    public func capture(
        outputPath: String,
        allowHostWindow: Bool,
        session: LiveSession?
    ) throws -> LiveCaptureReceipt {
        let targetHost = try resolveIsolatedTargetHost(session: session, allowHostWindow: allowHostWindow)
        let outURL = URL(fileURLWithPath: outputPath)
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let rawBundleId = session?.metadata["bundleId"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetBundleId: String? = (rawBundleId?.isEmpty == false) ? rawBundleId : nil

        var resolvedWindowID: Int?
        var prefixCommands: [String] = []
        if let targetBundleId {
            let resolveDisplay = targetHost == nil
                ? "CGWindowListCopyWindowInfo(bundleId=\(targetBundleId))"
                : try buildResolveWindowIDCommand(bundleId: targetBundleId, host: targetHost).displayString
            prefixCommands.append(resolveDisplay)
            do {
                resolvedWindowID = try resolveWindowID(bundleId: targetBundleId, host: targetHost)
            } catch LiveRuntimeError.invalidInput {
                // Tray-first apps (e.g. Decision #245 Mochie.app) launch with no visible window until activated.
                let activateSpec = try buildActivateBundleCommand(bundleId: targetBundleId, host: targetHost)
                prefixCommands.append(activateSpec.displayString)
                try executor.executeChecked(activateSpec)

                if let rawCurrentURL = session?.metadata["currentURL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !rawCurrentURL.isEmpty {
                    let lowerURL = rawCurrentURL.lowercased()
                    if !lowerURL.hasPrefix("http://") && !lowerURL.hasPrefix("https://"),
                       let openSpec = try? buildOpenURLCommand(url: rawCurrentURL, host: targetHost) {
                        prefixCommands.append(openSpec.displayString)
                        _ = try? executor.execute(openSpec)
                    }
                }

                prefixCommands.append(resolveDisplay)
                if activationSettleMilliseconds > 0 {
                    // Event-driven 50ms readiness poll bounded by activationSettleMilliseconds:
                    // require 2 consecutive identical window IDs so transient launch windows cannot pass early.
                    let deadline = ContinuousClock.now + .milliseconds(activationSettleMilliseconds)
                    var lastError: Error?
                    var previousWindowID: Int?
                    while true {
                        do {
                            let currentID = try resolveWindowID(bundleId: targetBundleId, host: targetHost)
                            if let prev = previousWindowID, prev == currentID {
                                resolvedWindowID = currentID
                                break
                            }
                            previousWindowID = currentID
                            let remaining = ContinuousClock.now.duration(to: deadline)
                            if remaining <= .zero {
                                resolvedWindowID = currentID
                                break
                            }
                            let stepMs = min(50, max(1, Int(remaining.components.seconds * 1000) + Int(remaining.components.attoseconds / 1_000_000_000_000_000)))
                            Thread.sleep(forTimeInterval: Double(stepMs) / 1000.0)
                        } catch let err as LiveRuntimeError {
                            previousWindowID = nil
                            lastError = err
                            let remaining = ContinuousClock.now.duration(to: deadline)
                            guard remaining > .zero else { break }
                            let stepMs = min(50, max(1, Int(remaining.components.seconds * 1000) + Int(remaining.components.attoseconds / 1_000_000_000_000_000)))
                            Thread.sleep(forTimeInterval: Double(stepMs) / 1000.0)
                        }
                    }
                    if resolvedWindowID == nil, let lastError {
                        throw lastError
                    }
                } else {
                    resolvedWindowID = try resolveWindowID(bundleId: targetBundleId, host: targetHost)
                }
            }
        }

        let targetNoteSuffix: String = {
            if let targetBundleId, let winID = resolvedWindowID {
                return " (bundleId=\(targetBundleId), windowID=\(winID))"
            }
            return ""
        }()

        if let host = targetHost {
            let remoteTmp = "/tmp/faber-macos-cap-\(UUID().uuidString.lowercased()).png"
            let combinedSpec = try buildRemoteOneShotCaptureCommand(
                outputPath: remoteTmp,
                host: host,
                windowID: resolvedWindowID
            )
            let capOut = try executor.execute(combinedSpec)
            if capOut.exitCode != 0 || capOut.stdout.isEmpty {
                let rawErr = capOut.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
                if rawErr.localizedCaseInsensitiveContains("could not create image from display") {
                    throw LiveRuntimeError.ioFailed(
                        "Remote Mac '\(host)' cannot capture its display (likely at the macOS login screen / loginwindow or missing Screen Recording permission). Log into a desktop user session on '\(host)' (or switch to another Mac) and retry."
                    )
                }
                throw LiveRuntimeError.commandFailed(
                    command: "remote macOS screencapture on '\(host)'",
                    exitCode: capOut.exitCode,
                    stderr: rawErr
                )
            }
            try capOut.stdout.write(to: outURL, options: .atomic)
            return LiveCaptureReceipt(
                ok: true,
                platform: .macos,
                routeId: session?.metadata["routeId"],
                theme: session?.metadata["theme"].flatMap(LiveTheme.parse),
                fixture: session?.metadata["fixture"],
                outputPath: outURL.path,
                bytes: capOut.stdout.count,
                commands: prefixCommands + [combinedSpec.displayString],
                note: "Captured macOS frame via remote host '\(host)' screencapture (1-call SSH)\(targetNoteSuffix)."
            )
        }

        let localSpec = try buildCaptureCommand(outputPath: outURL.path, host: nil, windowID: resolvedWindowID)
        let out = try executor.execute(localSpec)
        if out.exitCode != 0 {
            let rawErr = out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            if rawErr.localizedCaseInsensitiveContains("could not create image from display") {
                throw LiveRuntimeError.ioFailed(
                    "macOS cannot capture the display (likely at the login screen / loginwindow or missing Screen Recording permission). Log into a desktop user session and grant Screen Recording permission, then retry."
                )
            }
            throw LiveRuntimeError.commandFailed(
                command: "macOS screencapture",
                exitCode: out.exitCode,
                stderr: rawErr
            )
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: outURL.path)
        let bytes = (attrs?[.size] as? NSNumber)?.intValue ?? out.stdout.count
        guard bytes > 0 else {
            throw LiveRuntimeError.ioFailed("Local macOS screencapture produced an empty output at '\(outURL.path)'.")
        }
        return LiveCaptureReceipt(
            ok: true,
            platform: .macos,
            routeId: session?.metadata["routeId"],
            theme: session?.metadata["theme"].flatMap(LiveTheme.parse),
            fixture: session?.metadata["fixture"],
            outputPath: outURL.path,
            bytes: bytes,
            commands: prefixCommands + [localSpec.displayString],
            note: "Captured macOS frame via screencapture\(targetNoteSuffix)."
        )
    }

    /// Resolves the primary on-screen `CGWindowID` for a running macOS app matching `bundleId`.
    /// Uses native `CoreGraphics` + `NSRunningApplication` locally (`host == nil`) instead of spawning `/usr/bin/swift -e`.
    public func resolveWindowID(bundleId: String, host: String?) throws -> Int {
        let cleanBundleId = try RuntimeInputSanitizer.validateBundleIdentifier(bundleId)
        if host == nil {
            let resolver = localWindowIDResolver ?? Self.nativeLocalWindowID
            guard let windowID = resolver(cleanBundleId), windowID > 0 else {
                throw LiveRuntimeError.invalidInput(
                    "No on-screen macOS window found for bundle ID '\(cleanBundleId)' on host 'local'."
                )
            }
            return windowID
        }

        let spec = try buildResolveWindowIDCommand(bundleId: cleanBundleId, host: host)
        let out = try executor.execute(spec)
        if out.exitCode != 0 {
            throw LiveRuntimeError.commandFailed(
                command: spec.displayString,
                exitCode: out.exitCode,
                stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        let firstLine = out.stdoutString
            .split(whereSeparator: \.isNewline)
            .first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        guard let windowID = Int(firstLine), windowID > 0 else {
            throw LiveRuntimeError.invalidInput(
                "No on-screen macOS window found for bundle ID '\(cleanBundleId)' on host '\(host ?? "local")'."
            )
        }
        return windowID
    }

    public static func nativeLocalWindowID(bundleId: String) -> Int? {
        #if canImport(AppKit)
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).map(\.processIdentifier))
        guard !pids.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let matchingWindows = list.filter { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: Double],
                  (bounds["Width"] ?? 0) > 10, (bounds["Height"] ?? 0) > 10 else {
                return false
            }
            return true
        }
        let best = matchingWindows.max { a, b in
            let ba = a[kCGWindowBounds as String] as? [String: Double] ?? [:]
            let bb = b[kCGWindowBounds as String] as? [String: Double] ?? [:]
            return ((ba["Width"] ?? 0) * (ba["Height"] ?? 0)) < ((bb["Width"] ?? 0) * (bb["Height"] ?? 0))
        }
        return best?[kCGWindowNumber as String] as? Int
        #else
        return nil
        #endif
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
            arguments: ["run", "--no-graphics", "--suspendable", cleanName]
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
        try buildThemeCommand(theme: theme, bundleId: nil, host: host)
    }

    public func buildThemeCommand(theme: LiveTheme, bundleId: String?, host: String?) throws -> RuntimeCommandSpec {
        let cleanBundleId: String? = try bundleId
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
            .map(RuntimeInputSanitizer.validateBundleIdentifier)
        let domain = cleanBundleId ?? "NSGlobalDomain"
        let args: [String] = (theme == .dark)
            ? ["write", domain, "AppleInterfaceStyle", "-string", "Dark"]
            : ["delete", domain, "AppleInterfaceStyle"]
        let local = RuntimeCommandSpec(executable: "/usr/bin/defaults", arguments: args)
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildOpenURLCommand(url: String, host: String?) throws -> RuntimeCommandSpec {
        let cleanURL = try RuntimeInputSanitizer.validateDeepLink(url)
        let local = RuntimeCommandSpec(executable: "/usr/bin/open", arguments: [cleanURL])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildActivateBundleCommand(bundleId: String, host: String?, launchArgs: [String] = []) throws -> RuntimeCommandSpec {
        let cleanBundleId = try RuntimeInputSanitizer.validateBundleIdentifier(bundleId)
        let validArgs = try RuntimeInputSanitizer.validateLaunchArguments(launchArgs)
        var arguments = ["--env", "FABER_CAPTURE=1", "-b", cleanBundleId]
        if !validArgs.isEmpty {
            arguments.append("--args")
            arguments.append(contentsOf: validArgs)
        }
        let local = RuntimeCommandSpec(
            executable: "/usr/bin/open",
            arguments: arguments
        )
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

    /// Builds a safe command that resolves the primary on-screen `CGWindowID` for `bundleId`
    /// without interpolating user input into code (passed via `FABER_TARGET_BUNDLE_ID` env var).
    public func buildResolveWindowIDCommand(bundleId: String, host: String?) throws -> RuntimeCommandSpec {
        let cleanBundleId = try RuntimeInputSanitizer.validateBundleIdentifier(bundleId)
        let script = """
        import AppKit
        import CoreGraphics
        import Foundation
        let bid = ProcessInfo.processInfo.environment["FABER_TARGET_BUNDLE_ID"] ?? ""
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bid).map(\\.processIdentifier))
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            let wins = list.filter { info in
                guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                      let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                      let bounds = info[kCGWindowBounds as String] as? [String: Double],
                      (bounds["Width"] ?? 0) > 10, (bounds["Height"] ?? 0) > 10 else { return false }
                return true
            }
            if let best = wins.max(by: { a, b in
                let ba = a[kCGWindowBounds as String] as? [String: Double] ?? [:]
                let bb = b[kCGWindowBounds as String] as? [String: Double] ?? [:]
                return ((ba["Width"] ?? 0) * (ba["Height"] ?? 0)) < ((bb["Width"] ?? 0) * (bb["Height"] ?? 0))
            }), let num = best[kCGWindowNumber as String] as? Int {
                print(num)
            }
        }
        """
        let local = RuntimeCommandSpec(
            executable: "/usr/bin/swift",
            arguments: ["-e", script],
            environment: ["FABER_TARGET_BUNDLE_ID": cleanBundleId]
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildCaptureCommand(
        outputPath: String,
        host: String?,
        windowID: Int? = nil
    ) throws -> RuntimeCommandSpec {
        let args: [String]
        if let windowID {
            guard windowID > 0 else {
                throw LiveRuntimeError.invalidInput("Invalid macOS CGWindowID '\(windowID)': must be a positive integer.")
            }
            args = ["-x", "-o", "-l", "\(windowID)", "-t", "png", outputPath]
        } else {
            args = ["-x", "-t", "png", outputPath]
        }
        let local = RuntimeCommandSpec(
            executable: "/usr/sbin/screencapture",
            arguments: args
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    /// Collapses remote `screencapture` + `cat` + `rm` into a single multiplexed SSH invocation
    /// with `trap 'rm -f ...' EXIT` so temporary PNGs are always cleaned up on failure or completion.
    public func buildRemoteOneShotCaptureCommand(
        outputPath: String,
        host: String,
        windowID: Int? = nil
    ) throws -> RuntimeCommandSpec {
        let target = try SSHConnectionSpec.parse(host)
        let quotedTmp = SSHCommandBuilder.shellQuote(outputPath)
        var capArgs = ["/usr/sbin/screencapture", "-x"]
        if let windowID {
            guard windowID > 0 else {
                throw LiveRuntimeError.invalidInput("Invalid macOS CGWindowID '\(windowID)': must be a positive integer.")
            }
            capArgs += ["-o", "-l", "\(windowID)"]
        }
        capArgs += ["-t", "png", "\"$tmp\""]
        let remoteScript = "tmp=\(quotedTmp); trap 'rm -f \"$tmp\"' EXIT; \(capArgs.joined(separator: " ")) && /bin/cat \"$tmp\""
        return SSHCommandBuilder.wrapRawCommand(remoteScript, target: target)
    }

    public func buildAXTreeCommand(
        bundleId: String? = nil,
        title: String? = nil,
        maxDepth: Int = 8,
        host: String?
    ) throws -> RuntimeCommandSpec {
        let clampedDepth = max(1, min(16, maxDepth))
        let cleanBundle = try bundleId.flatMap { raw -> String? in
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : try RuntimeInputSanitizer.validateBundleIdentifier(t)
        }
        let cleanTitle = try title.flatMap { raw -> String? in
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : try RuntimeInputSanitizer.validateTextInput(t)
        }
        let script = """
        import AppKit
        import ApplicationServices
        import Foundation
        struct Bounds: Encodable { let x, y, width, height: Int }
        struct Node: Encodable {
            let automationId, name, controlType: String
            let bounds: Bounds
            let isEnabled, hasKeyboardFocus: Bool
            let children: [Node]
        }
        func dump(_ el: AXUIElement, _ depth: Int, _ maxD: Int) -> Node {
            func s(_ a: CFString) -> String {
                var r: CFTypeRef?
                return (AXUIElementCopyAttributeValue(el, a, &r) == .success) ? ((r as? String) ?? "") : ""
            }
            var b = Bounds(x: 0, y: 0, width: 0, height: 0)
            var pR: CFTypeRef?; var sR: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pR) == .success,
               AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sR) == .success,
               let p = pR, CFGetTypeID(p) == AXValueGetTypeID(),
               let sz = sR, CFGetTypeID(sz) == AXValueGetTypeID() {
                var pt = CGPoint.zero; var cgSz = CGSize.zero
                AXValueGetValue(unsafeBitCast(p, to: AXValue.self), .cgPoint, &pt)
                AXValueGetValue(unsafeBitCast(sz, to: AXValue.self), .cgSize, &cgSz)
                b = Bounds(x: Int(pt.x.rounded()), y: Int(pt.y.rounded()), width: Int(cgSz.width.rounded()), height: Int(cgSz.height.rounded()))
            }
            var eR: CFTypeRef?; let en = (AXUIElementCopyAttributeValue(el, kAXEnabledAttribute as CFString, &eR) == .success) ? ((eR as? Bool) ?? true) : true
            var fR: CFTypeRef?; let foc = (AXUIElementCopyAttributeValue(el, kAXFocusedAttribute as CFString, &fR) == .success) ? ((fR as? Bool) ?? false) : false
            var ch: [Node] = []
            if depth < maxD {
                var cR: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &cR) == .success, let arr = cR as? [AXUIElement] {
                    ch = arr.prefix(64).map { dump($0, depth + 1, maxD) }
                }
            }
            let title = s(kAXTitleAttribute as CFString)
            let desc = s(kAXDescriptionAttribute as CFString)
            let val = s(kAXValueAttribute as CFString)
            return Node(automationId: s(kAXIdentifierAttribute as CFString), name: !title.isEmpty ? title : (!desc.isEmpty ? desc : val), controlType: s(kAXRoleAttribute as CFString), bounds: b, isEnabled: en, hasKeyboardFocus: foc, children: ch)
        }
        let bid = ProcessInfo.processInfo.environment["FABER_TARGET_BUNDLE_ID"] ?? ""
        let maxD = Int(ProcessInfo.processInfo.environment["FABER_AX_MAX_DEPTH"] ?? "8") ?? 8
        let pid: pid_t? = !bid.isEmpty
            ? NSRunningApplication.runningApplications(withBundleIdentifier: bid).first?.processIdentifier
            : NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard let targetPID = pid else { fputs("No matching macOS process\\n", stderr); exit(1) }
        let root = dump(AXUIElementCreateApplication(targetPID), 1, maxD)
        if let data = try? JSONEncoder().encode(root), let text = String(data: data, encoding: .utf8) { print(text) }
        """
        var env = ["FABER_AX_MAX_DEPTH": "\(clampedDepth)"]
        if let cleanBundle { env["FABER_TARGET_BUNDLE_ID"] = cleanBundle }
        if let cleanTitle { env["FABER_AX_TITLE"] = cleanTitle }
        let local = RuntimeCommandSpec(executable: "/usr/bin/swift", arguments: ["-e", script], environment: env)
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public static func parseAXTreeJSON(_ data: Data, maxDepth: Int = 8) throws -> LiveAXNode {
        let raw = String(data: data, encoding: .utf8) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}") else {
            throw LiveRuntimeError.ioFailed("macOS ax-tree output did not contain JSON.")
        }
        let jsonData = Data(trimmed[start...end].utf8)
        do {
            return try JSONDecoder().decode(LiveAXNode.self, from: jsonData).clipped(toMaxDepth: maxDepth)
        } catch {
            throw LiveRuntimeError.ioFailed("Failed to decode macOS ax-tree JSON: \(error.localizedDescription)")
        }
    }

    private struct GuestIdentityEnvelope: Decodable {
        let ok: Bool
        let errorCode: String?
        let detail: String?
        let protocolVersion: Int?
        let bundleIdentifier: String
        let pid: Int32
        let launchGeneration: String
        let executablePath: String
        let binarySHA256: String
        let isFrontmost: Bool
        let foregroundWindowTitle: String?
        let foregroundWindowOwnerPID: Int32?
        let foregroundWindowID: Int?
        let hasActiveSheet: Bool
        let sheetTitle: String?
        let sheetOwnerPID: Int32?
        let matchingPIDs: [Int32]
    }

    private struct GuestCleanQuitEnvelope: Decodable {
        let ok: Bool
        let errorCode: String?
        let detail: String
        let protocolVersion: Int?
        let bundleIdentifier: String
        let terminatedPIDs: [Int32]
        let verifiedGone: Bool
    }

    /// Decodes a `faber-macos-guest identity` or `clean-launch` JSON payload, refusing
    /// ambiguous multi-PID matches, legacy helpers without protocolVersion >= 2, or failed checks.
    public static func parseIdentityJSON(_ data: Data, exitCode: Int32 = 0) throws -> GuestProcessIdentity {
        let raw = String(data: data, encoding: .utf8) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}") else {
            throw LiveRuntimeError.ioFailed("macOS guest identity output did not contain JSON (exit \(exitCode)).")
        }
        let jsonData = Data(trimmed[start...end].utf8)
        let envelope: GuestIdentityEnvelope
        do {
            envelope = try JSONDecoder().decode(GuestIdentityEnvelope.self, from: jsonData)
        } catch {
            throw LiveRuntimeError.ioFailed("Failed to decode macOS guest identity JSON: \(error.localizedDescription)")
        }
        if envelope.matchingPIDs.count > 1 || envelope.errorCode == IncomparableReason.ambiguousPID.rawValue {
            throw LiveRuntimeError.invalidInput(
                "ambiguous_pid: multiple macOS processes (\(envelope.matchingPIDs)) matched bundle '\(envelope.bundleIdentifier)'."
            )
        }
        let version = envelope.protocolVersion ?? 1
        guard version >= 2 else {
            throw LiveRuntimeError.invalidInput(
                "stale_helper: macOS guest helper protocolVersion=\(version) is below required v2."
            )
        }
        guard envelope.ok && exitCode == 0 else {
            let code = envelope.errorCode ?? IncomparableReason.unverifiedCleanLaunch.rawValue
            throw LiveRuntimeError.ioFailed("\(code): \(envelope.detail ?? "macOS guest identity verification failed.")")
        }
        return GuestProcessIdentity(
            protocolVersion: version,
            bundleIdentifier: envelope.bundleIdentifier,
            pid: envelope.pid,
            launchGeneration: envelope.launchGeneration,
            executablePath: envelope.executablePath,
            binarySHA256: envelope.binarySHA256,
            isFrontmost: envelope.isFrontmost,
            foregroundWindowTitle: envelope.foregroundWindowTitle,
            foregroundWindowOwnerPID: envelope.foregroundWindowOwnerPID,
            foregroundWindowID: envelope.foregroundWindowID,
            hasActiveSheet: envelope.hasActiveSheet,
            sheetTitle: envelope.sheetTitle,
            sheetOwnerPID: envelope.sheetOwnerPID,
            matchingPIDs: envelope.matchingPIDs
        )
    }

    /// Decodes a `faber-macos-guest clean-quit` JSON payload and verifies the old PID exited.
    public static func parseCleanQuitJSON(_ data: Data, exitCode: Int32 = 0) throws -> [Int32] {
        let raw = String(data: data, encoding: .utf8) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}") else {
            throw LiveRuntimeError.ioFailed("macOS guest clean-quit output did not contain JSON (exit \(exitCode)).")
        }
        let jsonData = Data(trimmed[start...end].utf8)
        let envelope = try JSONDecoder().decode(GuestCleanQuitEnvelope.self, from: jsonData)
        guard envelope.ok && envelope.verifiedGone && exitCode == 0 else {
            let code = envelope.errorCode ?? IncomparableReason.staleProcess.rawValue
            throw LiveRuntimeError.ioFailed("\(code): \(envelope.detail)")
        }
        return envelope.terminatedPIDs
    }

    /// Extracts observed foreground app/window fields from a verified `GuestProcessIdentity`.
    /// Never attributes the target `bundleIdentifier` as `foregroundApp` when another app is frontmost.
    public static func foregroundMetadata(from identity: GuestProcessIdentity) -> (app: String?, windowTitle: String?) {
        let rawTitle = identity.foregroundWindowTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (rawTitle?.isEmpty == false) ? rawTitle : nil
        let isOwnerFrontmost = identity.isFrontmost
            || (identity.foregroundWindowOwnerPID != nil && identity.foregroundWindowOwnerPID == identity.pid)
        let rawBundle = identity.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let app = (isOwnerFrontmost && !rawBundle.isEmpty) ? rawBundle : nil
        return (app, title)
    }

    public static func nativeLocalAXTree(bundleId: String?, title: String?, maxDepth: Int) -> LiveAXNode? {
        #if canImport(AppKit) && canImport(ApplicationServices)
        let pid: pid_t? = {
            if let bundleId, !bundleId.isEmpty {
                let matches = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
                    .filter { !$0.isTerminated && $0.processIdentifier > 0 }
                // Refuse ambiguous dual-PID bundles rather than silently picking `.first`.
                guard matches.count == 1 else { return nil }
                return matches[0].processIdentifier
            }
            return NSWorkspace.shared.frontmostApplication?.processIdentifier
        }()
        guard let targetPID = pid else { return nil }
        func dump(_ el: AXUIElement, depth: Int) -> LiveAXNode {
            func str(_ attr: CFString) -> String {
                var r: CFTypeRef?
                return (AXUIElementCopyAttributeValue(el, attr, &r) == .success) ? ((r as? String) ?? "") : ""
            }
            func toggle(_ role: String, _ subrole: String) -> ToggleState? {
                guard AXNormalizer.isToggleRole(role) || AXNormalizer.isToggleRole(subrole) else { return nil }
                var r: CFTypeRef?
                guard AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &r) == .success,
                      let val = r else { return .unknown }
                if CFGetTypeID(val) == CFBooleanGetTypeID() {
                    return ((val as? Bool) ?? false) ? .on : .off
                }
                if let num = val as? NSNumber {
                    switch num.intValue {
                    case 1: return .on
                    case 0: return .off
                    default: return .unknown
                    }
                }
                if let s = val as? String {
                    return ToggleState.fromRawAXValue(s)
                }
                return .unknown
            }
            var b = LiveAXBounds(x: 0, y: 0, width: 0, height: 0)
            var pR: CFTypeRef?; var sR: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pR) == .success,
               AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sR) == .success,
               let p = pR, CFGetTypeID(p) == AXValueGetTypeID(),
               let s = sR, CFGetTypeID(s) == AXValueGetTypeID() {
                var pt = CGPoint.zero; var cgSz = CGSize.zero
                AXValueGetValue(unsafeDowncast(p, to: AXValue.self), .cgPoint, &pt)
                AXValueGetValue(unsafeDowncast(s, to: AXValue.self), .cgSize, &cgSz)
                b = LiveAXBounds(x: Int(pt.x.rounded()), y: Int(pt.y.rounded()), width: Int(cgSz.width.rounded()), height: Int(cgSz.height.rounded()))
            }
            var eR: CFTypeRef?; let en = (AXUIElementCopyAttributeValue(el, kAXEnabledAttribute as CFString, &eR) == .success) ? ((eR as? Bool) ?? true) : true
            var fR: CFTypeRef?; let foc = (AXUIElementCopyAttributeValue(el, kAXFocusedAttribute as CFString, &fR) == .success) ? ((fR as? Bool) ?? false) : false
            var ch: [LiveAXNode] = []
            if depth < maxDepth {
                var cR: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &cR) == .success,
                   let arr = cR as? [AXUIElement] {
                    ch = arr.prefix(64).map { dump($0, depth: depth + 1) }
                }
            }
            let titleStr = str(kAXTitleAttribute as CFString)
            let descStr = str(kAXDescriptionAttribute as CFString)
            let valStr = str(kAXValueAttribute as CFString)
            let roleStr = str(kAXRoleAttribute as CFString)
            let subroleStr = str(kAXSubroleAttribute as CFString)
            return LiveAXNode(
                automationId: str(kAXIdentifierAttribute as CFString),
                name: !titleStr.isEmpty ? titleStr : (!descStr.isEmpty ? descStr : valStr),
                controlType: roleStr,
                bounds: b,
                isEnabled: en,
                hasKeyboardFocus: foc,
                toggleState: toggle(roleStr, subroleStr),
                children: ch
            )
        }
        let root = dump(AXUIElementCreateApplication(targetPID), depth: 1)
        if let title, !title.isEmpty, let matchedWindow = root.children.first(where: { $0.name.localizedCaseInsensitiveContains(title) }) {
            return matchedWindow
        }
        return root
        #else
        return nil
        #endif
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

    /// Ensures non-remote macOS actions never touch the host desktop unless explicit per-request `allowHostWindow` is enabled.
    /// Sticky `session.metadata["allowHostWindow"]` is NEVER conflated with explicit per-request consent.
    /// Returns the SSH target host (`remoteHost` or isolated Tart guest IP) or `nil` ONLY when explicit `allowHostWindow` opt-in is set.
    func resolveIsolatedTargetHost(session: LiveSession?, allowHostWindow: Bool = false) throws -> String? {
        let remoteHost = sessionHost(session)
        let hasSessionAllowHost = session?.metadata["allowHostWindow"] == "1"
        let hostDecision = SessionAuthorityKernel.hostAuthorityDecision(
            opMutates: false,
            targetKind: remoteHost != nil ? .remote : (allowHostWindow ? .hostBound : .guest),
            sessionMetaAllowHost: hasSessionAllowHost,
            reqExplicitHostConsent: InteractionPolicy.allowsHost(optedIn: allowHostWindow)
        )
        switch AdapterWorkflow.macTarget(
            remote: hostDecision == .remote,
            permitted: hostDecision == .host
        ) {
        case .remote: return remoteHost
        case .host: return nil
        case .isolated: break
        }

        let prober = ToolProber(executor: executor)
        let vmName = session?.metadata["vmName"] ?? session?.device ?? Self.defaultVMName
        if prober.probeTool("tart", versionArgs: ["--version"], host: nil).available,
           discoverTartVMs(host: nil).contains(vmName) {
            if let guestIP = resolveTartGuestIP(vmName: vmName) {
                return "admin@\(guestIP)"
            }
            throw LiveRuntimeError.invalidInput(
                "Isolated macOS VM '\(vmName)' is provisioned, but guest SSH is not reachable yet (enable Remote Login or pass --allow-host-window to explicitly target host desktop)."
            )
        }

        throw LiveRuntimeError.invalidInput(Self.noLocalVMProvisionedMessage)
    }

    private func isTartVMRunning(vmName: String, host: String?) -> Bool {
        do {
            let spec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: "tart", arguments: ["list"]),
                host: host
            )
            let out = try executor.execute(spec)
            guard out.exitCode == 0 else { return false }
            for line in out.stdoutString.split(whereSeparator: \.isNewline) {
                let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                let matchedName = cols.contains(vmName)
                if matchedName && line.localizedCaseInsensitiveContains("running") {
                    return true
                }
            }
            return false
        } catch {
            return false
        }
    }

    private func resolveTartGuestIP(vmName: String) -> String? {
        guard let cleanName = try? RuntimeInputSanitizer.validateDeviceIdentifier(vmName) else {
            return nil
        }
        let spec = RuntimeCommandSpec(executable: "tart", arguments: ["ip", "--wait", "2", cleanName])
        guard let out = try? executor.execute(spec), out.exitCode == 0 else {
            return nil
        }
        let ip = out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return ip.isEmpty ? nil : ip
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
}
