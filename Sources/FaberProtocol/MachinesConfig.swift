import Foundation

// MARK: - Centralized ~/.faber/machines.json Contract (Schema v1)

/// Transport used when connecting directly to a physical phone/tablet.
public enum DeviceTransport: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case usb
    case wifiADB = "wifi_adb"
    case wifiHDC = "wifi_hdc"
    case devicectl

    public var wireCode: UInt64 {
        switch self {
        case .usb: 1
        case .wifiADB: 2
        case .wifiHDC: 3
        case .devicectl: 4
        }
    }

    public var displayTitle: String {
        switch self {
        case .usb: "USB"
        case .wifiADB: "Wi-Fi (ADB)"
        case .wifiHDC: "Wi-Fi (HDC)"
        case .devicectl: "devicectl (iOS)"
        }
    }

    public static func defaultTransport(for platform: FaberPlatform) -> DeviceTransport? {
        switch platform {
        case .ios: .devicectl
        case .android, .harmony: .usb
        default: nil
        }
    }

    public static func parse(_ raw: String) -> DeviceTransport? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        return DeviceTransport(rawValue: normalized)
    }
}

/// Execution strategy for remote Linux LAN SSH targets.
public enum LinuxRemoteKind: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case remoteLima = "remote_lima"
    case bareMetalSSH = "bare_metal_ssh"

    public var wireCode: UInt64 {
        switch self {
        case .remoteLima: 1
        case .bareMetalSSH: 2
        }
    }

    public var displayTitle: String {
        switch self {
        case .remoteLima: "Remote Lima VM"
        case .bareMetalSSH: "Bare-Metal Linux SSH"
        }
    }

    public static func parse(_ raw: String) -> LinuxRemoteKind? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        return LinuxRemoteKind(rawValue: normalized)
    }
}

/// Execution strategy for remote Web LAN targets.
public enum WebRemoteKind: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case remoteURL = "remote_url"
    case remoteBrowser = "remote_browser"

    public var wireCode: UInt64 {
        switch self {
        case .remoteURL: 1
        case .remoteBrowser: 2
        }
    }

    public var displayTitle: String {
        switch self {
        case .remoteURL: "Remote URL (Local Browser)"
        case .remoteBrowser: "Remote Browser (SSH)"
        }
    }

    public static func parse(_ raw: String) -> WebRemoteKind? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        return WebRemoteKind(rawValue: normalized)
    }
}

public extension FaberPlatform {
    /// Canonical `0..=6` platform index used by the proved Rattle T2 `connection_matrix` kernel (`#3074`).
    var connectionMatrixCode: UInt64 {
        switch self {
        case .macos: 0
        case .ios: 1
        case .android: 2
        case .windows: 3
        case .linux: 4
        case .harmony: 5
        case .web: 6
        }
    }
}

/// Active connection/execution mode for a Faber platform.
/// Default strictly obeys Decision #254 (never `.hostWindowOptIn`).
public enum MachineConnectionMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case localVM = "local_vm"
    case lanSSH = "lan_ssh"
    case localNative = "local_native"
    case physicalDevice = "physical_device"
    case hostWindowOptIn = "host_window_opt_in"

    public var wireCode: UInt64 {
        switch self {
        case .localVM: 0
        case .localNative: 1
        case .physicalDevice: 2
        case .lanSSH: 3
        case .hostWindowOptIn: 4
        }
    }

    public static func defaultMode(for platform: FaberPlatform) -> MachineConnectionMode {
        switch platform {
        case .macos, .windows, .linux:
            return .localVM
        case .ios, .android, .harmony, .web:
            return .localNative
        }
    }

    public static func allowedModes(for platform: FaberPlatform) -> [MachineConnectionMode] {
        switch platform {
        case .macos:
            return [.localVM, .lanSSH, .hostWindowOptIn]
        case .windows, .linux:
            return [.localVM, .lanSSH]
        case .ios, .android, .harmony:
            return [.localNative, .physicalDevice, .lanSSH]
        case .web:
            return [.localNative, .lanSSH]
        }
    }

    public var displayTitle: String {
        switch self {
        case .localVM: "Local VM"
        case .lanSSH: "LAN Machine (SSH)"
        case .localNative: "Local Native"
        case .physicalDevice: "Physical Device (USB / Wi-Fi)"
        case .hostWindowOptIn: "Host Window (Opt-In)"
        }
    }

    public func displayTitle(for platform: FaberPlatform) -> String {
        switch self {
        case .localNative:
            switch platform {
            case .ios: "Local Simulator"
            case .android, .harmony: "Local Emulator"
            case .web: "Local Browser"
            default: "Local Native"
            }
        case .physicalDevice:
            switch platform {
            case .ios: "Physical (devicectl)"
            case .android: "Physical (USB / Wi-Fi)"
            case .harmony: "Physical (USB / Wi-Fi)"
            default: displayTitle
            }
        default:
            displayTitle
        }
    }

    public static func parse(_ raw: String) -> MachineConnectionMode? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        return MachineConnectionMode(rawValue: normalized)
    }
}

