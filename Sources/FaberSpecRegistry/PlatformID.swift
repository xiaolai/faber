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

    /// Canonical generated filename for this ecosystem.
    public var fileName: String {
        switch self {
        case .swift: "DS.swift"
        case .css: "tokens.css"
        case .kotlin: "DSTokens.kt"
        case .xaml: "DSResources.xaml"
        case .rust: "ds_tokens.rs"
        case .gtkcss: "gtk-tokens.css"
        case .arkts: "DSTokens.ets"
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

    public var primaryTokenEcosystem: TokenEcosystem {
        switch self {
        case .macos, .ios: .swift
        case .web: .css
        case .android: .kotlin
        case .windows: .xaml
        case .linux: .rust
        case .harmonyos: .arkts
        }
    }

    /// Only macOS supports the `utility.menu-bar` archetype.
    public var supportsMenuBarArchetype: Bool {
        self == .macos
    }

    /// Canonical master icon canvas size in pixels.
    public var defaultIconCanvasSize: Int {
        switch self {
        case .macos, .ios, .harmonyos: 1024
        case .android: 432
        case .windows, .linux, .web: 512
        }
    }
}
