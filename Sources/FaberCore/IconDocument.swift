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
        IconPolicy.plate(for: self)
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
        IconPolicy.issues(schema: schemaVersion, name: name, targets: targets.count)
    }
}
