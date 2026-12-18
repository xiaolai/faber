import FaberSpecRegistry
import Foundation

public enum PortableGuidelinesError: Error, LocalizedError, Equatable, Sendable {
    case missingRulePack(platform: String)
    case invalidUTF8(platform: String)
    case invalidDocument(platform: String, detail: String)
    case invalidPlatform(String)
    case invalidPagination(String)

    public var errorDescription: String? {
        switch self {
        case .missingRulePack(let platform):
            "Verified rule pack is missing for platform '\(platform)'."
        case .invalidUTF8(let platform):
            "Verified rule pack for platform '\(platform)' is not valid UTF-8."
        case .invalidDocument(let platform, let detail):
            "Invalid guidelines YAML for platform '\(platform)': \(detail)"
        case .invalidPlatform(let raw):
            "Unknown platform '\(raw)'. Expected one of: macos, ios, android, windows, linux, harmony, web."
        case .invalidPagination(let detail):
            detail
        }
    }
}

public struct PortableCompactHIGListReceipt: Codable, Equatable, Sendable {
    public let ok: Bool
    public let mode: String
    public let total: Int
    public let count: Int
    public let offset: Int
    public let limit: Int
    public let truncated: Bool
    public let compact: Bool
    public let rules: [CompactGuidelineRule]

    public init(
        ok: Bool = true,
        mode: String = "local",
        total: Int,
        count: Int,
        offset: Int,
        limit: Int,
        truncated: Bool,
        compact: Bool = true,
        rules: [CompactGuidelineRule]
    ) {
        self.ok = ok
        self.mode = mode
        self.total = total
        self.count = count
        self.offset = offset
        self.limit = limit
        self.truncated = truncated
        self.compact = compact
        self.rules = rules
    }
}

public struct PortableFullHIGListReceipt: Codable, Equatable, Sendable {
    public let ok: Bool
    public let mode: String
    public let total: Int
    public let count: Int
    public let offset: Int
    public let limit: Int
    public let truncated: Bool
    public let compact: Bool
    public let rules: [GuidelineRule]

    public init(
        ok: Bool = true,
        mode: String = "local",
        total: Int,
        count: Int,
        offset: Int,
        limit: Int,
        truncated: Bool,
        compact: Bool = false,
        rules: [GuidelineRule]
    ) {
        self.ok = ok
        self.mode = mode
        self.total = total
        self.count = count
        self.offset = offset
        self.limit = limit
        self.truncated = truncated
        self.compact = compact
        self.rules = rules
    }
}

/// Verified, symlink-free, in-memory guidelines store.
/// Always parses the exact bytes verified by `FaberSpecRegistry` against `pins.lock.json`,
/// never searching working directories, user home, or host app bundles for fallback files.
public struct PortableGuidelinesStore: Sendable {
    public let registry: FaberSpecRegistry

    public init(registry: FaberSpecRegistry = .shared) {
        self.registry = registry
    }

    /// Resolves and verifies a guidelines root (or embedded bundled bytes when `root == nil`).
    /// Fails closed on any missing file, malformed lock, or SHA-256 tamper.
    public static func load(root: URL? = nil, expected: GuidelinesPin? = nil) throws -> Self {
        let verified = try FaberSpecRegistry.resolve(root: root, expected: expected)
        return Self(registry: verified)
    }

