import Foundation

/// Supported export platform targets for Faber.
public enum PlatformTarget: String, Codable, CaseIterable, Sendable {
    case apple
    case android
    case windows
    case linux
    case harmony
    case web

    /// Official OS HIG default for whether primary launcher/taskbar/tab icons bake an opaque full-bleed background plate.
    ///
    /// - `false` (**Bare Subject**) on **Windows 11** (Fluent Design 2 unplated taskbar/Start/desktop `.ico`),
    ///   **Linux** (GNOME Adwaita / Freedesktop `hicolor`), and **Web** browser tab favicons (`favicon.ico`/`.svg`,
    ///   while `apple-touch-icon` and W3C `maskable` PWA icons always remain containerized full-bleed).
    /// - `true` (**Containerized**) on **Apple** (macOS/iOS 26/27 Liquid Glass), **Android** (Adaptive), and **HarmonyOS NEXT**.
    public var defaultUsesBackgroundPlate: Bool {
        switch self {
        case .windows, .linux, .web:
            return false
        case .apple, .android, .harmony:
            return true
        }
    }
}

/// Core Faber document descriptor backing `.icon` and `faber.json`.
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