/// Machine entry classification inside `machines.json`.
public enum MachineKind: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case localVM = "local_vm"
    case lanSSH = "lan_ssh"
    case localSimulator = "local_simulator"
    case localBrowser = "local_browser"
    case physicalDevice = "physical_device"

    public var wireCode: UInt64 {
        switch self {
        case .localVM: 0
        case .lanSSH: 1
        case .localSimulator: 2
        case .localBrowser: 3
        case .physicalDevice: 4
        }
    }

    public var displayTitle: String {
        switch self {
        case .localVM: "Local VM"
        case .lanSSH: "LAN Machine (SSH)"
        case .localSimulator: "Local Simulator / Emulator"
        case .localBrowser: "Local Browser"
        case .physicalDevice: "Physical Device"
        }
    }

    public static func parse(_ raw: String) -> MachineKind? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        return MachineKind(rawValue: normalized)
    }
}

/// Per-platform provisioning parameters persisted inside `machines.json`.
public struct MachineProvisionSettings: Codable, Equatable, Hashable, Sendable {
    public var vmName: String?
    public var imageRef: String?
    public var goldenCacheHost: String?
    public var goldenCachePath: String?
    public var goldenSHA256: String?
    public var virtioDriversPath: String?
    public var cpuCores: Int?
    public var memoryGB: Int?
    public var diskGB: Int?
    public var autoPullFromLAN: Bool
    public var lastProvisionedAt: String?
    public var lastVerifiedAt: String?
    public var lastVerifiedStatus: String?

    public init(
        vmName: String? = nil,
        imageRef: String? = nil,
        goldenCacheHost: String? = nil,
        goldenCachePath: String? = nil,
        goldenSHA256: String? = nil,
        virtioDriversPath: String? = nil,
        cpuCores: Int? = nil,
        memoryGB: Int? = nil,
        diskGB: Int? = nil,
        autoPullFromLAN: Bool = false,
        lastProvisionedAt: String? = nil,
        lastVerifiedAt: String? = nil,
        lastVerifiedStatus: String? = nil
    ) {
        self.vmName = vmName
        self.imageRef = imageRef
        self.goldenCacheHost = goldenCacheHost
        self.goldenCachePath = goldenCachePath
        self.goldenSHA256 = goldenSHA256
        self.virtioDriversPath = virtioDriversPath
        self.cpuCores = cpuCores
        self.memoryGB = memoryGB
        self.diskGB = diskGB
        self.autoPullFromLAN = autoPullFromLAN
        self.lastProvisionedAt = lastProvisionedAt
        self.lastVerifiedAt = lastVerifiedAt
        self.lastVerifiedStatus = lastVerifiedStatus
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.vmName = try c.decodeIfPresent(String.self, forKey: .vmName)
        self.imageRef = try c.decodeIfPresent(String.self, forKey: .imageRef)
        self.goldenCacheHost = try c.decodeIfPresent(String.self, forKey: .goldenCacheHost)
        self.goldenCachePath = try c.decodeIfPresent(String.self, forKey: .goldenCachePath)
        self.goldenSHA256 = try c.decodeIfPresent(String.self, forKey: .goldenSHA256)
        self.virtioDriversPath = try c.decodeIfPresent(String.self, forKey: .virtioDriversPath)
        self.cpuCores = try c.decodeIfPresent(Int.self, forKey: .cpuCores)
        self.memoryGB = try c.decodeIfPresent(Int.self, forKey: .memoryGB)
        self.diskGB = try c.decodeIfPresent(Int.self, forKey: .diskGB)
        self.autoPullFromLAN = try c.decodeIfPresent(Bool.self, forKey: .autoPullFromLAN) ?? false
        self.lastProvisionedAt = try c.decodeIfPresent(String.self, forKey: .lastProvisionedAt)
        self.lastVerifiedAt = try c.decodeIfPresent(String.self, forKey: .lastVerifiedAt)
        self.lastVerifiedStatus = try c.decodeIfPresent(String.self, forKey: .lastVerifiedStatus)
    }

