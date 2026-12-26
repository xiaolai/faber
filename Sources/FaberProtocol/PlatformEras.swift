import FaberRust
import Foundation

/// Routing old manifests remains possible, but no evaluation may infer "latest".
public struct MissingPlatformEra: LocalizedError, Equatable, Sendable {
    public let platform: FaberPlatform?
    public var errorDescription: String? {
        let example: String = switch platform {
        case .web, nil: "platforms.web.baseline"
        case .macos: "platforms.macos.targetOS"
        case .ios: "platforms.ios.targetOS"
        case .windows: "platforms.windows.targetOS"
        case .android: "platforms.android.targetSdk"
        case .harmony: "platforms.harmony.target"
        case .linux: "platforms.linux.gtk"
        }
        return "Declare target OS versions under platforms: in faber.yaml (e.g. \(example)) to run guideline checks."
    }
}

extension FaberManifest {
    public func requirePlatformEras() throws -> PlatformEras {
        guard let platforms else { throw MissingPlatformEra(platform: nil) }
        for target in targets.keys.sorted() {
            if let entry = targets[target] {
                _ = try platforms.targetVersion(for: entry.platform, desktop: entry.desktop)
            }
        }
        return platforms
    }
}

private func versionRange(_ target: String, _ since: String, _ until: String? = nil,
                          harmony: Bool = false) throws -> Bool {
    for case let value? in [target, since, until] where value.utf8.contains(0) {
        throw ManifestError("Invalid era version '\(value)'")
    }
    switch faber_era_range_v1(target, since, until, harmony) {
    case 0: return false
    case 1: return true
    case 2: throw ManifestError("Rule since exceeds until")
    case 3: throw ManifestError("Invalid era version '\(target)'")
    case 4: throw ManifestError("Invalid era version '\(since)'")
    default: throw ManifestError("Invalid era version '\(until ?? "")'")
    }
}

