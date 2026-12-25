import FaberProtocol
import FaberRust
import Darwin
import Foundation
import Synchronization

// MARK: - LocalVMManager

/// Orchestrates local-first isolated VMs on the current Mac across `macos` (`tart` / VZ),
/// `linux` (`limactl` / VZ), and `windows` (QEMU+HVF) per Decision #254.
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
    package var linuxDesktopTemplate: URL?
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
        var backend = LimaBackend(executor: executor, vmRootDirectory: vmRootDirectory)
        backend.desktopTemplate = linuxDesktopTemplate
        return backend
    }

    var qemuBackend: QEMUBackend {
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
        if platform == .windows, name == nil { return defaultVMName(for: platform) }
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
        guard faber_provision_vm_checkpoint_v1(checkpointable, meta.supportsCheckpointableLinux, true, true) != 0 else {
            throw LiveRuntimeError.invalidInput("Checkpointable setup requires Linux.")
        }
        let vmName = try Self.resolvedName(name, for: platform)
            ?? (checkpointable ? Self.checkpointableLinuxName : Self.defaultVMName(for: platform))
        if checkpointable {
            let valid = try RuntimeInputSanitizer.validateBundleIdentifier(vmName) == vmName
            let local = !vmName.lowercased().hasSuffix(".yaml") && !vmName.lowercased().hasSuffix(".yml")
            guard faber_provision_vm_checkpoint_v1(checkpointable, meta.supportsCheckpointableLinux, valid, local) == 1 else {
                throw LiveRuntimeError.invalidInput("Use a local instance name for checkpointable setup.")
            }
        }
        let managed = Self.isManagedLinuxDesktop(platform, name: vmName)
        let defaultRAM = managed ? LinuxDesktopTemplate.memoryGiB(ceilingBytes: governor.ceilingBytes) : 8
        let capacity = faber_provision_capacity_v1(cpus, memoryGiB ?? defaultRAM, diskGiB, managed)
        let (cleanCPUs, cleanMemGiB, cleanDiskGiB) = (capacity.cpu, capacity.memory, capacity.disk)
        let backend = faber_provision_backend_v1(meta.vmBackend == .tart, meta.vmBackend == .lima,
                                                 meta.vmBackend == .qemuHVF, resolveOnly, fetchISO)
        if backend == 4 {
            return try qemuBackend.setup(
                vmName: vmName, isoPath: image, cpus: cleanCPUs, memoryGiB: cleanMemGiB,
                diskGiB: cleanDiskGiB, resolveOnly: true, fetchISO: false
            )
        }
        let target = meta.faberPlatform
        let growth = ResourceGovernor.Reservation(platform: target).growthBytes
        try governor.checkDiskHeadroom(at: vmRootDirectory, additionalGrowth: growth)
        let existing = try inventoryGuest(platform, vmName, requireBackend: checkpointable || managed)
        let inventory = faber_provision_vm_inventory_v1(existing != nil, existing?.state == "paused", existing?.state == "running")
        var memory = UInt64(cleanMemGiB) * ResourceGovernor.gib
        if let existing {
            if (checkpointable || managed) && existing.vmType != "qemu" {
                throw LiveRuntimeError.ioFailed(
                    managed
                        ? "This Linux desktop guest is not verified as QEMU. Recreate '\(vmName)' with Faber for QEMU + HVF."
                        : "This Lima guest is not verified as QEMU. Use --checkpointable with a new --name."
                )
            }
            guard let effective = try existing.memoryBytes ?? storedRAM(platform: platform, name: vmName) else {
                throw LiveRuntimeError.ioFailed("Cannot verify memory for the existing guest '\(vmName)'.")
            }
            memory = effective
            guard inventory != 2 else {
                throw LiveRuntimeError.ioFailed("Resume or stop the paused guest before setup.")
            }
        }
        func provision() throws -> LocalVMSetupReceipt {
            switch backend {
            case 1:
                return try tartBackend.setup(
                    vmName: vmName, image: image, cpus: cleanCPUs, memoryGiB: cleanMemGiB,
                    existing: existing, reservedRAM: memory, writeMetadata: writeMetadata
                )
            case 2:
                return try limaBackend.setup(
                    vmName: vmName, image: image, cpus: cleanCPUs, memoryGiB: cleanMemGiB,
                    diskGiB: cleanDiskGiB, checkpointable: checkpointable, existing: existing,
                    reservedRAM: memory, writeMetadata: writeMetadata
                )
            case 3:
                return try qemuBackend.setup(
                    vmName: vmName, isoPath: image, cpus: cleanCPUs, memoryGiB: cleanMemGiB,
                    diskGiB: cleanDiskGiB, resolveOnly: resolveOnly, fetchISO: fetchISO
                )
            default:
                throw LiveRuntimeError.invalidInput("Unsupported VM platform '\(platform.rawValue)'.")
            }
        }
        if inventory == 3 {
            governor.recoverHostGuest(
                reservationID(platform.rawValue, vmName),
                reservation: .init(platform: target, guestRAMBytes: memory),
                state: .running
            )
            return try provision()
        }
        if backend == 2 {
            return try admittingVM(target, name: vmName, ram: memory, provision)
        }
        return try admittingVM(target, name: vmName, ram: memory, temporary: true, provision)
    }

    public func start(platform rawPlatform: LivePlatform, name: String? = nil) throws -> LocalVMActionReceipt {
        try startReturningLease(platform: rawPlatform, name: name).0
    }

    package func startReturningLease(
        platform rawPlatform: LivePlatform,
        name: String? = nil,
        onLeaseAcquired: ((String) -> Void)? = nil,
        onGovernorAdmitted: (() -> Void)? = nil
    ) throws -> (LocalVMActionReceipt, String?) {
        let platform = try Self.validateVMPlatform(rawPlatform)
        let meta = PlatformCapabilityMetadata.descriptor(for: platform)
        let vmName = try Self.resolvedName(name, for: platform) ?? Self.defaultVMName(for: platform)
        let target = meta.faberPlatform

        try governor.checkDiskHeadroom(at: vmRootDirectory,
                                       additionalGrowth: ResourceGovernor.Reservation(platform: target).growthBytes)
        let ram = try configuredRAM(platform: platform, name: vmName)
        var capturedLease: String?
        let receipt = try admittingVM(target, name: vmName, ram: ram, onLease: {
            capturedLease = $0
            if let id = $0 { onLeaseAcquired?(id) }
        }, onGovernorAdmitted: onGovernorAdmitted) {
            switch faber_provision_backend_v1(meta.vmBackend == .tart, meta.vmBackend == .lima, meta.vmBackend == .qemuHVF, false, false) {
            case 1: return try tartBackend.start(vmName: vmName)
            case 2: return try limaBackend.start(vmName: vmName)
            case 3: return try qemuBackend.start(vmName: vmName)
            default: throw LiveRuntimeError.invalidInput("Unsupported VM platform '\(platform.rawValue)'.")
            }
        }
        return (receipt, capturedLease)
    }

    public func stop(platform rawPlatform: LivePlatform, name: String? = nil) throws -> LocalVMActionReceipt {
        let platform = try Self.validateVMPlatform(rawPlatform)
        let meta = PlatformCapabilityMetadata.descriptor(for: platform)
        let vmName = try Self.resolvedName(name, for: platform) ?? Self.defaultVMName(for: platform)

        let result: LocalVMActionReceipt
        switch faber_provision_backend_v1(meta.vmBackend == .tart, meta.vmBackend == .lima, meta.vmBackend == .qemuHVF, false, false) {
        case 1: result = try tartBackend.stop(vmName: vmName)
        case 2: result = try limaBackend.stop(vmName: vmName)
        case 3: result = try qemuBackend.stop(vmName: vmName)
        default: throw LiveRuntimeError.invalidInput("Unsupported VM platform '\(platform.rawValue)'.")
        }
        if Self.releasesStoppedGuest(result) {
            let id = reservationID(platform.rawValue, vmName)
            let guestKey = Self.canonicalGuestKey(platform: meta.faberPlatform, vmName: vmName)
            try? reservationCoordinator?.confirmVMStopped(platform: meta.faberPlatform, guestId: guestKey, verified: true)
            governor.releaseWorkload(id, on: id, releaseHostIfIdle: true)
            governor.release(id)
        }
        return result
    }

    // MARK: - Package / Delegate Helpers

    package func releaseGovernorWorkload(platform: LivePlatform, name: String) {
        let id = reservationID(platform.rawValue, name)
        governor.releaseWorkload(id, on: id, releaseHostIfIdle: true)
        governor.release(id)
    }

    package func releaseConfirmedStopped(
        platform: LivePlatform,
        name: String,
        expectedLeaseId: String? = nil
    ) throws {
        let meta = PlatformCapabilityMetadata.descriptor(for: platform)
        let id = reservationID(platform.rawValue, name)
        let guestKey = Self.canonicalGuestKey(platform: meta.faberPlatform, vmName: name)
        if let expectedLeaseId {
            let attemptIdentity = "\(id)#\(expectedLeaseId)"
            try reservationCoordinator?.confirmVMStopped(
                leaseId: expectedLeaseId,
                platform: meta.faberPlatform,
                guestId: guestKey,
                verified: true,
                expectedProcessIdentity: attemptIdentity
            )
        } else {
            try reservationCoordinator?.confirmVMStopped(platform: meta.faberPlatform, guestId: guestKey, verified: true)
        }
        governor.releaseWorkload(id, on: id, releaseHostIfIdle: true)
        governor.release(id)
    }

    package func accountForRunningGuests(excluding platform: LivePlatform, name: String?) throws {
        let targetName = try Self.resolvedName(name, for: platform) ?? Self.defaultVMName(for: platform)
        for vm in list().vms where ["running", "paused"].contains(vm.state) {
            if vm.platform == platform && vm.vmName == targetName { continue }
            let target = PlatformCapabilityMetadata.descriptor(for: vm.platform).faberPlatform
            let canonical = Self.canonicalGuestKey(platform: target, vmName: vm.vmName)
            let observedState: ResourceGovernor.State = vm.state == "paused" ? .paused : .running
            let matchedKey = governor.hasGuestKey("local::\(canonical)") ? "local::\(canonical)"
                : (governor.hasGuestKey(canonical) ? canonical : nil)
            if let matchedKey {
                let ram = try configuredRAM(platform: vm.platform, name: vm.vmName)
                governor.recoverHostGuest(
                    matchedKey,
                    reservation: .init(platform: target, guestRAMBytes: ram),
                    state: observedState
                )
                continue
            }
            guard vm.vmName == Self.defaultVMName(for: vm.platform) ||
                    Self.isManagedLinuxDesktop(vm.platform, name: vm.vmName) ||
                    FileManager.default.fileExists(atPath: reservationID(vm.platform.rawValue, vm.vmName) + ".json")
            else { continue }
            let ram = try configuredRAM(platform: vm.platform, name: vm.vmName)
            governor.recover(.init(platform: target, guestRAMBytes: ram),
                             id: reservationID(target.rawValue, vm.vmName), state: observedState)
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
        if Self.releasesStoppedGuest(result) {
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

    private enum ReservationEffect: UInt8 {
        case retain, confirm, release, reprobe
    }

    private static func releasesStoppedGuest(_ result: LocalVMActionReceipt) -> Bool {
        faber_vm_reservation_v1(3, 0, result.state == "stopped" ? 1 : 0, result.ok ? 1 : 0)
            == ReservationEffect.release.rawValue
    }

    // Preserve the backend error identity. Rust decides refund eligibility.
    private static func launchErrorTag(_ error: Error) -> UInt8 {
        if error is ResourceGovernor.Refusal { return 0 }
        guard let runtime = error as? LiveRuntimeError else { return 12 }
        switch runtime {
        case .unavailable, .invalidInput: return 1
        case .invalidRemoteHost: return 2
        case .missingTool: return 3
        case .sandboxRestricted: return 4
        case .adapterNotImplemented: return 5
        case .routeNotFound: return 6
        case .flowNotFound: return 7
        case .platformNotSupportedForRoute: return 8
        case .sessionNotFound: return 9
        case .commandFailed: return 10
        case .ioFailed: return 11
        }
    }

    func admittingVM<T>(_ platform: FaberPlatform, name: String, ram: UInt64?,
                        temporary: Bool = false, onLease: ((String?) -> Void)? = nil,
                        onGovernorAdmitted: (() -> Void)? = nil,
                        _ operation: () throws -> T) throws -> T {
        let id = reservationID(platform.rawValue, name)
        let guestKey = Self.canonicalGuestKey(platform: platform, vmName: name)
        let lease = try reservationCoordinator?.reserveVMStart(
            platform: platform, guestId: guestKey, hostGuestRAMBytes: ram, at: vmRootDirectory
        )
        onLease?(lease)
        if lease == nil {
            let budget = ResourceGovernor.WorkloadBudget(
                workloadId: id, guestId: id, kind: .vmGuest,
                hostGuestReservation: .init(platform: platform, guestRAMBytes: ram)
            )
            _ = try governor.admitWorkload(budget, at: vmRootDirectory)
            onGovernorAdmitted?()
        }

        func settle(_ phase: UInt8, error: Error? = nil) throws {
            let code = faber_vm_reservation_v1(phase, lease == nil ? 0 : 1, temporary ? 1 : 0,
                                               error.map(Self.launchErrorTag) ?? 13)
            let effect = ReservationEffect(rawValue: code) ?? .retain
            if let coordinator = reservationCoordinator, let lease {
                switch effect {
                case .retain: break
                case .confirm:
                    try coordinator.confirmVMStarted(
                        leaseId: lease, guestId: guestKey, configuredRAMBytes: ram ?? (8 * ResourceGovernor.gib),
                        processId: nil, processIdentity: "\(id)#\(lease)"
                    )
                case .release, .reprobe:
                    try coordinator.failVMStart(leaseId: lease, confirmedNotRunning: effect == .release)
                }
            } else if effect == .release {
                governor.releaseWorkload(id, on: id, releaseHostIfIdle: true)
                governor.release(id)
            }
        }

        let result: T
        do {
            result = try operation()
        } catch {
            try? settle(1, error: error)
            throw error
        }
        do {
            try settle(0)
        } catch {
            // The backend already returned. A failed ledger write cannot prove exit.
            try? settle(2, error: error)
            throw error
        }
        return result
    }

    private func inventoryGuest(_ platform: LivePlatform, _ name: String,
                                requireBackend: Bool = false) throws -> VMInventoryGuest? {
        let backend = PlatformCapabilityMetadata.descriptor(for: platform).vmBackend
        switch faber_provision_backend_v1(backend == .tart, backend == .lima, backend == .qemuHVF, false, false) {
        case 1: return try tartBackend.inventoryGuest(name: name)
        case 2: return try limaBackend.inventoryGuest(name: name, requireBackend: requireBackend)
        default: return nil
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
