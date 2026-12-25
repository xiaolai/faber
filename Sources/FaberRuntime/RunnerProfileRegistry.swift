import Darwin
import FaberProtocol
import FaberRust
import Foundation

// MARK: - Fleet Runner Profile Models

/// Transport mechanism used to reach a platform's live execution surface.
public enum RunnerTransport: String, Codable, Equatable, Hashable, Sendable {
    case local
    case ssh
    case vm
}

/// Configured runner profile for a single `LivePlatform`.
public struct RunnerProfile: Codable, Equatable, Hashable, Sendable {
    public let platform: LivePlatform
    public let transport: RunnerTransport
    public let host: String?
    public let vmName: String?
    public let device: String?
    public let enabled: Bool
    public let notes: String?
    public let goldenCache: String?
    public let goldenSHA256: String?
    public let lastPairedAt: String?
    public let remoteOS: String?
    public let helperVersion: String?

    public init(
        platform: LivePlatform,
        transport: RunnerTransport,
        host: String? = nil,
        vmName: String? = nil,
        device: String? = nil,
        enabled: Bool = true,
        notes: String? = nil,
        goldenCache: String? = nil,
        goldenSHA256: String? = nil,
        lastPairedAt: String? = nil,
        remoteOS: String? = nil,
        helperVersion: String? = nil
    ) {
        self.platform = platform
        self.transport = transport
        self.host = host
        self.vmName = vmName
        self.device = device
        self.enabled = enabled
        self.notes = notes
        self.goldenCache = goldenCache
        self.goldenSHA256 = goldenSHA256
        self.lastPairedAt = lastPairedAt
        self.remoteOS = remoteOS
        self.helperVersion = helperVersion
    }
}

/// JSON-serializable entry inside `~/.config/faber/runners.json`.
public struct RunnerProfileEntry: Codable, Equatable, Hashable, Sendable {
    public let transport: RunnerTransport
    public let host: String?
    public let vmName: String?
    public let device: String?
    public let enabled: Bool?
    public let notes: String?
    public let goldenCache: String?
    public let goldenSHA256: String?
    public let lastPairedAt: String?
    public let remoteOS: String?
    public let helperVersion: String?

    public init(
        transport: RunnerTransport,
        host: String? = nil,
        vmName: String? = nil,
        device: String? = nil,
        enabled: Bool? = nil,
        notes: String? = nil,
        goldenCache: String? = nil,
        goldenSHA256: String? = nil,
        lastPairedAt: String? = nil,
        remoteOS: String? = nil,
        helperVersion: String? = nil
    ) {
        self.transport = transport
        self.host = host
        self.vmName = vmName
        self.device = device
        self.enabled = enabled
        self.notes = notes
        self.goldenCache = goldenCache
        self.goldenSHA256 = goldenSHA256
        self.lastPairedAt = lastPairedAt
        self.remoteOS = remoteOS
        self.helperVersion = helperVersion
    }
}

/// On-disk schema for `~/.config/faber/runners.json`.
public struct RunnerProfilesDocument: Codable, Equatable, Hashable, Sendable {
    public let schemaVersion: String
    public let runners: [String: RunnerProfileEntry]

    public init(schemaVersion: String = "1.0", runners: [String: RunnerProfileEntry]) {
        self.schemaVersion = schemaVersion
        self.runners = runners
    }
}

/// Machine-readable inspection entry for `faber live runners --json`.
public struct RunnerInspectionEntry: Codable, Equatable, Hashable, Sendable {
    public let platform: LivePlatform
    public let transport: RunnerTransport
    public let host: String
    public let vmName: String?
    public let device: String?
    public let enabled: Bool
    public let configured: Bool
    public let available: Bool
    public let implemented: Bool
    public let notes: String?

    public init(
        platform: LivePlatform,
        transport: RunnerTransport,
        host: String,
        vmName: String? = nil,
        device: String? = nil,
        enabled: Bool,
        configured: Bool,
        available: Bool,
        implemented: Bool,
        notes: String? = nil
    ) {
        self.platform = platform
        self.transport = transport
        self.host = host
        self.vmName = vmName
        self.device = device
        self.enabled = enabled
        self.configured = configured
        self.available = available
        self.implemented = implemented
        self.notes = notes
    }
}

