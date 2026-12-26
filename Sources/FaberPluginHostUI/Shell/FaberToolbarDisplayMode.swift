import AppKit
import SwiftUI

/// Native macOS toolbar display mode supporting `Icon Only` and `Icon and Text` (default).
public enum FaberToolbarDisplayMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case iconOnly
    case iconAndText

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .iconOnly: "Icon Only"
        case .iconAndText: "Icon and Text"
        }
    }

    public var nsDisplayMode: NSToolbar.DisplayMode {
        switch self {
        case .iconOnly: .iconOnly
        case .iconAndText: .iconAndLabel
        }
    }

    public init(nsDisplayMode: NSToolbar.DisplayMode) {
        switch nsDisplayMode {
        case .iconAndLabel, .labelOnly:
            self = .iconAndText
        default:
            self = .iconOnly
        }
    }
}

private struct FaberToolbarDisplayModeKey: EnvironmentKey {
    static let defaultValue: FaberToolbarDisplayMode = .iconAndText
}

public extension EnvironmentValues {
    var faberToolbarDisplayMode: FaberToolbarDisplayMode {
        get { self[FaberToolbarDisplayModeKey.self] }
        set { self[FaberToolbarDisplayModeKey.self] = newValue }
    }
}

public extension View {
    /// Applies the active toolbar display mode purely via SwiftUI label styles (zero `NSToolbar` mutation).
    @ViewBuilder
    func faberToolbarLabelStyle(_ mode: FaberToolbarDisplayMode) -> some View {
        switch mode {
        case .iconOnly:
            self.labelStyle(.iconOnly)
        case .iconAndText:
            self.labelStyle(.titleAndIcon)
        }
    }
}
