import Foundation

/// Supported export platform targets for Icon Smith.
public enum PlatformTarget: String, Codable, CaseIterable, Sendable {
    case apple
    case android
    case windows
    case linux
    case harmony
    case web
}

/// Core Icon Smith document descriptor backing `.icon` and `icon-smith.json`.
public struct IconDocument: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var name: String
    public var bundleIdentifier: String?
    public var targets: [PlatformTarget]

    public init(
        schemaVersion: Int = IconDocument.currentSchemaVersion,
        name: String,
        bundleIdentifier: String? = nil,
        targets: [PlatformTarget] = PlatformTarget.allCases
    ) {
        self.schemaVersion = schemaVersion
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.targets = targets
    }

    public func validate() -> [String] {
        var issues: [String] = []
        if schemaVersion < 1 {
            issues.append("schemaVersion must be >= 1")
        }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append("name must not be empty")
        }
        if targets.isEmpty {
            issues.append("at least one platform target is required")
        }
        return issues
    }
}