/// Aggregate receipt returned by `faber live runners --json`.
public struct LiveRunnersReport: Codable, Equatable, Hashable, Sendable {
    public let configPath: String
    public let configExists: Bool
    public let source: String
    public let runners: [RunnerInspectionEntry]

    public init(
        configPath: String,
        configExists: Bool,
        source: String,
        runners: [RunnerInspectionEntry]
    ) {
        self.configPath = configPath
        self.configExists = configExists
        self.source = source
        self.runners = runners
    }
}

// MARK: - RunnerProfileRegistry

/// Loads and resolves fleet runner profiles from `~/.config/faber/runners.json`
/// with clean defaults for all 7 Faber platforms (`macos`, `ios`, `android`, `linux`,
/// `web`, `windows`, `harmony`).
public struct RunnerProfileRegistry: Equatable, Sendable {
    public let configURL: URL
    public let configExists: Bool
    public let source: String
    public let profiles: [LivePlatform: RunnerProfile]
    public let configuredPlatforms: Set<LivePlatform>

    /// Default path routed strictly through `FaberEnvironment.current.runnersConfigURL`.
    public static var defaultConfigURL: URL {
        FaberEnvironment.current.runnersConfigURL
    }

    /// Clean default runner schema covering all 7 platforms with local-first isolation (Decision #254).
    /// Remote SSH hosts remain strictly optional overrides in `~/.config/faber/runners.json` or via `--host`.
    public static var defaultProfiles: [LivePlatform: RunnerProfile] {
        Dictionary(uniqueKeysWithValues: LivePlatform.allCases.map { platform in
            let (code, notes): (UInt8, String) = switch platform {
            case .macos: (0, "Isolated local macOS VM via Tart / Virtualization.framework (optional SSH host override)")
            case .ios: (1, "Local CoreSimulator")
            case .android: (2, "Local ADB / Android Emulator")
            case .linux: (4, "Isolated local Linux VM via Lima / Virtualization.framework")
            case .web: (6, "Local Playwright / browser")
            case .windows: (3, "Isolated local Windows 11 ARM64 VM via QEMU+HVF / UTM (optional SSH host override)")
            case .harmony: (5, "Local DevEco Studio / HDC (optional SSH host override)")
            }
            let vm = faber_runner_vm_v1(code).map { String(cString: $0) }
            return (platform, RunnerProfile(platform: platform, transport: vm == nil ? .local : .vm,
                                            vmName: vm, enabled: true, notes: notes))
        })
    }

    /// Generates a default `RunnerProfilesDocument` ready for serialization to `~/.config/faber/runners.json`.
    public static func defaultDocument() -> RunnerProfilesDocument {
        var map: [String: RunnerProfileEntry] = [:]
        for platform in LivePlatform.allCases {
            if let profile = defaultProfiles[platform] {
                map[platform.rawValue] = RunnerProfileEntry(
                    transport: profile.transport,
                    host: profile.host,
                    vmName: profile.vmName,
                    device: profile.device,
                    enabled: profile.enabled,
                    notes: profile.notes
                )
            }
        }
        return RunnerProfilesDocument(schemaVersion: "1.0", runners: map)
    }

    public init(
        configURL: URL = RunnerProfileRegistry.defaultConfigURL,
        configExists: Bool = false,
        source: String = "default",
        profiles: [LivePlatform: RunnerProfile] = RunnerProfileRegistry.defaultProfiles,
        configuredPlatforms: Set<LivePlatform> = []
    ) {
        self.configURL = configURL.standardizedFileURL
        self.configExists = configExists
        self.source = source
        self.profiles = profiles
        self.configuredPlatforms = configuredPlatforms
    }

    private static func atomicStore(for configURL: URL) -> AtomicLockedJSONStore<RunnerProfilesDocument> {
        AtomicLockedJSONStore<RunnerProfilesDocument>(
            fileURL: configURL.standardizedFileURL,
            mode: 0o600,
            directoryMode: 0o700,
            withoutEscapingSlashes: true
        )
    }

