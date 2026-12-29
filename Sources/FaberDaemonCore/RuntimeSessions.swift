import Foundation
import FaberProtocol
import FaberCore
import FaberRuntime
import FaberRust

/// Per-product outcome from real 3-browser W3C WebDriver verification (Safari / Chrome / Firefox).
/// Unavailable products produce an explicit gap record while remaining products still execute.
public struct WebProductVerificationOutcome: Codable, Equatable, Sendable {
    public let targetId: String
    public let product: String
    public let driver: String
    public let available: Bool
    public let browserVersion: String?
    public let driverVersion: String?
    public let bundleIdentifier: String?
    public let captureIds: [String: String]
    public let stableCaptures: [String: Bool]
    public let keyboardVerified: Bool
    public let pointerVerified: Bool
    public let sessionClosed: Bool
    public let sidesVerified: [String]
    public let sessionIdsBySide: [String: String]
    public let missingReason: String?
    public let errorCode: String?
    public let remediation: String?

    public init(
        targetId: String,
        product: String,
        driver: String,
        available: Bool,
        browserVersion: String? = nil,
        driverVersion: String? = nil,
        bundleIdentifier: String? = nil,
        captureIds: [String: String] = [:],
        stableCaptures: [String: Bool] = [:],
        keyboardVerified: Bool = false,
        pointerVerified: Bool = false,
        sessionClosed: Bool = true,
        sidesVerified: [String] = [],
        sessionIdsBySide: [String: String] = [:],
        missingReason: String? = nil,
        errorCode: String? = nil,
        remediation: String? = nil
    ) {
        self.targetId = targetId
        self.product = product
        self.driver = driver
        self.available = available
        self.browserVersion = browserVersion
        self.driverVersion = driverVersion
        self.bundleIdentifier = bundleIdentifier
        self.captureIds = captureIds
        self.stableCaptures = stableCaptures
        self.keyboardVerified = keyboardVerified
        self.pointerVerified = pointerVerified
        self.sessionClosed = sessionClosed
        self.sidesVerified = sidesVerified
        self.sessionIdsBySide = sessionIdsBySide
        self.missingReason = missingReason
        self.errorCode = errorCode
        self.remediation = remediation
    }
}

/// Bridge the installed live adapters to the daemon. A sampled capture without
/// a synchronous AX/DOM snapshot is deliberately ineligible for grading.
struct RuntimeSessions: SessionRuntime {
    let paths: DaemonPaths
    let windows: LocalVMManager
    private let webPool: WebDriverPool
    var dedicatedBrowser: Bool { webPool.siteIdentity != LocalVMManager.defaultVMName(for: .macos) }
    let native: NativeObservations
    let rfbTunnelRegistry: RealMachineRFBTunnelRegistry
    // Windows sessions on separate RPC lanes can share a single guest. A
    // lifecycle operation takes this lock before any short registry access.
    // Never hold a registry file lock while asking the VM owner to stop.
    private static let windowsLifecycle = NSLock()
    private static let macLifecycle = NSLock()
    private static let linuxLifecycle = NSLock()
    private static let mobileLifecycle = NSLock()

    init(
        paths: DaemonPaths,
        windows: LocalVMManager = LocalVMManager(),
        nativeDriver: (any NativeObservationDriver)? = nil,
        webTransportFactory: (@Sendable () throws -> any WebContextTransport)? = nil,
        w3cClient: W3CWebDriverClient? = nil,
        w3cEndpoints: [WebBrowserProduct: URL]? = nil,
        w3cGuestBundles: [WebBrowserProduct: WebGuestBundleInfo]? = nil,
        rfbTunnelRegistry: RealMachineRFBTunnelRegistry = RealMachineRFBTunnelRegistry()
    ) {
        self.paths = paths
        self.windows = windows
        self.rfbTunnelRegistry = rfbTunnelRegistry
        native = NativeObservations(store: ArtifactStore(root: paths.artifactsURL),
            mobile: nativeDriver ?? MobileObservationDriver(executor: windows.executor),
            desktop: nativeDriver ?? DesktopObservationDriver(executor: windows.executor),
            windows: windows,
            rfbTunnelRegistry: rfbTunnelRegistry)
        self.webPool = WebDriverPool(
            artifactsURL: paths.directory.appendingPathComponent("web-driver"),
            factory: webTransportFactory,
            guestTransport: GuestWebDriverTransport(executor: windows.executor, environment: ProcessInfo.processInfo.environment),
            w3cClient: w3cClient,
            w3cEndpoints: w3cEndpoints,
            w3cGuestBundles: w3cGuestBundles
        )
    }

    func webCapture(session: String) -> WebObservedCapture? { webPool.capture(session: session) }
    func unverifiedWebSettings(_ names: [String], fields: [String: JSONValue], observation: InspectObservation) -> [String] {
        guard !names.isEmpty else { return names }
        if let capture = webPool.capture(session: observation.session) {
            let identity = observation.platform == .web && observation.consistency == .instrumented &&
                capture.identity.verified &&
                capture.epoch == observation.epoch && capture.revision == observation.revision &&
                capture.shot.captureId == observation.snapshot && capture.shot.freshCapture &&
                capture.shot.stableBeforeAndAfter
            return InteractionPolicy.unverified(names, fields: fields, observation: observation, identity: identity,
                                        settings: capture.shot.measurement?.observedSettings ?? [:])
        }
        guard let driver = webPool.previewDriver(for: observation.session) else { return names }
        return (try? RuntimeSync.wait {
            await driver.unverified(names, fields: fields, observation: observation)
        }) ?? names
    }

    func requestedWebURL(session: String) -> String? { webPool.savedState(for: session)?.url }

    /// Expose the underlying transport only when already initialized (useful for test fault injection).
    func currentWebTransportForTesting() -> (any WebContextTransport)? {
        webPool.currentTransport()
    }

    private func lifecycle<T>(_ platform: LivePlatform, _ body: () throws -> T) rethrows -> T {
        switch platform {
        case .windows: return try Self.windowsLifecycle.withLock(body)
        case .linux: return try Self.linuxLifecycle.withLock(body)
        case .macos: return try Self.macLifecycle.withLock(body)
        case .ios, .android, .harmony: return try Self.mobileLifecycle.withLock(body)
        default: return try body()
        }
    }

    private var selectedRunners: RunnerProfileRegistry?

    /// One immutable profile snapshot for the entire admission and launch.
    func pinnedForStart() throws -> RuntimeSessions {
        if selectedRunners != nil { return self }
        var copy = self
        let profiles = manager().runnerRegistry
        if profiles.configExists && profiles.source == "default" {
            copy.selectedRunners = try RunnerProfileRegistry.load(from: profiles.configURL)
        } else {
            copy.selectedRunners = profiles
        }
        return copy
    }

    private var sessionsURL: URL { paths.liveSessionsURL }

    private func manager(for session: Session? = nil) -> LiveSessionManager {
        var adapters: [LivePlatform: any LiveSurfaceAdapter]?
        if let session, session.platform == .web {
            let key = ArtifactStore.sha256(Data(session.session.utf8))
            adapters = [.web: WebLiveAdapter(daemonDirectory: paths.directory.appendingPathComponent("web/\(key)"))]
        }
        return LiveSessionManager(
            executor: windows.executor,
            sessionsFileURL: sessionsURL,
            customAdapters: adapters,
            runnerRegistry: selectedRunners,
            runnersConfigURL: paths.effectiveRunnerConfigURL,
            machinesConfigURL: paths.machinesConfigURL
        )
    }

    func isBareMetalSSHLinux() -> Bool {
        MachinesRegistry.loadOrDefault(from: paths.machinesConfigURL).document.resolvedLinuxRemoteKind() == .bareMetalSSH
    }

    func resolvedBareMetalLinuxHost(explicitDevice: String?) throws -> String? {
        guard isBareMetalSSHLinux(), let remoteHost = remoteSSHHost(for: .linux) else {
            return nil
        }
        let trimmed = explicitDevice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty || LocalVMManager.isManagedLinuxDesktop(.linux, name: trimmed) {
            return remoteHost
        }
        guard trimmed.caseInsensitiveCompare("local") != .orderedSame else {
            throw JSONRPCError.invalid("Bare-metal SSH Linux device override cannot be 'local'.")
        }
        let validated: String
        do {
            validated = try SSHConnectionSpec.parse(trimmed).canonicalHostString
        } catch {
            validated = try RuntimeInputSanitizer.validateRemoteHost(trimmed)
        }
        guard validated.caseInsensitiveCompare("local") != .orderedSame else {
            throw JSONRPCError.invalid("Bare-metal SSH Linux device override cannot be 'local'.")
        }
        return validated
    }

    private func resolvedMobileDevice(
        platform: LivePlatform,
        explicitDevice: String?,
        posture: DevicePosture?,
        throwOnMissingFoldable: Bool = true
    ) throws -> (device: String, physicalMode: Bool) {
        let faberPlatform = PlatformCapabilityMetadata.descriptor(for: platform).faberPlatform
        let machinesDoc = MachinesRegistry.loadOrDefault(from: paths.machinesConfigURL).document
        let physicalMode = machinesDoc.platformConfig(for: faberPlatform).activeMode == .physicalDevice
        let trimmedExplicit = explicitDevice?.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitIsNil = trimmedExplicit?.isEmpty != false
        var device = explicitIsNil ? nil : trimmedExplicit
        if device == nil, !physicalMode,
           let installation = try? MobileTargetInstallation.load(root: paths.mobileVMRoot, platform: platform) {
            if let posture, [.folded, .halfOpen, .unfolded].contains(posture) {
                guard let foldable = installation.foldable else {
                    if throwOnMissingFoldable {
                        throw JSONRPCError.invalid("No foldable AVD installed.")
                    }
                    return ("", physicalMode)
                }
                device = foldable
            } else {
                device = installation.phone
            }
            if platform == .android, let name = device { device = "avd:" + name }
        }
        let rawRegistry = try manager().runnerRegistry.resolvedDevice(for: platform, explicitDevice: device)
        let trimmedRegistry = rawRegistry?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyRegistry = (trimmedRegistry?.isEmpty == false) ? trimmedRegistry : nil
        let selection: String?
        if physicalMode {
            let trimmedSerial = machinesDoc.resolvedDeviceSerial(for: faberPlatform)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let activeSerial = (trimmedSerial?.isEmpty == false) ? trimmedSerial : nil
            selection = explicitIsNil ? (activeSerial ?? nonEmptyRegistry) : nonEmptyRegistry
        } else if explicitIsNil, let reg = nonEmptyRegistry {
            // Switching back to local_native must not silently reconnect a stale physical phone from runners.json.
            let isStoredPhysical: Bool
            switch platform {
            case .ios: isStoredPhysical = reg.hasPrefix("physical:") || UUID(uuidString: reg) == nil
            case .android: isStoredPhysical = reg.hasPrefix("physical:") || (!AndroidLiveAdapter.isEmulatorSerial(reg) && !reg.hasPrefix("avd:"))
            case .harmony: isStoredPhysical = reg.hasPrefix("physical:") || (reg.contains(":") && !reg.hasPrefix("emulator:") && !HarmonyOSLiveAdapter.isLocalEmulatorTarget(reg))
            default: isStoredPhysical = false
            }
            selection = isStoredPhysical ? nil : reg
        } else {
            selection = nonEmptyRegistry
        }
        var bound = try Self.boundMobileGuest(platform, selection, physicalMode: physicalMode)
        if platform == .ios, bound.hasPrefix("physical:") {
            bound = try IOSLiveAdapter(executor: windows.executor).resolveCanonicalPhysicalUDID(bound, host: nil)
        }
        return (bound, physicalMode)
    }

    func resolvedGuestDevice(for request: SessionStart) throws -> String? {
        guard let platform = LivePlatform(rawValue: request.platform.rawValue) else { return request.device }
        if PlatformCapabilityMetadata.descriptor(for: platform).family == .mobile {
            var effectivePosture = request.posture.flatMap { DevicePosture(rawValue: $0.rawValue) }
            if effectivePosture == nil, let path = request.manifestPath,
               let target = try? FaberManifest.load(from: URL(fileURLWithPath: path)).targets[request.targetId],
               target.platform == request.platform {
                effectivePosture = target.posture.flatMap { DevicePosture(rawValue: $0.rawValue) }
            }
            return try resolvedMobileDevice(
                platform: platform,
                explicitDevice: request.device,
                posture: effectivePosture
            ).device
        }
        guard LocalVMManager.supportedPlatforms.contains(platform) else { return request.device }
        let selected = try manager().runnerRegistry.resolvedDevice(for: platform, explicitDevice: request.device)
        if platform == .linux {
            if let bareMetalHost = try resolvedBareMetalLinuxHost(explicitDevice: request.device) {
                return bareMetalHost
            }
            if let profile = try LinuxPreview(path: request.manifestPath, targetId: request.targetId,
                                              device: request.device, bundle: request.bundleId) {
                _ = try LinuxPreview.size(request.viewport ?? profile.manifest.targets[request.targetId]?.viewport)
                _ = try LinuxDesktopEvidence.sources(for: profile.root, desktop: profile.desktop)
                return profile.desktop.defaultDevice
            }
            // LinuxPreview has rejected incomplete recipes and mismatched device names.
            if let path = request.manifestPath,
               let desktop = try FaberManifest.load(from: URL(fileURLWithPath: path)).targets[request.targetId]?.desktop {
                return desktop.defaultDevice
            }
            if LinuxDesktop.allCases.contains(where: { $0.defaultDevice == selected }), request.device == nil {
                throw JSONRPCError.invalid("A Linux preview VM requires a matching manifest.")
            }
        }
        return selected
    }

