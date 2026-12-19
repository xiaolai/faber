import FaberProtocol
import Darwin
import Foundation
import Synchronization

// MARK: - LocalVMManager

/// Orchestrates local-first isolated VMs on the current Mac across `macos` (`tart` / VZ),
/// `linux` (`limactl` / VZ), and `windows` (QEMU+HVF / UTM) per Decision #254.
public struct LocalVMManager: Sendable {
    public static let supportedPlatforms: [LivePlatform] = PlatformCapabilityMetadata.localVMPlatforms
    package static var checkpointableLinuxName: String {
        "\(FaberRuntimeProfile.current.vmNamePrefix)faber-linux-qemu"
    }
    public static let defaultMacOSImage = "ghcr.io/cirruslabs/macos-sequoia-base:latest"
    public static let defaultMacOSDisplay = "1920x1080"

    public let executor: any RuntimeCommandExecutor
    public let vmRootDirectory: URL
    public let windowsISOResolver: WindowsISOResolver
    var qemu: any QEMUProcessControl
    private let governor: ResourceGovernor
    private let reservationCoordinator: (any VMReservationCoordinator)?

    public typealias DefaultCoordinatorFactory = @Sendable (URL, ResourceGovernor) -> (any VMReservationCoordinator)?
    private static let defaultCoordinatorFactoryStorage = Mutex<DefaultCoordinatorFactory?>(nil)

    public static func registerDefaultReservationCoordinatorFactory(_ factory: DefaultCoordinatorFactory?) {
        defaultCoordinatorFactoryStorage.withLock { $0 = factory }
    }

    /// Canonical guest key shared across `LocalVMManager`, `DaemonRouter`, `VMCommands`, and `LiveCommands`.
    public static func canonicalGuestKey(platform: FaberPlatform, vmName: String) -> String {
        "vm:\(platform.rawValue):\(vmName)"
    }