    private static func registryFromData(
        _ data: Data,
        resolvedURL: URL
    ) throws -> RunnerProfileRegistry {
        let decoded: RunnerProfilesDocument
        do {
            decoded = try JSONDecoder().decode(RunnerProfilesDocument.self, from: data)
        } catch {
            throw LiveRuntimeError.ioFailed("Invalid runner profiles JSON at '\(resolvedURL.path)': \(error.localizedDescription)")
        }

        var merged = defaultProfiles
        var configured: Set<LivePlatform> = []

        for (rawKey, entry) in decoded.runners {
            guard let platform = LivePlatform.parse(rawKey) else {
                continue
            }
            let normalizedHost: String?
            if let rawHost = entry.host?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawHost.isEmpty,
               rawHost != "local" {
                normalizedHost = try SSHConnectionSpec.parse(rawHost).canonicalHostString
            } else {
                normalizedHost = nil
            }
            let defaultEnabled = faber_runner_enabled_v1(entry.enabled != nil, entry.enabled == true,
                                                         entry.transport == .ssh, normalizedHost != nil)
            merged[platform] = RunnerProfile(
                platform: platform,
                transport: entry.transport,
                host: normalizedHost,
                vmName: entry.vmName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                device: entry.device?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                enabled: defaultEnabled,
                notes: entry.notes,
                goldenCache: entry.goldenCache,
                goldenSHA256: entry.goldenSHA256,
                lastPairedAt: entry.lastPairedAt,
                remoteOS: entry.remoteOS,
                helperVersion: entry.helperVersion
            )
            configured.insert(platform)
        }

        return RunnerProfileRegistry(
            configURL: resolvedURL,
            configExists: true,
            source: "file",
            profiles: merged,
            configuredPlatforms: configured
        )
    }

    /// Strictly loads runner profiles, routing default-path lookups through `MachinesRegistry` (`machines.json`)
    /// for single-source-of-truth parity while preserving explicit `runners.json` overrides.
    /// Throws `LiveRuntimeError.ioFailed` if the backing file exists but cannot be parsed.
    public static func load(from configURL: URL = defaultConfigURL) throws -> RunnerProfileRegistry {
        let env = FaberEnvironment.current
        let resolvedURL = configURL.standardizedFileURL
        if resolvedURL.lastPathComponent == "machines.json" {
            return try MachinesRegistry.load(from: resolvedURL).toRunnerProfileRegistry(sourceURL: resolvedURL)
        }
        if resolvedURL == env.runnersConfigURL.standardizedFileURL,
           MachinesRegistry.usesMachinesStoreForDefaultRunnersPath() {
            return try MachinesRegistry.load(from: env.machinesConfigURL).toRunnerProfileRegistry(sourceURL: env.machinesConfigURL)
        }
        var effectiveURL = resolvedURL
        let fm = FileManager.default
        if !fm.fileExists(atPath: effectiveURL.path),
           effectiveURL == env.runnersConfigURL.standardizedFileURL,
           let legacy = env.legacyRunnersConfigURL,
           fm.fileExists(atPath: legacy.path) {
            effectiveURL = legacy
        }
        let store = atomicStore(for: effectiveURL)
        let data: Data?
        do {
            data = try store.withLock(exclusive: false) {
                try store.readDataUnlocked()
            }
        } catch {
            throw LiveRuntimeError.ioFailed("Failed to read runner profiles at '\(effectiveURL.path)': \(error.localizedDescription)")
        }
        guard let data else {
            return RunnerProfileRegistry(
                configURL: effectiveURL,
                configExists: false,
                source: "default",
                profiles: defaultProfiles,
                configuredPlatforms: []
            )
        }
        return try registryFromData(data, resolvedURL: effectiveURL)
    }

