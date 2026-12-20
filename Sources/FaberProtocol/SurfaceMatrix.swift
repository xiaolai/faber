import FaberRust
import Foundation

/// Canonical 13-Surface Matrix identifiers backed by Rust `core/workbench/src/surface.rs`.
public enum FaberSurfaceID: UInt8, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case macos = 1
    case windows = 2
    case linuxGNOME = 3
    case linuxKDE = 4
    case web = 5
    case iphone = 6
    case ipad = 7
    case iphoneDuo = 8
    case appleWatch = 9
    case appleTV = 10
    case android = 11
    case harmony = 12
    case realMachine = 13

    public var id: UInt8 { rawValue }

    public var wireKey: String {
        switch self {
        case .macos: "macos"
        case .windows: "windows"
        case .linuxGNOME: "linux-gnome"
        case .linuxKDE: "linux-kde"
        case .web: "web"
        case .iphone: "iphone"
        case .ipad: "ipad"
        case .iphoneDuo: "iphone-duo"
        case .appleWatch: "apple-watch"
        case .appleTV: "apple-tv"
        case .android: "android"
        case .harmony: "harmony"
        case .realMachine: "real-machine"
        }
    }

    public var displayTitle: String {
        switch self {
        case .macos: "macOS"
        case .windows: "Windows"
        case .linuxGNOME: "Linux GNOME"
        case .linuxKDE: "Linux KDE"
        case .web: "Web"
        case .iphone: "iPhone"
        case .ipad: "iPad"
        case .iphoneDuo: "iPhone Duo"
        case .appleWatch: "Apple Watch"
        case .appleTV: "Apple TV"
        case .android: "Android"
        case .harmony: "HarmonyOS"
        case .realMachine: "Real Machine (RFB)"
        }
    }

    public var profile: FaberSurfaceDescriptor {
        FaberSurfaceDescriptor(id: self)
    }

    public static var canonicalCount: Int {
        Int(faber_surface_count_v1())
    }

    public static func parse(_ raw: String) -> FaberSurfaceID? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "macos", "mac": .macos
        case "windows", "win": .windows
        case "linux-gnome", "gnome": .linuxGNOME
        case "linux-kde", "kde": .linuxKDE
        case "web", "browser": .web
        case "iphone", "ios": .iphone
        case "ipad", "ipados": .ipad
        case "iphone-duo", "iphoneduo", "duo": .iphoneDuo
        case "apple-watch", "watchos", "watch": .appleWatch
        case "apple-tv", "tvos", "tv": .appleTV
        case "android": .android
        case "harmony", "harmonyos": .harmony
        case "real-machine", "rfb", "vnc": .realMachine
        default: nil
        }
    }
}

/// CoreSimulator family resolved from Rust `FaberSurfaceProfile.sim_family`.
public enum AppleSimulatorFamily: UInt8, CaseIterable, Codable, Hashable, Sendable {
    case none = 0
    case iphone = 1
    case ipad = 2
    case watchos = 3
    case tvos = 4
    case iphoneDuo = 5

    public var runtimePrefix: String? {
        switch self {
        case .iphone, .ipad, .iphoneDuo: "SimRuntime.iOS-"
        case .watchos: "SimRuntime.watchOS-"
        case .tvos: "SimRuntime.tvOS-"
        case .none: nil
        }
    }
}

/// Rust-backed descriptor for one surface in Faber's 13-surface matrix.
public struct FaberSurfaceDescriptor: Equatable, Hashable, Sendable, Identifiable {
    public let id: FaberSurfaceID
    public let defaultViewport: [Int]
    public let simulatorFamily: AppleSimulatorFamily
    public let isPaired: Bool
    public let supportsCrown: Bool
    public let supportsRemoteFocus: Bool
    public let supportsRFBDirect: Bool

    public init(id: FaberSurfaceID) {
        let raw = faber_surface_profile_v1(id.rawValue)
        self.id = id
        self.defaultViewport = [Int(raw.default_width), Int(raw.default_height)]
        self.simulatorFamily = AppleSimulatorFamily(rawValue: raw.sim_family) ?? .none
        self.isPaired = raw.is_paired
        self.supportsCrown = raw.supports_crown
        self.supportsRemoteFocus = raw.supports_remote_focus
        self.supportsRFBDirect = raw.supports_rfb_direct
    }

    public func supportsInput(op: UInt8) -> Bool {
        faber_surface_input_kind_v1(id.rawValue, op)
    }

    public static var allProfiles: [FaberSurfaceDescriptor] {
        FaberSurfaceID.allCases.map(FaberSurfaceDescriptor.init(id:))
    }
}

/// Paired 2-simulator / 2-viewport side-by-side session binding for `iPhone Duo`.
public struct IPhoneDuoBinding: Equatable, Hashable, Codable, Sendable {
    public enum Status: UInt8, Equatable, Hashable, Codable, Sendable {
        case rejected = 0
        case pairedReady = 1
        case awaitingSecondary = 2
    }

    public let primaryUDID: String
    public let secondaryUDID: String
    public let primaryTargetID: String
    public let secondaryTargetID: String
    public let viewport: [Int]
    public let status: Status

    public init(
        primaryUDID: String,
        secondaryUDID: String,
        primaryTargetID: String = "iphone-duo-primary",
        secondaryTargetID: String = "iphone-duo-secondary",
        bothRunning: Bool = true
    ) {
        let trimmedPrimary = primaryUDID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecondary = secondaryUDID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.primaryUDID = trimmedPrimary
        self.secondaryUDID = trimmedSecondary
        self.primaryTargetID = primaryTargetID
        self.secondaryTargetID = secondaryTargetID
        self.viewport = FaberSurfaceID.iphoneDuo.profile.defaultViewport
        let pValid = !trimmedPrimary.isEmpty
        let sValid = !trimmedSecondary.isEmpty
        let distinct = trimmedPrimary.caseInsensitiveCompare(trimmedSecondary) != .orderedSame
        let code = faber_surface_duo_bind_v1(pValid, sValid, distinct, bothRunning)
        self.status = Status(rawValue: code) ?? .rejected
    }

    public var isValid: Bool { status != .rejected }
    public var isReady: Bool { status == .pairedReady }
}
