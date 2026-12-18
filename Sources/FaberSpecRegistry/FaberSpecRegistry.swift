import Foundation

/// Read-only, hash-bound platform specs and stack pins. The embedded registry
/// comes only from package inputs, never from the caller's working directory.
public struct FaberSpecRegistry: Sendable {
    public static let shared = FaberSpecRegistry()
    public static var appleSquircleCornerRadiusRatio: Double { shared.maskGeometry(for: .macos).cornerRadiusRatio }
    public static var appleSquircleSuperellipseExponent: Double { shared.maskGeometry(for: .macos).superellipseExponent! }
    public static var androidBleedTrimFraction: Double { shared.maskGeometry(for: .android).bleedTrimFraction }
    public static var androidSafeZoneRatio: Double { shared.maskGeometry(for: .android).safeZone.width }
    public static var webMaskableSafeCircleRatio: Double { shared.maskGeometry(for: .web).safeZone.width }

    public var registryVersion: String { lock.release }
    public let lock: GuidelinesLock
    public let pin: GuidelinesPin
    public let stackPins: [PlatformID: PlatformPinsLock]
    public let rulePacks: [PlatformID: Data]

    private let iconSpecsByPlatform: [PlatformID: IconSpecRecord]
    private let uiSpecsByPlatform: [PlatformID: UISpecRecord]
    private let masksByID: [String: MaskGeometrySpec]

    public init() {
        // Preserve the nonthrowing icon API for immutable, build-time assets.
        // The throwing resolver below handles all external data and project pins.
        do { self = try Self.resolve() }
        catch { preconditionFailure("Invalid embedded Faber registry: \(error)") }
    }

    public static func resolve(root: URL? = nil, expected: GuidelinesPin? = nil) throws -> Self {
        try Self(inputs: root.map(RegistryInputs.read) ?? .bundled, expected: expected)
    }

    /// Callers may persist these original bytes without re-encoding JSON or YAML.
    public static var bundledObjects: [String: Data] {
        let inputs = RegistryInputs.bundled
        var objects = [String: Data]()
        for data in [inputs.lock, inputs.records] + inputs.stacks.values + inputs.rules.values {
            objects[RegistryInputs.digest(data)] = data
        }
        return objects
    }

    public static func resolve(pin: GuidelinesPin, objects: URL) throws -> Self {
        if pin.guidelinesSHA256 == RegistryInputs.digest(RegistryInputs.bundled.lock) {
            return try resolve(expected: pin)
        }
        guard pin.guidelinesSHA256.wholeMatch(of: /[a-f0-9]{64}/) != nil else {
            throw GuidelinesLockError.invalid("SHA-256 object name")
        }
        let manifestURL = objects.appending(path: pin.guidelinesSHA256)
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw GuidelinesLockError.unavailable(pin)
        }
        return try Self(inputs: .archived(pin: pin, objects: objects), expected: pin)
    }

    private init(inputs: RegistryInputs, expected: GuidelinesPin?) throws {
        (lock, pin, stackPins) = try inputs.resolve(expected: expected)
        rulePacks = inputs.rules
        struct Records: Decodable {
            let icons: [IconSpecRecord]
            let ui: [UISpecRecord]
        }
        let records = try JSONDecoder().decode(Records.self, from: inputs.records)
        let platforms = Set(PlatformID.allCases)
        let masks = records.icons.flatMap(\.allMasks)
        guard records.icons.count == platforms.count, Set(records.icons.map(\.platform)) == platforms,
              records.ui.count == platforms.count, Set(records.ui.map(\.platform)) == platforms,
              Set(masks.map(\.id)).count == masks.count,
              records.icons.allSatisfy({ icon in
                  icon.canvasSizePx > 0 && icon.allMasks.allSatisfy { $0.platform == icon.platform }
              }),
              records.icons.first(where: { $0.platform == .macos })?.primaryMask.superellipseExponent != nil else {
            throw GuidelinesLockError.invalid("guidelines/registry.json")
        }
        iconSpecsByPlatform = Dictionary(uniqueKeysWithValues: records.icons.map { ($0.platform, $0) })
        uiSpecsByPlatform = Dictionary(uniqueKeysWithValues: records.ui.map { ($0.platform, $0) })
        masksByID = Dictionary(uniqueKeysWithValues: masks.map { ($0.id, $0) })
    }

    /// All 7 supported platforms in canonical order.
    public var allPlatforms: [PlatformID] {
        PlatformID.allCases
    }

    /// All 7 versioned icon specs in canonical platform order.
    public var allIconSpecs: [IconSpecRecord] {
        PlatformID.allCases.compactMap { iconSpecsByPlatform[$0] }
    }

    /// All 7 versioned UI specs in canonical platform order.
    public var allUISpecs: [UISpecRecord] {
        PlatformID.allCases.compactMap { uiSpecsByPlatform[$0] }
    }

    /// Returns the authoritative icon spec for a platform.
    public func iconSpec(for platform: PlatformID) -> IconSpecRecord {
        iconSpecsByPlatform[platform]!
    }

    /// Returns the authoritative UI spec for a platform.
    public func uiSpec(for platform: PlatformID) -> UISpecRecord {
        uiSpecsByPlatform[platform]!
    }

    /// Returns the primary OS mask geometry for a platform.
    public func maskGeometry(for platform: PlatformID) -> MaskGeometrySpec {
        iconSpec(for: platform).primaryMask
    }

    /// Returns all mask geometries (primary + alternates) for a platform.
    public func allMaskGeometries(for platform: PlatformID) -> [MaskGeometrySpec] {
        iconSpec(for: platform).allMasks
    }

    /// Looks up any mask geometry across all 7 platforms by its canonical ID.
    public func maskGeometry(id: String) -> MaskGeometrySpec? {
        masksByID[id]
    }

    /// Loads all 7 platform cartridges from a `stacks/` directory on disk.
    public func loadCartridges(from stacksRootURL: URL) throws -> [PlatformID: LoadedPlatformCartridge] {
        try CartridgeLoader().loadAll(stacksRootURL: stacksRootURL)
    }
}