public struct PlatformEras: Codable, Equatable, Sendable {
    public let apple: Apple?
    public let macos: Apple?
    public let ios: Apple?
    public let windows: Windows?
    public let android: Android?
    public let harmony: Harmony?
    public let linux: Linux?
    public let web: Web?

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        guard !c.allKeys.isEmpty else { throw MissingPlatformEra(platform: nil) }
        apple = try c.decodeIfPresent(Apple.self, forKey: .apple)
        macos = try c.decodeIfPresent(Apple.self, forKey: .macos)
        ios = try c.decodeIfPresent(Apple.self, forKey: .ios)
        if !faber_era_apple_v1(apple != nil, macos != nil, ios != nil) {
            throw ManifestError("Use a shared apple era or individual macos and ios eras")
        }
        windows = try c.decodeIfPresent(Windows.self, forKey: .windows)
        android = try c.decodeIfPresent(Android.self, forKey: .android)
        harmony = try c.decodeIfPresent(Harmony.self, forKey: .harmony)
        linux = try c.decodeIfPresent(Linux.self, forKey: .linux)
        web = try c.decodeIfPresent(Web.self, forKey: .web)
    }

    public struct Apple: Codable, Equatable, Sendable {
        public let minOS: String
        public let targetOS: String

        public init(from decoder: Decoder) throws {
            let c = try decoder.strictFields(CodingKeys.self)
            minOS = try c.decode(String.self, forKey: .minOS)
            targetOS = try c.decode(String.self, forKey: .targetOS)
            guard try versionRange(targetOS, minOS) else { throw ManifestError("Apple minOS exceeds targetOS") }
        }
    }

    public struct Windows: Codable, Equatable, Sendable {
        public let minOS: String
        public let targetOS: String
        public let winAppSDK: String

        public init(from decoder: Decoder) throws {
            let c = try decoder.strictFields(CodingKeys.self)
            minOS = try c.decode(String.self, forKey: .minOS)
            targetOS = try c.decode(String.self, forKey: .targetOS)
            winAppSDK = try c.decode(String.self, forKey: .winAppSDK)
            _ = try versionRange(winAppSDK, winAppSDK)
            guard try versionRange(targetOS, minOS) else { throw ManifestError("Windows minOS exceeds targetOS") }
        }
    }

    public struct Android: Codable, Equatable, Sendable {
        public let minSdk: Int
        public let targetSdk: Int
        public let compileSdk: Int
        public let material: String

        public init(from decoder: Decoder) throws {
            let c = try decoder.strictFields(CodingKeys.self)
            minSdk = try c.decode(Int.self, forKey: .minSdk)
            targetSdk = try c.decode(Int.self, forKey: .targetSdk)
            compileSdk = try c.decode(Int.self, forKey: .compileSdk)
            material = try c.decode(String.self, forKey: .material)
            _ = try versionRange(material, material)
            guard faber_era_sdk_v1(Int64(minSdk), Int64(targetSdk), Int64(compileSdk)) else {
                throw ManifestError("Android requires 0 < minSdk <= targetSdk <= compileSdk")
            }
        }
    }

    public struct Harmony: Codable, Equatable, Sendable {
        public let compatible: String
        public let target: String
        public let compile: String

        public init(from decoder: Decoder) throws {
            let c = try decoder.strictFields(CodingKeys.self)
            compatible = try c.decode(String.self, forKey: .compatible)
            target = try c.decode(String.self, forKey: .target)
            compile = try c.decode(String.self, forKey: .compile)
            guard try versionRange(target, compatible, harmony: true),
                  try versionRange(compile, target, harmony: true) else {
                throw ManifestError("Harmony requires compatible <= target <= compile")
            }
        }
    }

    public struct Linux: Codable, Equatable, Sendable {
        public let gtk: String?
        public let libadwaita: String?
        public let qt: String?
        public let kirigami: String?

        public init(from decoder: Decoder) throws {
            let c = try decoder.strictFields(CodingKeys.self)
            gtk = try c.decodeIfPresent(String.self, forKey: .gtk)
            libadwaita = try c.decodeIfPresent(String.self, forKey: .libadwaita)
            qt = try c.decodeIfPresent(String.self, forKey: .qt)
            kirigami = try c.decodeIfPresent(String.self, forKey: .kirigami)
            guard faber_project_pairs_v1(gtk != nil, libadwaita != nil, qt != nil, kirigami != nil) else {
                throw ManifestError("Linux requires a gtk/libadwaita pair, a qt/kirigami pair, or both")
            }
            for case let version? in [gtk, libadwaita, qt, kirigami] { _ = try versionRange(version, version) }
        }
    }

    public struct Web: Codable, Equatable, Sendable {
        public let baseline: String
        public let wcag: String

        public init(from decoder: Decoder) throws {
            let c = try decoder.strictFields(CodingKeys.self)
            baseline = try c.decode(String.self, forKey: .baseline)
            wcag = try c.decode(String.self, forKey: .wcag)
            let bytes = Array(baseline.utf8)
            guard bytes.count == 4, faber_baseline_year_v1(bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }) else { throw ManifestError("Web baseline must be a four-digit year") }
            _ = try versionRange(wcag, wcag)
        }
    }

    public func targetVersion(for platform: FaberPlatform, desktop: LinuxDesktop? = nil) throws -> String {
        let desktopID: UInt8 = switch desktop { case nil: 0; case .gnome: 1; case .kde: 2 }
        let source = faber_era_source_v1(ProjectTargetPolicy.platformID(platform), desktopID,
                                         macos != nil, ios != nil, linux?.gtk != nil)
        let version: String? = switch source {
        case 0: apple?.targetOS
        case 1: macos?.targetOS
        case 2: ios?.targetOS
        case 3: android.map { String($0.targetSdk) }
        case 4: windows?.targetOS
        case 5: linux?.gtk
        case 6: harmony?.target
        case 7: web?.baseline
        case 8: linux?.qt
        default: nil
        }
        guard let version else { throw MissingPlatformEra(platform: platform) }
        return version
    }

    /// Rule bounds are inclusive and use the target era, never the deployment floor.
    public func applies(to platform: FaberPlatform, desktop: LinuxDesktop? = nil, since: String, until: String? = nil) throws -> Bool {
        try versionRange(targetVersion(for: platform, desktop: desktop), since, until, harmony: platform == .harmony)
    }
}
