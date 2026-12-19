import Foundation

/// Routing old manifests remains possible, but no evaluation may infer "latest".
public struct MissingPlatformEra: LocalizedError, Equatable, Sendable {
    public let platform: FaberPlatform?
    public var errorDescription: String? {
        "Declare platforms\(platform.map { "." + $0.rawValue } ?? "") in faber.yaml before evaluating guidelines."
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

/// Numeric components keep 10.0.9 below 10.0.10. Compare Harmony's parenthesized
/// API level only after comparing its OS version, including implied trailing zeros.
private struct Version: Comparable {
    let components: [UInt64]
    let api: UInt64

    init(_ text: String, harmony: Bool = false) throws {
        let parts = text.split(separator: "(", omittingEmptySubsequences: false)
        guard let main = parts.first, main.wholeMatch(of: /[0-9]+(?:\.[0-9]+)*/) != nil else {
            throw ManifestError("Invalid era version '\(text)'")
        }
        var numbers = try main.split(separator: ".").map {
            guard let n = UInt64($0) else { throw ManifestError("Invalid era version '\(text)'") }
            return n
        }
        while numbers.last == 0 { numbers.removeLast() }
        components = numbers
        if parts.count == 1 {
            api = 0
        } else if harmony, parts.count == 2, parts[1].wholeMatch(of: /[0-9]+\)/) != nil,
                  let level = UInt64(parts[1].dropLast()) {
            api = level
        } else {
            throw ManifestError("Invalid era version '\(text)'")
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.components == rhs.components { return lhs.api < rhs.api }
        return lhs.components.lexicographicallyPrecedes(rhs.components)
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
        if apple != nil && (macos != nil || ios != nil) {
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
            guard try Version(minOS) <= Version(targetOS) else { throw ManifestError("Apple minOS exceeds targetOS") }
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
            _ = try Version(winAppSDK)
            guard try Version(minOS) <= Version(targetOS) else { throw ManifestError("Windows minOS exceeds targetOS") }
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
            _ = try Version(material)
            guard minSdk > 0, minSdk <= targetSdk, targetSdk <= compileSdk else {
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
            let version = try Version(target, harmony: true)
            guard try Version(compatible, harmony: true) <= version, version <= (try Version(compile, harmony: true)) else {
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
            guard gtk != nil || qt != nil, (gtk == nil) == (libadwaita == nil), (qt == nil) == (kirigami == nil) else {
                throw ManifestError("Linux requires a gtk/libadwaita pair, a qt/kirigami pair, or both")
            }
            for case let version? in [gtk, libadwaita, qt, kirigami] { _ = try Version(version) }
        }
    }

    public struct Web: Codable, Equatable, Sendable {
        public let baseline: String
        public let wcag: String

        public init(from decoder: Decoder) throws {
            let c = try decoder.strictFields(CodingKeys.self)
            baseline = try c.decode(String.self, forKey: .baseline)
            wcag = try c.decode(String.self, forKey: .wcag)
            guard baseline.wholeMatch(of: /[0-9]{4}/) != nil else { throw ManifestError("Web baseline must be a four-digit year") }
            _ = try Version(wcag)
        }
    }

    public func targetVersion(for platform: FaberPlatform, desktop: LinuxDesktop? = nil) throws -> String {
        let version: String? = switch platform {
        case .macos: (macos ?? apple)?.targetOS
        case .ios: (ios ?? apple)?.targetOS
        case .android: android.map { String($0.targetSdk) }
        case .windows: windows?.targetOS
        case .harmony: harmony?.target
        case .linux:
            switch desktop {
            case .gnome: linux?.gtk
            case .kde: linux?.qt
            case nil: linux?.gtk ?? linux?.qt
            }
        case .web: web?.baseline
        }
        guard let version else { throw MissingPlatformEra(platform: platform) }
        return version
    }

    /// Rule bounds are inclusive and use the target era, never the deployment floor.
    public func applies(to platform: FaberPlatform, desktop: LinuxDesktop? = nil, since: String, until: String? = nil) throws -> Bool {
        let target = try Version(targetVersion(for: platform, desktop: desktop), harmony: platform == .harmony)
        let first = try Version(since, harmony: platform == .harmony)
        guard let until else { return first <= target }
        let last = try Version(until, harmony: platform == .harmony)
        guard first <= last else { throw ManifestError("Rule since exceeds until") }
        return first <= target && target <= last
    }
}