    func remoteSSHHost(for platform: FaberPlatform) -> String? {
        guard let livePlatform = LivePlatform(rawValue: platform.rawValue) else { return nil }
        return try? manager().runnerRegistry.resolvedHost(for: livePlatform, explicitHost: nil)
    }

    func reservation(for request: SessionStart) throws -> ResourceGovernor.Reservation {
        guard let platform = LivePlatform(rawValue: request.platform.rawValue) else { throw JSONRPCError.invalid() }
        let product = platform == .web ? Self.formalWebProduct(targetId: request.targetId, device: request.device) : nil
        let runners = manager().runnerRegistry
        let host = try runners.resolvedHost(for: platform, explicitHost: nil)
        switch AdapterWorkflow.daemonReservation(
            formal: product != nil, remote: host != nil, desktop: LocalVMManager.supportedPlatforms.contains(platform)
        ) {
        case .browser:
            guard let product else { throw JSONRPCError.invalid() }
            _ = try webPool.qualifiedBundle(product)
            if dedicatedBrowser { return .init(platform: .web) }
            return .init(platform: .macos, guestRAMBytes: try windows.configuredRAM(platform: .macos, name: nil))
        case .remote:
            return .init(platform: request.platform, guestRAMBytes: 0, remoteDesktop: true)
        case .standard:
            return .init(platform: request.platform)
        case .guest:
            let device = try runners.resolvedDevice(for: platform, explicitDevice: request.device)
            return .init(platform: request.platform, guestRAMBytes: try windows.configuredRAM(platform: platform, name: device))
        }
    }

    private var desktop: TartLimaCheckpoint {
        TartLimaCheckpoint(executor: windows.executor, directory: paths.directory.appendingPathComponent("checkpoints"))
    }

    func checkpoint(_ operation: CheckpointOperation, session: Session, tag: String) throws {
        try checkpoint(operation, session: session, tag: tag, allowHostWindow: false)
    }

    func checkpoint(_ operation: CheckpointOperation, session: Session, tag: String, allowHostWindow: Bool) throws {
        guard let platform = LivePlatform(rawValue: session.platform.rawValue) else { throw JSONRPCError.invalid() }
        let manager = manager(for: session)
        try lifecycle(platform) {
            let peers = try manager.loadSessions().filter { $0.platform == platform }
            guard let live = peers.first(where: { $0.sessionId == session.session }),
                  let raw = live.metadata["vmName"] ?? live.metadata["instance"],
                  !peers.contains(where: { AdapterWorkflow.checkpointPeer(
                      same: $0.sessionId == live.sessionId, named: ($0.metadata["vmName"] ?? $0.metadata["instance"]) == raw,
                      windows: platform == .windows, host: $0.host == live.host
                  ) }) else { throw JSONRPCError.offline("Checkpoint requires one exclusive managed guest.") }
            let name = try RuntimeInputSanitizer.validateDeviceIdentifier(raw)
            var newPID: pid_t?
            if platform == .windows {
                newPID = try windowsCheckpoint(operation, live: live, name: name, tag: tag)
            } else {
                let hasAllowHostFlag = live.metadata["allowHostWindow"] == "1"
                let isHostBound = hasAllowHostFlag || live.metadata["mode"] == "local-window"
                let hostDecision = SessionAuthorityKernel.hostAuthorityDecision(
                    opMutates: false,
                    targetKind: isHostBound ? .hostBound : .guest,
                    sessionMetaAllowHost: hasAllowHostFlag,
                    reqExplicitHostConsent: allowHostWindow
                )
                guard hostDecision == .guest,
                      AdapterWorkflow.isolatedGuest(local: live.host == "local",
                      opted: isHostBound, matching: session.device == name) else { throw JSONRPCError.offline("Not an isolated local VM.") }
                // T2-3 op:2: enforce persisted lease expiry strictly when recorded (fail closed on malformed expiry).
                let nowTs = UInt64(max(0, Int64(Date().timeIntervalSince1970)))
                if let rawExpiry = live.metadata["leaseExpiresAt"] {
                    guard let persistedExpiry = UInt64(rawExpiry) else {
                        throw JSONRPCError.offline("Malformed guest lease expiry metadata.")
                    }
                    if SessionAuthorityKernel.isLeaseExpired(nowTs: nowTs, expiresAt: persistedExpiry) {
                        throw JSONRPCError.offline("Guest lease expired.")
                    }
                }
                // T2-3 op:3: validate lifecycle transition strictly against real persisted status/epoch when present.
                let leaseOp: UInt64 = (operation == .suspend) ? 4 : ((operation == .resume) ? 7 : 3)
                let curLeaseState: UInt64 = (live.status == "suspended") ? 5 : 3
                let ownerMatches = (live.sessionId == session.session && live.platform == platform && live.host == "local" && (live.metadata["vmName"] ?? live.metadata["instance"]) == session.device)
                if let rawEpoch = live.metadata["leaseEpoch"] {
                    guard let persistedEpoch = UInt64(rawEpoch), persistedEpoch == UInt64(max(0, session.epoch)) else {
                        throw JSONRPCError.offline("Stale guest lease epoch for checkpoint.")
                    }
                }
                let nextLease = SessionAuthorityKernel.leaseTransition(
                    state: curLeaseState,
                    op: leaseOp,
                    ownerMatches: ownerMatches,
                    genMatches: true,
                    nowTs: nowTs,
                    expiresAt: live.metadata["leaseExpiresAt"].flatMap(UInt64.init) ?? (nowTs &+ 1),
                    hasActiveWriter: peers.contains { $0.sessionId != live.sessionId && ($0.metadata["vmName"] ?? $0.metadata["instance"]) == name }
                )
                guard nextLease <= 5 || nextLease >= 10 else {
                    throw JSONRPCError.offline("Checkpoint lease transition rejected by T2-3 authority kernel (code=\(nextLease)).")
                }
                if platform == .linux, live.metadata["transport"] == "qemu-rfb" {
                    guard live.metadata["instance"] == name else {
                        throw JSONRPCError.offline("Linux console ownership changed.")
                    }
                    if operation == .resume {
                        guard live.status == "suspended" else {
                            throw JSONRPCError.offline("Linux guest must be suspended before resuming.")
                        }
                        if (try? windows.managedLinuxDisplay(name: name)) != nil {
                            throw CheckpointFailure.resumeUnverified
                        }
                    } else if live.status != "suspended" {
                        try verifyLinuxConsole(live, name: name)
                    }
                } else if operation != .resume {
                    try verifyLinuxConsole(live, name: name)
                }
                try desktop.perform(operation, platform: session.platform, name: name, tag: tag)
                if operation == .resume, platform == .linux, live.metadata["transport"] == "qemu-rfb" {
                    do { newPID = try windows.managedLinuxDisplay(name: name).pid }
                    catch { throw CheckpointFailure.resumeUnverified }
                }
            }
            if operation == .resume || operation == .suspend {
                do { try manager.recordCheckpoint(live, suspended: operation == .suspend, pid: newPID) }
                catch {
                    if operation == .resume { throw CheckpointFailure.resumeUnverified }
                    throw error
                }
            }
        }
    }

    private func externallyOwned(_ live: LiveSession, name: String) throws -> Bool {
        // Preserve ownership across config changes and pre-existing registrations.
        try live.metadata["vmLifetime"] == "external" ||
            LocalWindowsVMConfig.isAttachOnly(name: name, root: windows.vmRootDirectory)
    }

    private func verifyLinuxConsole(_ live: LiveSession, name: String) throws {
        guard faber_runtime_linux_console_owner_v1(
            live.platform == .linux, live.metadata["transport"] == "qemu-rfb", true, true
        ) != 0 else { return }
        let owner = try windows.managedLinuxDisplay(name: name)
        guard faber_runtime_linux_console_owner_v1(
            true, true, live.metadata["vmPID"] == String(owner.pid), live.metadata["instance"] == name
        ) == 1 else {
            throw JSONRPCError.offline("Linux console ownership changed.")
        }
    }

    private func windowsCheckpoint(_ op: CheckpointOperation, live: LiveSession, name: String, tag: String) throws -> pid_t? {
        guard try !externallyOwned(live, name: name) else {
            throw JSONRPCError.offline("An attach-only guest cannot be checkpointed by Faber.")
        }
        guard LocalWindowsVMConfig.checkpointSupported(name: name, root: windows.vmRootDirectory,
                secureSession: live.metadata["secureHardware"] == "1") else {
            throw JSONRPCError.offline("Checkpoint requires a verified Windows VM without private TPM and EFI state.")
        }
        let pidFile = windows.vmRootDirectory.appendingPathComponent("windows/\(name).pid")
        let endpoint = try windows.qmpSocket(for: pidFile)
        if op == .resume {
            guard !FileManager.default.fileExists(atPath: pidFile.path) else {
                throw CheckpointFailure.resumeUnverified
            }
            do {
                try windows.resumeWindowsQEMU(vmName: name, tag: tag)
            } catch {
                if FileManager.default.fileExists(atPath: pidFile.path) { throw CheckpointFailure.resumeUnverified }
                throw error
            }
            do {
                let owner = try windows.windowsGuest(forwardedHost: live.host)
                guard owner.name == name else { throw CheckpointFailure.resumeUnverified }
                do { try QMPCheckpoint(url: endpoint, expectedPID: owner.pid).requireRunning() }
                catch {
                    // Preserve the positively identified new process for a later
                    // verified stop, even if it did not confirm the restored state.
                    try manager().recordCheckpoint(live, suspended: false, pid: owner.pid)
                    throw CheckpointFailure.resumeUnverified
                }
                return owner.pid
            } catch { throw CheckpointFailure.resumeUnverified }
        }
        let owner = try windows.windowsGuest(forwardedHost: live.host)
        guard owner.name == name, live.metadata["vmPID"] == String(owner.pid) else {
            throw JSONRPCError.offline("Windows guest identity changed.")
        }
        do {
            try QMPCheckpoint(url: endpoint, expectedPID: owner.pid).checkpoint(save: op != .restore, tag: tag)
        } catch { throw JSONRPCError.offline("Could not verify the QEMU checkpoint.") }
        if op == .suspend {
            let receipt = try windows.stopWindowsQEMU(vmName: name, expectedPID: owner.pid)
            guard receipt.ok, receipt.state == "stopped" else { throw JSONRPCError.offline("Guest still running.") }
        }
        return nil
    }