    public static var defaultVMRootDirectory: URL {
        FaberPaths.vmRootDirectory
    }

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        vmRootDirectory: URL? = nil,
        windowsISOResolver: WindowsISOResolver = WindowsISOResolver(),
        governor: ResourceGovernor? = nil,
        reservationCoordinator: (any VMReservationCoordinator)? = nil
    ) {
        let resolvedRoot = (vmRootDirectory ?? Self.defaultVMRootDirectory).standardizedFileURL
        let resolvedGovernor = governor ?? vmRootDirectory.map { ResourceGovernor(volume: $0) } ?? .shared
        self.governor = resolvedGovernor
        self.reservationCoordinator = reservationCoordinator
            ?? Self.defaultCoordinatorFactoryStorage.withLock { $0?(resolvedRoot, resolvedGovernor) }
        self.executor = executor
        self.vmRootDirectory = resolvedRoot
        self.windowsISOResolver = windowsISOResolver
        self.qemu = LocalQEMUProcessControl(executor: executor)
    }

    private var tartBackend: TartBackend {
        TartBackend(executor: executor, vmRootDirectory: vmRootDirectory)
    }

    private var limaBackend: LimaBackend {
        LimaBackend(executor: executor, vmRootDirectory: vmRootDirectory)
    }

    private var qemuBackend: QEMUBackend {
        QEMUBackend(
            executor: executor,
            vmRootDirectory: vmRootDirectory,
            windowsISOResolver: windowsISOResolver,
            qemu: qemu
        )
    }

    public static func defaultVMName(for platform: LivePlatform) -> String {
        "\(FaberRuntimeProfile.current.vmNamePrefix)\(PlatformCapabilityMetadata.descriptor(for: platform).defaultVMName)"
    }

    public static func validateVMPlatform(_ platform: LivePlatform) throws -> LivePlatform {
        guard PlatformCapabilityMetadata.descriptor(for: platform).supportsLocalVM else {
            throw LiveRuntimeError.invalidInput(
                "VM lifecycle currently targets desktop platforms: macos, linux, windows (got '\(platform.rawValue)')."
            )
        }
        return platform
    }

    // MARK: - Status & Inventory

    public func status() -> LocalVMStatusReport {
        let prober = ToolProber(executor: executor)
        let vz = prober.probeVirtualizationFramework(host: nil)
        let vms = [
            probeMacOSDefaultVM(vzAvailable: vz.available),
            probeLinuxDefaultVM(),
            probeWindowsDefaultVM(hvAvailable: vz.available),
        ]
        #if arch(arm64)
        let hostArch = "arm64"
        #else
        let hostArch = "x86_64"
        #endif
        return LocalVMStatusReport(
            ok: true,
            hostArch: hostArch,
            hypervisorAvailable: vz.available,
            vmRootPath: vmRootDirectory.path,
            vms: vms
        )
    }

    public func list() -> LocalVMListReport {
        let prober = ToolProber(executor: executor)
        let vz = prober.probeVirtualizationFramework(host: nil)
        var discovered: [LocalVMInfo] = []

        let macDiscovered = tartBackend.discoverAll()
        discovered.append(contentsOf: macDiscovered.isEmpty ? [probeMacOSDefaultVM(vzAvailable: vz.available)] : macDiscovered)

        let linuxDiscovered = limaBackend.discoverAll()
        discovered.append(contentsOf: linuxDiscovered.isEmpty ? [probeLinuxDefaultVM()] : linuxDiscovered)

        let winDiscovered = qemuBackend.discoverAll(hvAvailable: vz.available)
        discovered.append(contentsOf: winDiscovered.isEmpty ? [probeWindowsDefaultVM(hvAvailable: vz.available)] : winDiscovered)

        return LocalVMListReport(ok: true, vmRootPath: vmRootDirectory.path, vms: discovered)
    }

    // MARK: - Setup / Start / Stop

    package static func isManagedLinuxDesktop(_ platform: LivePlatform, name: String?) -> Bool {
        platform == .linux && name.flatMap(LinuxDesktopTemplate.profile) != nil
    }

    private static func resolvedName(_ name: String?, for platform: LivePlatform) throws -> String? {
        if platform == .linux { return try name.map(LinuxDesktopTemplate.validatedName) }
        return try name.map(RuntimeInputSanitizer.validateDeviceIdentifier)
    }

    public func setup(
        platform rawPlatform: LivePlatform,
        name: String? = nil,
        image: String? = nil,
        cpus: Int = 4,
        memoryGiB: Int? = nil,
        diskGiB: Int = 64,
        resolveOnly: Bool = false,
        fetchISO: Bool = false,
        checkpointable: Bool = false
    ) throws -> LocalVMSetupReceipt {
        let platform = try Self.validateVMPlatform(rawPlatform)
        let meta = PlatformCapabilityMetadata.descriptor(for: platform)
        guard !checkpointable || meta.supportsCheckpointableLinux else {
            throw LiveRuntimeError.invalidInput("Checkpointable setup requires Linux.")
        }
        let vmName = try Self.resolvedName(name, for: platform)
            ?? (checkpointable ? Self.checkpointableLinuxName : meta.defaultVMName)
        if checkpointable {
            guard try RuntimeInputSanitizer.validateBundleIdentifier(vmName) == vmName,
                  !vmName.lowercased().hasSuffix(".yaml"), !vmName.lowercased().hasSuffix(".yml") else {
                throw LiveRuntimeError.invalidInput("Use a local instance name for checkpointable setup.")
            }
        }
        let cleanCPUs = max(1, min(16, cpus))
        let managed = Self.isManagedLinuxDesktop(platform, name: vmName)
        let defaultRAM = managed ? LinuxDesktopTemplate.memoryGiB(ceilingBytes: governor.ceilingBytes) : 8
        let cleanMemGiB = max(managed ? 1 : 2, min(64, memoryGiB ?? defaultRAM))
        let cleanDiskGiB = max(16, min(512, diskGiB))

        if resolveOnly && meta.vmBackend == .qemuHVF && !fetchISO {
            return try qemuBackend.setup(
                vmName: vmName, isoPath: image, cpus: cleanCPUs, memoryGiB: cleanMemGiB,
                diskGiB: cleanDiskGiB, resolveOnly: true, fetchISO: false
            )
        }
        let target = meta.faberPlatform
        let growth = ResourceGovernor.Reservation(platform: target).growthBytes
        try governor.checkDiskHeadroom(at: vmRootDirectory, additionalGrowth: growth)
        let existing = try inventoryGuest(platform, vmName, requireBackend: checkpointable)
        var memory = UInt64(cleanMemGiB) * ResourceGovernor.gib
        if let existing {
            if checkpointable && existing.vmType != "qemu" {
                throw LiveRuntimeError.ioFailed("This Lima guest is not verified as QEMU. Use --checkpointable with a new --name.")
            }
            guard let effective = try existing.memoryBytes ?? storedRAM(platform: platform, name: vmName) else {
                throw LiveRuntimeError.ioFailed("Cannot verify memory for the existing guest '\(vmName)'.")
            }
            memory = effective
            guard existing.state != "paused" else {
                throw LiveRuntimeError.ioFailed("Resume or stop the paused guest before setup.")
            }
        }
        func provision() throws -> LocalVMSetupReceipt {
            switch meta.vmBackend {
            case .tart:
                return try tartBackend.setup(
                    vmName: vmName, image: image, cpus: cleanCPUs, memoryGiB: cleanMemGiB,
                    existing: existing, reservedRAM: memory, writeMetadata: writeMetadata
                )
            case .lima:
                return try limaBackend.setup(
                    vmName: vmName, image: image, cpus: cleanCPUs, memoryGiB: cleanMemGiB,
                    diskGiB: cleanDiskGiB, checkpointable: checkpointable, existing: existing,
                    reservedRAM: memory, writeMetadata: writeMetadata
                )
            case .qemuHVF:
                return try qemuBackend.setup(
                    vmName: vmName, isoPath: image, cpus: cleanCPUs, memoryGiB: cleanMemGiB,
                    diskGiB: cleanDiskGiB, resolveOnly: resolveOnly, fetchISO: fetchISO
                )
            case nil:
                throw LiveRuntimeError.invalidInput("Unsupported VM platform '\(platform.rawValue)'.")
            }
        }
        if existing?.state == "running" {
            governor.recoverHostGuest(
                reservationID(platform.rawValue, vmName),
                reservation: .init(platform: target, guestRAMBytes: memory),
                state: .running
            )
            return try provision()
        }
        if meta.vmBackend == .lima {
            return try admittingVM(target, name: vmName, ram: memory, provision)
        }
        return try admittingVM(target, name: vmName, ram: memory, temporary: true, provision)
    }

    public func start(platform rawPlatform: LivePlatform, name: String? = nil) throws -> LocalVMActionReceipt {
        let platform = try Self.validateVMPlatform(rawPlatform)
        let meta = PlatformCapabilityMetadata.descriptor(for: platform)
        let vmName = try Self.resolvedName(name, for: platform) ?? meta.defaultVMName
        let target = meta.faberPlatform

        try governor.checkDiskHeadroom(at: vmRootDirectory,
                                       additionalGrowth: ResourceGovernor.Reservation(platform: target).growthBytes)
        let ram = try configuredRAM(platform: platform, name: vmName)
        return try admittingVM(target, name: vmName, ram: ram) {
            switch meta.vmBackend {
            case .tart: return try tartBackend.start(vmName: vmName)
            case .lima: return try limaBackend.start(vmName: vmName)
            case .qemuHVF: return try qemuBackend.start(vmName: vmName)
            case nil: throw LiveRuntimeError.invalidInput("Unsupported VM platform '\(platform.rawValue)'.")
            }
        }
    }

    public func stop(platform rawPlatform: LivePlatform, name: String? = nil) throws -> LocalVMActionReceipt {
        let platform = try Self.validateVMPlatform(rawPlatform)
        let meta = PlatformCapabilityMetadata.descriptor(for: platform)
        let vmName = try Self.resolvedName(name, for: platform) ?? meta.defaultVMName

        let result: LocalVMActionReceipt
        switch meta.vmBackend {
        case .tart: result = try tartBackend.stop(vmName: vmName)
        case .lima: result = try limaBackend.stop(vmName: vmName)
        case .qemuHVF: result = try qemuBackend.stop(vmName: vmName)
        case nil: throw LiveRuntimeError.invalidInput("Unsupported VM platform '\(platform.rawValue)'.")
        }
        if result.ok, result.state == "stopped" {
            let id = reservationID(platform.rawValue, vmName)
            let guestKey = Self.canonicalGuestKey(platform: meta.faberPlatform, vmName: vmName)
            try? reservationCoordinator?.confirmVMStopped(platform: meta.faberPlatform, guestId: guestKey, verified: true)
            governor.releaseWorkload(id, on: id, releaseHostIfIdle: true)
            governor.release(id)
        }
        return result
    }

    // MARK: - Package / Delegate Helpers

    package func accountForRunningGuests(excluding platform: LivePlatform, name: String?) throws {
        let targetName = try Self.resolvedName(name, for: platform) ?? Self.defaultVMName(for: platform)
        for vm in list().vms where ["running", "paused"].contains(vm.state) {
            if vm.platform == platform && vm.vmName == targetName { continue }
            let target = PlatformCapabilityMetadata.descriptor(for: vm.platform).faberPlatform
            guard vm.vmName == Self.defaultVMName(for: vm.platform) ||
                    FileManager.default.fileExists(atPath: reservationID(vm.platform.rawValue, vm.vmName) + ".json")
            else { continue }
            let ram = try configuredRAM(platform: vm.platform, name: vm.vmName)
            governor.recover(.init(platform: target, guestRAMBytes: ram),
                             id: reservationID(target.rawValue, vm.vmName), state: vm.state == "paused" ? .paused : .running)
        }
    }

    package func configuredRAM(platform: LivePlatform, name: String?) throws -> UInt64? {
        let vm = try name.map(RuntimeInputSanitizer.validateDeviceIdentifier) ?? Self.defaultVMName(for: platform)
        let guest = try inventoryGuest(platform, vm)
        let ram = try guest?.memoryBytes ?? storedRAM(platform: platform, name: vm)
        if guest != nil, ram == nil {
            throw LiveRuntimeError.ioFailed("Cannot determine RAM for existing guest '\(vm)'.")
        }
        return ram
    }

    package func resumeWindowsQEMU(vmName: String, tag: String) throws {
        _ = try qemuBackend.start(vmName: RuntimeInputSanitizer.validateDeviceIdentifier(vmName), checkpoint: tag)
    }

    package func qmpSocket(for pidFile: URL) throws -> URL {
        try qemuBackend.qmpSocket(for: pidFile)
    }

    package func windowsGuest(forwardedHost: String) throws -> (name: String, pid: pid_t) {
        try qemuBackend.windowsGuest(forwardedHost: forwardedHost)
    }

    package func stopWindowsQEMU(vmName: String, expectedPID: pid_t) throws -> LocalVMActionReceipt {
        let result = try qemuBackend.stopQEMU(
            vmName: RuntimeInputSanitizer.validateDeviceIdentifier(vmName),
            expectedPID: expectedPID
        )
        if result.ok, result.state == "stopped" {
            let id = reservationID("windows", vmName)
            let guestKey = Self.canonicalGuestKey(platform: .windows, vmName: vmName)
            try? reservationCoordinator?.confirmVMStopped(platform: .windows, guestId: guestKey, verified: true)
            governor.releaseWorkload(id, on: id, releaseHostIfIdle: true)
            governor.release(id)
        }
        return result
    }

    public func probeMacOSDefaultVM(vzAvailable: Bool? = nil) -> LocalVMInfo {
        tartBackend.probeDefaultVM(vzAvailable: vzAvailable)
    }

    public func probeLinuxDefaultVM() -> LocalVMInfo {
        limaBackend.probeDefaultVM()
    }

    public func probeWindowsDefaultVM(hvAvailable: Bool? = nil) -> LocalVMInfo {
        qemuBackend.probeDefaultVM(hvAvailable: hvAvailable)
    }

    public static func resolveBundledLinuxTemplatePath() -> String? {
        LimaBackend.resolveBundledLinuxTemplatePath()
    }

    // MARK: - Private Coordination Helpers

    private func reservationID(_ platform: String, _ name: String) -> String {
        vmRootDirectory.appendingPathComponent(platform).appendingPathComponent(name).path
    }

    private static func isPreLaunchRefusal(_ error: Error) -> Bool {
        if error is ResourceGovernor.Refusal {
            return true
        }
        if let runtimeError = error as? LiveRuntimeError {
            switch runtimeError {
            case .invalidInput, .invalidRemoteHost, .missingTool, .sandboxRestricted,
                 .adapterNotImplemented, .routeNotFound, .flowNotFound, .platformNotSupportedForRoute:
                return true
            case .sessionNotFound, .commandFailed, .ioFailed:
                return false
            }
        }
        return false
    }

    private func admittingVM<T>(_ platform: FaberPlatform, name: String, ram: UInt64?,
                                temporary: Bool = false,
                                _ operation: () throws -> T) throws -> T {
        let id = reservationID(platform.rawValue, name)
        let guestKey = Self.canonicalGuestKey(platform: platform, vmName: name)
        let configuredRAM = ram ?? (8 * ResourceGovernor.gib)
        if let coordinator = reservationCoordinator {
            let leaseId = try coordinator.reserveVMStart(
                platform: platform,
                guestId: guestKey,
                hostGuestRAMBytes: ram,
                at: vmRootDirectory
            )
            do {
                let result = try operation()
                if temporary {
                    try coordinator.failVMStart(leaseId: leaseId, confirmedNotRunning: true)
                } else {
                    try coordinator.confirmVMStarted(
                        leaseId: leaseId,
                        guestId: guestKey,
                        configuredRAMBytes: configuredRAM,
                        processId: nil,
                        processIdentity: id
                    )
                }
                return result
            } catch {
                try? coordinator.failVMStart(
                    leaseId: leaseId,
                    confirmedNotRunning: Self.isPreLaunchRefusal(error)
                )
                throw error
            }
        }
        let budget = ResourceGovernor.WorkloadBudget(
            workloadId: id,
            guestId: id,
            kind: .vmGuest,
            hostGuestReservation: .init(platform: platform, guestRAMBytes: ram)
        )
        _ = try governor.admitWorkload(budget, at: vmRootDirectory)
        do {
            let result = try operation()
            if temporary {
                governor.releaseWorkload(id, on: id, releaseHostIfIdle: true)
                governor.release(id)
            }
            return result
        } catch {
            if Self.isPreLaunchRefusal(error) {
                governor.releaseWorkload(id, on: id, releaseHostIfIdle: true)
                governor.release(id)
            }
            throw error
        }
    }

    private func inventoryGuest(_ platform: LivePlatform, _ name: String,
                                requireBackend: Bool = false) throws -> VMInventoryGuest? {
        switch PlatformCapabilityMetadata.descriptor(for: platform).vmBackend {
        case .tart: return try tartBackend.inventoryGuest(name: name)
        case .lima: return try limaBackend.inventoryGuest(name: name, requireBackend: requireBackend)
        case .qemuHVF, nil: return nil
        }
    }

    private func storedRAM(platform: LivePlatform, name: String) throws -> UInt64? {
        let url = FaberPaths.vmPlatformDirectory(platform, vmRoot: vmRootDirectory)
            .appendingPathComponent(name + ".json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        struct Metadata: Decodable { let memoryGiB: String?; let memoryMiB: Int?; let memoryBytes: UInt64? }
        guard let metadata = try? JSONDecoder().decode(Metadata.self, from: Data(contentsOf: url)) else {
            throw LiveRuntimeError.ioFailed("Invalid VM memory configuration.")
        }
        if let bytes = metadata.memoryBytes, (1...1024 * ResourceGovernor.gib).contains(bytes) { return bytes }
        if let mib = metadata.memoryMiB, (1...1_048_576).contains(mib) { return UInt64(mib) << 20 }
        if let gib = metadata.memoryGiB.flatMap(UInt64.init), (1...1024).contains(gib) { return gib << 30 }
        throw LiveRuntimeError.ioFailed("Missing or invalid VM memory configuration.")
    }

    private func writeMetadata(_ url: URL, vmName: String, platform: LivePlatform, backend: String,
                               memory: UInt64, newSettings: [String: String]?) throws {
        var fields: [String: Any] = [:]
        if let newSettings {
            fields = newSettings
        } else if FileManager.default.fileExists(atPath: url.path) {
            guard let existing = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
                throw LiveRuntimeError.ioFailed("Invalid guest metadata.")
            }
            fields = existing
        }
        fields["platform"] = platform.rawValue
        fields["vmName"] = vmName
        fields["backend"] = backend
        let wholeGiB = memory.isMultiple(of: ResourceGovernor.gib)
        fields["memoryBytes"] = wholeGiB ? nil : memory
        fields["memoryMiB"] = nil
        fields["memoryGiB"] = wholeGiB ? String(memory / ResourceGovernor.gib) : nil
        let encoded = try JSONSerialization.data(withJSONObject: fields, options: [.prettyPrinted, .sortedKeys])
        try encoded.write(to: url, options: .atomic)
    }
}
