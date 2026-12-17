import FaberSpecRegistry

/// Wire names match the runtime and the v1 schemas, including the shorter "harmony".
public enum FaberPlatform: String, CaseIterable, Codable, Hashable, Sendable {
    case macos, ios, android, windows, linux, harmony, web

    public var specPlatformID: PlatformID {
        switch self {
        case .macos: .macos
        case .ios: .ios
        case .android: .android
        case .windows: .windows
        case .linux: .linux
        case .harmony: .harmonyos
        case .web: .web
        }
    }
}

public enum FaberPosture: String, CaseIterable, Codable, Hashable, Sendable {
    case desktop, phone, tablet, folded, unfolded
    case halfOpen = "half-open"
}