    /// Never let discovery bind a daemon session to an unrelated booted guest.
    /// Accepts emulators/simulators by default, and validated physical device identifiers
    /// (Wi-Fi ADB/HDC endpoints, `physical:<id>`, or USB serials/UDIDs in `physical_device` mode).
    static func boundMobileGuest(_ platform: LivePlatform, _ selection: String?, physicalMode: Bool = false) throws -> String {
        guard let raw = selection?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            switch platform {
            case .ios:
                throw JSONRPCError.invalid("Provision iOS, select a Simulator UDID, or pass physical:<udid>.")
            case .android:
                throw JSONRPCError.invalid("Provision Android or select avd:<name>, emulator-<port>, or a validated physical device (<host>:<port> or physical:<serial>).")
            case .harmony:
                throw JSONRPCError.invalid("Provision HarmonyOS NEXT or select a named emulator, <host>:<port>, or physical:<serial>.")
            default:
                throw JSONRPCError.invalid("Expected iOS, Android, or HarmonyOS.")
            }
        }
        let isExplicitPhysical = raw.hasPrefix("physical:")
        let candidate = isExplicitPhysical
            ? String(raw.dropFirst("physical:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            : raw
        guard !candidate.isEmpty, candidate.lowercased() != "booted" else {
            throw JSONRPCError.invalid("Select a concrete device identifier rather than an empty or 'booted' target.")
        }
        func validatedPhysicalID(_ value: String) throws -> String {
            let safe: String
            do {
                safe = try RuntimeInputSanitizer.validateDeviceIdentifier(value)
                if safe.contains(":") {
                    _ = try AndroidLiveAdapter.validateWiFiEndpoint(safe)
                }
            } catch {
                throw JSONRPCError.invalid("Invalid physical device identifier '\(value)': \(error.localizedDescription)")
            }
            return safe
        }
        switch platform {
        case .ios:
            if !isExplicitPhysical, !physicalMode, let uuid = UUID(uuidString: candidate) {
                return uuid.uuidString
            }
            if isExplicitPhysical {
                let safe = try validatedPhysicalID(candidate)
                return "physical:" + safe.lowercased()
            }
            if physicalMode {
                let safe = try validatedPhysicalID(candidate)
                guard UUID(uuidString: safe) != nil ||
                        safe.wholeMatch(of: /[A-Fa-f0-9][A-Fa-f0-9-]{15,63}/) != nil else {
                    throw JSONRPCError.invalid("Invalid physical iOS device UDID '\(candidate)'.")
                }
                return "physical:" + safe.lowercased()
            }
            throw JSONRPCError.invalid("Provision iOS or select a Simulator UDID.")
        case .android:
            if !isExplicitPhysical && !physicalMode {
                if AndroidLiveAdapter.isEmulatorSerial(candidate) ||
                    candidate.wholeMatch(of: /avd:[a-zA-Z0-9][a-zA-Z0-9_.-]*/) != nil {
                    return candidate
                }
                if candidate.contains(":") {
                    return "physical:" + (try validatedPhysicalID(candidate))
                }
                throw JSONRPCError.invalid("Provision Android or select avd:<name>, emulator-<port>, <host>:<port>, or physical:<serial>.")
            }
            if candidate.hasPrefix("avd:") || AndroidLiveAdapter.isEmulatorSerial(candidate) {
                throw JSONRPCError.invalid("Cannot bind emulator target '\(candidate)' as a physical Android device.")
            }
            return "physical:" + (try validatedPhysicalID(candidate))
        case .harmony:
            if isExplicitPhysical || physicalMode {
                if candidate.hasPrefix("emulator:") || HarmonyOSLiveAdapter.isLocalEmulatorTarget(candidate) {
                    throw JSONRPCError.invalid("Cannot bind emulator target '\(candidate)' as a physical HarmonyOS device.")
                }
                return "physical:" + (try validatedPhysicalID(candidate))
            }
            if candidate.contains(":"), !candidate.hasPrefix("emulator:") {
                return "physical:" + (try validatedPhysicalID(candidate))
            }
            let name = candidate.hasPrefix("emulator:") ? String(candidate.dropFirst("emulator:".count)) : candidate
            guard name.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9_.-]*/) != nil else {
                throw JSONRPCError.invalid("Select a named HarmonyOS emulator, <host>:<port>, or physical:<serial>.")
            }
            return "emulator:" + name
        default:
            throw JSONRPCError.invalid("Expected iOS, Android, or HarmonyOS.")
        }
    }

    /// Start on the declared app instead of inspecting the simulator launcher.
    /// An absent app leaves the guest available for installation or a route.
    static func launchInstalledSimulatorApp(_ live: LiveSession, device: String, app: String,
                                            launchArgs: [String] = [],
                                            requireInstalled: Bool = false,
                                            executor: any RuntimeCommandExecutor) throws {
        let bundle = try RuntimeInputSanitizer.validateBundleIdentifier(app)
        let validArgs = try RuntimeInputSanitizer.validateLaunchArguments(launchArgs)
        guard live.platform == .ios, live.host == "local", UUID(uuidString: device) != nil,
              live.device == device, live.metadata["simulator"] == device, live.metadata["bundleId"] == bundle else {
            throw JSONRPCError.invalid("Simulator or application binding changed before launch.")
        }
        let container = try executor.execute(.init(executable: "xcrun",
            arguments: ["simctl", "get_app_container", device, bundle, "app"]))
        guard container.exitCode == 0,
              container.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(".app") else {
            if requireInstalled {
                throw JSONRPCError.offline("Declared app '\(bundle)' is not installed on the target Simulator.")
            }
            return
        }
        let launch = try executor.execute(.init(executable: "xcrun", arguments: ["simctl", "launch", device, bundle] + validArgs))
        guard launch.exitCode == 0 else { throw JSONRPCError.offline("Could not launch the declared Simulator app.") }
    }

    func isLocalHostSession(_ session: Session) -> Bool {
        guard let platform = LivePlatform(rawValue: session.platform.rawValue),
              let live = manager(for: session).activeSession(for: platform, sessionId: session.session) else {
            return false
        }
        return live.host == "local" && (
            (live.platform == .web && live.metadata["w3cSessionId"] == nil && live.metadata["w3cGuest"] == nil) ||
            live.metadata["mode"] == "local-window"
        )
    }

    private func persistSessionMetadata(_ live: LiveSession, updatedMetadata: [String: String], session: Session) throws {
        guard !updatedMetadata.isEmpty else { return }
        let sessionManager = manager(for: session)
        try sessionManager.sessionStore.mutateSessions { current in
            guard let index = current.firstIndex(where: { $0.sessionId == live.sessionId && $0.platform == live.platform }) else {
                throw JSONRPCError.offline("Target session ended during relaunch.")
            }
            var sessions = current
            let existing = sessions[index]
            let merged = existing.metadata.merging(updatedMetadata) { _, new in new }
            sessions[index] = LiveSession(
                sessionId: existing.sessionId,
                platform: existing.platform,
                device: existing.device,
                posture: existing.posture,
                host: existing.host,
                status: existing.status,
                startedAt: existing.startedAt,
                metadata: merged
            )
            return sessions
        }
    }

    func launchTarget(_ target: FaberManifest.Target, session: Session, launchArgs: [String]) throws {
        let validArgs = try RuntimeInputSanitizer.validateLaunchArguments(launchArgs)
        guard let platform = LivePlatform(rawValue: target.platform.rawValue) else {
            throw JSONRPCError.offline("Unsupported target platform.")
        }
        guard let live = manager(for: session).activeSession(for: platform, sessionId: session.session) else {
            throw JSONRPCError.offline("Missing live session")
        }
        guard let rawApp = target.app?.trimmingCharacters(in: .whitespacesAndNewlines), !rawApp.isEmpty else {
            throw JSONRPCError.invalid("Target must declare an app identifier to launch with custom launchArgs.")
        }
        switch platform {
        case .ios:
            let bundle = try RuntimeInputSanitizer.validateBundleIdentifier(rawApp)
            guard let device = live.device, !device.isEmpty else {
                throw JSONRPCError.offline("Missing iOS target device.")
            }
            if live.host == "local", UUID(uuidString: device) != nil {
                try Self.launchInstalledSimulatorApp(
                    live, device: device, app: bundle, launchArgs: validArgs,
                    requireInstalled: true, executor: windows.executor
                )
            } else if live.metadata["deviceTransport"] == DeviceTransport.devicectl.rawValue || device.hasPrefix("physical:") {
                let udid = live.metadata["deviceUDID"] ?? (device.hasPrefix("physical:") ? String(device.dropFirst("physical:".count)) : device)
                let host = live.host == "local" ? nil : live.host
                let spec = try IOSLiveAdapter(executor: windows.executor)
                    .buildPhysicalLaunchCommand(udid: udid, bundleId: bundle, host: host, launchArgs: validArgs)
                try windows.executor.executeChecked(spec)
            } else {
                throw JSONRPCError.offline("The iOS target driver does not support custom launch arguments for this session.")
            }
        case .android:
            let bundle = try RuntimeInputSanitizer.validateBundleIdentifier(rawApp)
            guard let device = live.device, !device.isEmpty else {
                throw JSONRPCError.offline("Missing Android target device.")
            }
            let adapter = AndroidLiveAdapter(executor: windows.executor, adbExecutable: live.metadata["adb"])
            if live.host == "local", AndroidLiveAdapter.isEmulatorSerial(device) {
                try adapter.launchInstalledApp(live, selection: device, app: bundle, launchArgs: validArgs)
            } else {
                let host = live.host == "local" ? nil : live.host
                try adapter.resolveAndLaunchMainActivity(serial: device, bundle: bundle, host: host,
                                                         reverifyAVDName: nil, launchArgs: validArgs)
            }
        case .macos:
            if live.metadata["mode"] == "local-window" {
                let bundle = try RuntimeInputSanitizer.validateBundleIdentifier(rawApp)
                let spec = try MacOSLiveAdapter(executor: windows.executor)
                    .buildActivateBundleCommand(bundleId: bundle, host: nil, launchArgs: validArgs)
                try windows.executor.executeChecked(spec)
            } else if live.metadata["mode"] == "remote-host" {
                let bundle = try RuntimeInputSanitizer.validateBundleIdentifier(rawApp)
                let spec = try MacOSLiveAdapter(executor: windows.executor)
                    .buildActivateBundleCommand(bundleId: bundle, host: live.host, launchArgs: validArgs)
                try windows.executor.executeChecked(spec)
            } else if live.host == "local", live.metadata["mode"] == "vz-vm" {
                let bundle = rawApp.hasSuffix(".app")
                    ? try (live.metadata["bundleId"]).map(RuntimeInputSanitizer.validateBundleIdentifier)
                    : try RuntimeInputSanitizer.validateBundleIdentifier(rawApp)
                if let pilot = try ExportSheetPilot(platform: .macos, bundle: bundle, arguments: validArgs) {
                    let updatedMeta = try pilot.launch(live, native: native)
                    try persistSessionMetadata(live, updatedMetadata: updatedMeta, session: session)
                } else if let appPath = live.metadata["appPath"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !appPath.isEmpty {
                    let identity = try native.cleanLaunch(live, appPath: appPath, launchArguments: validArgs)
                    try persistSessionMetadata(
                        live,
                        updatedMetadata: [
                            "appPath": appPath,
                            "expectedPID": String(identity.pid),
                            "expectedLaunchGeneration": identity.launchGeneration,
                        ],
                        session: session
                    )
                } else if rawApp.hasSuffix(".app") {
                    guard bundle != nil else {
                        throw JSONRPCError.offline("The macOS guest VM session requires bundleId metadata when target.app is a .app path.")
                    }
                    let identity = try native.cleanLaunch(live, appPath: rawApp, launchArguments: validArgs)
                    try persistSessionMetadata(
                        live,
                        updatedMetadata: [
                            "appPath": rawApp,
                            "expectedPID": String(identity.pid),
                            "expectedLaunchGeneration": identity.launchGeneration,
                        ],
                        session: session
                    )
                } else {
                    throw JSONRPCError.offline("The macOS guest VM target requires --design-scene arguments, live.metadata[\"appPath\"], or a .app target path to forward custom launchArgs.")
                }
            } else {
                throw JSONRPCError.offline("The macOS target driver does not support custom launch arguments for this session.")
            }
        case .web, .linux, .windows, .harmony:
            throw JSONRPCError.offline("The \(platform.rawValue) target driver does not support custom launch arguments.")
        }
    }

    func start(_ request: SessionStart) throws -> LiveSession {
        let target = try request.manifestPath.map { path -> FaberManifest.Target in
            let manifest = try FaberManifest.load(from: URL(fileURLWithPath: path))
            guard let target = manifest.targets[request.targetId], target.platform == request.platform else {
                throw JSONRPCError.invalid("Target and platform must match the manifest")
            }
            return target
        }
        guard let platform = LivePlatform(rawValue: request.platform.rawValue) else { throw JSONRPCError.invalid() }
        let pilot = try ExportSheetPilot(platform: platform, bundle: request.bundleId ?? target?.app,
                                          arguments: target?.launchArgs)
        let launchArgs = try target?.launchArgs.map(RuntimeInputSanitizer.validateLaunchArguments) ?? []
        if !launchArgs.isEmpty && pilot == nil {
            switch platform {
            case .ios, .android:
                break
            case .macos:
                throw JSONRPCError.invalid("macOS guest VM startup requires --design-scene fixture arguments (ExportSheetPilot); ordinary launchArgs are only forwarded on explicit local-window/remote-host sessions or vz-vm app.run with appPath.")
            case .web, .linux, .windows, .harmony:
                throw JSONRPCError.invalid("The \(platform.rawValue) target driver does not support custom launchArgs.")
            }
        }
        let isRemoteLinux = platform == .linux && isBareMetalSSHLinux() && remoteSSHHost(for: .linux) != nil
        let preview = (platform == .linux && !isRemoteLinux) ? try LinuxPreview(path: request.manifestPath, targetId: request.targetId,
            device: request.device, bundle: request.bundleId) : nil
        let viewport = request.viewport ?? target?.viewport
        let posture = (request.posture ?? target?.posture).flatMap { DevicePosture(rawValue: $0.rawValue) }
        var device = preview?.desktop.defaultDevice ?? request.device
        var remoteLinuxHost: String?
        if isRemoteLinux, let resolvedHost = try resolvedBareMetalLinuxHost(explicitDevice: request.device) {
            device = resolvedHost
            remoteLinuxHost = resolvedHost
        }
        let isMobile = PlatformCapabilityMetadata.descriptor(for: platform).family == .mobile
        var physicalMode = false
        if isMobile {
            if let pinnedDevice = device?.trimmingCharacters(in: .whitespacesAndNewlines),
               pinnedDevice.hasPrefix("physical:") {
                device = pinnedDevice
                physicalMode = true
            } else {
                let resolved = try resolvedMobileDevice(
                    platform: platform,
                    explicitDevice: device,
                    posture: posture
                )
                device = resolved.device
                physicalMode = resolved.physicalMode
            }
        }
        if platform == .web, let formalProduct = Self.formalWebProduct(targetId: request.targetId, device: device) {
            let daemonSessionId = "\(FaberRuntimeProfile.current.sessionPrefix)w3c-\(formalProduct.productName)-\(UUID().uuidString.prefix(8))"
            let baseURL = request.baseURL ?? target?.app ?? "http://127.0.0.1:3000"
            let pool = webPool
            let w3cSession = try RuntimeSync.wait {
                try await pool.openW3CSession(daemonSessionId: daemonSessionId, product: formalProduct)
            }
            var metadata: [String: String] = [
                "baseURL": baseURL,
                "currentURL": baseURL,
                "driver": w3cSession.proof.driver,
                "browserProduct": w3cSession.proof.product.displayName,
                "browserProductKey": formalProduct.productName,
                "browserVersion": w3cSession.proof.browserVersion,
                "driverVersion": w3cSession.proof.driverVersion,
                "bundleIdentifier": w3cSession.proof.bundleIdentifier,
                "w3cSessionId": w3cSession.sessionId,
                "w3cGuest": webPool.siteIdentity,
                "w3cEndpoint": w3cSession.endpoint.absoluteString,
                "captureMode": w3cSession.proof.captureMode.rawValue,
                "accessibilitySource": w3cSession.proof.accessibilitySource.rawValue,
            ]
            if let w = viewport?.first { metadata["viewportWidth"] = String(w) }
            if let h = viewport?.last { metadata["viewportHeight"] = String(h) }
            let live = LiveSession(
                sessionId: daemonSessionId,
                platform: .web,
                device: formalProduct.productName,
                posture: posture,
                host: "local",
                status: "live",
                startedAt: ISO8601DateFormatter().string(from: Date()),
                metadata: metadata
            )
            let w3cOptions = LiveStartOptions(
                device: formalProduct.productName,
                posture: posture,
                host: "local",
                baseURL: baseURL,
                viewportWidth: viewport?.first,
                viewportHeight: viewport?.last,
                allowHostWindow: SessionAuthorityKernel.nextSessionAllowHost(prevMetaAllowHost: false, reqExplicitHostConsent: false)
            )
            do {
                // A verified driver can still be showing its blank startup tab.
                // Bind the manifest URL and viewport before exposing the session.
                let fallback = (posture ?? .desktop).defaultViewport
                let width = viewport?.first ?? fallback.width
                let height = viewport?.last ?? fallback.height
                try RuntimeSync.wait {
                    try await pool.navigate(session: daemonSessionId, url: baseURL,
                        width: width, height: height, theme: nil, epoch: 1)
                }
                let registrationManager = LiveSessionManager(
                    sessionsFileURL: sessionsURL,
                    customAdapters: [.web: W3CSessionRegistrationAdapter(session: live)], runnerRegistry: selectedRunners
                )
                return try registrationManager.start(
                    platform: .web,
                    options: w3cOptions,
                    targetId: request.targetId,
                    source: "studio",
                    windowsOwner: windows
                )
            } catch {
                let closed = try? RuntimeSync.wait {
                    try await pool.closeW3CSession(daemonSessionId: daemonSessionId)
                }
                guard closed == true else { throw error }
                throw VerifiedBrowserRollback(failure: error)
            }
        }
        let options = LiveStartOptions(
            device: device, posture: posture, host: isRemoteLinux ? remoteLinuxHost : nil,
            baseURL: platform == .web ? request.baseURL ?? target?.app : nil,
            viewportWidth: viewport?.first, viewportHeight: viewport?.last,
            bundleId: platform == .web || preview != nil ? nil : request.bundleId ?? target?.app,
            allowHostWindow: SessionAuthorityKernel.nextSessionAllowHost(prevMetaAllowHost: false, reqExplicitHostConsent: false),
            launchArgs: ((platform == .ios || platform == .android) && physicalMode && !launchArgs.isEmpty) ? launchArgs : nil,
            settleIgnoreRegions: request.settleIgnoreRegions,
            settleAllowLocalizedTick: request.settleAllowLocalizedTick == true)
        return try lifecycle(platform) {
            let manager = manager()
            let activeSessions = try manager.loadSessions()
            if LocalVMManager.supportedPlatforms.contains(platform), remoteSSHHost(for: request.platform) == nil {
                let resolvedName = try manager.runnerRegistry.resolvedDevice(for: platform, explicitDevice: options.device)
                    ?? LocalVMManager.defaultVMName(for: platform)
                if activeSessions.contains(where: {
                    $0.platform == platform && $0.status == "suspended" &&
                    ($0.metadata["vmName"] ?? $0.metadata["instance"] ?? $0.device) == resolvedName
                }) { throw JSONRPCError.offline("This guest is suspended. Use target resume.") }
                // T2-3 op:4: overflow-safe reservation check against distinct running local macOS guest VMs.
                if platform == .macos {
                    let runningMacVMNames = Set(activeSessions.compactMap { s -> String? in
                        guard s.platform == .macos, s.host == "local", s.metadata["mode"] != "local-window",
                              s.status != "stopped", s.status != "suspended" else { return nil }
                        return s.metadata["vmName"] ?? s.device
                    })
                    let activeLocalMacVMs = UInt64(runningMacVMNames.count)
                    let reserveVerdict = SessionAuthorityKernel.resourceReserve(
                        capacity: UInt64(MacOSEULAGuard.maxConcurrentMacOSVMs),
                        reserved: 0,
                        allocated: activeLocalMacVMs,
                        request: runningMacVMNames.contains(resolvedName) ? 0 : 1
                    )
                    if !runningMacVMNames.contains(resolvedName) && reserveVerdict != 2 {
                        throw JSONRPCError.offline("macOS guest capacity exhausted (running=\(activeLocalMacVMs)/\(MacOSEULAGuard.maxConcurrentMacOSVMs), code=\(reserveVerdict)).")
                    }
                }
            }
            var prepare: ((LiveSession) throws -> [String: String])? = pilot.map { fixture in
                { live in try fixture.launch(live, native: self.native) }
            }
            // IOSLiveAdapter.start & AndroidLiveAdapter.start own physical app launch directly using options.bundleId.
            if platform == .ios || platform == .android, prepare == nil, !physicalMode,
               !(options.device?.hasPrefix("physical:") == true) {
                if let device = options.device, let app = target?.app, app == options.bundleId {
                    prepare = { live in
                        if platform == .android {
                            let adapter = AndroidLiveAdapter(executor: self.windows.executor, adbExecutable: live.metadata["adb"])
                            try adapter.launchInstalledApp(live, selection: device, app: app, launchArgs: launchArgs)
                        } else {
                            try Self.launchInstalledSimulatorApp(live, device: device, app: app, launchArgs: launchArgs,
                                                                 requireInstalled: !launchArgs.isEmpty,
                                                                 executor: self.windows.executor)
                        }
                        return [:]
                    }
                } else if !launchArgs.isEmpty {
                    throw JSONRPCError.invalid("Target must declare an app matching bundleId to forward custom launchArgs.")
                }
            }
            let isLocalHost = !isRemoteLinux && (options.host?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            if isLocalHost, LocalVMManager.isManagedLinuxDesktop(platform, name: options.device) {
                guard !((try manager.loadSessions()).contains {
                    $0.platform == .linux && $0.host == "local" && $0.device == options.device
                }) else { throw JSONRPCError.offline("Close the active Linux preview before reusing its VM.") }
                if preview == nil {
                    prepare = { live in
                        _ = try self.windows.consoleFrame(live)
                        return ["linuxConsoleOnly": "1"]
                    }
                }
            }
            if let preview {
                let size = try LinuxPreview.size(viewport)
                let wasStopped = try preview.inventoryState(executor: windows.executor) == "stopped"
                prepare = { live in
                    do { return try preview.launch(live: live, size: size) }
                    catch {
                        // A VM can be running even when its build failed. Register it
                        // before returning an error so the lease remains recoverable.
                        let detail = String(SafeSubprocess.defaultStderrRedactor(error.localizedDescription).prefix(240))
                        let message = detail.isEmpty
                            ? "Linux preview launch failed. Check the guest build log and dependencies."
                            : "Linux preview launch failed: \(detail)"
                        return ["linuxLaunchError": message,
                                "linuxBootedHere": wasStopped ? "1" : "0"]
                    }
                }
            }
            return try manager.startReserved(platform: platform, options: options, targetId: request.targetId,
                                     source: "studio", windowsOwner: windows, prepareRegistration: prepare)
        }
    }

    func registrations() throws -> [LiveSession] { try manager().loadSessions() }

    func forgetLiveRegistration(platform: LivePlatform, sessionId: String) throws {
        try manager().forgetStoppedSession(platform: platform, sessionId: sessionId)
    }

    func discardStart(_ live: LiveSession) throws {
        // A successful attach is not proof that this request started the VM.
        // Preserve ambiguous registrations for reconciliation on restart.
        let closePool = webPool
        let hasW3C = live.metadata["w3cSessionId"] != nil || closePool.isW3CSession(live.sessionId)
        switch faber_runtime_discard_start_v1(live.platform == .web, hasW3C) {
        case 0:
            throw JSONRPCError.offline("Could not commit the guest session. RAM remains reserved until verified shutdown.")
        case 2:
            try RuntimeSync.wait {
                try await closePool.rehydrateW3CSessionIfNeeded(from: live)
                guard try await closePool.closeW3CSession(daemonSessionId: live.sessionId) else {
                    throw JSONRPCError.offline("WebDriver session changed during shutdown. Refresh sessions before retrying.")
                }
            }
        default:
            break
        }
        try manager().forgetStoppedSession(platform: live.platform, sessionId: live.sessionId)
    }

    /// Registers an external real-machine `tcp-rfb` session in `LiveSessionManager`
    /// so `preview.input`, `media.subscribe`, and `session.stop` resolve it cleanly.
    func registerExternalRFBSession(_ live: LiveSession, targetId: String, allowHostWindow: Bool = false) throws {
        let registrationManager = LiveSessionManager(
            sessionsFileURL: sessionsURL,
            customAdapters: [live.platform: ExternalRFBSessionRegistrationAdapter(session: live)],
            runnerRegistry: selectedRunners
        )
        let allowExternalHost = SessionAuthorityKernel.nextSessionAllowHost(
            prevMetaAllowHost: live.metadata["allowHostWindow"] == "1",
            reqExplicitHostConsent: allowHostWindow
        )
        let options = LiveStartOptions(
            device: live.device,
            posture: live.posture ?? .desktop,
            host: live.host,
            allowHostWindow: allowExternalHost
        )
        _ = try registrationManager.start(
            platform: live.platform,
            options: options,
            targetId: targetId,
            source: "studio",
            windowsOwner: windows
        )
    }

    func forgetRegisteredSession(platform: LivePlatform, sessionId: String) throws {
        try manager().forgetStoppedSession(platform: platform, sessionId: sessionId)
    }

    func stop(_ session: Session) throws -> StopOutcome {
        try stop(session, allowHostWindow: false)
    }

    func stop(_ session: Session, allowHostWindow: Bool) throws -> StopOutcome {
        rfbTunnelRegistry.closeAndRemove(forSession: session.session)
        guard let platform = LivePlatform(rawValue: session.platform.rawValue) else { throw JSONRPCError.invalid() }
        let manager = manager(for: session)
        // Validate lease ownership/epoch and host-bound consent BEFORE observable native.close(live) teardown.
        if platform != .web, let live = manager.activeSession(for: platform, sessionId: session.session) {
            if let rawEpoch = live.metadata["leaseEpoch"] {
                guard let persistedEpoch = UInt64(rawEpoch), persistedEpoch == UInt64(max(0, session.epoch)) else {
                    throw JSONRPCError.offline("Stale guest lease epoch for stop.")
                }
            }
            if live.metadata["transport"] == RealMachineRFBClient.transportTag {
                RealMachineRFBEphemeralSecrets.shared.clear(for: session.session)
                try manager.forgetStoppedSession(platform: platform, sessionId: session.session)
                return .remoteDetached
            }
            let hasAllowHostFlag = live.metadata["allowHostWindow"] == "1"
            let isHostBound = hasAllowHostFlag || live.metadata["mode"] == "local-window"
            let hostDecision = SessionAuthorityKernel.hostAuthorityDecision(
                opMutates: false,
                targetKind: isHostBound ? .hostBound : .guest,
                sessionMetaAllowHost: hasAllowHostFlag,
                reqExplicitHostConsent: allowHostWindow
            )
            if isHostBound {
                guard hostDecision == .host else {
                    throw JSONRPCError.offline("Refusing host-bound session stop without explicit allowHostWindow consent.")
                }
                // Consented host-bound stop detaches cleanly without killing the host or leaving a dangling ledger entry.
                try manager.forgetStoppedSession(platform: platform, sessionId: session.session)
                return .physicalDetached
            }
            try native.close(live)
        }
        let lane = AdapterWorkflow.shutdownLane(
            mobile: PlatformCapabilityMetadata.descriptor(for: platform).family == .mobile,
            windows: platform == .windows, suspended: session.status == "suspended", web: platform == .web
        )
        switch lane {
        case .mobile:
            return try lifecycle(platform) { try stopMobile(session, manager: manager, platform: platform) }
        case .suspended:
            try lifecycle(platform) { try manager.forgetStoppedSession(platform: platform, sessionId: session.session) }
            return .stopped
        case .desktop:
            return try lifecycle(platform) {
                let peers = try manager.loadSessions().filter { $0.platform == platform }
                guard let live = peers.first(where: { $0.sessionId == session.session }) else {
                    throw JSONRPCError.offline("No managed local guest identity.")
                }
                let name = live.metadata["vmName"] ?? live.metadata["instance"]
                let hasAllowHostFlag = live.metadata["allowHostWindow"] == "1"
                let isHostBound = hasAllowHostFlag || live.metadata["mode"] == "local-window"
                let hostDecision = SessionAuthorityKernel.hostAuthorityDecision(
                    opMutates: false,
                    targetKind: isHostBound ? .hostBound : .guest,
                    sessionMetaAllowHost: hasAllowHostFlag,
                    reqExplicitHostConsent: allowHostWindow
                )
                if isHostBound {
                    guard hostDecision == .host else {
                        throw JSONRPCError.offline("Refusing host-bound session stop without explicit allowHostWindow consent.")
                    }
                    try manager.forgetStoppedSession(platform: platform, sessionId: live.sessionId)
                    return .physicalDetached
                }
                let managed = hostDecision == .guest && AdapterWorkflow.isolatedGuest(local: live.host == "local",
                    opted: isHostBound, matching: name != nil && name == session.device)
                // T2-3 op:3: validate lease stop transition using real persisted ownership and epoch.
                if managed && live.status != "suspended" {
                    let nowTs = UInt64(max(0, Int64(Date().timeIntervalSince1970)))
                    if let rawExpiry = live.metadata["leaseExpiresAt"], UInt64(rawExpiry) == nil {
                        throw JSONRPCError.offline("Malformed guest lease expiry metadata.")
                    }
                    let ownerMatches = (live.sessionId == session.session && live.host == "local" && name == session.device)
                    if let rawEpoch = live.metadata["leaseEpoch"] {
                        guard let persistedEpoch = UInt64(rawEpoch), persistedEpoch == UInt64(max(0, session.epoch)) else {
                            throw JSONRPCError.offline("Stale guest lease epoch for stop.")
                        }
                    }
                    let hasPeerConflict = peers.contains {
                        $0.sessionId != live.sessionId && ($0.metadata["vmName"] ?? $0.metadata["instance"]) == name
                    }
                    let stopVerdict = SessionAuthorityKernel.leaseTransition(
                        state: 3,
                        op: 4, // Stop
                        ownerMatches: ownerMatches,
                        genMatches: true,
                        nowTs: nowTs,
                        expiresAt: live.metadata["leaseExpiresAt"].flatMap(UInt64.init) ?? (nowTs &+ 1),
                        hasActiveWriter: hasPeerConflict
                    )
                    guard stopVerdict == 4 else {
                        throw JSONRPCError.offline("Stop lease transition rejected by T2-3 authority kernel (code=\(stopVerdict)).")
                    }
                }
                let shared = peers.contains { $0.sessionId != live.sessionId && $0.device == name }
                let plan = AdapterWorkflow.guestShutdown(
                    remote: (platform == .macos || platform == .linux) && live.host != "local",
                    managed: managed,
                    shared: shared
                )
                switch plan {
                case .remote:
                    if platform == .linux {
                        try manager.forgetStoppedSession(platform: platform, sessionId: live.sessionId)
                        return .remoteDetached
                    }
                    let receipt = try manager.stop(platform: platform, sessionId: session.session,
                                                   adapterOwnsSession: false, source: "studio")
                    guard receipt.ok else { throw JSONRPCError.offline("Session shutdown was not confirmed") }
                    return .remoteDetached
                case .reject: throw JSONRPCError.offline("No managed local guest identity.")
                case .detach: break
                case .stop:
                    guard let name else { throw JSONRPCError.offline("Missing guest name.") }
                    if live.status != "suspended" { try verifyLinuxConsole(live, name: name) }
                    try desktop.stop(platform: session.platform, name: name)
                }
                try manager.forgetStoppedSession(platform: platform, sessionId: live.sessionId)
                return plan == .detach ? .detached : .stopped
            }
        case .windows:
            return try lifecycle(platform) {
                let registered = try manager.loadSessions()
                let matches = registered.filter { $0.sessionId == session.session && $0.platform == platform }
                guard matches.count == 1, let live = matches.first else {
                    throw JSONRPCError.offline("Missing Windows guest ownership information.")
                }
                if live.host != "local", live.metadata["vmPID"] == nil {
                    let receipt = try manager.stop(platform: platform, sessionId: session.session,
                                                   adapterOwnsSession: false, source: "studio")
                    guard receipt.ok else { throw JSONRPCError.offline("Session shutdown was not confirmed") }
                    return .remoteDetached
                }
                guard let name = live.metadata["vmName"],
                      let pid = live.metadata["vmPID"].flatMap(pid_t.init) else {
                    throw JSONRPCError.offline("Missing Windows guest ownership information.")
                }
                let shared = registered.contains {
                    $0.sessionId != live.sessionId && $0.platform == platform &&
                        ($0.metadata["vmName"] == name || $0.host == live.host)
                }
                // Detaching a peer never needs permission to control the guest.
                let external = try !shared && externallyOwned(live, name: name)
                // The external launcher remains a peer even after the last console detaches.
                let plan = AdapterWorkflow.guestShutdown(remote: false, managed: true, shared: shared || external)
                guard plan == .stop || plan == .detach else { throw JSONRPCError.offline("Invalid Windows shutdown plan.") }
                if plan == .stop {
                    let owner = try windows.windowsGuest(forwardedHost: live.host)
                    guard owner.name == name, owner.pid == pid else {
                        throw JSONRPCError.offline("The Windows guest identity changed.")
                    }
                    let vm = try windows.stopWindowsQEMU(vmName: owner.name, expectedPID: owner.pid)
                    guard vm.ok, vm.state == "stopped" else { throw JSONRPCError.offline("Guest still running") }
                }
                try manager.forgetStoppedSession(platform: platform, sessionId: live.sessionId)
                if external { return .externalDetached }
                return plan == .detach ? .detached : .stopped
            }
        case .web:
            let closePool = webPool
            let sessionId = session.session
            if let live = manager.activeSession(for: .web, sessionId: sessionId),
               live.metadata["w3cSessionId"] != nil {
                try RuntimeSync.wait {
                    try await closePool.rehydrateW3CSessionIfNeeded(from: live)
                }
            }
            if closePool.isW3CSession(sessionId) {
                try RuntimeSync.wait {
                    guard try await closePool.closeW3CSession(daemonSessionId: sessionId) else {
                        throw JSONRPCError.offline("WebDriver session changed during shutdown. Refresh sessions before retrying.")
                    }
                }
                try manager.forgetStoppedSession(platform: .web, sessionId: sessionId)
                return .stopped
            }
            try RuntimeSync.wait { await closePool.close(session: sessionId) }
        }
        let receipt = try manager.stop(platform: platform, sessionId: session.session,
                                       adapterOwnsSession: platform == .web, source: "studio")
        guard receipt.ok else { throw JSONRPCError.offline("Session shutdown was not confirmed") }
        switch receipt.action {
        // An adapter acknowledgment confirms detachment, not process exit.
        case "stop", "detach": return .detached
        default: throw JSONRPCError.offline("Unexpected session shutdown response")
        }
    }

    /// Resolves `manifestPath` with fallback order:
    /// (a) explicit request `manifestPath`, (b) session `manifestPath`,
    /// (c) active workbench `manifestPath` from `<dataDir>/workbench-state.json`,
    /// (d) `faber.yaml` in the current working directory.
    /// Fallback entries (c)/(d) are only accepted when they declare `session.targetId`
    /// so an unrelated project never hijacks a standalone session.
    func resolvedManifestPath(explicit: String?, session: Session) -> String? {
        if let raw = explicit?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return URL(fileURLWithPath: raw).standardizedFileURL.path
        }
        if let bound = session.manifestPath?.trimmingCharacters(in: .whitespacesAndNewlines), !bound.isEmpty {
            return bound
        }
        func matchesTarget(_ path: String) -> Bool {
            guard FileManager.default.fileExists(atPath: path),
                  let manifest = try? FaberManifest.load(from: URL(fileURLWithPath: path)) else {
                return false
            }
            return manifest.targets[session.targetId] != nil
        }
        let workbenchURL = paths.rootURL.appendingPathComponent(WorkbenchStateStore.fileName, isDirectory: false)
        if let record = try? WorkbenchStateStore.readIfPresent(from: workbenchURL) {
            let candidate = record.manifestPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty, matchesTarget(candidate) {
                return candidate
            }
        }
        let cwdManifest = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(FaberManifest.defaultRelativePath)
        if matchesTarget(cwdManifest.path) {
            return cwdManifest.path
        }
        return nil
    }

    func prepareTarget(_ values: [String: JSONValue], session: Session) throws -> TargetUpdate {
        struct Change: Decodable {
            let routeId, fixture, contrast, locale, manifestPath: String?
            let textScale: Double?
            let theme: String?
            let viewport: [Int]?
            let posture: DevicePosture?
        }
        let change = try JSONValue.object(values).decode(Change.self)
        let effectiveManifestPath = resolvedManifestPath(explicit: change.manifestPath, session: session)
        // Workbench includes its baseline preferences on every route change.
        // Legacy adapters can preview this state but cannot certify those values.
        guard AdapterWorkflow.baseline(contrast: (change.contrast ?? "normal") == "normal",
            scale: (change.textScale ?? 1) == 1, locale: (change.locale ?? "en-US") == "en-US") else {
            throw JSONRPCError.offline("This adapter cannot confirm contrast, text scale or locale.")
        }
        let manager = manager(for: session)
        guard let platform = LivePlatform(rawValue: session.platform.rawValue),
              let live = manager.activeSession(for: platform, sessionId: session.session) else {
            throw JSONRPCError.offline("Missing live session")
        }
        // A fixture query parameter alone proves neither seeding nor readiness.
        var unverified = ["contrast", "textScale", "locale", "fixture"].filter { values[$0] != nil }

        let isRemoteLinux = platform == .linux && (LinuxLiveAdapter.isBareMetalSSH(metadata: live.metadata) || (live.host != "local" && isBareMetalSSHLinux()))
        let preview = (platform == .linux && !isRemoteLinux) ? try LinuxPreview(path: session.manifestPath,
            targetId: session.targetId, device: session.device) : nil
        let valid = preview != nil
            ? (change.posture == nil || change.posture == .desktop) && change.fixture == nil
                && ["system", "light", "dark"].contains(change.theme ?? "system")
            : (isRemoteLinux || change.viewport == nil) && values["_rebuildLinux"] == nil
                && (change.theme == nil || change.theme.flatMap(LiveTheme.init(rawValue:)) != nil)
        if isRemoteLinux && change.viewport != nil && !unverified.contains("viewport") {
            unverified.append("viewport")
        }
        let lane = AdapterWorkflow.targetLane(
            linux: preview != nil, web: platform == .web, valid: valid,
            route: change.routeId != nil || change.theme != nil || change.fixture != nil
        )
        switch lane {
        case .reject:
            throw JSONRPCError.invalid(preview == nil ? "Unsupported viewport or appearance for this target."
                : "Choose a Linux demo route, desktop posture and supported color scheme.")
        case .linux:
            guard let preview else { throw JSONRPCError.invalid() }
            return try preview.update(live: live, manager: manager, route: change.routeId, theme: change.theme,
                size: change.viewport, rebuild: values["_rebuildLinux"] == .bool(true), unverified: unverified)
        case .navigate, .resize: break
        case .web:
            let saved = webPool.savedState(for: session.session)
            var resolvedURL = saved?.url ?? live.metadata["currentURL"] ?? live.metadata["baseURL"] ?? "http://127.0.0.1:3000"
            let defaultDesktop = DevicePosture.desktop.defaultViewport
            var resolvedWidth = saved?.width ?? Int(live.metadata["viewportWidth"] ?? "") ?? (live.posture?.defaultViewport.width ?? defaultDesktop.width)
            var resolvedHeight = saved?.height ?? Int(live.metadata["viewportHeight"] ?? "") ?? (live.posture?.defaultViewport.height ?? defaultDesktop.height)
            if let posture = change.posture, posture != live.posture {
                resolvedWidth = posture.defaultViewport.width
                resolvedHeight = posture.defaultViewport.height
            }
            if let routeId = change.routeId ?? live.metadata["routeId"] {
                if let path = effectiveManifestPath {
                    let manifest = try FaberManifest.load(from: URL(fileURLWithPath: path))
                    guard let declared = manifest.routes[routeId], let binding = declared.targets[session.targetId] else {
                        throw JSONRPCError.invalid("The requested route is not declared for this target")
                    }
                    let base = manifest.targets[session.targetId]?.app ?? resolvedURL
                    resolvedURL = WebControlPlane.join(app: base, open: binding.open)
                    if let fixture = change.fixture,
                       let params = binding.fixtures?[fixture]?.queryParams,
                       !params.isEmpty,
                       var components = URLComponents(string: resolvedURL) {
                        var query = components.queryItems ?? []
                        for (k, v) in params.sorted(by: { $0.key < $1.key }) {
                            query.removeAll { $0.name.lowercased() == k.lowercased() && (k.lowercased() == "fixture" || k.lowercased() == "theme") || $0.name == k }
                            query.append(URLQueryItem(name: k, value: v))
                        }
                        components.queryItems = query
                        resolvedURL = components.string ?? resolvedURL
                    }
                } else if let base = live.metadata["baseURL"], let requested = change.routeId {
                    let normalized = (requested.hasPrefix("/") || requested.hasPrefix("http://") || requested.hasPrefix("https://"))
                        ? requested
                        : "/" + requested
                    resolvedURL = WebControlPlane.join(app: base, open: normalized)
                }
            }
            let targetURL = resolvedURL
            let targetWidth = resolvedWidth
            let targetHeight = resolvedHeight
            let targetTheme = change.theme ?? saved?.theme ?? live.metadata["theme"]
            guard let targetEpoch = BrowserRuntime.epoch(current: session.epoch, supplied: nil) else {
                throw JSONRPCError.invalid("Web session epoch exhausted.")
            }
            let unsupportedAppearance = live.metadata["w3cSessionId"] != nil && change.theme != nil
            let sessionId = session.session
            let pool = webPool
            let persistedLive = live
            return TargetUpdate(unverifiedSettings: unverified + (unsupportedAppearance ? ["theme"] : [])) {
                try RuntimeSync.wait {
                    if persistedLive.metadata["w3cSessionId"] != nil {
                        try await pool.rehydrateW3CSessionIfNeeded(from: persistedLive)
                    }
                    try await pool.navigate(
                        session: sessionId,
                        url: targetURL,
                        width: targetWidth,
                        height: targetHeight,
                        theme: targetTheme,
                        epoch: targetEpoch
                    )
                }
            }
        }

        func resize() throws {
            guard let posture = change.posture, posture != live.posture else { return }
            // The display may be physically replaced when a hinge closes.
            // Rebind the decoder, preserving this session's log cursor.
            if platform == .android { native.resetVideo(live) }
            let receipt = try manager.input(platform: platform, action: .posture(posture),
                                            sessionId: session.session, source: "studio")
            guard receipt.ok else { throw JSONRPCError.offline("Resize failed") }
        }
        if lane == .resize {
            return TargetUpdate(unverifiedSettings: unverified, perform: resize)
        }
        let routeId = change.routeId ?? live.metadata["routeId"] ?? "base"
        let route: RouteDefinition
        if let path = effectiveManifestPath {
            let manifest = try FaberManifest.load(from: URL(fileURLWithPath: path))
            guard let declared = manifest.routes[routeId], let binding = declared.targets[session.targetId] else {
                throw JSONRPCError.invalid("The requested route is not declared for this target")
            }
            let fixtures = (binding.fixtures ?? [:]).map { name, options in
                RouteFixture(name: name, description: options.description, queryParams: options.queryParams)
            }
            route = RouteDefinition(id: routeId, title: declared.title, group: "", deepLink: binding.open,
                                    fixtures: fixtures, platforms: [platform])
        } else {
            guard let base = live.metadata["baseURL"] else {
                throw JSONRPCError.invalid("A manifest is required to resolve routes")
            }
            let path = change.routeId ?? live.metadata["currentURL"] ?? base
            route = RouteDefinition(id: routeId, title: routeId, group: "", deepLink: path,
                                    webPath: path, fixtures: [], platforms: [.web])
        }
        let manifest = RouteManifest(app: session.targetId, deepLinkScheme: "faber",
                                     webBaseURL: live.metadata["baseURL"], routes: [route])
        return TargetUpdate(unverifiedSettings: unverified) {
            try resize()
            let result = try manager.navigate(manifest: manifest, routeId: routeId, platform: platform,
                                              theme: change.theme.flatMap(LiveTheme.init(rawValue:)), fixture: change.fixture, sessionId: session.session,
                                              source: "studio")
            guard result.ok else { throw JSONRPCError.offline("Navigation failed") }
        }
    }

    func inspectTreeOnly(_ request: InspectRequest, session: Session) throws -> TreeOnlySnapshot {
        guard let platform = LivePlatform(rawValue: session.platform.rawValue) else { throw JSONRPCError.invalid() }
        let manager = manager(for: session)
        if platform == .web {
            guard let live = manager.activeSession(for: .web, sessionId: session.session) else {
                throw JSONRPCError.offline("Missing live web session")
            }
            let pool = webPool
            return try RuntimeSync.wait {
                if live.metadata["w3cSessionId"] != nil {
                    try await pool.rehydrateW3CSessionIfNeeded(from: live)
                }
                let result = try await pool.inspectTreeOnly(request: request, fallbackURL: live.metadata["currentURL"] ?? live.metadata["baseURL"] ?? "http://127.0.0.1:3000", fallbackWidth: Int(live.metadata["viewportWidth"] ?? "") ?? 1440, fallbackHeight: Int(live.metadata["viewportHeight"] ?? "") ?? 900, fallbackTheme: live.metadata["theme"], sessionEpoch: session.epoch)
                return TreeOnlySnapshot(
                    session: request.session,
                    epoch: result.epoch,
                    snapshot: result.snapshot,
                    revision: result.revision,
                    platform: session.platform,
                    routeObserved: result.routeObserved,
                    settle: result.settle,
                    nodes: result.nodes,
                    logs: result.logs
                )
            }
        }
        let live = try nativeGuest(session)
        let result = try native.inspectTreeOnly(request, live: live)
        return TreeOnlySnapshot(
            session: request.session,
            epoch: result.epoch,
            snapshot: result.snapshot,
            revision: result.revision,
            platform: session.platform,
            routeObserved: result.routeObserved,
            settle: result.settle,
            nodes: result.nodes,
            logs: result.logs
        )
    }

    func takePersistBuffer(session: String, snapshot: String) -> PersistBuffer? {
        if let buf = native.takePersistBuffer(session: session, snapshot: snapshot) {
            return PersistBuffer(clean: buf.clean, cleanSHA256: buf.cleanSHA256, som: buf.som, somSHA256: buf.somSHA256, px: buf.px)
        }
        if let buf = webPool.takePersistBuffer(session: session, snapshot: snapshot) {
            return PersistBuffer(clean: buf.clean, cleanSHA256: buf.cleanSHA256, som: buf.som, somSHA256: buf.somSHA256, px: buf.px)
        }
        return nil
    }

    func inspect(_ request: InspectRequest, session: Session) throws -> InspectObservation {
        guard let platform = LivePlatform(rawValue: session.platform.rawValue) else { throw JSONRPCError.invalid() }
        let manager = manager(for: session)
        if platform == .web {
            guard let live = manager.activeSession(for: .web, sessionId: session.session) else {
                throw JSONRPCError.offline("Missing live web session")
            }
            let fallbackURL = live.metadata["currentURL"] ?? live.metadata["baseURL"] ?? "http://127.0.0.1:3000"
            let defaultDesktop = DevicePosture.desktop.defaultViewport
            let fallbackWidth = Int(live.metadata["viewportWidth"] ?? "") ?? (live.posture?.defaultViewport.width ?? defaultDesktop.width)
            let fallbackHeight = Int(live.metadata["viewportHeight"] ?? "") ?? (live.posture?.defaultViewport.height ?? defaultDesktop.height)
            let fallbackTheme = live.metadata["theme"]
            let pool = webPool
            let persistedLive = live
            return try RuntimeSync.wait {
                if persistedLive.metadata["w3cSessionId"] != nil {
                    try await pool.rehydrateW3CSessionIfNeeded(from: persistedLive)
                }
                return try await pool.inspect(
                    request: request,
                    fallbackURL: fallbackURL,
                    fallbackWidth: fallbackWidth,
                    fallbackHeight: fallbackHeight,
                    fallbackTheme: fallbackTheme,
                    sessionEpoch: session.epoch
                )
            }
        }
        let live = try nativeGuest(session)
        if DesktopObservationDriver.isSceneEvidenceEnforced(metadata: live.metadata) {
            return try native.inspectEnforcedScene(request, live: live).observation
        }
        return try native.inspect(request, live: live)
    }

    func nativeGuest(_ session: Session) throws -> LiveSession {
        guard session.platform != .web, let platform = LivePlatform(rawValue: session.platform.rawValue),
              let live = manager(for: session).activeSession(for: platform, sessionId: session.session),
              AdapterWorkflow.guestMatch(present: live.sessionId == session.session, matching: live.device == session.device,
                                         suspended: live.status == "suspended") else {
            throw JSONRPCError.offline("Missing or changed guest registration.")
        }
        return live
    }

    func webGuest(_ session: Session) -> LiveSession? {
        guard session.platform == .web,
              let live = manager(for: session).activeSession(for: .web, sessionId: session.session),
              live.sessionId == session.session,
              live.status != "suspended" else {
            return nil
        }
        return live
    }

    func consoleWebFrame(_ session: Session) throws -> NativeFrame {
        guard let live = manager(for: session).activeSession(for: .web, sessionId: session.session) else {
            throw JSONRPCError.offline("Missing live browser.")
        }
        let pool = webPool
        return try RuntimeSync.wait {
            if live.metadata["w3cSessionId"] != nil {
                try await pool.rehydrateW3CSessionIfNeeded(from: live)
            }
            return try await pool.consoleFrame(live, epoch: session.epoch)
        }
    }

    func sendPreviewInput(_ request: PreviewInputRequest, session: Session) throws -> (Data, CaptureKind) {
        if session.platform == .web {
            let pool = webPool
            return try RuntimeSync.wait { try await pool.previewInput(request) }
        }
        try sendNativeInput(request, session: session)
        let frame = try native.preview(nativeGuest(session))
        return (frame.png, frame.captureKind)
    }

    func act(_ request: ActRequest, session: Session, previous: InspectObservation) throws -> ActReceipt {
        if session.platform == .web {
            let pool = webPool
            let live = manager(for: session).activeSession(for: .web, sessionId: session.session)
            return try RuntimeSync.wait {
                if let live, live.metadata["w3cSessionId"] != nil {
                    try await pool.rehydrateW3CSessionIfNeeded(from: live)
                }
                return try await pool.act(request: request, previous: previous)
            }
        }
        guard let live = try? nativeGuest(session) else {
            throw AgentFailure(code: .staleRef, message: "Guest registration changed.", actionId: request.actionId)
        }
        return try native.act(request, previous: previous, live: live)
    }
    private static func formalWebProduct(targetId: String, device: String?) -> WebBrowserProduct? {
        if let device, let parsed = try? WebBrowserProduct.parse(device) {
            return parsed
        }
        return try? WebBrowserProduct.parse(targetId)
    }
}

