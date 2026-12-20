import Foundation
import FaberRust

// MARK: - Local VM Inventory & Lifecycle Models (Decision #254)

/// Inventory record for a single local isolated VM (`macos`, `linux`, `windows`).
public struct LocalVMInfo: Codable, Equatable, Hashable, Sendable {
    public let platform: LivePlatform
    public let vmName: String
    public let backend: String
    public let hypervisorInstalled: Bool
    public let provisioned: Bool
    public let state: String
    public let hostIsolation: String
    public let details: String?
    public let nextStep: String?

    public init(
        platform: LivePlatform,
        vmName: String,
        backend: String,
        hypervisorInstalled: Bool,
        provisioned: Bool,
        state: String,
        hostIsolation: String = "isolated-vm",
        details: String? = nil,
        nextStep: String? = nil
    ) {
        self.platform = platform
        self.vmName = vmName
        self.backend = backend
        self.hypervisorInstalled = hypervisorInstalled
        self.provisioned = provisioned
        self.state = state
        self.hostIsolation = hostIsolation
        self.details = details
        self.nextStep = nextStep
    }
}

/// Machine-readable report returned by `faber vm status [--json]`.
public struct LocalVMStatusReport: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let timestamp: String
    public let hostArch: String
    public let hypervisorAvailable: Bool
    public let vmRootPath: String
    public let vms: [LocalVMInfo]

    public init(
        ok: Bool = true,
        timestamp: String = ISO8601DateFormatter().string(from: Date()),
        hostArch: String,
        hypervisorAvailable: Bool,
        vmRootPath: String,
        vms: [LocalVMInfo]
    ) {
        self.ok = ok
        self.timestamp = timestamp
        self.hostArch = hostArch
        self.hypervisorAvailable = hypervisorAvailable
        self.vmRootPath = vmRootPath
        self.vms = vms
    }
}

/// Machine-readable report returned by `faber vm list [--json]`.
public struct LocalVMListReport: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let vmRootPath: String
    public let vms: [LocalVMInfo]

    public init(ok: Bool = true, vmRootPath: String, vms: [LocalVMInfo]) {
        self.ok = ok
        self.vmRootPath = vmRootPath
        self.vms = vms
    }
}

/// Persisted declarative configuration for a local QEMU+HVF Windows 11 ARM64 VM under `~/.faber/vms/windows/`.
public struct LocalWindowsVMConfig: Codable, Equatable, Hashable, Sendable {
    /// An externally booted guest may be displayed only while this PID owns its endpoints.
    public var attachOnlyPID: Int32?
    /// Preserve legacy disk controllers. New secure guests own a private pflash and TPM.
    public var secureHardware: Bool?

    static func load(name: String, root: URL) throws -> Self {
        let validated = try RuntimeInputSanitizer.validateDeviceIdentifier(name)
        let file = FaberPaths.vmPlatformDirectory(.windows, vmRoot: root)
            .appendingPathComponent("\(validated).json")
        let config = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        guard config.vmName == validated else { throw LiveRuntimeError.invalidInput("Windows VM identity mismatch.") }
        return config
    }

    package static func checkpointSupported(name: String, root: URL, secureSession: Bool) -> Bool {
        guard let config = try? load(name: name, root: root) else { return false }
        return faber_provision_vm_checkpoint_v1(true, !secureSession && config.secureHardware != true,
                                               config.vmName == name, config.attachOnlyPID == nil) == 1
    }

    package static func isAttachOnly(name: String, root: URL) throws -> Bool {
        do {
            return try load(name: name, root: root).attachOnlyPID != nil
        } catch CocoaError.fileReadNoSuchFile {
            // Legacy registrations can consist of a PID file alone.
            return false
        }
    }

    public let vmName: String
    public let diskImagePath: String
    public let isoPath: String?
    /// Legacy guests keep their original optical controller and checkpoint topology.
    public let usbInstaller: Bool?
    public let firmwarePath: String?
    public let cpus: Int
    public let memoryMiB: Int
    public let sshPort: Int
    public let arch: String
    public let accelerator: String

    public init(
        vmName: String = LocalVMManager.defaultVMName(for: .windows),
        diskImagePath: String,
        isoPath: String? = nil,
        usbInstaller: Bool? = nil,
        firmwarePath: String? = nil,
        cpus: Int = 4,
        memoryMiB: Int = 8192,
        sshPort: Int = 2222,
        arch: String = "aarch64",
        accelerator: String = "hvf"
    ) {
        self.vmName = vmName
        self.diskImagePath = diskImagePath
        self.isoPath = isoPath
        self.usbInstaller = usbInstaller
        self.firmwarePath = firmwarePath
        self.cpus = cpus
        self.memoryMiB = memoryMiB
        self.sshPort = sshPort
        self.arch = arch
        self.accelerator = accelerator
    }
}

/// Machine-readable receipt returned by `faber vm setup <macos|linux|windows> [--json]`.
public struct LocalVMSetupReceipt: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let platform: LivePlatform
    public let vmName: String
    public let backend: String
    public let vmRootPath: String
    public let artifactPath: String?
    public let state: String
    public let commands: [String]
    public let nextSteps: [String]
    public let detail: String
    public let isoResolution: WindowsISOResolution?

    public init(
        ok: Bool = true,
        platform: LivePlatform,
        vmName: String,
        backend: String,
        vmRootPath: String,
        artifactPath: String? = nil,
        state: String,
        commands: [String] = [],
        nextSteps: [String] = [],
        detail: String,
        isoResolution: WindowsISOResolution? = nil
    ) {
        self.ok = ok
        self.platform = platform
        self.vmName = vmName
        self.backend = backend
        self.vmRootPath = vmRootPath
        self.artifactPath = artifactPath
        self.state = state
        self.commands = commands
        self.nextSteps = nextSteps
        self.detail = detail
        self.isoResolution = isoResolution
    }
}

/// Machine-readable receipt returned by `faber vm start|stop <platform> [--json]`.
public struct LocalVMActionReceipt: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let action: String
    public let platform: LivePlatform
    public let vmName: String
    public let backend: String
    public let state: String
    public let commands: [String]
    public let detail: String

    public init(
        ok: Bool = true,
        action: String,
        platform: LivePlatform,
        vmName: String,
        backend: String,
        state: String,
        commands: [String] = [],
        detail: String
    ) {
        self.ok = ok
        self.action = action
        self.platform = platform
        self.vmName = vmName
        self.backend = backend
        self.state = state
        self.commands = commands
        self.detail = detail
    }
}
