import Foundation

/// Canonical token output ecosystems emitted by `FaberTokens`.
public enum TokenEcosystem: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case swift
    case css
    case kotlin
    case xaml
    case rust
    case gtkcss = "gtk-css"
    case arkts

    public var id: String { rawValue }

    public var registryCode: UInt8 {
        switch self {
        case .swift: 1
        case .css: 2
        case .kotlin: 3
        case .xaml: 4
        case .rust: 5
        case .gtkcss: 6
        case .arkts: 7
        }
    }

    public var displayName: String {
        switch self {
        case .swift: "SwiftUI (Apple)"
        case .css: "CSS Custom Properties (Web)"
        case .kotlin: "Jetpack Compose (Android)"
        case .xaml: "WinUI 3 XAML (Windows)"
        case .rust: "GTK4 / Libadwaita (Linux Rust)"
        case .gtkcss: "GTK4 / Libadwaita CSS (Linux)"
        case .arkts: "ArkUI ArkTS (HarmonyOS NEXT)"
        }
    }
}

/// The 7 target platforms supported across Faber Icon Studio and Faber v2 UI Spike Compiler.
public enum PlatformID: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case macos
    case ios
    case android
    case windows
    case linux
    case harmonyos
    case web

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .macos: "macOS"
        case .ios: "iOS / iPadOS"
        case .android: "Android"
        case .windows: "Windows 11"
        case .linux: "Linux (GTK4 / Libadwaita)"
        case .harmonyos: "HarmonyOS NEXT"
        case .web: "Web / PWA"
        }
    }

    public var registryCode: UInt8 {
        switch self {
        case .macos: 0
        case .ios: 1
        case .android: 2
        case .windows: 3
        case .linux: 4
        case .harmonyos: 5
        case .web: 6
        }
    }

    /// The public wire name differs from the historical stack directory name.
    public var guidelinesKey: String { self == .harmonyos ? "harmony" : rawValue }
}