struct WebObservedCapture: Sendable {
    let session: String
    let identity: WebProductIdentityProof
    let shot: W3CScreenshotCapture

    let epoch: UInt64
    let revision: UInt64
}

/// The browser pool issues this only after deleting the newly opened session.
struct VerifiedBrowserRollback: LocalizedError {
    let failure: any Error
    fileprivate init(failure: any Error) { self.failure = failure }
    var errorDescription: String? { failure.localizedDescription }
}

private final class WebDriverPool: @unchecked Sendable {
    struct ContextState: Sendable {
        var url: String
        var width: Int
        var height: Int
        var theme: String?
    }

    struct W3CSessionBinding: Sendable {
        let w3cSessionId: String
        let product: WebBrowserProduct
        let endpoint: URL
        let proof: WebProductIdentityProof
    }

    private let artifactsURL: URL
    private let factory: (@Sendable () throws -> any WebContextTransport)?
    let siteIdentity: String
    private let guestTransport: GuestWebDriverTransport?
    private let w3cClient: W3CWebDriverClient
    private let w3cEndpoints: [WebBrowserProduct: URL]
    private let w3cGuestBundles: [WebBrowserProduct: WebGuestBundleInfo]
    private let lock = NSLock()
    private var transportInstance: (any WebContextTransport)?
    private var driverInstance: WebDriver?
    private var contexts: [String: ContextState] = [:]
    private var w3cBindings: [String: W3CSessionBinding] = [:]
    private var lastCaptures: [String: WebObservedCapture] = [:]

