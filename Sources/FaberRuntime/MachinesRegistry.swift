import Darwin
import FaberProtocol
import Foundation

// MARK: - Centralized ~/.faber/machines.json Registry

/// Single source of truth for platform connection modes, local VMs, LAN SSH machines,
/// and provisioning parameters (`<dataDir>/machines.json`, mode `0o600`).
public struct MachinesRegistry: Equatable, Sendable {
    public let configURL: URL
    public let configExists: Bool
    public let source: String
    public let migratedFrom: String?
    public let document: MachinesConfigDocument

    /// Default path routed strictly through `FaberEnvironment.current.machinesConfigURL`.
    public static var defaultConfigURL: URL {
        FaberEnvironment.current.machinesConfigURL
    }

    /// Returns `true` when `RunnerProfileRegistry` default-path reads/writes should route to `machines.json`.
    /// When a caller explicitly sets `FABER_RUNNERS_CONFIG_PATH` (without `FABER_MACHINES_CONFIG_PATH`),
    /// legacy `runners.json` overrides stay honored cleanly for backwards compatibility.
    public static func usesMachinesStoreForDefaultRunnersPath(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        let explicitRunners = environment["FABER_RUNNERS_CONFIG_PATH"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitMachines = environment["FABER_MACHINES_CONFIG_PATH"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let explicitMachines, !explicitMachines.isEmpty {
            return true
        }
        if let explicitRunners, !explicitRunners.isEmpty {
            return false
        }
        return true
    }

    public init(
        configURL: URL = MachinesRegistry.defaultConfigURL,
        configExists: Bool = false,
        source: String = "default",
        migratedFrom: String? = nil,
        document: MachinesConfigDocument = .defaultDocument()
    ) {
        self.configURL = configURL.standardizedFileURL
        self.configExists = configExists
        self.source = source
        self.migratedFrom = migratedFrom
        self.document = document
    }

    private static func atomicStore(for configURL: URL) -> AtomicLockedJSONStore<MachinesConfigDocument> {
        AtomicLockedJSONStore<MachinesConfigDocument>(
            fileURL: configURL.standardizedFileURL,
            mode: 0o600,
            directoryMode: 0o700,
            withoutEscapingSlashes: true
        )
    }

    private static func legacyRunnersStore(for url: URL) -> AtomicLockedJSONStore<RunnerProfilesDocument> {
        AtomicLockedJSONStore<RunnerProfilesDocument>(
            fileURL: url.standardizedFileURL,
            mode: 0o600,
            directoryMode: 0o700,
            withoutEscapingSlashes: true
        )
    }

    private static func defaultLegacyCandidates(for configURL: URL) -> [URL] {
        let env = FaberEnvironment.current
        let resolved = configURL.standardizedFileURL
        var raw: [URL] = []
        if resolved == env.machinesConfigURL.standardizedFileURL {
            raw.append(env.runnersConfigURL)
            raw.append(env.dataDir.appendingPathComponent("runners.json", isDirectory: false))
            if let legacy = env.legacyRunnersConfigURL {
                raw.append(legacy)
            }
        } else {
            let parent = resolved.deletingLastPathComponent()
            raw.append(parent.appendingPathComponent("runners.json", isDirectory: false))
            raw.append(parent.appendingPathComponent("config/runners.json", isDirectory: false))
        }
        var seen: Set<String> = []
        return raw.compactMap { candidate in
            let std = candidate.standardizedFileURL
            guard std != resolved, seen.insert(std.path).inserted else { return nil }
            return std
        }
    }

    private static func timestamp() -> String {
        ISO8601DateFormatter().string(from: Date())
    }

    private static func normalizedDocument(_ raw: MachinesConfigDocument) -> MachinesConfigDocument {
        var doc = raw
        if doc.schemaVersion <= 0 {
            doc.schemaVersion = MachinesConfigDocument.currentSchemaVersion
        }
        for platform in FaberPlatform.allCases {
            if doc.platforms[platform.rawValue] == nil {
                doc.platforms[platform.rawValue] = MachinePlatformConfig.defaultConfig(for: platform)
            }
        }
        return doc
    }

    private static func validateDocument(_ doc: MachinesConfigDocument, at url: URL) throws {
        guard doc.schemaVersion == MachinesConfigDocument.currentSchemaVersion else {
            throw LiveRuntimeError.ioFailed(
                "Unsupported machines.json schemaVersion \(doc.schemaVersion) at '\(url.path)' (expected \(MachinesConfigDocument.currentSchemaVersion))."
            )
        }
        for (rawKey, cfg) in doc.platforms {
            guard let platform = FaberPlatform(rawValue: rawKey) else { continue }
            if cfg.activeMode == .hostWindowOptIn && platform != .macos {
                throw LiveRuntimeError.ioFailed(
                    "Invalid activeMode 'host_window_opt_in' for platform '\(rawKey)' at '\(url.path)' (only permitted on macos)."
                )
            }
        }
    }

    // MARK: - Loading & One-Time Seamless Migration

    /// Strictly loads `machines.json`. When missing, automatically migrates from legacy `runners.json`
    /// if present (leaving the legacy file untouched read-only) and persists mode `0o600`.
    public static func load(
        from configURL: URL = defaultConfigURL,
        legacyRunnersURLs: [URL]? = nil,
        migrateIfMissing: Bool = true
    ) throws -> MachinesRegistry {
        let resolvedURL = configURL.standardizedFileURL
        let store = atomicStore(for: resolvedURL)
        let fm = FileManager.default

        let existingData: Data?
        do {
            existingData = try store.withLock(exclusive: false) {
                try store.readDataUnlocked()
            }
        } catch {
            throw LiveRuntimeError.ioFailed("Failed to read machines config at '\(resolvedURL.path)': \(error.localizedDescription)")
        }

        if let existingData {
            let decoded: MachinesConfigDocument
            do {
                decoded = try JSONDecoder().decode(MachinesConfigDocument.self, from: existingData)
            } catch {
                throw LiveRuntimeError.ioFailed("Invalid machines.json at '\(resolvedURL.path)': \(error.localizedDescription)")
            }
            try validateDocument(decoded, at: resolvedURL)
            return MachinesRegistry(
                configURL: resolvedURL,
                configExists: true,
                source: "file",
                migratedFrom: nil,
                document: normalizedDocument(decoded)
            )
        }

        // One-time seamless migration from legacy runners.json candidates.
        let candidates = (legacyRunnersURLs ?? defaultLegacyCandidates(for: resolvedURL))
            .map(\.standardizedFileURL)
        for legacyURL in candidates where fm.fileExists(atPath: legacyURL.path) {
            let legacyData: Data?
            do {
                let ls = legacyRunnersStore(for: legacyURL)
                legacyData = try ls.withLock(exclusive: false) {
                    try ls.readDataUnlocked()
                }
            } catch {
                throw LiveRuntimeError.ioFailed("Failed to read legacy runners.json at '\(legacyURL.path)': \(error.localizedDescription)")
            }
            guard let legacyData else { continue }
            let legacyDoc: RunnerProfilesDocument
            do {
                legacyDoc = try JSONDecoder().decode(RunnerProfilesDocument.self, from: legacyData)
            } catch {
                throw LiveRuntimeError.ioFailed("Invalid legacy runners.json at '\(legacyURL.path)': \(error.localizedDescription)")
            }
            let migrated = try migrateDocument(from: legacyDoc, now: timestamp())
            if migrateIfMissing {
                let saved: MachinesRegistry
                do {
                    saved = try store.withLock(exclusive: true) {
                        if let raceData = try store.readDataUnlocked() {
                            let raceDoc = try JSONDecoder().decode(MachinesConfigDocument.self, from: raceData)
                            try validateDocument(raceDoc, at: resolvedURL)
                            return MachinesRegistry(
                                configURL: resolvedURL,
                                configExists: true,
                                source: "file",
                                migratedFrom: nil,
                                document: normalizedDocument(raceDoc)
                            )
                        }
                        try store.writeUnlocked(migrated)
                        return MachinesRegistry(
                            configURL: resolvedURL,
                            configExists: true,
                            source: "migrated",
                            migratedFrom: legacyURL.path,
                            document: migrated
                        )
                    }
                } catch {
                    throw LiveRuntimeError.ioFailed("Failed to persist migrated machines.json at '\(resolvedURL.path)': \(error.localizedDescription)")
                }
                return saved
            }
            return MachinesRegistry(
                configURL: resolvedURL,
                configExists: false,
                source: "migrated-preview",
                migratedFrom: legacyURL.path,
                document: migrated
            )
        }

        return MachinesRegistry(
            configURL: resolvedURL,
            configExists: false,
            source: "default",
            migratedFrom: nil,
            document: .defaultDocument()
        )
    }

    public static func loadOrDefault(from configURL: URL = defaultConfigURL) -> MachinesRegistry {
        (try? load(from: configURL)) ?? MachinesRegistry(
            configURL: configURL,
            configExists: FileManager.default.fileExists(atPath: configURL.path),
            source: "default",
            migratedFrom: nil,
            document: .defaultDocument()
        )
    }

    /// Converts a legacy `RunnerProfilesDocument` into `MachinesConfigDocument` without losing any entry.
    public static func migrateDocument(
        from legacy: RunnerProfilesDocument,
        now: String = ISO8601DateFormatter().string(from: Date())
    ) throws -> MachinesConfigDocument {
        var doc = MachinesConfigDocument.defaultDocument(now: now)
        var sshIndexByHost: [String: Int] = [:]

        // Deterministic platform ordering for stable migrated output.
        let orderedKeys = legacy.runners.keys.sorted()
        for rawKey in orderedKeys {
            guard let entry = legacy.runners[rawKey],
                  let live = LivePlatform.parse(rawKey),
                  let platform = FaberPlatform(rawValue: live.rawValue) else {
                continue
            }

            var pCfg = doc.platformConfig(for: platform)
            let cleanedVM = entry.vmName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let cleanedDevice = entry.device?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let cleanedGolden = entry.goldenCache?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let cleanedSHA = entry.goldenSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().nilIfEmpty

            pCfg.device = cleanedDevice
            if let cleanedVM { pCfg.provision.vmName = cleanedVM }
            if let cleanedGolden { pCfg.provision.goldenCachePath = cleanedGolden }
            if let cleanedSHA { pCfg.provision.goldenSHA256 = cleanedSHA }

            let rawHost = entry.host?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isSSHHost = !rawHost.isEmpty && rawHost != "local"
            if entry.transport == .ssh, isSSHHost {
                let canonicalHost = try SSHConnectionSpec.parse(rawHost).canonicalHostString
                if cleanedGolden != nil {
                    pCfg.provision.goldenCacheHost = canonicalHost
                }
                let isEnabled = entry.enabled ?? true
                if let idx = sshIndexByHost[canonicalHost] {
                    if !doc.machines[idx].platforms.contains(platform) {
                        doc.machines[idx].platforms.append(platform)
                    }
                    if doc.machines[idx].vmName == nil, let cleanedVM {
                        doc.machines[idx].vmName = cleanedVM
                    }
                    if doc.machines[idx].helperVersion == nil, let ver = entry.helperVersion {
                        doc.machines[idx].helperVersion = ver
                        doc.machines[idx].warmHelperInstalled = true
                        doc.machines[idx].warmHelperStatus = "v\(ver)"
                    }
                    pCfg.selectedMachineId = doc.machines[idx].id
                } else {
                    let machineID = sanitizedMachineID(from: canonicalHost, existing: Set(doc.machines.map(\.id)))
                    let helperVer = entry.helperVersion?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                    let machine = MachineEntry(
                        id: machineID,
                        name: canonicalHost,
                        kind: .lanSSH,
                        platforms: [platform],
                        host: canonicalHost,
                        transport: "ssh",
                        vmName: cleanedVM,
                        warmHelperInstalled: helperVer != nil,
                        warmHelperStatus: helperVer.map { "v\($0)" },
                        helperVersion: helperVer,
                        remoteOS: entry.remoteOS,
                        lastPairedAt: entry.lastPairedAt,
                        enabled: isEnabled,
                        notes: entry.notes
                    )
                    sshIndexByHost[canonicalHost] = doc.machines.count
                    doc.machines.append(machine)
                    pCfg.selectedMachineId = machineID
                }
                pCfg.activeMode = isEnabled ? .lanSSH : MachineConnectionMode.defaultMode(for: platform)
            } else if entry.transport == .vm {
                pCfg.activeMode = .localVM
                let vmName = cleanedVM ?? pCfg.provision.vmName ?? "faber-\(platform.rawValue)"
                pCfg.provision.vmName = vmName
                let vmID = sanitizedMachineID(from: vmName, existing: [])
                if let existingIdx = doc.machines.firstIndex(where: { $0.id == vmID }) {
                    doc.machines[existingIdx].vmName = vmName
                    if let notes = entry.notes?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
                        doc.machines[existingIdx].notes = notes
                    }
                    doc.machines[existingIdx].enabled = entry.enabled ?? true
                } else {
                    doc.machines.append(MachineEntry(
                        id: vmID,
                        name: vmName,
                        kind: .localVM,
                        platforms: [platform],
                        transport: defaultVMTransport(for: platform),
                        vmName: vmName,
                        enabled: entry.enabled ?? true,
                        notes: entry.notes
                    ))
                }
                pCfg.selectedMachineId = vmID
            } else {
                pCfg.activeMode = .localNative
                pCfg.selectedMachineId = nil
            }

            doc.platforms[platform.rawValue] = pCfg
        }

        return doc
    }

    // MARK: - Persistence & Mutations

    public static func saveDocument(
        _ document: MachinesConfigDocument,
        to configURL: URL = defaultConfigURL
    ) throws {
        let resolvedURL = configURL.standardizedFileURL
        try validateDocument(document, at: resolvedURL)
        var stamped = normalizedDocument(document)
        stamped.updatedAt = timestamp()
        do {
            try atomicStore(for: resolvedURL).save(stamped)
        } catch {
            throw LiveRuntimeError.ioFailed("Failed to save machines.json at '\(resolvedURL.path)': \(error.localizedDescription)")
        }
    }

    @discardableResult
    public static func update(
        at configURL: URL = defaultConfigURL,
        legacyRunnersURLs: [URL]? = nil,
        _ mutate: (inout MachinesConfigDocument) throws -> Void
    ) throws -> MachinesRegistry {
        let resolvedURL = configURL.standardizedFileURL
        let store = atomicStore(for: resolvedURL)
        return try store.withLock(exclusive: true) {
            var doc: MachinesConfigDocument
            if let existingData = try store.readDataUnlocked() {
                do {
                    doc = normalizedDocument(try JSONDecoder().decode(MachinesConfigDocument.self, from: existingData))
                } catch {
                    throw LiveRuntimeError.ioFailed("Invalid machines.json at '\(resolvedURL.path)': \(error.localizedDescription)")
                }
            } else {
                doc = try loadUnlockedLegacyOrDefault(
                    for: resolvedURL,
                    legacyRunnersURLs: legacyRunnersURLs
                )
            }
            try mutate(&doc)
            doc.updatedAt = timestamp()
            doc = normalizedDocument(doc)
            try validateDocument(doc, at: resolvedURL)
            try store.writeUnlocked(doc)
            return MachinesRegistry(
                configURL: resolvedURL,
                configExists: true,
                source: "file",
                migratedFrom: nil,
                document: doc
            )
        }
    }

    private static func loadUnlockedLegacyOrDefault(
        for resolvedURL: URL,
        legacyRunnersURLs: [URL]?
    ) throws -> MachinesConfigDocument {
        let fm = FileManager.default
        let candidates = (legacyRunnersURLs ?? defaultLegacyCandidates(for: resolvedURL))
            .map(\.standardizedFileURL)
        for legacyURL in candidates where fm.fileExists(atPath: legacyURL.path) {
            let ls = legacyRunnersStore(for: legacyURL)
            if let legacyData = try ls.withLock(exclusive: false, { try ls.readDataUnlocked() }) {
                let legacyDoc = try JSONDecoder().decode(RunnerProfilesDocument.self, from: legacyData)
                return try migrateDocument(from: legacyDoc, now: timestamp())
            }
        }
        return .defaultDocument(now: timestamp())
    }

    /// Switches a platform's active connection mode and persists atomically to `machines.json`.
    @discardableResult
    public static func usePlatformMode(
        platform: FaberPlatform,
        mode: MachineConnectionMode,
        host: String? = nil,
        vmName: String? = nil,
        machineId: String? = nil,
        device: String? = nil,
        at configURL: URL = defaultConfigURL
    ) throws -> MachinesRegistry {
        guard MachineConnectionMode.allowedModes(for: platform).contains(mode) else {
            let allowed = MachineConnectionMode.allowedModes(for: platform).map(\.rawValue).joined(separator: ", ")
            throw LiveRuntimeError.ioFailed(
                "Mode '\(mode.rawValue)' is not allowed for platform '\(platform.rawValue)'. Allowed: \(allowed)."
            )
        }

        let cleanedHost: String? = try {
            guard let host else { return nil }
            let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "local", trimmed != "none" else { return nil }
            return try SSHConnectionSpec.parse(trimmed).canonicalHostString
        }()
        let cleanedVM = vmName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let cleanedID = machineId?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let cleanedDevice = device?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty

        return try update(at: configURL) { doc in
            var cfg = doc.platformConfig(for: platform)
            cfg.activeMode = mode
            if let cleanedDevice { cfg.device = cleanedDevice }

            switch mode {
            case .lanSSH:
                if let cleanedID, let idx = doc.machines.firstIndex(where: { $0.id == cleanedID }) {
                    guard doc.machines[idx].kind == .lanSSH else {
                        throw LiveRuntimeError.ioFailed("Machine '\(cleanedID)' is not a LAN SSH machine.")
                    }
                    if !doc.machines[idx].platforms.contains(platform) {
                        doc.machines[idx].platforms.append(platform)
                    }
                    if let cleanedVM { doc.machines[idx].vmName = cleanedVM; cfg.provision.vmName = cleanedVM }
                    doc.machines[idx].enabled = true
                    cfg.selectedMachineId = doc.machines[idx].id
                } else if let cleanedHost {
                    if let idx = doc.machines.firstIndex(where: { $0.kind == .lanSSH && $0.host == cleanedHost }) {
                        if !doc.machines[idx].platforms.contains(platform) {
                            doc.machines[idx].platforms.append(platform)
                        }
                        if let cleanedVM { doc.machines[idx].vmName = cleanedVM; cfg.provision.vmName = cleanedVM }
                        doc.machines[idx].enabled = true
                        cfg.selectedMachineId = doc.machines[idx].id
                    } else {
                        let newID = sanitizedMachineID(from: cleanedHost, existing: Set(doc.machines.map(\.id)))
                        doc.machines.append(MachineEntry(
                            id: newID,
                            name: cleanedHost,
                            kind: .lanSSH,
                            platforms: [platform],
                            host: cleanedHost,
                            transport: "ssh",
                            vmName: cleanedVM,
                            enabled: true
                        ))
                        if let cleanedVM { cfg.provision.vmName = cleanedVM }
                        cfg.selectedMachineId = newID
                    }
                } else if let existing = doc.machines.first(where: { $0.kind == .lanSSH && $0.enabled && $0.platforms.contains(platform) }) {
                    cfg.selectedMachineId = existing.id
                } else {
                    throw LiveRuntimeError.ioFailed(
                        "Switching '\(platform.rawValue)' to lan_ssh requires --host <alias> or an existing LAN machine for \(platform.rawValue)."
                    )
                }

            case .localVM:
                let resolvedVM = cleanedVM ?? cfg.provision.vmName ?? MachineProvisionSettings.defaultSettings(for: platform).vmName ?? "faber-\(platform.rawValue)"
                cfg.provision.vmName = resolvedVM
                if let cleanedID, let idx = doc.machines.firstIndex(where: { $0.id == cleanedID && $0.kind == .localVM }) {
                    doc.machines[idx].vmName = resolvedVM
                    if !doc.machines[idx].platforms.contains(platform) {
                        doc.machines[idx].platforms.append(platform)
                    }
                    doc.machines[idx].enabled = true
                    cfg.selectedMachineId = doc.machines[idx].id
                } else if let idx = doc.machines.firstIndex(where: { $0.kind == .localVM && $0.vmName == resolvedVM }) {
                    if !doc.machines[idx].platforms.contains(platform) {
                        doc.machines[idx].platforms.append(platform)
                    }
                    doc.machines[idx].enabled = true
                    cfg.selectedMachineId = doc.machines[idx].id
                } else {
                    let newID = sanitizedMachineID(from: resolvedVM, existing: Set(doc.machines.map(\.id)))
                    doc.machines.append(MachineEntry(
                        id: newID,
                        name: "Local \(platform.rawValue.capitalized) VM",
                        kind: .localVM,
                        platforms: [platform],
                        transport: defaultVMTransport(for: platform),
                        vmName: resolvedVM,
                        enabled: true
                    ))
                    cfg.selectedMachineId = newID
                }

            case .localNative:
                if let cleanedID, let match = doc.machines.first(where: { $0.id == cleanedID && ($0.kind == .localSimulator || $0.kind == .localBrowser) }) {
                    cfg.selectedMachineId = match.id
                } else {
                    cfg.selectedMachineId = nil
                }

            case .hostWindowOptIn:
                cfg.selectedMachineId = nil
            }

            doc.platforms[platform.rawValue] = cfg
        }
    }

    /// Adds or replaces a machine entry in `machines.json`, enforcing ID, host, and Keychain-ref safety.
    @discardableResult
    public static func addMachine(
        _ rawEntry: MachineEntry,
        setActiveForPlatforms: Bool = false,
        imageRef: String? = nil,
        virtioDriversPath: String? = nil,
        at configURL: URL = defaultConfigURL
    ) throws -> MachinesRegistry {
        let validID = try validateMachineID(rawEntry.id)
        var entry = rawEntry
        entry.id = validID
        entry.name = rawEntry.name.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? validID
        entry.vmName = rawEntry.vmName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        entry.notes = rawEntry.notes?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        entry.vncKeychainRef = try validateKeychainRef(rawEntry.vncKeychainRef)
        if let port = entry.vncPort, !(1...65535).contains(port) {
            throw LiveRuntimeError.ioFailed("Invalid vncPort \(port): must be in 1...65535.")
        }
        guard !entry.platforms.isEmpty else {
            throw LiveRuntimeError.ioFailed("Machine '\(validID)' must declare at least one platform.")
        }
        if entry.kind == .lanSSH {
            guard let rawHost = entry.host?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawHost.isEmpty, rawHost != "local" else {
                throw LiveRuntimeError.ioFailed("LAN SSH machine '\(validID)' requires a valid --host alias.")
            }
            entry.host = try SSHConnectionSpec.parse(rawHost).canonicalHostString
            entry.transport = entry.transport ?? "ssh"
        } else {
            entry.host = nil
            if entry.transport == nil {
                entry.transport = entry.kind == .localVM
                    ? defaultVMTransport(for: entry.platforms[0])
                    : (entry.kind == .localBrowser ? "playwright" : "local")
            }
            if entry.kind == .localVM && entry.vmName == nil {
                entry.vmName = validID
            }
        }

        return try update(at: configURL) { doc in
            if let existingIdx = doc.machines.firstIndex(where: { $0.id == validID }) {
                doc.machines[existingIdx] = entry
            } else {
                doc.machines.append(entry)
            }
            for platform in entry.platforms {
                var cfg = doc.platformConfig(for: platform)
                if let imageRef = imageRef?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
                    cfg.provision.imageRef = imageRef
                }
                if let virtio = virtioDriversPath?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
                    cfg.provision.virtioDriversPath = virtio
                }
                if setActiveForPlatforms {
                    cfg.selectedMachineId = validID
                    switch entry.kind {
                    case .lanSSH:
                        cfg.activeMode = .lanSSH
                    case .localVM:
                        cfg.activeMode = .localVM
                        if let vm = entry.vmName { cfg.provision.vmName = vm }
                    case .localSimulator, .localBrowser:
                        cfg.activeMode = .localNative
                    }
                }
                doc.platforms[platform.rawValue] = cfg
            }
        }
    }

    /// Removes a machine entry by ID, safely resetting any platform that selected it to its local default.
    @discardableResult
    public static func removeMachine(
        id: String,
        at configURL: URL = defaultConfigURL
    ) throws -> MachinesRegistry {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LiveRuntimeError.ioFailed("Machine id cannot be empty.")
        }
        return try update(at: configURL) { doc in
            guard let idx = doc.machines.firstIndex(where: { $0.id == trimmed }) else {
                throw LiveRuntimeError.ioFailed("Machine '\(trimmed)' not found in machines.json.")
            }
            doc.machines.remove(at: idx)
            for platform in FaberPlatform.allCases {
                var cfg = doc.platformConfig(for: platform)
                if cfg.selectedMachineId == trimmed {
                    cfg.selectedMachineId = nil
                    if cfg.activeMode == .lanSSH || cfg.activeMode == .localVM {
                        cfg.activeMode = MachineConnectionMode.defaultMode(for: platform)
                    }
                    doc.platforms[platform.rawValue] = cfg
                }
            }
        }
    }

    /// Updates provisioning parameters for a single platform atomically.
    @discardableResult
    public static func updateProvision(
        platform: FaberPlatform,
        patch: MachineProvisionPatch,
        at configURL: URL = defaultConfigURL
    ) throws -> MachinesRegistry {
        if let sha = patch.goldenSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !sha.isEmpty {
            guard sha.count == 64 && sha.allSatisfy({ $0.isHexDigit }) else {
                throw LiveRuntimeError.ioFailed("Invalid goldenSHA256: expected 64 lowercase hexadecimal characters.")
            }
        }
        if let cpu = patch.cpuCores, !(1...128).contains(cpu) {
            throw LiveRuntimeError.ioFailed("Invalid cpuCores \(cpu): expected 1...128.")
        }
        if let mem = patch.memoryGB, !(1...512).contains(mem) {
            throw LiveRuntimeError.ioFailed("Invalid memoryGB \(mem): expected 1...512.")
        }
        if let disk = patch.diskGB, !(4...4096).contains(disk) {
            throw LiveRuntimeError.ioFailed("Invalid diskGB \(disk): expected 4...4096.")
        }
        let validatedGoldenHost: String? = try {
            guard let raw = patch.goldenCacheHost?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            if raw.isEmpty { return "" }
            return try SSHConnectionSpec.parse(raw).canonicalHostString
        }()

        return try update(at: configURL) { doc in
            var cfg = doc.platformConfig(for: platform)
            if let vm = patch.vmName { cfg.provision.vmName = vm.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
            if let img = patch.imageRef { cfg.provision.imageRef = img.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
            if let gh = validatedGoldenHost { cfg.provision.goldenCacheHost = gh.nilIfEmpty }
            if let gp = patch.goldenCachePath { cfg.provision.goldenCachePath = gp.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
            if let sha = patch.goldenSHA256 { cfg.provision.goldenSHA256 = sha.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().nilIfEmpty }
            if let v = patch.virtioDriversPath { cfg.provision.virtioDriversPath = v.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
            if let cpu = patch.cpuCores { cfg.provision.cpuCores = cpu }
            if let mem = patch.memoryGB { cfg.provision.memoryGB = mem }
            if let disk = patch.diskGB { cfg.provision.diskGB = disk }
            if let auto = patch.autoPullFromLAN { cfg.provision.autoPullFromLAN = auto }
            if let lp = patch.lastProvisionedAt { cfg.provision.lastProvisionedAt = lp.nilIfEmpty }
            if let lv = patch.lastVerifiedAt { cfg.provision.lastVerifiedAt = lv.nilIfEmpty }
            if let ls = patch.lastVerifiedStatus { cfg.provision.lastVerifiedStatus = ls.nilIfEmpty }
            doc.platforms[platform.rawValue] = cfg
        }
    }

    // MARK: - Live Reachability / Capability Probe

    /// Probes a platform (`macos`, `windows`, etc.) or machine ID, persisting `lastTestedAt` + `lastTestStatus`.
    public static func testTarget(
        _ target: String,
        at configURL: URL = defaultConfigURL,
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        timeoutSeconds: Int = 5
    ) throws -> MachinesTestReport {
        let registry = try load(from: configURL)
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = timestamp()

        let resolvedPlatform = FaberPlatform(rawValue: trimmed.lowercased())
            ?? (trimmed.lowercased() == "harmonyos" ? .harmony : nil)
        let matchedMachine = registry.document.machine(id: trimmed)

        if let machine = matchedMachine, resolvedPlatform == nil {
            let result = probeMachineEntry(machine, executor: executor, timeoutSeconds: timeoutSeconds)
            _ = try? update(at: configURL) { doc in
                if let idx = doc.machines.firstIndex(where: { $0.id == machine.id }) {
                    doc.machines[idx].lastTestedAt = now
                    doc.machines[idx].lastTestStatus = result.status
                }
            }
            return MachinesTestReport(
                ok: result.ok,
                target: trimmed,
                platform: machine.platforms.first,
                machineId: machine.id,
                mode: machine.kind == .lanSSH ? .lanSSH : (machine.kind == .localVM ? .localVM : .localNative),
                host: machine.host,
                status: result.status,
                detail: result.detail,
                remediation: result.remediation,
                checkedAt: now,
                configPath: registry.configURL.path
            )
        }

        guard let platform = resolvedPlatform else {
            throw LiveRuntimeError.ioFailed("Unknown platform or machine id '\(trimmed)'.")
        }

        let pCfg = registry.document.platformConfig(for: platform)
        let selected = registry.document.selectedMachine(for: platform)
        let result: (ok: Bool, status: String, detail: String, remediation: String?, host: String?)

        switch pCfg.activeMode {
        case .lanSSH:
            if let selected, selected.kind == .lanSSH {
                let probe = probeMachineEntry(selected, executor: executor, timeoutSeconds: timeoutSeconds)
                result = (probe.ok, probe.status, probe.detail, probe.remediation, selected.host)
            } else {
                result = (
                    false,
                    "unconfigured",
                    "No LAN SSH machine is selected for \(platform.rawValue).",
                    "Run 'faber machines use \(platform.rawValue) --mode lan_ssh --host <alias>'.",
                    nil
                )
            }
        case .localVM:
            let probe = probeLocalVM(platform: platform, vmName: pCfg.provision.vmName ?? selected?.vmName, executor: executor)
            result = (probe.ok, probe.status, probe.detail, probe.remediation, "local")
        case .localNative:
            let probe = probeLocalNative(platform: platform, executor: executor)
            result = (probe.ok, probe.status, probe.detail, probe.remediation, "local")
        case .hostWindowOptIn:
            result = (
                true,
                "host_window_opt_in",
                "Host Window opt-in is enabled for macOS (controls active desktop windows per Decision #254 override).",
                "Switch back to local_vm or lan_ssh for isolated execution.",
                "local"
            )
        }

        _ = try? update(at: configURL) { doc in
            var cfg = doc.platformConfig(for: platform)
            cfg.provision.lastVerifiedAt = now
            cfg.provision.lastVerifiedStatus = result.status
            doc.platforms[platform.rawValue] = cfg
            if let selectedID = selected?.id,
               let idx = doc.machines.firstIndex(where: { $0.id == selectedID }) {
                doc.machines[idx].lastTestedAt = now
                doc.machines[idx].lastTestStatus = result.status
            }
        }

        return MachinesTestReport(
            ok: result.ok,
            target: trimmed,
            platform: platform,
            machineId: selected?.id,
            mode: pCfg.activeMode,
            host: result.host,
            status: result.status,
            detail: result.detail,
            remediation: result.remediation,
            checkedAt: now,
            configPath: registry.configURL.path
        )
    }

    private static func probeMachineEntry(
        _ machine: MachineEntry,
        executor: any RuntimeCommandExecutor,
        timeoutSeconds: Int
    ) -> (ok: Bool, status: String, detail: String, remediation: String?) {
        switch machine.kind {
        case .lanSSH:
            guard let rawHost = machine.host?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawHost.isEmpty else {
                return (false, "config_error", "LAN machine '\(machine.id)' is missing an SSH host.", "Edit or re-add '\(machine.id)' with --host <alias>.")
            }
            guard let conn = try? SSHConnectionSpec.parse(rawHost) else {
                return (false, "config_error", "Invalid SSH host '\(rawHost)'.", "Use a valid SSH alias, host, or user@host.")
            }
            let spec = SSHCommandBuilder.wrapRawCommand("echo FABER_OK", target: conn, connectTimeout: timeoutSeconds)
            do {
                let out = try executor.execute(spec)
                if out.exitCode == 0 {
                    return (true, "reachable", "SSH BatchMode probe succeeded on '\(conn.canonicalHostString)'.", nil)
                }
                let errLower = out.stderrString.lowercased()
                if errLower.contains("permission denied") || errLower.contains("publickey") {
                    return (false, "auth_failed", "SSH key authentication failed for '\(conn.canonicalHostString)'.", "Authorize your SSH key with ssh-copy-id \(conn.host).")
                }
                return (false, "unreachable", "SSH probe exited \(out.exitCode) for '\(conn.canonicalHostString)'.", "Verify host is awake, reachable, and allows BatchMode SSH.")
            } catch {
                return (false, "unreachable", "SSH probe failed for '\(conn.canonicalHostString)': \(error.localizedDescription)", "Verify SSH configuration and network connectivity.")
            }
        case .localVM:
            return probeLocalVM(platform: machine.platforms.first ?? .linux, vmName: machine.vmName ?? machine.id, executor: executor)
        case .localSimulator, .localBrowser:
            return probeLocalNative(platform: machine.platforms.first ?? .web, executor: executor)
        }
    }

    private static func probeLocalVM(
        platform: FaberPlatform,
        vmName: String?,
        executor: any RuntimeCommandExecutor
    ) -> (ok: Bool, status: String, detail: String, remediation: String?) {
        let fm = FileManager.default
        let resolvedVM = vmName ?? "faber-\(platform.rawValue)"
        switch platform {
        case .macos:
            guard let tartPath = findExecutable("tart") else {
                return (false, "missing_tool", "Tart hypervisor is not installed.", "Run 'brew install cirruslabs/cli/tart' or switch macOS to a LAN SSH Mac.")
            }
            let out = try? executor.execute(RuntimeCommandSpec(executable: tartPath, arguments: ["list", "--format", "json"]))
            let hasVM = out?.stdoutString.contains(resolvedVM) == true
            return hasVM
                ? (true, "ready", "Tart installed and VM '\(resolvedVM)' present.", nil)
                : (false, "needs_vm", "Tart installed, but VM '\(resolvedVM)' was not found.", "Run 'faber machines provision macos --execute' or 'faber vm setup macos'.")
        case .windows:
            guard findExecutable("qemu-system-aarch64") != nil else {
                return (false, "missing_tool", "QEMU ARM64 (qemu-system-aarch64) is not installed.", "Run 'brew install qemu' or switch Windows to a LAN SSH host.")
            }
            let vmDir = FaberEnvironment.current.vmRootDir.appendingPathComponent("windows/\(resolvedVM)")
            let exists = fm.fileExists(atPath: vmDir.path)
            return exists
                ? (true, "ready", "QEMU installed and VM workspace '\(resolvedVM)' present.", nil)
                : (false, "needs_vm", "QEMU installed, but VM '\(resolvedVM)' has not been provisioned.", "Run 'faber machines provision windows --dry-run' to plan setup.")
        case .linux:
            let hasLima = findExecutable("limactl") != nil
            let hasQemu = findExecutable("qemu-system-aarch64") != nil
            guard hasLima || hasQemu else {
                return (false, "missing_tool", "Neither Lima nor QEMU is installed.", "Run 'brew install lima qemu' or switch Linux to a LAN SSH host.")
            }
            let toolLabel = hasLima ? "Lima" : "QEMU"
            return (true, "tool_ready", "\(toolLabel) is available for '\(resolvedVM)'.", nil)
        default:
            return probeLocalNative(platform: platform, executor: executor)
        }
    }

    private static func probeLocalNative(
        platform: FaberPlatform,
        executor: any RuntimeCommandExecutor
    ) -> (ok: Bool, status: String, detail: String, remediation: String?) {
        switch platform {
        case .ios:
            guard let xcrun = findExecutable("xcrun") else {
                return (false, "missing_tool", "xcrun is not available.", "Install Xcode and run 'xcode-select --install'.")
            }
            let out = try? executor.execute(RuntimeCommandSpec(executable: xcrun, arguments: ["simctl", "list", "runtimes"]))
            return out?.exitCode == 0
                ? (true, "ready", "CoreSimulator (xcrun simctl) is available.", nil)
                : (false, "needs_setup", "CoreSimulator runtime probe failed.", "Open Xcode Settings -> Components and install an iOS runtime.")
        case .android:
            guard findExecutable("adb") != nil else {
                return (false, "missing_tool", "adb is not installed.", "Install Android SDK platform-tools or switch Android to a LAN SSH host.")
            }
            return (true, "ready", "Android adb tool is available locally.", nil)
        case .harmony:
            guard findExecutable("hdc") != nil else {
                return (false, "missing_tool", "HarmonyOS hdc is not installed.", "Install DevEco Studio SDK or switch HarmonyOS to a LAN SSH host.")
            }
            return (true, "ready", "HarmonyOS hdc tool is available locally.", nil)
        case .web:
            let hasNode = findExecutable("node") != nil
                || FileManager.default.isExecutableFile(atPath: FaberEnvironment.userLocalNodeBinary.path)
            return hasNode
                ? (true, "ready", "Local Node / Playwright runtime is available.", nil)
                : (false, "missing_tool", "Node.js is not found for local Playwright.", "Install Node.js or run 'faber target provision web'.")
        default:
            return (false, "missing_tool", "Local native check unavailable for \(platform.rawValue).", nil)
        }
    }

    private static func findExecutable(_ name: String) -> String? {
        let fm = FileManager.default
        var dirs: [String] = []
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            dirs.append(contentsOf: pathEnv.split(separator: ":").map(String.init))
        }
        dirs.append(contentsOf: [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            FaberEnvironment.userLocalBinDirectory.path,
            FaberEnvironment.userAndroidSDKDirectory.appendingPathComponent("platform-tools").path,
        ])
        for dir in dirs where !dir.isEmpty {
            let candidate = URL(fileURLWithPath: dir, isDirectory: true)
                .appendingPathComponent(name, isDirectory: false).path
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    // MARK: - Projection to RunnerProfileRegistry (Single Source of Truth)

    public func toRunnerProfileRegistry(sourceURL: URL? = nil) -> RunnerProfileRegistry {
        var merged = RunnerProfileRegistry.defaultProfiles
        var configured: Set<LivePlatform> = []

        for platform in FaberPlatform.allCases {
            guard let live = LivePlatform(rawValue: platform.rawValue) else { continue }
            let cfg = document.platformConfig(for: platform)
            let selected = document.selectedMachine(for: platform)

            let transport: RunnerTransport
            let host: String?
            let vmName: String?
            let enabled: Bool
            let notes: String?
            let lastPairedAt: String?
            let remoteOS: String?
            let helperVersion: String?

            switch cfg.activeMode {
            case .lanSSH:
                transport = .ssh
                host = selected?.host?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                vmName = cfg.provision.vmName ?? selected?.vmName
                enabled = (selected?.enabled ?? true) && (host != nil)
                notes = selected?.notes
                lastPairedAt = selected?.lastPairedAt
                remoteOS = selected?.remoteOS
                helperVersion = selected?.helperVersion
            case .localVM:
                transport = .vm
                host = nil
                vmName = cfg.provision.vmName ?? selected?.vmName
                enabled = selected?.enabled ?? true
                notes = selected?.notes
                lastPairedAt = nil
                remoteOS = nil
                helperVersion = nil
            case .localNative, .hostWindowOptIn:
                transport = .local
                host = nil
                vmName = cfg.provision.vmName
                enabled = true
                notes = cfg.activeMode == .hostWindowOptIn ? "Host Window opt-in enabled" : selected?.notes
                lastPairedAt = nil
                remoteOS = nil
                helperVersion = nil
            }

            merged[live] = RunnerProfile(
                platform: live,
                transport: transport,
                host: host,
                vmName: vmName,
                device: cfg.device,
                enabled: enabled,
                notes: notes,
                goldenCache: cfg.provision.goldenCachePath,
                goldenSHA256: cfg.provision.goldenSHA256,
                lastPairedAt: lastPairedAt,
                remoteOS: remoteOS,
                helperVersion: helperVersion
            )
            if configExists || document.platforms[platform.rawValue] != nil {
                configured.insert(live)
            }
        }

        return RunnerProfileRegistry(
            configURL: (sourceURL ?? configURL).standardizedFileURL,
            configExists: configExists,
            source: source,
            profiles: merged,
            configuredPlatforms: configured
        )
    }

    public func listReport() -> MachinesListReport {
        MachinesListReport(
            configPath: configURL.path,
            configExists: configExists,
            source: source,
            migratedFrom: migratedFrom,
            schemaVersion: document.schemaVersion,
            platforms: document.platforms,
            machines: document.machines
        )
    }

    // MARK: - Helpers

    private static func defaultVMTransport(for platform: FaberPlatform) -> String {
        switch platform {
        case .macos: "tart"
        case .windows: "qemu"
        case .linux: "lima"
        default: "local"
        }
    }

    private static func validateMachineID(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.contains(".."),
              trimmed.utf8.allSatisfy({ byte in
                  (byte >= 48 && byte <= 57) // 0-9
                      || (byte >= 65 && byte <= 90) // A-Z
                      || (byte >= 97 && byte <= 122) // a-z
                      || byte == 45 || byte == 95 || byte == 46 // - _ .
              }) else {
            throw LiveRuntimeError.ioFailed("Invalid machine id '\(raw)': use alphanumeric characters, '-', '_', or '.'.")
        }
        return trimmed
    }

    private static func validateKeychainRef(_ raw: String?) throws -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        guard trimmed.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }) else {
            throw LiveRuntimeError.ioFailed("Invalid vncKeychainRef: must be a Keychain account identifier without whitespace or control characters.")
        }
        return trimmed
    }

    public static func sanitizedMachineID(from raw: String, existing: Set<String>) -> String {
        let baseRaw = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "@", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let filtered = String(baseRaw.map { ch in
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == ".") {
                return ch
            }
            return "-"
        }).trimmingCharacters(in: CharacterSet(charactersIn: "-_."))
        let base = filtered.isEmpty ? "machine" : filtered
        if !existing.contains(base) { return base }
        var n = 2
        while existing.contains("\(base)-\(n)") { n += 1 }
        return "\(base)-\(n)"
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
