import Foundation

/// Schema for `stacks/<platform>/cartridge.json`.
public struct PlatformCartridgeManifest: Codable, Hashable, Sendable {
    public let schemaVersion: String
    public let platform: PlatformID
    public let displayName: String
    public let designSystem: String
    public let sdkBaseline: String
    public let tokenEcosystem: TokenEcosystem
    public let tokenFileName: String
    public let supportedArchetypes: [String]
    public let unsupportedArchetypes: [String]
    public let captureDriver: String
    public let runnerRequirements: [String]
    public let conformanceProfiles: [String]

    public init(
        schemaVersion: String,
        platform: PlatformID,
        displayName: String,
        designSystem: String,
        sdkBaseline: String,
        tokenEcosystem: TokenEcosystem,
        tokenFileName: String,
        supportedArchetypes: [String],
        unsupportedArchetypes: [String],
        captureDriver: String,
        runnerRequirements: [String],
        conformanceProfiles: [String]
    ) {
        self.schemaVersion = schemaVersion
        self.platform = platform
        self.displayName = displayName
        self.designSystem = designSystem
        self.sdkBaseline = sdkBaseline
        self.tokenEcosystem = tokenEcosystem
        self.tokenFileName = tokenFileName
        self.supportedArchetypes = supportedArchetypes
        self.unsupportedArchetypes = unsupportedArchetypes
        self.captureDriver = captureDriver
        self.runnerRequirements = runnerRequirements
        self.conformanceProfiles = conformanceProfiles
    }
}

/// Schema for `stacks/<platform>/pins.lock.json`.
public struct PlatformPinsLock: Codable, Hashable, Sendable {
    public let schemaVersion: String
    public let platform: PlatformID
    public let lockedAt: String
    public let sdkVersion: String
    public let compilerPin: String
    public let runtimePins: [String: String]
    public let specDigestSHA256: String

    public init(
        schemaVersion: String,
        platform: PlatformID,
        lockedAt: String,
        sdkVersion: String,
        compilerPin: String,
        runtimePins: [String: String],
        specDigestSHA256: String
    ) {
        self.schemaVersion = schemaVersion
        self.platform = platform
        self.lockedAt = lockedAt
        self.sdkVersion = sdkVersion
        self.compilerPin = compilerPin
        self.runtimePins = runtimePins
        self.specDigestSHA256 = specDigestSHA256
    }
}

/// Individual authoritative specification reference inside `stacks/<platform>/sources.json`.
public struct SpecSourceEntry: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let kind: String
    public let reference: String
    public let harvestMethod: String

    public init(
        id: String,
        title: String,
        kind: String,
        reference: String,
        harvestMethod: String
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.reference = reference
        self.harvestMethod = harvestMethod
    }
}

/// Schema for `stacks/<platform>/sources.json`.
public struct PlatformSourcesManifest: Codable, Hashable, Sendable {
    public let schemaVersion: String
    public let platform: PlatformID
    public let authoritativeSources: [SpecSourceEntry]

    public init(
        schemaVersion: String,
        platform: PlatformID,
        authoritativeSources: [SpecSourceEntry]
    ) {
        self.schemaVersion = schemaVersion
        self.platform = platform
        self.authoritativeSources = authoritativeSources
    }
}

/// Fully loaded platform cartridge bundle from `stacks/<platform>/`.
public struct LoadedPlatformCartridge: Hashable, Sendable {
    public let platform: PlatformID
    public let directoryURL: URL
    public let cartridge: PlatformCartridgeManifest
    public let pinsLock: PlatformPinsLock
    public let sources: PlatformSourcesManifest

    public init(
        platform: PlatformID,
        directoryURL: URL,
        cartridge: PlatformCartridgeManifest,
        pinsLock: PlatformPinsLock,
        sources: PlatformSourcesManifest
    ) {
        self.platform = platform
        self.directoryURL = directoryURL
        self.cartridge = cartridge
        self.pinsLock = pinsLock
        self.sources = sources
    }
}

/// Typed errors emitted when loading platform cartridges from disk.
public enum CartridgeLoaderError: Error, LocalizedError, Equatable, Sendable {
    case missingFile(platform: PlatformID, fileName: String)
    case decodingFailed(platform: PlatformID, fileName: String, detail: String)
    case platformMismatch(expected: PlatformID, found: PlatformID, fileName: String)

    public var errorDescription: String? {
        switch self {
        case .missingFile(let platform, let fileName):
            "Missing cartridge file '\(fileName)' for platform '\(platform.rawValue)'."
        case .decodingFailed(let platform, let fileName, let detail):
            "Failed to decode '\(fileName)' for platform '\(platform.rawValue)': \(detail)"
        case .platformMismatch(let expected, let found, let fileName):
            "Platform mismatch in '\(fileName)': expected '\(expected.rawValue)', found '\(found.rawValue)'."
        }
    }
}

/// Loads and validates `stacks/<platform>/{cartridge.json, pins.lock.json, sources.json}`.
public struct CartridgeLoader: Sendable {
    public init() {}

    public func load(platform: PlatformID, stacksRootURL: URL) throws -> LoadedPlatformCartridge {
        let dir = stacksRootURL.appendingPathComponent(platform.rawValue, isDirectory: true)
        let cartridge: PlatformCartridgeManifest = try decodeJSON(
            at: dir.appendingPathComponent("cartridge.json"),
            platform: platform,
            fileName: "cartridge.json"
        )
        let pinsLock: PlatformPinsLock = try decodeJSON(
            at: dir.appendingPathComponent("pins.lock.json"),
            platform: platform,
            fileName: "pins.lock.json"
        )
        let sources: PlatformSourcesManifest = try decodeJSON(
            at: dir.appendingPathComponent("sources.json"),
            platform: platform,
            fileName: "sources.json"
        )

        guard cartridge.platform == platform else {
            throw CartridgeLoaderError.platformMismatch(expected: platform, found: cartridge.platform, fileName: "cartridge.json")
        }
        guard pinsLock.platform == platform else {
            throw CartridgeLoaderError.platformMismatch(expected: platform, found: pinsLock.platform, fileName: "pins.lock.json")
        }
        guard sources.platform == platform else {
            throw CartridgeLoaderError.platformMismatch(expected: platform, found: sources.platform, fileName: "sources.json")
        }

        return LoadedPlatformCartridge(
            platform: platform,
            directoryURL: dir,
            cartridge: cartridge,
            pinsLock: pinsLock,
            sources: sources
        )
    }

    public func loadAll(stacksRootURL: URL) throws -> [PlatformID: LoadedPlatformCartridge] {
        var result: [PlatformID: LoadedPlatformCartridge] = [:]
        result.reserveCapacity(PlatformID.allCases.count)
        for platform in PlatformID.allCases {
            result[platform] = try load(platform: platform, stacksRootURL: stacksRootURL)
        }
        return result
    }

    private func decodeJSON<T: Decodable>(at url: URL, platform: PlatformID, fileName: String) throws -> T {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CartridgeLoaderError.missingFile(platform: platform, fileName: fileName)
        }
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            return try decoder.decode(T.self, from: data)
        } catch {
            throw CartridgeLoaderError.decodingFailed(
                platform: platform,
                fileName: fileName,
                detail: error.localizedDescription
            )
        }
    }
}