    public static func defaultSettings(for platform: FaberPlatform) -> MachineProvisionSettings {
        switch platform {
        case .macos:
            return MachineProvisionSettings(vmName: "faber-macos", cpuCores: 4, memoryGB: 8, diskGB: 64)
        case .windows:
            return MachineProvisionSettings(vmName: "faber-windows", cpuCores: 4, memoryGB: 8, diskGB: 64)
        case .linux:
            return MachineProvisionSettings(
                vmName: "\(FaberRuntimeProfile.current.vmNamePrefix)faber-linux",
                cpuCores: 4,
                memoryGB: 4,
                diskGB: 32
            )
        default:
            return MachineProvisionSettings()
        }
    }
}

/// Active mode, selected machine reference, optional device ID, and provision settings for one platform.
public struct MachinePlatformConfig: Codable, Equatable, Hashable, Sendable {
    public var activeMode: MachineConnectionMode
    public var selectedMachineId: String?
    public var device: String?
    public var deviceTransport: DeviceTransport?
    public var provision: MachineProvisionSettings

    public init(
        activeMode: MachineConnectionMode,
        selectedMachineId: String? = nil,
        device: String? = nil,
        deviceTransport: DeviceTransport? = nil,
        provision: MachineProvisionSettings = MachineProvisionSettings()
    ) {
        self.activeMode = activeMode
        self.selectedMachineId = selectedMachineId
        self.device = device
        self.deviceTransport = deviceTransport
        self.provision = provision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.activeMode = try c.decode(MachineConnectionMode.self, forKey: .activeMode)
        self.selectedMachineId = try c.decodeIfPresent(String.self, forKey: .selectedMachineId)
        self.device = try c.decodeIfPresent(String.self, forKey: .device)
        self.deviceTransport = try c.decodeIfPresent(DeviceTransport.self, forKey: .deviceTransport)
        self.provision = try c.decodeIfPresent(MachineProvisionSettings.self, forKey: .provision) ?? MachineProvisionSettings()
    }

    public static func defaultConfig(for platform: FaberPlatform) -> MachinePlatformConfig {
        let mode = MachineConnectionMode.defaultMode(for: platform)
        let provision = MachineProvisionSettings.defaultSettings(for: platform)
        let selectedID: String? = switch platform {
        case .macos: "faber-macos"
        case .windows: "faber-windows"
        case .linux: "faber-linux"
        default: nil
        }
        return MachinePlatformConfig(
            activeMode: mode,
            selectedMachineId: selectedID,
            device: nil,
            provision: provision
        )
    }
}

