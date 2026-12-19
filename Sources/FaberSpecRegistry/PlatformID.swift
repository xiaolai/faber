import FaberRust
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
        String(cString: faber_token_filename_v1(code))
    }

    fileprivate var code: UInt8 {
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

    var registryCode: UInt8 {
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

    private var defaults: FaberPlatformDefaults { faber_platform_defaults_v1(registryCode) }
    public var primaryTokenEcosystem: TokenEcosystem {
        TokenEcosystem.allCases.first { $0.code == defaults.token }!
    }
    public var supportsMenuBarArchetype: Bool { defaults.menu }
    public var defaultIconCanvasSize: Int { defaults.canvas }
}