    /// Loads `runners.json` from `configURL`, falling back to clean defaults on missing or unreadable files.
    public static func loadOrDefault(from configURL: URL = defaultConfigURL) -> RunnerProfileRegistry {
        (try? load(from: configURL)) ?? RunnerProfileRegistry(
            configURL: configURL,
            configExists: FileManager.default.fileExists(atPath: configURL.path),
            source: "default",
            profiles: defaultProfiles,
            configuredPlatforms: []
        )
    }

    /// Writes `document` atomically under `flock(LOCK_EX)` with mode `0o600` and parent dir `fsync`.
    public static func saveDocument(
        _ document: RunnerProfilesDocument,
        to configURL: URL = defaultConfigURL
    ) throws {
        do {
            try atomicStore(for: configURL).save(document)
        } catch {
            throw LiveRuntimeError.ioFailed("Failed to save runner profiles at '\(configURL.path)': \(error.localizedDescription)")
        }
    }

    /// Initializes `runners.json` with clean local-first defaults.
    @discardableResult
    public static func initDefaultConfig(
        at configURL: URL = defaultConfigURL,
        force: Bool = false
    ) throws -> RunnerProfileRegistry {
        let resolvedURL = configURL.standardizedFileURL
        let store = atomicStore(for: resolvedURL)
        return try store.withLock(exclusive: true) {
            if FileManager.default.fileExists(atPath: resolvedURL.path) && !force {
                throw LiveRuntimeError.ioFailed(
                    "Runner profiles already exist at '\(resolvedURL.path)'. Pass --force to overwrite."
                )
            }
            let doc = defaultDocument()
            try store.writeUnlocked(doc)
            return try registryFromData(store.encode(doc), resolvedURL: resolvedURL)
        }
    }

