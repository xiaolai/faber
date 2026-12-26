@_exported import FaberSpecRegistry
import FaberRust
import Foundation

/// Read-only, hash-bound platform specs and stack pins backed by `FaberNativeBridge`.
/// Re-exports pure Swift data models from `FaberSpecRegistry` while keeping
/// `FaberSpecRegistry` itself 100% pure Swift with zero `FaberRust` / `RustCore` dependency.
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
        let valid = RegistryInputs.validDigest(pin.guidelinesSHA256)
        let bundled = pin.guidelinesSHA256 == RegistryInputs.digest(RegistryInputs.bundled.lock)
        let exists = valid && !bundled && FileManager.default.fileExists(atPath: objects.appending(path: pin.guidelinesSHA256).path)
        switch faber_registry_archive_v1(valid, bundled, exists) {
        case 1: return try resolve(expected: pin)
        case 2: return try Self(inputs: .archived(pin: pin, objects: objects), expected: pin)
        case 3: throw GuidelinesLockError.unavailable(pin)
        default: throw GuidelinesLockError.invalid("SHA-256 object name")
        }
    }

    private init(inputs: RegistryInputs, expected: GuidelinesPin?) throws {
        (lock, pin, stackPins) = try inputs.resolve(expected: expected)
        rulePacks = inputs.rules
        struct Records: Decodable {
            let icons: [IconSpecRecord]
            let ui: [UISpecRecord]
        }
        let records = try JSONDecoder().decode(Records.self, from: inputs.records)
        let icons = records.icons.map {
            FaberRegistryIcon(platform: $0.platform.registryCode, canvas: Int64($0.canvasSizePx),
                              exponent: $0.primaryMask.superellipseExponent != nil)
        }
        let ui = records.ui.map { $0.platform.registryCode }
        var ids = [String: Int]()
        var entries = [FaberRegistryMask]()
        for icon in records.icons {
            for mask in icon.allMasks {
                let id = ids[mask.id] ?? ids.count
                ids[mask.id] = id
                entries.append(FaberRegistryMask(owner: icon.platform.registryCode,
                                                 platform: mask.platform.registryCode, id: id))
            }
        }
        guard faber_registry_records_v1(icons, icons.count, ui, ui.count, entries, entries.count) else {
            throw GuidelinesLockError.invalid("guidelines/registry.json")
        }
        let masks = records.icons.flatMap(\.allMasks)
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
