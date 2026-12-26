import Foundation

/// The immutable identity stored in faber.lock.json alongside other provenance.
public struct GuidelinesPin: Codable, Equatable, Sendable {
    public let guidelinesRelease: String
    public let guidelinesSHA256: String

    public init(guidelinesRelease: String, guidelinesSHA256: String) {
        self.guidelinesRelease = guidelinesRelease
        self.guidelinesSHA256 = guidelinesSHA256
    }
}

/// A null digest denotes unavailable evidence. It must never be interpreted as
/// proof that an OS image, rule pack or promotion has been verified.
public struct GuidelinesLock: Codable, Equatable, Sendable {
    public struct Platform: Codable, Equatable, Sendable {
        public let stackLockSHA256: String
        public let rulesSHA256: String?
        public let toolchainSHA256: String?
        public let runtimeImageSHA256: String?
    }

    public let schemaVersion: Int
    public let release: String
    public let previousRelease: String?
    public let registrySHA256: String
    public let platforms: [String: Platform]
    public let corpusSHA256: String?
    public let verificationReceiptSHA256: String?
}

public enum GuidelinesLockError: LocalizedError, Equatable, Sendable {
    case invalid(String)
    case unavailable(GuidelinesPin)

    public var errorDescription: String? {
        switch self {
        case .invalid(let path): "Invalid or mismatched guideline data in \(path)."
        case .unavailable(let pin): "Pinned guidelines \(pin.guidelinesRelease) (\(pin.guidelinesSHA256)) are unavailable. Restore the pinned release before continuing."
        }
    }
}

/// Raw embedded plain-file bytes from `FaberSpecRegistry/Bundled`.
/// Integrity verification is performed by `FaberSpecEngine.FaberSpecRegistry.resolve(...)`
/// against `pins.lock.json` — callers must not treat direct accessors as pre-verified.
public enum BundledSpecResources {
    public static let lock = Data(PackageResources.pins_lock_json)
    public static let records = Data(PackageResources.registry_json)
    public static let stacks: [PlatformID: Data] = [
        .macos: Data(PackageResources.macos_json), .ios: Data(PackageResources.ios_json),
        .android: Data(PackageResources.android_json), .windows: Data(PackageResources.windows_json),
        .harmonyos: Data(PackageResources.harmonyos_json), .linux: Data(PackageResources.linux_json),
        .web: Data(PackageResources.web_json),
    ]
    public static let rules: [PlatformID: Data] = [
        .macos: Data(PackageResources.macos_yaml), .ios: Data(PackageResources.ios_yaml),
        .android: Data(PackageResources.android_yaml), .windows: Data(PackageResources.windows_yaml),
        .harmonyos: Data(PackageResources.harmony_yaml), .linux: Data(PackageResources.linux_yaml),
        .web: Data(PackageResources.web_yaml),
    ]
}
