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

    public init(
        platform: LivePlatform,
        transport: RunnerTransport,
        host: String? = nil,
        vmName: String? = nil,
        device: String? = nil,
        enabled: Bool = true,
        notes: String? = nil
    ) {
        self.platform = platform
        self.transport = transport
        self.host = host
        self.vmName = vmName
        self.device = device
        self.enabled = enabled
        self.notes = notes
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

    public init(
        transport: RunnerTransport,
        host: String? = nil,
        vmName: String? = nil,
        device: String? = nil,
        enabled: Bool? = nil,
        notes: String? = nil
    ) {
        self.transport = transport
        self.host = host
        self.vmName = vmName
        self.device = device
        self.enabled = enabled
        self.notes = notes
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

    /// Default path: `$FABER_RUNNERS_CONFIG_PATH` or `~/.config/faber/runners.json`.
    public static var defaultConfigURL: URL {
        if let envPath = ProcessInfo.processInfo.environment["FABER_RUNNERS_CONFIG_PATH"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !envPath.isEmpty {
            return URL(fileURLWithPath: envPath).standardizedFileURL
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("faber", isDirectory: true)
            .appendingPathComponent("runners.json", isDirectory: false)
    }

    /// Clean default runner schema covering all 7 platforms with local-first isolation (Decision #254).
    /// Remote SSH hosts remain strictly optional overrides in `~/.config/faber/runners.json` or via `--host`.
    public static var defaultProfiles: [LivePlatform: RunnerProfile] {
        [
            .macos: RunnerProfile(
                platform: .macos,
                transport: .vm,
                host: nil,
                vmName: "faber-macos",
                device: nil,
                enabled: true,
                notes: "Isolated local macOS VM via Tart / Virtualization.framework (optional SSH host override)"
            ),
            .ios: RunnerProfile(
                platform: .ios,
                transport: .local,
                host: nil,
                vmName: nil,
                device: nil,
                enabled: true,
                notes: "Local CoreSimulator"
            ),
            .android: RunnerProfile(
                platform: .android,
                transport: .local,
                host: nil,
                vmName: nil,
                device: nil,
                enabled: true,
                notes: "Local ADB / Android Emulator"
            ),
            .linux: RunnerProfile(
                platform: .linux,
                transport: .vm,
                host: nil,
                vmName: "faber-linux",
                device: nil,
                enabled: true,
                notes: "Isolated local Linux VM via Lima / Virtualization.framework"
            ),
            .web: RunnerProfile(
                platform: .web,
                transport: .local,
                host: nil,
                vmName: nil,
                device: nil,
                enabled: true,
                notes: "Local Playwright / browser"
            ),
            .windows: RunnerProfile(
                platform: .windows,
                transport: .vm,
                host: nil,
                vmName: "faber-windows",
                device: nil,
                enabled: true,
                notes: "Isolated local Windows 11 ARM64 VM via QEMU+HVF / UTM (optional SSH host override)"
            ),
            .harmony: RunnerProfile(
                platform: .harmony,
                transport: .local,
                host: nil,
                vmName: nil,
                device: nil,
                enabled: true,
                notes: "Local DevEco Studio / HDC (optional SSH host override)"
            ),
        ]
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

    /// Strictly loads `runners.json` from `configURL` (falling back to defaults only if the file does not exist).
    /// Throws `LiveRuntimeError.ioFailed` if the file exists but cannot be parsed.
    public static func load(from configURL: URL = defaultConfigURL) throws -> RunnerProfileRegistry {
        let resolvedURL = configURL.standardizedFileURL
        let fm = FileManager.default
        guard fm.fileExists(atPath: resolvedURL.path) else {
            return RunnerProfileRegistry(
                configURL: resolvedURL,
                configExists: false,
                source: "default",
                profiles: defaultProfiles,
                configuredPlatforms: []
            )
        }

        let data: Data
        do {
            data = try Data(contentsOf: resolvedURL)
        } catch {
            throw LiveRuntimeError.ioFailed("Failed to read runner profiles at '\(resolvedURL.path)': \(error.localizedDescription)")
        }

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
            let defaultEnabled: Bool = {
                if let explicit = entry.enabled { return explicit }
                if entry.transport == .ssh { return normalizedHost != nil }
                return true
            }()
            merged[platform] = RunnerProfile(
                platform: platform,
                transport: entry.transport,
                host: normalizedHost,
                vmName: entry.vmName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                device: entry.device?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                enabled: defaultEnabled,
                notes: entry.notes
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

    /// Writes `document` atomically to `configURL`.
    public static func saveDocument(
        _ document: RunnerProfilesDocument,
        to configURL: URL = defaultConfigURL
    ) throws {
        let resolvedURL = configURL.standardizedFileURL
        let fm = FileManager.default
        try fm.createDirectory(at: resolvedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(document)
        try data.write(to: resolvedURL, options: .atomic)
    }

    /// Initializes `~/.config/faber/runners.json` with clean local-first defaults.
    @discardableResult
    public static func initDefaultConfig(
        at configURL: URL = defaultConfigURL,
        force: Bool = false
    ) throws -> RunnerProfileRegistry {
        let resolvedURL = configURL.standardizedFileURL
        if FileManager.default.fileExists(atPath: resolvedURL.path) && !force {
            throw LiveRuntimeError.ioFailed(
                "Runner profiles already exist at '\(resolvedURL.path)'. Pass --force to overwrite."
            )
        }
        try saveDocument(defaultDocument(), to: resolvedURL)
        return try load(from: resolvedURL)
    }

    /// Updates (or creates) a single platform runner profile inside `configURL` atomically.
    @discardableResult
    public static func setProfile(
        platform: LivePlatform,
        transport: RunnerTransport? = nil,
        host: String? = nil,
        vmName: String? = nil,
        device: String? = nil,
        enabled: Bool? = nil,
        notes: String? = nil,
        at configURL: URL = defaultConfigURL
    ) throws -> RunnerProfileRegistry {
        let resolvedURL = configURL.standardizedFileURL
        let existing = loadOrDefault(from: resolvedURL)

        var runnersMap: [String: RunnerProfileEntry] = [:]
        for p in LivePlatform.allCases {
            let base = existing.profile(for: p)
            runnersMap[p.rawValue] = RunnerProfileEntry(
                transport: base.transport,
                host: base.host,
                vmName: base.vmName,
                device: base.device,
                enabled: base.enabled,
                notes: base.notes
            )
        }

        let current = existing.profile(for: platform)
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
            notes: nextNotes
        )

        try saveDocument(RunnerProfilesDocument(schemaVersion: "1.0", runners: runnersMap), to: resolvedURL)
        return try load(from: resolvedURL)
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
        if let explicitHost {
            let trimmed = explicitHost.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if trimmed == "local" {
                    return nil
                }
                return try SSHConnectionSpec.parse(trimmed).canonicalHostString
            }
        }

        let prof = profile(for: platform)
        guard prof.enabled, prof.transport == .ssh, let rawHost = prof.host else {
            return nil
        }
        let trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "local" else {
            return nil
        }
        return try SSHConnectionSpec.parse(trimmed).canonicalHostString
    }

    /// Resolves the effective device identifier for a platform (explicit `--device` overrides profile default).
    public func resolvedDevice(for platform: LivePlatform, explicitDevice: String?) throws -> String? {
        if let explicitDevice {
            let trimmed = explicitDevice.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return try RuntimeInputSanitizer.validateDeviceIdentifier(trimmed)
            }
        }
        let prof = profile(for: platform)
        if prof.enabled, let profDevice = prof.device?.trimmingCharacters(in: .whitespacesAndNewlines), !profDevice.isEmpty {
            return try RuntimeInputSanitizer.validateDeviceIdentifier(profDevice)
        }
        return nil
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