    func capture(session: String) -> WebObservedCapture? {
        lock.withLock {
            guard let binding = w3cBindings[session], let capture = lastCaptures[session],
                  binding.w3cSessionId == capture.session, binding.proof == capture.identity else { return nil }
            return capture
        }
    }

    init(
        artifactsURL: URL,
        factory: (@Sendable () throws -> any WebContextTransport)? = nil,
        guestTransport: GuestWebDriverTransport,
        w3cClient: W3CWebDriverClient? = nil,
        w3cEndpoints: [WebBrowserProduct: URL]? = nil,
        w3cGuestBundles: [WebBrowserProduct: WebGuestBundleInfo]? = nil
    ) {
        self.artifactsURL = artifactsURL
        self.factory = factory
        self.siteIdentity = guestTransport.identity
        self.guestTransport = w3cClient == nil && w3cGuestBundles == nil ? guestTransport : nil
        self.w3cClient = w3cClient ?? W3CWebDriverClient(transport: guestTransport)
        self.w3cEndpoints = w3cEndpoints ?? Self.defaultW3CEndpoints()
        self.w3cGuestBundles = w3cGuestBundles ?? [:]
    }

    private static func defaultW3CEndpoints() -> [WebBrowserProduct: URL] {
        let env = ProcessInfo.processInfo.environment
        var endpoints: [WebBrowserProduct: URL] = [:]
        if let safariURL = env["FABER_W3C_SAFARI_URL"].flatMap(URL.init(string:)) {
            endpoints[.safari] = safariURL
        }
        if let chromeURL = env["FABER_W3C_CHROME_URL"].flatMap(URL.init(string:)) {
            endpoints[.chrome] = chromeURL
        }
        if let firefoxURL = env["FABER_W3C_FIREFOX_URL"].flatMap(URL.init(string:)) {
            endpoints[.firefox] = firefoxURL
        }
        return endpoints
    }