/// Single machine entry stored inside `machines.json`. Never stores plaintext passwords.
public struct MachineEntry: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var kind: MachineKind
    public var platforms: [FaberPlatform]
    public var host: String?
    public var transport: String?
    public var vmName: String?
    public var deviceSerial: String?
    public var deviceTransport: DeviceTransport?
    public var linuxRemoteKind: LinuxRemoteKind?
    public var webRemoteKind: WebRemoteKind?
    public var vncPort: Int?
    public var rdpPort: Int?
    public var vncKeychainRef: String?
    public var warmHelperInstalled: Bool
    public var warmHelperStatus: String?
    public var helperVersion: String?
    public var remoteOS: String?
    public var lastPairedAt: String?
    public var enabled: Bool
    public var notes: String?
    public var lastTestedAt: String?
    public var lastTestStatus: String?

    public init(
        id: String,
        name: String,
        kind: MachineKind,
        platforms: [FaberPlatform],
        host: String? = nil,
        transport: String? = nil,
        vmName: String? = nil,
        deviceSerial: String? = nil,
        deviceTransport: DeviceTransport? = nil,
        linuxRemoteKind: LinuxRemoteKind? = nil,
        webRemoteKind: WebRemoteKind? = nil,
        vncPort: Int? = nil,
        rdpPort: Int? = nil,
        vncKeychainRef: String? = nil,
        warmHelperInstalled: Bool = false,
        warmHelperStatus: String? = nil,
        helperVersion: String? = nil,
        remoteOS: String? = nil,
        lastPairedAt: String? = nil,
        enabled: Bool = true,
        notes: String? = nil,
        lastTestedAt: String? = nil,
        lastTestStatus: String? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.platforms = platforms
        self.host = host
        self.transport = transport
        self.vmName = vmName
        self.deviceSerial = deviceSerial
        self.deviceTransport = deviceTransport
        self.linuxRemoteKind = linuxRemoteKind
        self.webRemoteKind = webRemoteKind
        self.vncPort = vncPort
        self.rdpPort = rdpPort
        self.vncKeychainRef = vncKeychainRef
        self.warmHelperInstalled = warmHelperInstalled
        self.warmHelperStatus = warmHelperStatus
        self.helperVersion = helperVersion
        self.remoteOS = remoteOS
        self.lastPairedAt = lastPairedAt
        self.enabled = enabled
        self.notes = notes
        self.lastTestedAt = lastTestedAt
        self.lastTestStatus = lastTestStatus
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.kind = try c.decode(MachineKind.self, forKey: .kind)
        self.platforms = try c.decodeIfPresent([FaberPlatform].self, forKey: .platforms) ?? []
        self.host = try c.decodeIfPresent(String.self, forKey: .host)
        self.transport = try c.decodeIfPresent(String.self, forKey: .transport)
        self.vmName = try c.decodeIfPresent(String.self, forKey: .vmName)
        self.deviceSerial = try c.decodeIfPresent(String.self, forKey: .deviceSerial)
        self.deviceTransport = try c.decodeIfPresent(DeviceTransport.self, forKey: .deviceTransport)
        self.linuxRemoteKind = try c.decodeIfPresent(LinuxRemoteKind.self, forKey: .linuxRemoteKind)
        self.webRemoteKind = try c.decodeIfPresent(WebRemoteKind.self, forKey: .webRemoteKind)
        self.vncPort = try c.decodeIfPresent(Int.self, forKey: .vncPort)
        self.rdpPort = try c.decodeIfPresent(Int.self, forKey: .rdpPort)
        self.vncKeychainRef = try c.decodeIfPresent(String.self, forKey: .vncKeychainRef)
        self.warmHelperInstalled = try c.decodeIfPresent(Bool.self, forKey: .warmHelperInstalled) ?? false
        self.warmHelperStatus = try c.decodeIfPresent(String.self, forKey: .warmHelperStatus)
        self.helperVersion = try c.decodeIfPresent(String.self, forKey: .helperVersion)
        self.remoteOS = try c.decodeIfPresent(String.self, forKey: .remoteOS)
        self.lastPairedAt = try c.decodeIfPresent(String.self, forKey: .lastPairedAt)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes)
        self.lastTestedAt = try c.decodeIfPresent(String.self, forKey: .lastTestedAt)
        self.lastTestStatus = try c.decodeIfPresent(String.self, forKey: .lastTestStatus)
    }
}