    /// Updates (or creates) a single platform runner profile inside `machines.json` (when targeting
    /// the default path) or `configURL` atomically under `flock(LOCK_EX)`.
    @discardableResult
    public static func setProfile(
        platform: LivePlatform,
        transport: RunnerTransport? = nil,
        host: String? = nil,
        vmName: String? = nil,
        device: String? = nil,
        enabled: Bool? = nil,
        notes: String? = nil,
        lastPairedAt: String? = nil,
        remoteOS: String? = nil,
        helperVersion: String? = nil,
        preserveLocalNative: Bool = false,
        at configURL: URL = defaultConfigURL
    ) throws -> RunnerProfileRegistry {
        let resolvedURL = configURL.standardizedFileURL
        let env = FaberEnvironment.current
        let targetMachinesURL: URL? = {
            if resolvedURL.lastPathComponent == "machines.json" {
                return resolvedURL
            }
            if resolvedURL == env.runnersConfigURL.standardizedFileURL,
               MachinesRegistry.usesMachinesStoreForDefaultRunnersPath() {
                return env.machinesConfigURL
            }
            return nil
        }()
        if let targetMachinesURL,
           let faberPlatform = FaberPlatform(rawValue: platform.rawValue) {
            let updated = try MachinesRegistry.update(at: targetMachinesURL) { doc in
                var cfg = doc.platformConfig(for: faberPlatform)
                let currentSelected = doc.selectedMachine(for: faberPlatform)
                let nextHost: String?
                if let host {
                    let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty || trimmed == "local" || trimmed == "none" {
                        nextHost = nil
                    } else {
                        nextHost = try SSHConnectionSpec.parse(trimmed).canonicalHostString
                    }
                } else {
                    nextHost = currentSelected?.host
                }
                let nextTransport = transport ?? ((nextHost != nil) ? .ssh : (cfg.activeMode == .localVM ? .vm : .local))
                if let device {
                    cfg.device = device.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                }
                if let vmName {
                    cfg.provision.vmName = vmName.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                }
                switch nextTransport {
                case .ssh:
                    if let nextHost {
                        let machineID: String
                        if let idx = doc.machines.firstIndex(where: { $0.kind == .lanSSH && $0.host == nextHost }) {
                            if !doc.machines[idx].platforms.contains(faberPlatform) {
                                doc.machines[idx].platforms.append(faberPlatform)
                            }
                            if let vmName { doc.machines[idx].vmName = vmName.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
                            if let enabled { doc.machines[idx].enabled = enabled } else { doc.machines[idx].enabled = true }
                            if let notes { doc.machines[idx].notes = notes }
                            if let lastPairedAt { doc.machines[idx].lastPairedAt = lastPairedAt }
                            if let remoteOS { doc.machines[idx].remoteOS = remoteOS }
                            if let helperVersion {
                                doc.machines[idx].helperVersion = helperVersion
                                doc.machines[idx].warmHelperInstalled = true
                                doc.machines[idx].warmHelperStatus = "v\(helperVersion)"
                            }
                            machineID = doc.machines[idx].id
                        } else {
                            machineID = MachinesRegistry.sanitizedMachineID(from: nextHost, existing: Set(doc.machines.map(\.id)))
                            doc.machines.append(MachineEntry(
                                id: machineID,
                                name: nextHost,
                                kind: .lanSSH,
                                platforms: [faberPlatform],
                                host: nextHost,
                                transport: "ssh",
                                vmName: vmName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                                warmHelperInstalled: helperVersion != nil,
                                warmHelperStatus: helperVersion.map { "v\($0)" },
                                helperVersion: helperVersion,
                                remoteOS: remoteOS,
                                lastPairedAt: lastPairedAt,
                                enabled: enabled ?? true,
                                notes: notes
                            ))
                        }
                        if !(preserveLocalNative && cfg.activeMode == .localNative) {
                            cfg.activeMode = (enabled ?? true) ? .lanSSH : MachineConnectionMode.defaultMode(for: faberPlatform)
                            cfg.selectedMachineId = machineID
                        }
                    } else {
                        cfg.activeMode = MachineConnectionMode.defaultMode(for: faberPlatform)
                        cfg.selectedMachineId = nil
                    }
                case .vm:
                    cfg.activeMode = .localVM
                    let resolvedVM = cfg.provision.vmName ?? MachineProvisionSettings.defaultSettings(for: faberPlatform).vmName ?? "faber-\(faberPlatform.rawValue)"
                    cfg.provision.vmName = resolvedVM
                    if let idx = doc.machines.firstIndex(where: { $0.kind == .localVM && $0.vmName == resolvedVM }) {
                        if let enabled { doc.machines[idx].enabled = enabled }
                        if let notes { doc.machines[idx].notes = notes }
                        cfg.selectedMachineId = doc.machines[idx].id
                    } else {
                        let newID = MachinesRegistry.sanitizedMachineID(from: resolvedVM, existing: Set(doc.machines.map(\.id)))
                        doc.machines.append(MachineEntry(
                            id: newID,
                            name: "Local \(faberPlatform.rawValue.capitalized) VM",
                            kind: .localVM,
                            platforms: [faberPlatform],
                            transport: faberPlatform == .macos ? "tart" : (faberPlatform == .windows ? "qemu" : "lima"),
                            vmName: resolvedVM,
                            enabled: enabled ?? true,
                            notes: notes
                        ))
                        cfg.selectedMachineId = newID
                    }
                case .local:
                    cfg.activeMode = .localNative
                    cfg.selectedMachineId = nil
                }
                doc.platforms[faberPlatform.rawValue] = cfg
            }
            return updated.toRunnerProfileRegistry(sourceURL: targetMachinesURL)
        }
        let store = atomicStore(for: resolvedURL)
        return try store.withLock(exclusive: true) {
            let existing: RunnerProfileRegistry
            if let data = try? store.readDataUnlocked(),
               let parsed = try? registryFromData(data, resolvedURL: resolvedURL) {
                existing = parsed
            } else if resolvedURL == env.runnersConfigURL.standardizedFileURL,
                      let legacy = env.legacyRunnersConfigURL,
                      let legacyData = try? atomicStore(for: legacy).readDataUnlocked(),
                      let parsedLegacy = try? registryFromData(legacyData, resolvedURL: legacy) {
                existing = parsedLegacy
            } else {
                existing = RunnerProfileRegistry(
                    configURL: resolvedURL,
                    configExists: false,
                    source: "default",
                    profiles: defaultProfiles,
                    configuredPlatforms: []
                )
            }

            var runnersMap: [String: RunnerProfileEntry] = [:]
            for p in LivePlatform.allCases {
                let base = existing.profile(for: p)
                runnersMap[p.rawValue] = RunnerProfileEntry(
                    transport: base.transport,
                    host: base.host,
                    vmName: base.vmName,
                    device: base.device,
                    enabled: base.enabled,
                    notes: base.notes,
                    goldenCache: base.goldenCache,
                    goldenSHA256: base.goldenSHA256,
                    lastPairedAt: base.lastPairedAt,
                    remoteOS: base.remoteOS,
                    helperVersion: base.helperVersion
                )
            }

            let current = existing.profile(for: platform)
            if preserveLocalNative && current.transport == .local && ![.macos, .windows, .linux].contains(platform) {
                return existing
            }
            let nextHost: String?
            if let host {
                let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed == "local" || trimmed == "none" {
                    nextHost = nil
                } else {
                    nextHost = try SSHConnectionSpec.parse(trimmed).canonicalHostString
                }
            } else {
                nextHost = current.host
            }

            let nextTransport = transport ?? ((nextHost != nil) ? .ssh : current.transport)
            let nextVM = vmName.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty } ?? current.vmName
            let nextDevice = device.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty } ?? current.device
            let nextEnabled = enabled ?? current.enabled
            let nextNotes = notes ?? current.notes

            runnersMap[platform.rawValue] = RunnerProfileEntry(
                transport: nextTransport,
                host: nextHost,
                vmName: nextVM,
                device: nextDevice,
                enabled: nextEnabled,
                notes: nextNotes,
                goldenCache: current.goldenCache,
                goldenSHA256: current.goldenSHA256,
                lastPairedAt: lastPairedAt ?? current.lastPairedAt,
                remoteOS: remoteOS ?? current.remoteOS,
                helperVersion: helperVersion ?? current.helperVersion
            )

            let nextDoc = RunnerProfilesDocument(schemaVersion: "1.0", runners: runnersMap)
            try store.writeUnlocked(nextDoc)
            return try registryFromData(store.encode(nextDoc), resolvedURL: resolvedURL)
        }
    }

    /// Returns the resolved `RunnerProfile` for a platform.
    public func profile(for platform: LivePlatform) -> RunnerProfile {
        profiles[platform] ?? RunnerProfileRegistry.defaultProfiles[platform] ?? RunnerProfile(
            platform: platform,
            transport: .local,
            enabled: true
        )
    }

    /// Resolves the effective SSH host for a platform:
    /// 1. Non-empty explicit `--host` always wins (`"local"` explicitly forces local execution and returns `nil`).
    /// 2. Empty or whitespace-only `explicitHost` is treated identically to `nil` and falls back to `runners.json`.
    /// 3. Otherwise, if the configured profile is enabled with `.ssh` transport and a non-empty host, returns it.
    /// 4. Otherwise returns `nil` (local / VM transport).
    public func resolvedHost(for platform: LivePlatform, explicitHost: String?) throws -> String? {
        let prof = profile(for: platform)
        let explicit = explicitHost?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let stored = prof.host?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch faber_runner_source_v1(!explicit.isEmpty, explicit == "local", prof.enabled,
                                      prof.transport == .ssh, !stored.isEmpty && stored != "local") {
        case 1: return try SSHConnectionSpec.parse(explicit).canonicalHostString
        case 2: return try SSHConnectionSpec.parse(stored).canonicalHostString
        default: return nil
        }
    }

    /// Resolves the effective device identifier for a platform (explicit `--device` overrides profile default).
    public func resolvedDevice(for platform: LivePlatform, explicitDevice: String?) throws -> String? {
        let prof = profile(for: platform)
        let explicit = explicitDevice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let stored = prof.device?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch faber_runner_source_v1(!explicit.isEmpty, false, prof.enabled, true, !stored.isEmpty) {
        case 1: return try RuntimeInputSanitizer.validateDeviceIdentifier(explicit)
        case 2: return try RuntimeInputSanitizer.validateDeviceIdentifier(stored)
        default: return nil
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