    public static func parsePlatform(_ raw: String) throws -> PlatformID {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "macos": return .macos
        case "ios": return .ios
        case "android": return .android
        case "windows": return .windows
        case "linux": return .linux
        case "harmony", "harmonyos": return .harmonyos
        case "web": return .web
        default:
            throw PortableGuidelinesError.invalidPlatform(raw)
        }
    }

    public static func validatePagination(limit: Int?, offset: Int?) throws -> (limit: Int, offset: Int) {
        let resolvedLimit = limit ?? 50
        let resolvedOffset = offset ?? 0
        guard (1...500).contains(resolvedLimit) else {
            throw PortableGuidelinesError.invalidPagination("Option 'limit' must be an integer in 1...500.")
        }
        guard resolvedOffset >= 0 else {
            throw PortableGuidelinesError.invalidPagination("Option 'offset' must be an integer >= 0.")
        }
        return (resolvedLimit, resolvedOffset)
    }

    /// Parses rules directly from the verified in-memory rule pack bytes.
    /// Fails closed if any requested platform's rule pack is missing or malformed.
    public func loadRules(platform: PlatformID? = nil) throws -> [GuidelineRule] {
        let targets: [PlatformID]
        if let platform {
            targets = [platform]
        } else {
            targets = PlatformID.allCases.sorted { $0.guidelinesKey < $1.guidelinesKey }
        }

        var rules: [GuidelineRule] = []
        for target in targets {
            let key = target.guidelinesKey
            guard let bytes = registry.rulePacks[target] else {
                throw PortableGuidelinesError.missingRulePack(platform: key)
            }
            let parsed = try Self.parseRules(from: bytes, platformKey: key)
            rules.append(contentsOf: parsed)
        }
        return rules
    }

    public static func parseRules(from bytes: Data, platformKey: String) throws -> [GuidelineRule] {
        guard let raw = String(data: bytes, encoding: .utf8) else {
            throw PortableGuidelinesError.invalidUTF8(platform: platformKey)
        }
        let path = "guidelines/\(platformKey)/rules.yaml"
        let parsed: PortableYAMLValue
        do {
            parsed = try PortableYAMLParser.parse(raw, path: path)
        } catch let error as PortableYAMLError {
            throw PortableGuidelinesError.invalidDocument(platform: platformKey, detail: error.localizedDescription)
        }
        guard let doc = parsed.mapValue else {
            throw PortableGuidelinesError.invalidDocument(platform: platformKey, detail: "Root document must be a mapping.")
        }
        guard let ruleList = doc["rules"]?.arrayValue else {
            throw PortableGuidelinesError.invalidDocument(platform: platformKey, detail: "Missing 'rules' sequence.")
        }

        let resolvedPlatform = doc["platform"]?.stringValue ?? platformKey
        var rules: [GuidelineRule] = []
        rules.reserveCapacity(ruleList.count)
        for (idx, item) in ruleList.enumerated() {
            guard let m = item.mapValue, let id = m["id"]?.stringValue, !id.isEmpty else {
                throw PortableGuidelinesError.invalidDocument(
                    platform: platformKey,
                    detail: "Rule entry at index \(idx) is missing a non-empty 'id'."
                )
            }
            let aliases = (m["legacy_aliases"]?.arrayValue ?? []).compactMap(\.stringValue)
            rules.append(
                GuidelineRule(
                    id: id,
                    platform: resolvedPlatform,
                    tier: m["tier"]?.stringValue ?? "static",
                    severity: m["severity"]?.stringValue ?? "error",
                    confidence: m["confidence"]?.stringValue ?? "measured",
                    title: m["title"]?.stringValue ?? id,
                    description: m["description"]?.stringValue ?? "",
                    appliesWhen: m["applies_when"]?.stringValue ?? "",
                    skipWhen: m["skip_when"]?.stringValue ?? "",
                    officialCitation: m["official_citation"]?.stringValue ?? "",
                    nativeFix: m["native_fix"]?.stringValue ?? "",
                    legacyAliases: aliases,
                    engineID: m["engine_id"]?.stringValue,
                    since: m["since"]?.stringValue,
                    until: m["until"]?.stringValue,
                    threshold: m["threshold"]?.stringValue,
                    goldenSnippet: m["golden_snippet"]?.stringValue
                )
            )
        }
        return rules
    }

    public func listCompact(
        platform: PlatformID? = nil,
        limit: Int? = nil,
        offset: Int? = nil
    ) throws -> PortableCompactHIGListReceipt {
        let (resolvedLimit, resolvedOffset) = try Self.validatePagination(limit: limit, offset: offset)
        let all = try loadRules(platform: platform)
        let sliced = resolvedOffset < all.count
            ? Array(all[resolvedOffset..<min(all.count, resolvedOffset + resolvedLimit)])
            : []
        let compactRules = sliced.map {
            CompactGuidelineRule(id: $0.id, platform: $0.platform, severity: $0.severity, title: $0.title)
        }
        return PortableCompactHIGListReceipt(
            total: all.count,
            count: compactRules.count,
            offset: resolvedOffset,
            limit: resolvedLimit,
            truncated: resolvedOffset + compactRules.count < all.count,
            rules: compactRules
        )
    }

    public func listFull(
        platform: PlatformID? = nil,
        limit: Int? = nil,
        offset: Int? = nil
    ) throws -> PortableFullHIGListReceipt {
        let (resolvedLimit, resolvedOffset) = try Self.validatePagination(limit: limit, offset: offset)
        let all = try loadRules(platform: platform)
        let sliced = resolvedOffset < all.count
            ? Array(all[resolvedOffset..<min(all.count, resolvedOffset + resolvedLimit)])
            : []
        return PortableFullHIGListReceipt(
            total: all.count,
            count: sliced.count,
            offset: resolvedOffset,
            limit: resolvedLimit,
            truncated: resolvedOffset + sliced.count < all.count,
            rules: sliced
        )
    }
}