/// On-disk schema for `<dataDir>/machines.json` (`schemaVersion: 1`, mode `0o600`).
public struct MachinesConfigDocument: Codable, Equatable, Hashable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var updatedAt: String?
    public var platforms: [String: MachinePlatformConfig]
    public var machines: [MachineEntry]

    public init(
        schemaVersion: Int = MachinesConfigDocument.currentSchemaVersion,
        updatedAt: String? = nil,
        platforms: [String: MachinePlatformConfig],
        machines: [MachineEntry]
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.platforms = platforms
        self.machines = machines
    }

    public static func defaultDocument(now: String? = nil) -> MachinesConfigDocument {
        var platformsMap: [String: MachinePlatformConfig] = [:]
        for platform in FaberPlatform.allCases {
            platformsMap[platform.rawValue] = MachinePlatformConfig.defaultConfig(for: platform)
        }
        let defaultMachines: [MachineEntry] = [
            MachineEntry(
                id: "faber-macos",
                name: "Local macOS VM",
                kind: .localVM,
                platforms: [.macos],
                transport: "tart",
                vmName: "faber-macos",
                enabled: true,
                notes: "Isolated local macOS VM via Tart / Virtualization.framework"
            ),
            MachineEntry(
                id: "faber-windows",
                name: "Local Windows 11 VM",
                kind: .localVM,
                platforms: [.windows],
                transport: "qemu",
                vmName: "faber-windows",
                enabled: true,
                notes: "Isolated local Windows 11 ARM64 VM via QEMU+HVF / UTM"
            ),
            MachineEntry(
                id: "faber-linux",
                name: "Local Linux VM",
                kind: .localVM,
                platforms: [.linux],
                transport: "lima",
                vmName: "\(FaberRuntimeProfile.current.vmNamePrefix)faber-linux",
                enabled: true,
                notes: "Isolated local Linux VM via Lima / Virtualization.framework"
            ),
        ]
        return MachinesConfigDocument(
            schemaVersion: currentSchemaVersion,
            updatedAt: now,
            platforms: platformsMap,
            machines: defaultMachines
        )
    }

    public func platformConfig(for platform: FaberPlatform) -> MachinePlatformConfig {
        platforms[platform.rawValue] ?? MachinePlatformConfig.defaultConfig(for: platform)
    }

    public func machine(id: String) -> MachineEntry? {
        machines.first { $0.id == id }
    }

    public func selectedMachine(for platform: FaberPlatform) -> MachineEntry? {
        let cfg = platformConfig(for: platform)
        if let id = cfg.selectedMachineId, let match = machine(id: id) {
            return match
        }
        switch cfg.activeMode {
        case .lanSSH:
            return machines.first { $0.kind == .lanSSH && $0.enabled && $0.platforms.contains(platform) }
        case .localVM:
            return machines.first { $0.kind == .localVM && $0.platforms.contains(platform) }
        case .physicalDevice:
            return machines.first { $0.kind == .physicalDevice && $0.enabled && $0.platforms.contains(platform) }
        case .localNative, .hostWindowOptIn:
            return nil
        }
    }

    public func resolvedDeviceSerial(for platform: FaberPlatform) -> String? {
        let cfg = platformConfig(for: platform)
        if let selected = selectedMachine(for: platform),
           let serial = selected.deviceSerial?.trimmingCharacters(in: .whitespacesAndNewlines),
           !serial.isEmpty {
            return serial
        }
        if let dev = cfg.device?.trimmingCharacters(in: .whitespacesAndNewlines), !dev.isEmpty {
            return dev
        }
        return nil
    }

    public func resolvedDeviceTransport(for platform: FaberPlatform) -> DeviceTransport? {
        let cfg = platformConfig(for: platform)
        guard cfg.activeMode == .physicalDevice else { return nil }
        return cfg.deviceTransport
            ?? selectedMachine(for: platform)?.deviceTransport
            ?? DeviceTransport.defaultTransport(for: platform)
    }

    public func resolvedLinuxRemoteKind(for platform: FaberPlatform = .linux) -> LinuxRemoteKind? {
        let cfg = platformConfig(for: platform)
        guard platform == .linux, cfg.activeMode == .lanSSH else { return nil }
        return selectedMachine(for: .linux)?.linuxRemoteKind ?? .remoteLima
    }

    public func resolvedWebRemoteKind(for platform: FaberPlatform = .web) -> WebRemoteKind? {
        let cfg = platformConfig(for: platform)
        guard platform == .web, cfg.activeMode == .lanSSH else { return nil }
        return selectedMachine(for: .web)?.webRemoteKind ?? .remoteBrowser
    }

    public func resolvedSSHHost(for platform: FaberPlatform) -> String? {
        let cfg = platformConfig(for: platform)
        guard cfg.activeMode == .lanSSH,
              let selected = selectedMachine(for: platform),
              selected.enabled,
              selected.kind == .lanSSH,
              let host = selected.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty,
              host != "local" else {
            return nil
        }
        return host
    }
}

/// Optional partial update patch for `MachineProvisionSettings`.
public struct MachineProvisionPatch: Codable, Equatable, Sendable {
    public var vmName: String?
    public var imageRef: String?
    public var goldenCacheHost: String?
    public var goldenCachePath: String?
    public var goldenSHA256: String?
    public var virtioDriversPath: String?
    public var cpuCores: Int?
    public var memoryGB: Int?
    public var diskGB: Int?
    public var autoPullFromLAN: Bool?
    public var lastProvisionedAt: String?
    public var lastVerifiedAt: String?
    public var lastVerifiedStatus: String?