    func qualifiedBundle(_ product: WebBrowserProduct) throws -> WebGuestBundleInfo {
        guard let endpoint = w3cEndpoints[product] else {
            throw WebBrowserIdentityError.driverUnavailable(product: product, driver: product.driverName,
                remediation: "Configure FABER_W3C_\(product.rawValue.uppercased())_URL for the isolated macOS guest. \(product.remediationHint)")
        }
        try W3CWebDriverClient.validateLoopbackEndpoint(endpoint)
        if let bundle = w3cGuestBundles[product] { return bundle }
        if let bundle = try? guestTransport?.probe(product, endpoint: endpoint) { return bundle }
        throw WebBrowserIdentityError.driverUnavailable(product: product, driver: product.driverName,
            remediation: "Check Tart guest agent, installed bundle and WebDriver /status readiness. \(product.remediationHint)")
    }

    func isW3CSession(_ daemonSessionId: String) -> Bool {
        lock.withLock { w3cBindings[daemonSessionId] != nil }
    }

    /// Restores an in-memory W3C session binding and re-attaches it to `w3cClient` from persisted
    /// `LiveSessionManager` metadata (e.g., after a daemon restart).
    func rehydrateW3CSessionIfNeeded(from live: LiveSession) async throws {
        if lock.withLock({ w3cBindings[live.sessionId] != nil }) {
            return
        }
        guard let w3cSessionId = live.metadata["w3cSessionId"], !w3cSessionId.isEmpty,
              let endpointStr = live.metadata["w3cEndpoint"], let endpoint = URL(string: endpointStr),
              live.metadata["w3cGuest"] == siteIdentity
        else {
            throw JSONRPCError.offline("Cannot verify persisted WebDriver guest identity.")
        }
        let productRaw = live.metadata["browserProductKey"] ?? live.device ?? live.metadata["browserProduct"] ?? ""
        let product = try WebBrowserProduct.parse(productRaw)
        guard w3cEndpoints[product] == endpoint else {
            throw JSONRPCError.offline("Configured WebDriver endpoint changed. Start a new browser session.")
        }
        let browserVersion = live.metadata["browserVersion"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let driverVersion = live.metadata["driverVersion"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard AdapterWorkflow.restoreDriver(
            driver: live.metadata["driver"] == product.driverName,
            bundle: product.expectedBundleIdentifiers.contains(live.metadata["bundleIdentifier"] ?? ""),
            browser: !browserVersion.isEmpty && browserVersion.lowercased() != "unknown",
            revision: !driverVersion.isEmpty && driverVersion.lowercased() != "unknown"
        ) else {
            throw JSONRPCError.offline("Persisted WebDriver product proof is incomplete.")
        }
        let captureMode = live.metadata["captureMode"].flatMap(WebBrowserCaptureMode.init(rawValue:)) ?? .screenshotOnly
        let axSource = live.metadata["accessibilitySource"].flatMap(WebAccessibilitySource.init(rawValue:)) ?? .domInferred
        let proof = WebProductIdentityProof(
            targetId: product.targetId,
            product: product,
            driver: live.metadata["driver"] ?? product.driverName,
            browserVersion: browserVersion,
            driverVersion: driverVersion,
            bundleIdentifier: live.metadata["bundleIdentifier"] ?? "unknown",
            captureMode: captureMode,
            accessibilitySource: axSource,
            capabilities: WebProductCapabilities(
                canLaunch: true,
                canNavigate: false,
                canInput: false,
                canScreenshot: false,
                canMeasureDOM: false,
                hasSystemAX: false,
                hasAxe: false,
                hasContinuousVideo: false,
                captureMode: captureMode,
                accessibilitySource: axSource
            ),
            verified: true
        )
        let session = W3CWebDriverSession(sessionId: w3cSessionId, endpoint: endpoint, proof: proof)
        try await w3cClient.reattachPersistedSession(session)
        let binding = W3CSessionBinding(
            w3cSessionId: w3cSessionId,
            product: product,
            endpoint: endpoint,
            proof: proof
        )
        lock.withLock { w3cBindings[live.sessionId] = binding }
    }

    func openW3CSession(daemonSessionId: String, product: WebBrowserProduct) async throws -> W3CWebDriverSession {
        guard let endpoint = w3cEndpoints[product] else {
            throw WebBrowserIdentityError.driverUnavailable(
                product: product,
                driver: product.driverName,
                remediation: "No isolated guest WebDriver endpoint configured for \(product.displayName). \(product.remediationHint)"
            )
        }
        let bundle = try qualifiedBundle(product)
        let session = try await w3cClient.createSession(
            product: product,
            endpoint: endpoint,
            guestBundle: bundle, expectedBrowserVersion: bundle.bundleVersion
        )
        _ = try? await w3cClient.probeCapabilities(sessionId: session.sessionId)
        let latestProof = (try? await w3cClient.sessionProof(sessionId: session.sessionId)) ?? session.proof
        let binding = W3CSessionBinding(
            w3cSessionId: session.sessionId,
            product: product,
            endpoint: endpoint,
            proof: latestProof
        )
        lock.withLock { w3cBindings[daemonSessionId] = binding }
        return W3CWebDriverSession(sessionId: session.sessionId, endpoint: endpoint, proof: latestProof)
    }

    @discardableResult
    func closeW3CSession(daemonSessionId: String) async throws -> Bool {
        guard let binding = lock.withLock({ w3cBindings[daemonSessionId] }) else { return false }
        // Keep binding registered until W3C DELETE confirms exit.
        try await w3cClient.deleteOwnedSession(sessionId: binding.w3cSessionId)
        return lock.withLock {
            guard w3cBindings[daemonSessionId]?.w3cSessionId == binding.w3cSessionId else { return false }
            _ = w3cBindings.removeValue(forKey: daemonSessionId)
            lastCaptures[daemonSessionId] = nil
            _ = contexts.removeValue(forKey: daemonSessionId)
            return true
        }
    }

    func previewDriver(for session: String) -> WebDriver? {
        lock.withLock { w3cBindings[session] == nil ? driverInstance : nil }
    }

    func currentTransport() -> (any WebContextTransport)? {
        lock.withLock { transportInstance }
    }

    func savedState(for session: String) -> ContextState? {
        lock.withLock { contexts[session] }
    }

    private func ensureDriver() throws -> WebDriver {
        try lock.withLock {
            if let driverInstance { return driverInstance }
            let transport: any WebContextTransport
            if let factory {
                transport = try factory()
            } else {
                let mode = ProcessInfo.processInfo.environment["FABER_WEB_TRANSPORT"]?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased() ?? "playwright"
                if mode == "memory" {
                    transport = InMemoryWebTransport()
                } else {
                    transport = try PlaywrightBridge()
                }
            }
            let driver = WebDriver(transport: transport, artifacts: artifactsURL)
            self.transportInstance = transport
            self.driverInstance = driver
            return driver
        }
    }

    func navigate(
        session: String,
        url: String,
        width: Int,
        height: Int,
        theme: String?,
        epoch: UInt64
    ) async throws {
        if let binding = lock.withLock({ w3cBindings[session] }) {
            do {
                try await w3cClient.navigate(sessionId: binding.w3cSessionId, url: url)
                _ = try await w3cClient.calibrateViewport(
                    sessionId: binding.w3cSessionId,
                    targetCSSWidth: width,
                    targetCSSHeight: height
                )
                try lock.withLock {
                    guard w3cBindings[session]?.w3cSessionId == binding.w3cSessionId else {
                        throw JSONRPCError.offline("The browser changed during navigation.")
                    }
                    contexts[session] = ContextState(url: url, width: width, height: height, theme: theme)
                    lastCaptures[session] = nil
                }
            } catch {
                throw JSONRPCError.offline("W3C WebDriver navigation failed (\(binding.product.displayName)): \(error.localizedDescription)")
            }
            return
        }
        let driver = try ensureDriver()
        do {
            try await driver.navigate(session: session, url: url, width: width, height: height, theme: theme, epoch: epoch)
            lock.withLock {
                contexts[session] = ContextState(url: url, width: width, height: height, theme: theme)
            }
        } catch let failure as AgentFailure {
            throw failure
        } catch {
            throw JSONRPCError.offline("Web navigation failed: \(error.localizedDescription)")
        }
    }

    func takePersistBuffer(session: String, snapshot: String) -> (clean: Data, cleanSHA256: String, som: Data?, somSHA256: String?, px: [Int])? {
        guard let driver = lock.withLock({ driverInstance }) else { return nil }
        return try? RuntimeSync.wait {
            await driver.takePersistBuffer(session: session, snapshot: snapshot)
        }
    }

    func inspectTreeOnly(
        request: InspectRequest,
        fallbackURL: String,
        fallbackWidth: Int,
        fallbackHeight: Int,
        fallbackTheme: String?,
        sessionEpoch: UInt64
    ) async throws -> (snapshot: String, epoch: UInt64, revision: UInt64, routeObserved: String?, settle: ActReceipt.Settle, nodes: [InspectNode], logs: InspectLogs?) {
        let driver = try ensureDriver()
        if await driver.epoch(of: request.session) == nil {
            let saved = lock.withLock { contexts[request.session] }
            try await driver.navigate(
                session: request.session,
                url: saved?.url ?? fallbackURL,
                width: saved?.width ?? fallbackWidth,
                height: saved?.height ?? fallbackHeight,
                theme: saved?.theme ?? fallbackTheme,
                epoch: sessionEpoch
            )
        }
        return try await driver.inspectTreeOnly(request)
    }

    func inspect(
        request: InspectRequest,
        fallbackURL: String,
        fallbackWidth: Int,
        fallbackHeight: Int,
        fallbackTheme: String?,
        sessionEpoch: UInt64
    ) async throws -> InspectObservation {
        if let binding = lock.withLock({ w3cBindings[request.session] }) {
            do {
                let shot = try await w3cClient.screenshot(sessionId: binding.w3cSessionId, includeIdentifiedElements: true)
                guard AdapterWorkflow.driverContext(
                    known: lock.withLock { w3cBindings[request.session]?.w3cSessionId == binding.w3cSessionId },
                    matching: request.epoch == sessionEpoch, observed: shot.freshCapture, ready: binding.proof.verified
                ), let dom = shot.measurement,
                      let size = ReviewEvidenceAvailability.validateDecodablePNG(shot.pngData),
                      ReviewEvidenceAvailability.matchesViewport(width: size.width, height: size.height,
                          viewport: dom.viewport.cssViewport, dpr: dom.viewport.devicePixelRatio) else {
                    throw JSONRPCError.offline("WebDriver screenshot dimensions disagree with viewport and DPR.")
                }
                try FileManager.default.createDirectory(at: artifactsURL, withIntermediateDirectories: true)
                let imgURL = artifactsURL.appendingPathComponent("\(shot.captureId).png")
                try shot.pngData.write(to: imgURL, options: .atomic)
                let w = dom.viewport.innerWidth, h = dom.viewport.innerHeight
                let dpr = dom.viewport.devicePixelRatio
                let frame = try InspectFrame(
                    clean: .init(image: imgURL.path, px: [size.width, size.height]),
                    unit: .csspx,
                    toPx: [dpr, 0, 0, dpr, 0, 0],
                    captureKind: binding.proof.captureMode.protocolCaptureKind
                )
                let viewport = try AgentRect(x: 0, y: 0, width: Double(w), height: Double(h))
                let observation = try InspectObservation(
                    session: request.session,
                    epoch: sessionEpoch,
                    snapshot: shot.captureId,
                    revision: sessionEpoch,
                    platform: .web,
                    routeObserved: dom.url,
                    frame: frame,
                    nodes: try Self.inspectNodes(dom),
                    consistency: .instrumented,
                    settle: (dom.stableAcrossTwoFrames && shot.stableBeforeAndAfter) ? .stable : .timeout,
                    viewport: viewport
                )
                try lock.withLock {
                    guard w3cBindings[request.session]?.w3cSessionId == binding.w3cSessionId,
                          w3cBindings[request.session]?.proof == binding.proof else {
                        throw JSONRPCError.invalid("Browser identity changed during inspection.")
                    }
                    lastCaptures[request.session] = WebObservedCapture(session: binding.w3cSessionId,
                        identity: binding.proof, shot: shot, epoch: observation.epoch, revision: observation.revision)
                }
                return observation
            } catch {
                throw JSONRPCError.offline("W3C WebDriver inspection failed (\(binding.product.displayName)): \(error.localizedDescription)")
            }
        }
        let driver = try ensureDriver()
        let activeEpoch = await driver.epoch(of: request.session)
        if activeEpoch == nil {
            let saved = lock.withLock { contexts[request.session] }
            let url = saved?.url ?? fallbackURL
            let width = saved?.width ?? fallbackWidth
            let height = saved?.height ?? fallbackHeight
            let theme = saved?.theme ?? fallbackTheme
            do {
                try await driver.navigate(session: request.session, url: url, width: width, height: height, theme: theme, epoch: sessionEpoch)
            } catch let failure as AgentFailure {
                throw failure
            } catch {
                throw JSONRPCError.offline("Web session open failed: \(error.localizedDescription)")
            }
        }
        do {
            return try await driver.inspect(request)
        } catch let failure as AgentFailure {
            throw failure
        } catch {
            throw JSONRPCError.offline("Web inspection failed: \(error.localizedDescription)")
        }
    }

    private static func inspectNodes(_ dom: W3CDOMMeasurement) throws -> [InspectNode] {
        try dom.elements.enumerated().compactMap { index, element in
            guard element.found, let id = element.elementID, !id.isEmpty else { return nil }
            let rect = try AgentRect(x: element.x, y: element.y, width: element.width, height: element.height)
            var node = InspectNode(ref: "@e\(index + 1)", role: element.role ?? "generic", name: id,
                nativeId: id, bounds: rect, interactive: element.interactive == true, enabled: element.enabled == true)
            node.visible = element.visible
            return node
        }
    }

    func consoleFrame(_ live: LiveSession, epoch: UInt64) async throws -> NativeFrame {
        let id = live.sessionId
        if let binding = lock.withLock({ w3cBindings[id] }) {
            guard binding.proof.verified, binding.w3cSessionId == live.metadata["w3cSessionId"] else {
                throw JSONRPCError.invalid("Browser identity changed.")
            }
            let frame = try await w3cClient.measuredConsoleFrame(sessionId: binding.w3cSessionId)
            guard lock.withLock({ w3cBindings[id]?.w3cSessionId == binding.w3cSessionId &&
                w3cBindings[id]?.proof == binding.proof }) else {
                throw JSONRPCError.invalid("Browser identity changed during capture.")
            }
            return frame
        }
        let driver = try ensureDriver()
        if await driver.epoch(of: id) == nil {
            let state = savedState(for: id)
            guard let url = state?.url ?? live.metadata["currentURL"] ?? live.metadata["baseURL"] else {
                throw JSONRPCError.offline("Browser session has no URL.")
            }
            try await navigate(session: id, url: url,
                width: state?.width ?? Int(live.metadata["viewportWidth"] ?? "") ?? DevicePosture.desktop.defaultViewport.width,
                height: state?.height ?? Int(live.metadata["viewportHeight"] ?? "") ?? DevicePosture.desktop.defaultViewport.height,
                theme: state?.theme ?? live.metadata["theme"], epoch: epoch)
        }
        let bytes = try await driver.consoleFrame(session: id, epoch: epoch)
        return NativeFrame(png: bytes, scale: 1, captureKind: .sampledPreview)
    }

    func previewInput(_ request: PreviewInputRequest) async throws -> (Data, CaptureKind) {
        if let binding = lock.withLock({ w3cBindings[request.session] }) {
            guard binding.proof.verified else { throw JSONRPCError.invalid("Browser identity is unverified.") }
            // Input invalidates the previous measurement even if its reply is lost.
            lock.withLock { lastCaptures[request.session] = nil }
            let png = try await w3cClient.consoleInput(sessionId: binding.w3cSessionId, request: request)
            return (png, .sampledPreview)
        }
        guard let driver = lock.withLock({ w3cBindings[request.session] == nil ? driverInstance : nil }) else {
            throw JSONRPCError.invalid("Direct control requires an active isolated browser context")
        }
        return (try await driver.previewInput(request), .settledStill)
    }

    func act(request: ActRequest, previous: InspectObservation) async throws -> ActReceipt {
        if let binding = lock.withLock({ w3cBindings[request.session] }) {
            let id = binding.w3cSessionId
            let stale = AgentFailure(code: .staleRef, message: "Web target changed or is unavailable. Inspect again.",
                                     actionId: request.actionId)
            var dispatched = false
            do {
                guard previous.session == request.session, previous.epoch == request.epoch,
                      previous.snapshot == request.snapshot, previous.isGradable,
                      let viewport = previous.viewport else { throw stale }
                let dom = try await w3cClient.measureDOM(sessionId: id, selectors: [], includeIdentifiedElements: true)
                guard dom.url == previous.routeObserved, dom.stableAcrossTwoFrames,
                      Double(dom.viewport.innerWidth) == viewport.width, Double(dom.viewport.innerHeight) == viewport.height,
                      dom.viewport.devicePixelRatio == previous.frame.toPx.first else { throw stale }
                let before = try await w3cClient.probeInteractionState(sessionId: id)
                var effectBaseline = before
                var baselineNodes = previous.nodes
                let action = request.action
                func resolveTarget(from action: ActRequest.Action) throws -> (point: (Double, Double), node: InspectNode?) {
                    let x: Double, y: Double
                    var matchedNode: InspectNode?
                    if let coordinates = action.xy {
                        x = coordinates[0]
                        y = coordinates[1]
                    } else if let norm = action.norm {
                        x = min(norm[0] * viewport.width, viewport.width - 1)
                        y = min(norm[1] * viewport.height, viewport.height - 1)
                    } else {
                        let matches = previous.nodes.filter { node in
                            if let ref = action.ref { return node.ref == ref }
                            return action.target == node.nativeId || action.target == node.name
                        }
                        guard matches.count == 1, let node = matches.first, node.visible == true, node.enabled,
                              node.interactive, try Self.inspectNodes(dom).contains(node) else { throw stale }
                        matchedNode = node
                        x = node.bounds.x + node.bounds.width / 2
                        y = node.bounds.y + node.bounds.height / 2
                    }
                    guard x >= 0, x < viewport.width, y >= 0, y < viewport.height else { throw stale }
                    return ((x, y), matchedNode)
                }
                func rejectedReceipt() throws -> ActReceipt {
                    try ActReceipt(session: request.session, epoch: request.epoch, snapshot: request.snapshot,
                        actionId: request.actionId, dispatch: .rejected, effect: .unverified, settle: .timeout)
                }
                switch action.op {
                case .tap:
                    let (x, y) = try resolveTarget(from: action).point
                    dispatched = true
                    try await w3cClient.performPointerClick(sessionId: id, x: Int(x), y: Int(y))
                case .type, .key:
                    guard let value = action.text ?? action.key, !value.isEmpty else { throw stale }
                    let hasTarget = action.ref != nil || action.target != nil || action.norm != nil || action.xy != nil
                    let focusTarget = hasTarget ? try resolveTarget(from: action) : nil
                    dispatched = true
                    if let focusTarget {
                        try await w3cClient.performPointerClick(
                            sessionId: id,
                            x: Int(focusTarget.point.0),
                            y: Int(focusTarget.point.1)
                        )
                        let focused = try await w3cClient.probeInteractionState(sessionId: id)
                        let descriptor = focused.activeElementDescriptor.trimmingCharacters(in: .whitespacesAndNewlines)
                        let expectedNativeId = focusTarget.node?.nativeId?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let focusMatched: Bool
                        if let expectedNativeId, !expectedNativeId.isEmpty {
                            let activeId = descriptor.firstIndex(of: "#").map {
                                String(descriptor[descriptor.index(after: $0)...])
                            }
                            focusMatched = activeId == expectedNativeId
                        } else {
                            let clicked = focused.lastClickedDescriptor.trimmingCharacters(in: .whitespacesAndNewlines)
                            focusMatched = !descriptor.isEmpty
                                && !["body", "html"].contains(descriptor.lowercased())
                                && focused.clickCount > before.clickCount
                                && descriptor == clicked
                        }
                        guard focusMatched else {
                            throw AgentFailure(
                                code: .outcomeUnknown,
                                message: "Focus did not land on the requested target element before keyboard input.",
                                actionId: request.actionId
                            )
                        }
                        // Refresh both interaction and node baselines after focusing so focus-only
                        // DOM changes (e.g., dropdowns/geometry) cannot falsely verify typing.
                        effectBaseline = focused
                        let focusedSample = try await inspect(
                            request: InspectRequest(session: request.session, epoch: request.epoch, timeoutMs: request.timeoutMs),
                            fallbackURL: dom.url, fallbackWidth: dom.viewport.innerWidth, fallbackHeight: dom.viewport.innerHeight,
                            fallbackTheme: nil, sessionEpoch: request.epoch
                        )
                        baselineNodes = focusedSample.nodes
                    }
                    try await w3cClient.performKeyboardActions(sessionId: id,
                        keys: action.op == .key ? [value] : value.unicodeScalars.map(String.init))
                case .swipe:
                    guard let start = action.xy, start.count == 2, let end = action.endXY, end.count == 2 else {
                        return try rejectedReceipt()
                    }
                    let duration = action.durationMs ?? 200
                    let inBounds = start[0] >= 0 && start[0] < viewport.width && start[1] >= 0 && start[1] < viewport.height
                        && end[0] >= 0 && end[0] < viewport.width && end[1] >= 0 && end[1] < viewport.height
                    guard inBounds, duration <= min(request.timeoutMs, 30_000) else {
                        return try rejectedReceipt()
                    }
                    dispatched = true
                    try await w3cClient.performPointerSwipe(
                        sessionId: id,
                        fromX: Int(start[0]), fromY: Int(start[1]),
                        toX: Int(end[0]), toY: Int(end[1]),
                        durationMs: duration
                    )
                case .wait:
                    let duration = action.durationMs ?? 0
                    guard duration <= min(request.timeoutMs, 30_000) else {
                        return try rejectedReceipt()
                    }
                    dispatched = true
                    if duration > 0 {
                        try await Task.sleep(for: .milliseconds(Int(clamping: duration)))
                    }
                default:
                    throw JSONRPCError.invalid("Unsupported WebDriver action.")
                }
                let sample = try await inspect(
                    request: InspectRequest(session: request.session, epoch: request.epoch, timeoutMs: request.timeoutMs),
                    fallbackURL: dom.url, fallbackWidth: dom.viewport.innerWidth, fallbackHeight: dom.viewport.innerHeight,
                    fallbackTheme: nil, sessionEpoch: request.epoch)
                let after = try await w3cClient.probeInteractionState(sessionId: id)
                // Keydown and click counters alone prove dispatch, not an effect.
                let changed = AdapterWorkflow.effectChange(
                    route: after.url != effectBaseline.url, focus: after.activeElementDescriptor != effectBaseline.activeElementDescriptor,
                    inputs: after.inputCount > effectBaseline.inputCount, nodes: sample.nodes != baselineNodes
                )
                let matched = request.expect.map {
                    $0.route == sample.routeObserved || ($0.route.hasPrefix("/") &&
                        WebControlPlane.join(app: dom.url, open: $0.route) == sample.routeObserved)
                } ?? true
                let verified = AdapterWorkflow.effectProof(changed: changed, matched: matched,
                    gradable: sample.isGradable, consistent: after.url == sample.routeObserved)
                return try ActReceipt(session: request.session, epoch: request.epoch, snapshot: request.snapshot,
                    actionId: request.actionId, dispatch: .sent, effect: verified ? .verified : .unverified,
                    settle: sample.settle, routeObserved: sample.routeObserved,
                    observation: request.thenInspect == true ? sample : nil)
            } catch {
                if !dispatched { throw error }
                throw AgentFailure(code: .outcomeUnknown, message: "WebDriver post-action observation failed.",
                                   actionId: request.actionId)
            }
        }
        let driver = try ensureDriver()
        return try await driver.act(request)
    }

    func close(session: String) async {
        let driver = lock.withLock {
            _ = contexts.removeValue(forKey: session)
            return driverInstance
        }
        await driver?.close(session: session)
    }
}

enum RuntimeSync {
    private final class Box<T>: @unchecked Sendable {
        var result: Result<T, Error>?
    }

    static func wait<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) throws -> T {
        let sem = DispatchSemaphore(value: 0)
        let box = Box<T>()
        Task.detached {
            do {
                box.result = .success(try await operation())
            } catch {
                box.result = .failure(error)
            }
            sem.signal()
        }
        sem.wait()
        guard let result = box.result else {
            throw JSONRPCError.offline("Runtime execution produced no result")
        }
        return try result.get()
    }
}

/// Persists a formally verified W3C WebDriver session into `LiveSessionManager`'s
/// `live-sessions.json` store so `apply`, `inspect`, `act`, `stop`, and post-restart
/// recovery all share the same durable session identity.
private struct W3CSessionRegistrationAdapter: LiveSurfaceAdapter {
    let session: LiveSession
    var platform: LivePlatform { .web }
    var isImplemented: Bool { true }

