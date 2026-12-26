import SwiftUI

/// Pure SwiftUI toolbar display mode supporting `Icon Only` and `Icon and Text` (default).
public enum FaberToolbarDisplayMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case iconOnly
    case iconAndText

    public static let defaultMode: FaberToolbarDisplayMode = .iconAndText

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .iconOnly: "Icon Only"
        case .iconAndText: "Icon and Text"
        }
    }

    public static func resolve(rawValue: String?) -> FaberToolbarDisplayMode {
        guard let rawValue, let mode = FaberToolbarDisplayMode(rawValue: rawValue) else {
            return defaultMode
        }
        return mode
    }
}

private struct FaberToolbarDisplayModeKey: EnvironmentKey {
    static let defaultValue: FaberToolbarDisplayMode = .defaultMode
}

public extension EnvironmentValues {
    var faberToolbarDisplayMode: FaberToolbarDisplayMode {
        get { self[FaberToolbarDisplayModeKey.self] }
        set { self[FaberToolbarDisplayModeKey.self] = newValue }
    }
}

public extension View {
    /// Applies the active toolbar display mode purely via SwiftUI label styles (zero AppKit / `NSToolbar` mutation).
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