    public init(
        vmName: String? = nil,
        imageRef: String? = nil,
        goldenCacheHost: String? = nil,
        goldenCachePath: String? = nil,
        goldenSHA256: String? = nil,
        virtioDriversPath: String? = nil,
        cpuCores: Int? = nil,
        memoryGB: Int? = nil,
        diskGB: Int? = nil,
        autoPullFromLAN: Bool? = nil,
        lastProvisionedAt: String? = nil,
        lastVerifiedAt: String? = nil,
        lastVerifiedStatus: String? = nil
    ) {
        self.vmName = vmName
        self.imageRef = imageRef
        self.goldenCacheHost = goldenCacheHost
        self.goldenCachePath = goldenCachePath
        self.goldenSHA256 = goldenSHA256
        self.virtioDriversPath = virtioDriversPath
        self.cpuCores = cpuCores
        self.memoryGB = memoryGB
        self.diskGB = diskGB
        self.autoPullFromLAN = autoPullFromLAN
        self.lastProvisionedAt = lastProvisionedAt
        self.lastVerifiedAt = lastVerifiedAt
        self.lastVerifiedStatus = lastVerifiedStatus
    }
}

/// Machine-readable response returned by `faber machines list --json`.
public struct MachinesListReport: Codable, Equatable, Sendable {
    public let configPath: String
    public let configExists: Bool
    public let source: String
    public let migratedFrom: String?
    public let schemaVersion: Int
    public let platforms: [String: MachinePlatformConfig]
    public let machines: [MachineEntry]

    public init(
        configPath: String,
        configExists: Bool,
        source: String,
        migratedFrom: String? = nil,
        schemaVersion: Int,
        platforms: [String: MachinePlatformConfig],
        machines: [MachineEntry]
    ) {
        self.configPath = configPath
        self.configExists = configExists
        self.source = source
        self.migratedFrom = migratedFrom
        self.schemaVersion = schemaVersion
        self.platforms = platforms
        self.machines = machines
    }
}

/// Machine-readable result returned by `faber machines test <platform|id> --json`.
public struct MachinesTestReport: Codable, Equatable, Sendable {
    public let ok: Bool
    public let target: String
    public let platform: FaberPlatform?
    public let machineId: String?
    public let mode: MachineConnectionMode?
    public let host: String?
    public let status: String
    public let detail: String
    public let remediation: String?
    public let checkedAt: String
    public let configPath: String

    public init(
        ok: Bool,
        target: String,
        platform: FaberPlatform? = nil,
        machineId: String? = nil,
        mode: MachineConnectionMode? = nil,
        host: String? = nil,
        status: String,
        detail: String,
        remediation: String? = nil,
        checkedAt: String,
        configPath: String
    ) {
        self.ok = ok
        self.target = target
        self.platform = platform
        self.machineId = machineId
        self.mode = mode
        self.host = host
        self.status = status
        self.detail = detail
        self.remediation = remediation
        self.checkedAt = checkedAt
        self.configPath = configPath
    }
}

/// Machine-readable response returned by `faber machines path --json`.
public struct MachinesPathReport: Codable, Equatable, Sendable {
    public let configPath: String
    public let exists: Bool

    public init(configPath: String, exists: Bool) {
        self.configPath = configPath
        self.exists = exists
    }
}

/// Discovered physical phone/tablet returned by `faber machines discover-devices --json`.
public struct DiscoveredPhysicalDevice: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let platform: FaberPlatform
    public let serial: String
    public let name: String
    public let transport: DeviceTransport
    public let model: String?
    public let osVersion: String?
    public let state: String

    public var id: String { "\(platform.rawValue):\(serial)" }

    public init(
        platform: FaberPlatform,
        serial: String,
        name: String,
        transport: DeviceTransport,
        model: String? = nil,
        osVersion: String? = nil,
        state: String = "connected"
    ) {
        self.platform = platform
        self.serial = serial
        self.name = name
        self.transport = transport
        self.model = model
        self.osVersion = osVersion
        self.state = state
    }
}

/// Machine-readable report returned by `faber machines discover-devices --json`.
public struct PhysicalDevicesDiscoveryReport: Codable, Equatable, Sendable {
    public let ok: Bool
    public let checkedAt: String
    public let devices: [DiscoveredPhysicalDevice]
    public let toolsProbed: [String: Bool]
    public let notes: [String]

    public init(
        ok: Bool = true,
        checkedAt: String,
        devices: [DiscoveredPhysicalDevice],
        toolsProbed: [String: Bool],
        notes: [String] = []
    ) {
        self.ok = ok
        self.checkedAt = checkedAt
        self.devices = devices
        self.toolsProbed = toolsProbed
        self.notes = notes
    }
}
