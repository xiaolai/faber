import Foundation

// MARK: - Centralized ~/.faber/machines.json Contract (Schema v1)

/// Active connection/execution mode for a Faber platform.
/// Default strictly obeys Decision #254 (never `.hostWindowOptIn`).
public enum MachineConnectionMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case localVM = "local_vm"
    case lanSSH = "lan_ssh"
    case localNative = "local_native"
    case hostWindowOptIn = "host_window_opt_in"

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
        case .ios, .android, .harmony, .web:
            return [.localNative, .lanSSH]
        }
    }

    public var displayTitle: String {
        switch self {
        case .localVM: "Local VM"
        case .lanSSH: "LAN Machine (SSH)"
        case .localNative: "Local Native"
        case .hostWindowOptIn: "Host Window (Opt-In)"
        }
    }

    public func displayTitle(for platform: FaberPlatform) -> String {
        switch self {
        case .localNative:
            switch platform {
            case .ios: "Local Simulator"
            case .android, .harmony: "Local Emulator / Device"
            case .web: "Local Browser"
            default: "Local Native"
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

    public var displayTitle: String {
        switch self {
        case .localVM: "Local VM"
        case .lanSSH: "LAN Machine (SSH)"
        case .localSimulator: "Local Simulator / Emulator"
        case .localBrowser: "Local Browser"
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
            return MachineProvisionSettings(vmName: "faber-linux", cpuCores: 4, memoryGB: 4, diskGB: 32)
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
    public var provision: MachineProvisionSettings

    public init(
        activeMode: MachineConnectionMode,
        selectedMachineId: String? = nil,
        device: String? = nil,
        provision: MachineProvisionSettings = MachineProvisionSettings()
    ) {
        self.activeMode = activeMode
        self.selectedMachineId = selectedMachineId
        self.device = device
        self.provision = provision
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
    public var vncPort: Int?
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
        vncPort: Int? = nil,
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
        self.vncPort = vncPort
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
        self.vncPort = try c.decodeIfPresent(Int.self, forKey: .vncPort)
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
                vmName: "faber-linux",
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
        case .localNative, .hostWindowOptIn:
            return nil
        }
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