    func probe(host: String?) -> LiveCapabilityStatus {
        LiveCapabilityStatus(
            platform: .web,
            tier: 1,
            available: true,
            implemented: true,
            host: host ?? "local",
            tools: [],
            notes: "Formal W3C WebDriver session"
        )
    }

    func start(options: LiveStartOptions) throws -> LiveSession {
        session
    }

    func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
        LiveActionReceipt(
            ok: true,
            platform: .web,
            sessionId: sessionId,
            action: "stop",
            detail: "Stopped formal W3C WebDriver session '\(sessionId)'.",
            commands: []
        )
    }

    func navigate(
        route: RouteDefinition,
        deepLink: String,
        fixture: String?,
        theme: LiveTheme?,
        session: LiveSession?
    ) throws -> LiveActionReceipt {
        throw LiveRuntimeError.invalidInput("Formal W3C WebDriver sessions navigate through WebDriverPool.")
    }

    func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
        throw LiveRuntimeError.invalidInput("Formal W3C WebDriver sessions dispatch input through WebDriverPool.")
    }

    func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
        throw LiveRuntimeError.invalidInput("Formal W3C WebDriver sessions capture through WebDriverPool.")
    }
}

private struct ExternalRFBSessionRegistrationAdapter: LiveSurfaceAdapter {
    let session: LiveSession
    var platform: LivePlatform { session.platform }
    let isImplemented: Bool = true

    func probe(host: String?) -> LiveCapabilityStatus {
        LiveCapabilityStatus(
            platform: session.platform,
            tier: session.platform.tier,
            available: true,
            implemented: true,
            host: host ?? session.host,
            tools: [],
            notes: "External real-machine RFB session"
        )
    }

    func start(options: LiveStartOptions) throws -> LiveSession {
        session
    }

    func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
        LiveActionReceipt(
            ok: true,
            platform: session.platform,
            sessionId: sessionId,
            action: "stop",
            detail: "Detached external real-machine RFB session '\(sessionId)'.",
            commands: []
        )
    }

    func navigate(
        route: RouteDefinition,
        deepLink: String,
        fixture: String?,
        theme: LiveTheme?,
        session: LiveSession?
    ) throws -> LiveActionReceipt {
        throw LiveRuntimeError.invalidInput("External real-machine RFB sessions do not support route navigation.")
    }

    func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
        throw LiveRuntimeError.invalidInput("External real-machine RFB sessions dispatch input through RealMachineRFBClient.")
    }

    func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
        throw LiveRuntimeError.invalidInput("External real-machine RFB sessions capture through RealMachineRFBClient.")
    }
}
