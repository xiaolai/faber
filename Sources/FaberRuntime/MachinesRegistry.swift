import Darwin
import FaberProtocol
import FaberRust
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

    private static func expectedMode(for kind: MachineKind) -> MachineConnectionMode {
        switch kind {
        case .localVM: .localVM
        case .lanSSH: .lanSSH
        case .localSimulator, .localBrowser: .localNative
        case .physicalDevice: .physicalDevice
        }
    }

    private static func validateMatrixCompatibility(
        kind: MachineKind,
        platforms: [FaberPlatform],
        deviceSerial: String?,
        deviceTransport: DeviceTransport?,
        linuxRemoteKind: LinuxRemoteKind?,
        webRemoteKind: WebRemoteKind?
    ) throws {
        let mode = expectedMode(for: kind)
        for platform in platforms {
            let allowed = faber_connection_matrix_eval_v1(FaberConnectionMatrixInput(
                op: 0,
                a0: platform.connectionMatrixCode,
                a1: mode.wireCode,
                a2: 0, a3: 0, a4: 0, a5: 0, a6: 0, a7: 0
            ))
            guard allowed == 1 else {
                throw LiveRuntimeError.ioFailed(
                    "Connection mode '\(mode.rawValue)' (from kind '\(kind.rawValue)') is not allowed for platform '\(platform.rawValue)'."
                )
            }
            let kindOK = faber_connection_matrix_eval_v1(FaberConnectionMatrixInput(
                op: 6,
                a0: kind.wireCode,
                a1: mode.wireCode,
                a2: 0, a3: 0, a4: 0, a5: 0, a6: 0, a7: 0
            ))
            guard kindOK == 1 else {
                throw LiveRuntimeError.ioFailed(
                    "Machine kind '\(kind.rawValue)' is incompatible with mode '\(mode.rawValue)'."
                )
            }
            let linuxRK: UInt64
            if mode == .lanSSH && platform == .linux {
                linuxRK = (linuxRemoteKind ?? .remoteLima).wireCode
            } else if mode == .lanSSH && platforms.contains(.linux) {
                linuxRK = 0
            } else {
                linuxRK = linuxRemoteKind?.wireCode ?? 0
            }
            let webRK: UInt64
            if mode == .lanSSH && platform == .web {
                webRK = (webRemoteKind ?? .remoteBrowser).wireCode
            } else if mode == .lanSSH && platforms.contains(.web) {
                webRK = 0
            } else {
                webRK = webRemoteKind?.wireCode ?? 0
            }
            let devTr: UInt64
            if mode == .physicalDevice {
                let inferred: DeviceTransport?
                if let deviceTransport {
                    inferred = deviceTransport
                } else if platform == .ios {
                    inferred = .devicectl
                } else if let serial = deviceSerial, serial.contains(":") {
                    inferred = platform == .android ? .wifiADB : (platform == .harmony ? .wifiHDC : nil)
                } else {
                    inferred = DeviceTransport.defaultTransport(for: platform)
                }
                devTr = inferred?.wireCode ?? 0
            } else {
                devTr = deviceTransport?.wireCode ?? 0
            }
            let subkind = faber_connection_matrix_eval_v1(FaberConnectionMatrixInput(
                op: 1,
                a0: platform.connectionMatrixCode,
                a1: mode.wireCode,
                a2: linuxRK,
                a3: webRK,
                a4: devTr,
                a5: 0, a6: 0, a7: 0
            ))
            guard subkind == 0 else {
                throw LiveRuntimeError.ioFailed(
                    "Invalid sub-kind configuration (code \(subkind)) for kind '\(kind.rawValue)' on platform '\(platform.rawValue)'."
                )
            }
            if mode == .physicalDevice {
                let isEmulatorSerial: Bool
                if let s = deviceSerial {
                    let isAndroidEmu = platform == .android && AndroidLiveAdapter.isEmulatorSerial(s)
                    let isHarmonyEmu = platform == .harmony && HarmonyOSLiveAdapter.isLocalEmulatorTarget(s)
                    isEmulatorSerial = isAndroidEmu || isHarmonyEmu
                } else {
                    isEmulatorSerial = false
                }
                let verdict = faber_connection_matrix_eval_v1(FaberConnectionMatrixInput(
                    op: 5,
                    a0: platform.connectionMatrixCode,
                    a1: mode.wireCode,
                    a2: 1,
                    a3: isEmulatorSerial ? 1 : 0,
                    a4: deviceSerial != nil ? 1 : 0,
                    a5: 0, a6: 0, a7: 0
                ))
                guard verdict == 1 else {
                    throw LiveRuntimeError.ioFailed(
                        verdict == 6
                            ? "Refusing to register emulator target '\(deviceSerial ?? "")' as a physical_device for '\(platform.rawValue)'."
                            : "Physical device '\(platform.rawValue)' failed isolation check (code \(verdict))."
                    )
                }
            }
        }
    }

    private static func validateDocument(_ doc: MachinesConfigDocument, at url: URL) throws {
        guard doc.schemaVersion == MachinesConfigDocument.currentSchemaVersion else {
            throw LiveRuntimeError.ioFailed(
                "Unsupported machines.json schemaVersion \(doc.schemaVersion) at '\(url.path)' (expected \(MachinesConfigDocument.currentSchemaVersion))."
            )
        }
        for (rawKey, cfg) in doc.platforms {
            guard let platform = FaberPlatform(rawValue: rawKey) else { continue }
            let allowed = faber_connection_matrix_eval_v1(FaberConnectionMatrixInput(
                op: 0,
                a0: platform.connectionMatrixCode,
                a1: cfg.activeMode.wireCode,
                a2: 0, a3: 0, a4: 0, a5: 0, a6: 0, a7: 0
            ))
            guard allowed == 1 else {
                throw LiveRuntimeError.ioFailed(
                    "Invalid activeMode '\(cfg.activeMode.rawValue)' for platform '\(rawKey)' at '\(url.path)'."
                )
            }
            let selected = doc.selectedMachine(for: platform)
            if let selected {
                let kindOK = faber_connection_matrix_eval_v1(FaberConnectionMatrixInput(
                    op: 6,
                    a0: selected.kind.wireCode,
                    a1: cfg.activeMode.wireCode,
                    a2: 0, a3: 0, a4: 0, a5: 0, a6: 0, a7: 0
                ))
                guard kindOK == 1 else {
                    throw LiveRuntimeError.ioFailed(
                        "Selected machine '\(selected.id)' (kind '\(selected.kind.rawValue)') is incompatible with activeMode '\(cfg.activeMode.rawValue)' for platform '\(rawKey)' at '\(url.path)'."
                    )
                }
            }
            let linuxRK: UInt64 = (platform == .linux && cfg.activeMode == .lanSSH)
                ? (selected?.linuxRemoteKind ?? .remoteLima).wireCode
                : 0
            let webRK: UInt64 = (platform == .web && cfg.activeMode == .lanSSH)
                ? (selected?.webRemoteKind ?? .remoteBrowser).wireCode
                : 0
            let devTr: UInt64
            if cfg.activeMode == .physicalDevice {
                devTr = (cfg.deviceTransport ?? selected?.deviceTransport ?? DeviceTransport.defaultTransport(for: platform))?.wireCode ?? 0
            } else {
                devTr = cfg.deviceTransport?.wireCode ?? 0
            }
            let subkind = faber_connection_matrix_eval_v1(FaberConnectionMatrixInput(
                op: 1,
                a0: platform.connectionMatrixCode,
                a1: cfg.activeMode.wireCode,
                a2: linuxRK,
                a3: webRK,
                a4: devTr,
                a5: 0, a6: 0, a7: 0
            ))
            guard subkind == 0 else {
                throw LiveRuntimeError.ioFailed(
                    "Invalid sub-kind configuration (code \(subkind)) for platform '\(rawKey)' mode '\(cfg.activeMode.rawValue)' at '\(url.path)'."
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
        deviceTransport: DeviceTransport? = nil,
        linuxRemoteKind: LinuxRemoteKind? = nil,
        webRemoteKind: WebRemoteKind? = nil,
        at configURL: URL = defaultConfigURL
    ) throws -> MachinesRegistry {
        let allowed = faber_connection_matrix_eval_v1(FaberConnectionMatrixInput(
            op: 0,
            a0: platform.connectionMatrixCode,
            a1: mode.wireCode,
            a2: 0, a3: 0, a4: 0, a5: 0, a6: 0, a7: 0
        ))
        guard allowed == 1 else {
            let allowedList = MachineConnectionMode.allowedModes(for: platform).map(\.rawValue).joined(separator: ", ")
            throw LiveRuntimeError.ioFailed(
                "Mode '\(mode.rawValue)' is not allowed for platform '\(platform.rawValue)'. Allowed: \(allowedList)."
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
                    if platform == .linux, let linuxRemoteKind { doc.machines[idx].linuxRemoteKind = linuxRemoteKind }
                    if platform == .web, let webRemoteKind { doc.machines[idx].webRemoteKind = webRemoteKind }
                    doc.machines[idx].enabled = true
                    cfg.selectedMachineId = doc.machines[idx].id
                } else if let cleanedHost {
                    if let idx = doc.machines.firstIndex(where: { $0.kind == .lanSSH && $0.host == cleanedHost }) {
                        if !doc.machines[idx].platforms.contains(platform) {
                            doc.machines[idx].platforms.append(platform)
                        }
                        if let cleanedVM { doc.machines[idx].vmName = cleanedVM; cfg.provision.vmName = cleanedVM }
                        if platform == .linux, let linuxRemoteKind { doc.machines[idx].linuxRemoteKind = linuxRemoteKind }
                        if platform == .web, let webRemoteKind { doc.machines[idx].webRemoteKind = webRemoteKind }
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
                            linuxRemoteKind: platform == .linux ? (linuxRemoteKind ?? .remoteLima) : nil,
                            webRemoteKind: platform == .web ? (webRemoteKind ?? .remoteBrowser) : nil,
                            enabled: true
                        ))
                        if let cleanedVM { cfg.provision.vmName = cleanedVM }
                        cfg.selectedMachineId = newID
                    }
                } else if let idx = doc.machines.firstIndex(where: { $0.kind == .lanSSH && $0.enabled && $0.platforms.contains(platform) }) {
                    if platform == .linux, let linuxRemoteKind { doc.machines[idx].linuxRemoteKind = linuxRemoteKind }
                    if platform == .web, let webRemoteKind { doc.machines[idx].webRemoteKind = webRemoteKind }
                    cfg.selectedMachineId = doc.machines[idx].id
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
                cfg.deviceTransport = nil
                if let cleanedID,
                   let match = doc.machines.first(where: { $0.id == cleanedID && ($0.kind == .localSimulator || $0.kind == .localBrowser) }) {
                    cfg.selectedMachineId = match.id
                } else {
                    cfg.selectedMachineId = nil
                }

            case .physicalDevice:
                try applyPhysicalDeviceMode(
                    doc: &doc,
                    cfg: &cfg,
                    platform: platform,
                    cleanedID: cleanedID,
                    cleanedDevice: cleanedDevice,
                    deviceTransport: deviceTransport
                )

            case .hostWindowOptIn:
                cfg.deviceTransport = nil
                cfg.selectedMachineId = nil
            }

            doc.platforms[platform.rawValue] = cfg
        }
    }

    private static func applyPhysicalDeviceMode(
        doc: inout MachinesConfigDocument,
        cfg: inout MachinePlatformConfig,
        platform: FaberPlatform,
        cleanedID: String?,
        cleanedDevice: String?,
        deviceTransport: DeviceTransport?
    ) throws {
        let inferredSerial: String?
        if let cleanedDevice {
            inferredSerial = cleanedDevice
        } else if let cleanedID,
                  let match = doc.machines.first(where: { $0.id == cleanedID && $0.kind == .physicalDevice }),
                  let serial = match.deviceSerial {
            inferredSerial = serial
        } else if let existingDev = cfg.device {
            inferredSerial = existingDev
        } else {
            inferredSerial = doc.machines.first(where: {
                $0.kind == .physicalDevice && $0.enabled && $0.platforms.contains(platform)
            })?.deviceSerial
        }
        let safeSerial: String?
        if let raw = inferredSerial {
            safeSerial = try RuntimeInputSanitizer.validateDeviceIdentifier(raw)
        } else {
            safeSerial = nil
        }
        let isEmulatorSerial: Bool
        if let s = safeSerial {
            let isAndroidEmu = platform == .android && AndroidLiveAdapter.isEmulatorSerial(s)
            let isHarmonyEmu = platform == .harmony && HarmonyOSLiveAdapter.isLocalEmulatorTarget(s)
            isEmulatorSerial = isAndroidEmu || isHarmonyEmu
        } else {
            isEmulatorSerial = false
        }
        let verdict = faber_connection_matrix_eval_v1(FaberConnectionMatrixInput(
            op: 5,
            a0: platform.connectionMatrixCode,
            a1: MachineConnectionMode.physicalDevice.wireCode,
            a2: 1,
            a3: isEmulatorSerial ? 1 : 0,
            a4: safeSerial != nil ? 1 : 0,
            a5: 0, a6: 0, a7: 0
        ))
        guard verdict == 1, let resolvedSerial = safeSerial else {
            throw LiveRuntimeError.ioFailed(
                verdict == 6
                    ? "Cannot bind emulator serial '\(safeSerial ?? "")' in physical_device mode."
                    : "Switching '\(platform.rawValue)' to physical_device requires --device/--serial <id> or a saved physical device entry."
            )
        }
        let resolvedTransport: DeviceTransport
        if let deviceTransport {
            resolvedTransport = deviceTransport
        } else if platform == .ios {
            resolvedTransport = .devicectl
        } else if resolvedSerial.contains(":") {
            resolvedTransport = platform == .android ? .wifiADB : .wifiHDC
        } else {
            resolvedTransport = .usb
        }
        let subkindCheck = faber_connection_matrix_eval_v1(FaberConnectionMatrixInput(
            op: 1,
            a0: platform.connectionMatrixCode,
            a1: MachineConnectionMode.physicalDevice.wireCode,
            a2: 0,
            a3: 0,
            a4: resolvedTransport.wireCode,
            a5: 0, a6: 0, a7: 0
        ))
        guard subkindCheck == 0 else {
            throw LiveRuntimeError.ioFailed(
                "Device transport '\(resolvedTransport.rawValue)' is invalid for physical \(platform.rawValue)."
            )
        }
        cfg.device = resolvedSerial
        cfg.deviceTransport = resolvedTransport
        if let cleanedID, let idx = doc.machines.firstIndex(where: { $0.id == cleanedID && $0.kind == .physicalDevice }) {
            doc.machines[idx].deviceSerial = resolvedSerial
            doc.machines[idx].deviceTransport = resolvedTransport
            doc.machines[idx].enabled = true
            cfg.selectedMachineId = doc.machines[idx].id
        } else if let idx = doc.machines.firstIndex(where: {
            $0.kind == .physicalDevice && $0.platforms.contains(platform) && $0.deviceSerial == resolvedSerial
        }) {
            doc.machines[idx].deviceTransport = resolvedTransport
            doc.machines[idx].enabled = true
            cfg.selectedMachineId = doc.machines[idx].id
        } else {
            let newID = sanitizedMachineID(from: "\(platform.rawValue)-\(resolvedSerial)", existing: Set(doc.machines.map(\.id)))
            doc.machines.append(MachineEntry(
                id: newID,
                name: "\(platform.rawValue.capitalized) (\(resolvedSerial))",
                kind: .physicalDevice,
                platforms: [platform],
                transport: resolvedTransport.rawValue,
                deviceSerial: resolvedSerial,
                deviceTransport: resolvedTransport,
                enabled: true
            ))
            cfg.selectedMachineId = newID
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
        if let port = entry.rdpPort, !(1...65535).contains(port) {
            throw LiveRuntimeError.ioFailed("Invalid rdpPort \(port): must be in 1...65535.")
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
        } else if entry.kind == .physicalDevice {
            guard let rawSerial = entry.deviceSerial?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawSerial.isEmpty else {
                throw LiveRuntimeError.ioFailed("Physical device '\(validID)' requires a non-empty --serial <id>.")
            }
            let serial = try RuntimeInputSanitizer.validateDeviceIdentifier(rawSerial)
            entry.host = nil
            entry.deviceSerial = serial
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
        try validateMatrixCompatibility(
            kind: entry.kind,
            platforms: entry.platforms,
            deviceSerial: entry.deviceSerial,
            deviceTransport: entry.deviceTransport,
            linuxRemoteKind: entry.linuxRemoteKind,
            webRemoteKind: entry.webRemoteKind
        )
        if entry.kind == .physicalDevice, let serial = entry.deviceSerial {
            let primaryPlat = entry.platforms[0]
            if entry.deviceTransport == nil {
                entry.deviceTransport = primaryPlat == .ios
                    ? .devicectl
                    : (serial.contains(":") ? (primaryPlat == .android ? .wifiADB : .wifiHDC) : .usb)
            }
            entry.transport = entry.deviceTransport?.rawValue ?? "usb"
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
                    case .physicalDevice:
                        cfg.activeMode = .physicalDevice
                        cfg.device = entry.deviceSerial
                        cfg.deviceTransport = entry.deviceTransport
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
                    if cfg.activeMode == .lanSSH || cfg.activeMode == .localVM || cfg.activeMode == .physicalDevice {
                        cfg.activeMode = MachineConnectionMode.defaultMode(for: platform)
                        cfg.deviceTransport = nil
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
            let result = probeMachineEntry(machine, platform: nil, executor: executor, timeoutSeconds: timeoutSeconds)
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
                mode: machine.kind == .lanSSH ? .lanSSH : (machine.kind == .localVM ? .localVM : (machine.kind == .physicalDevice ? .physicalDevice : .localNative)),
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
            if platform == .web, registry.document.resolvedWebRemoteKind() == .remoteURL {
                let probe = probeLocalNative(platform: .web, executor: executor)
                result = (probe.ok, probe.ok ? "remote_url_ready" : probe.status,
                          probe.ok ? "Local Playwright ready for remote URL target (\(selected?.host ?? "configured"))." : probe.detail,
                          probe.remediation, selected?.host)
            } else if let selected, selected.kind == .lanSSH {
                let probe = probeMachineEntry(selected, platform: platform, executor: executor, timeoutSeconds: timeoutSeconds)
                if platform == .linux, probe.ok, selected.linuxRemoteKind == .bareMetalSSH {
                    result = (true, "bare_metal_ssh_ready", "\(probe.detail) (bare-metal Linux SSH, no limactl required)", nil, selected.host)
                } else {
                    result = (probe.ok, probe.status, probe.detail, probe.remediation, selected.host)
                }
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
        case .physicalDevice:
            let serial = registry.document.resolvedDeviceSerial(for: platform)
            let probe = probePhysicalDevice(platform: platform, serial: serial, executor: executor)
            result = (probe.ok, probe.status, probe.detail, probe.remediation, "physical")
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

    /// Records a newly paired `lan_ssh` host atomically in `machines.json`, attaching all detected/requested
    /// `platforms` on `machines[]` while optionally preserving existing `local_native` platform bindings.
    @discardableResult
    public static func upsertPairedMachine(
        host: String,
        platforms: [FaberPlatform],
        preserveLocalNative: Bool,
        remoteOS: String? = nil,
        lastPairedAt: String? = nil,
        helpersByPlatform: [FaberPlatform: String] = [:],
        notes: String? = nil,
        at configURL: URL = defaultConfigURL
    ) throws -> (registry: MachinesRegistry, activatedPlatforms: [FaberPlatform], preservedPlatforms: [FaberPlatform]) {
        let canonicalHost = try SSHConnectionSpec.parse(host).canonicalHostString
        var activated: [FaberPlatform] = []
        var preserved: [FaberPlatform] = []
        let registry = try update(at: configURL) { doc in
            let machineID: String
            let primaryHelper = helpersByPlatform.values.first(where: { !$0.isEmpty && $0 != "missing" })
            if let idx = doc.machines.firstIndex(where: { $0.kind == .lanSSH && $0.host == canonicalHost }) {
                for platform in platforms where !doc.machines[idx].platforms.contains(platform) {
                    doc.machines[idx].platforms.append(platform)
                }
                doc.machines[idx].enabled = true
                if let remoteOS { doc.machines[idx].remoteOS = remoteOS }
                if let lastPairedAt { doc.machines[idx].lastPairedAt = lastPairedAt }
                if let notes { doc.machines[idx].notes = notes }
                if let primaryHelper {
                    doc.machines[idx].helperVersion = primaryHelper
                    doc.machines[idx].warmHelperInstalled = true
                    doc.machines[idx].warmHelperStatus = "v\(primaryHelper)"
                }
                machineID = doc.machines[idx].id
            } else {
                machineID = sanitizedMachineID(from: canonicalHost, existing: Set(doc.machines.map(\.id)))
                doc.machines.append(MachineEntry(
                    id: machineID,
                    name: canonicalHost,
                    kind: .lanSSH,
                    platforms: platforms,
                    host: canonicalHost,
                    transport: "ssh",
                    warmHelperInstalled: primaryHelper != nil,
                    warmHelperStatus: primaryHelper.map { "v\($0)" },
                    helperVersion: primaryHelper,
                    remoteOS: remoteOS,
                    lastPairedAt: lastPairedAt,
                    enabled: true,
                    notes: notes
                ))
            }

            for platform in platforms {
                var cfg = doc.platformConfig(for: platform)
                if preserveLocalNative && cfg.activeMode == .localNative {
                    preserved.append(platform)
                    continue
                }
                cfg.activeMode = .lanSSH
                cfg.selectedMachineId = machineID
                doc.platforms[platform.rawValue] = cfg
                activated.append(platform)
            }
        }
        return (registry, activated, preserved)
    }

    /// Parses `CONSOLE_USER=<user>` emitted by the macOS SSH reachability probe.
    public static func parseConsoleUser(from stdout: String) -> String? {
        for raw in stdout.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("CONSOLE_USER=") {
                let value = String(line.dropFirst("CONSOLE_USER=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    /// Returns `true` when a macOS console user string indicates the login screen (`root` or `loginwindow`).
    public static func isLoginScreenConsoleUser(_ user: String?) -> Bool {
        guard let lower = user?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !lower.isEmpty else {
            return false
        }
        return lower == "root" || lower == "loginwindow"
    }

    private static func probeMachineEntry(
        _ machine: MachineEntry,
        platform: FaberPlatform?,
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
            let checkConsole = platform == .macos || (platform == nil && machine.platforms.contains(.macos))
            let remoteCmd = checkConsole
                ? "echo FABER_OK; if [ \"$(uname -s 2>/dev/null)\" = \"Darwin\" ]; then echo \"CONSOLE_USER=$(stat -f '%Su' /dev/console 2>/dev/null || echo unknown)\"; fi"
                : "echo FABER_OK"
            let spec = SSHCommandBuilder.wrapRawCommand(remoteCmd, target: conn, connectTimeout: timeoutSeconds)
            do {
                let out = try executor.execute(spec)
                if out.exitCode == 0 {
                    if checkConsole {
                        let consoleUser = parseConsoleUser(from: out.stdoutString)
                        guard let consoleUser, consoleUser.lowercased() != "unknown" else {
                            return (
                                false,
                                "console_unknown",
                                "SSH succeeded on '\(conn.canonicalHostString)', but the macOS console session could not be verified (uname/stat failed or missing CONSOLE_USER marker).",
                                "Verify '\(conn.canonicalHostString)' is running macOS with an active desktop session and retry."
                            )
                        }
                        if isLoginScreenConsoleUser(consoleUser) {
                            return (
                                false,
                                "login_screen_locked",
                                "Remote Mac '\(conn.canonicalHostString)' is at the macOS login screen (loginwindow). Log into a desktop user session on '\(conn.canonicalHostString)' (or switch to another Mac) to enable screen capture.",
                                "Log into a desktop user session on '\(conn.canonicalHostString)' (or switch macOS to another Mac with 'faber machines use macos --mode lan_ssh --host <other-host>')."
                            )
                        }
                    }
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
        case .physicalDevice:
            return probePhysicalDevice(platform: machine.platforms.first ?? .android, serial: machine.deviceSerial, executor: executor)
        }
    }

    /// Scans live `xcrun devicectl`, `adb devices -l`, and `hdc list targets` for physical phones/tablets.
    /// Excludes all emulators (`emulator-*`, `127.0.0.1:*`).
    public static func discoverPhysicalDevices(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor()
    ) -> PhysicalDevicesDiscoveryReport {
        var devices: [DiscoveredPhysicalDevice] = []
        var toolsProbed: [String: Bool] = [:]
        var notes: [String] = []

        // 1. iOS (`xcrun devicectl`)
        let hasXcrun = findExecutable("xcrun") != nil
        if hasXcrun {
            let iosAdapter = IOSLiveAdapter(executor: executor)
            let findSpec = RuntimeCommandSpec(executable: "xcrun", arguments: ["--find", "devicectl"])
            let devicectlOK = (try? executor.execute(findSpec))?.exitCode == 0
            toolsProbed["devicectl"] = devicectlOK
            if devicectlOK {
                let iosFound = iosAdapter.discoverPhysicalDevices(host: nil)
                for dev in iosFound {
                    devices.append(DiscoveredPhysicalDevice(
                        platform: .ios,
                        serial: dev.hardwareUDID ?? dev.udid,
                        name: dev.name,
                        transport: .devicectl,
                        model: dev.model,
                        osVersion: dev.osVersion,
                        state: dev.connectionState
                    ))
                }
            } else {
                notes.append("xcrun devicectl not available.")
            }
        } else {
            toolsProbed["devicectl"] = false
        }

        // 2. Android (`adb`)
        let adbPath = findExecutable("adb")
        toolsProbed["adb"] = adbPath != nil
        if let adbPath {
            let androidAdapter = AndroidLiveAdapter(executor: executor, adbExecutable: adbPath)
            devices.append(contentsOf: androidAdapter.discoverPhysicalDevices(host: nil))
        } else {
            notes.append("adb not installed.")
        }

        // 3. HarmonyOS (`hdc`)
        let hdcPath = findExecutable("hdc")
        toolsProbed["hdc"] = hdcPath != nil
        if hdcPath != nil {
            let harmonyAdapter = HarmonyOSLiveAdapter(executor: executor)
            devices.append(contentsOf: harmonyAdapter.discoverPhysicalDevices(host: nil))
        } else {
            notes.append("hdc not installed.")
        }

        return PhysicalDevicesDiscoveryReport(
            ok: true,
            checkedAt: timestamp(),
            devices: devices,
            toolsProbed: toolsProbed,
            notes: notes
        )
    }

    private static func probePhysicalDevice(
        platform: FaberPlatform,
        serial: String?,
        executor: any RuntimeCommandExecutor
    ) -> (ok: Bool, status: String, detail: String, remediation: String?) {
        guard let serial = serial?.trimmingCharacters(in: .whitespacesAndNewlines), !serial.isEmpty else {
            return (false, "unconfigured", "No physical device serial configured for \(platform.rawValue).",
                    "Run 'faber machines discover-devices' and 'faber machines use \(platform.rawValue) --mode physical_device --serial <id>'.")
        }
        switch platform {
        case .ios:
            let ios = IOSLiveAdapter(executor: executor)
            let found = ios.discoverPhysicalDevices(host: nil)
            if let match = found.first(where: { $0.udid == serial || $0.hardwareUDID == serial }) {
                return (true, "connected", "Physical iOS device '\(match.name)' (\(serial)) detected via devicectl.", nil)
            }
            return (false, "disconnected", "iOS device '\(serial)' not found in `xcrun devicectl list devices`.",
                    "Connect and unlock the iPhone/iPad, then re-run 'faber machines discover-devices'.")
        case .android:
            guard let adbPath = findExecutable("adb") else {
                return (false, "missing_tool", "adb is not installed.", "Install Android platform-tools.")
            }
            let found = AndroidLiveAdapter(executor: executor, adbExecutable: adbPath).discoverPhysicalDevices(host: nil)
            if let match = found.first(where: { $0.serial == serial }) {
                return (true, "connected", "Physical Android device '\(match.name)' (\(serial)) ready via \(match.transport.rawValue).", nil)
            }
            return (false, "disconnected", "Android device '\(serial)' not connected in `adb devices`.",
                    "Reconnect USB or run 'adb connect <host:port>'.")
        case .harmony:
            guard findExecutable("hdc") != nil else {
                return (false, "missing_tool", "hdc is not installed.", "Install DevEco Studio SDK command-line tools (`hdc`).")
            }
            let found = HarmonyOSLiveAdapter(executor: executor).discoverPhysicalDevices(host: nil)
            if let match = found.first(where: { $0.serial == serial }) {
                return (true, "connected", "Physical HarmonyOS target '\(match.serial)' ready via \(match.transport.rawValue).", nil)
            }
            return (false, "disconnected", "HarmonyOS target '\(serial)' not connected in `hdc list targets`.",
                    "Reconnect USB or run 'hdc tconn <host:port>'.")
        default:
            return (false, "unsupported", "physical_device mode is only valid for ios, android, and harmony.", nil)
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
            case .physicalDevice:
                transport = .local
                host = nil
                vmName = nil
                enabled = selected?.enabled ?? true
                notes = selected?.notes ?? "Physical device (\(cfg.deviceTransport?.rawValue ?? "usb"))"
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
