import FaberProtocol
import Foundation

/// High-level runtime family for a Faber target platform.
public enum PlatformFamily: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case desktop
    case mobile
    case web
}

/// Local hypervisor / VM backend managing isolated desktop guests.
public enum PlatformVMBackend: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case tart
    case lima
    case qemuHVF = "qemu-hvf"
}

/// Native or web observation driver family backing live inspection/input.
public enum ObservationDriverKind: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case desktop
    case mobile
    case web
}

/// Canonical declarative capability & runtime metadata descriptor for one of Faber's 7 target platforms.
/// Replaces scattered 7-way `switch` statements across VM lifecycle, observation drivers, and session orchestration.
public struct PlatformCapabilityMetadata: Codable, Equatable, Hashable, Sendable {
    public let platform: LivePlatform
    public let faberPlatform: FaberPlatform
    public let family: PlatformFamily
    public let observationDriver: ObservationDriverKind
    public let vmBackend: PlatformVMBackend?
    public let defaultVMName: String
    public let supportsLocalVM: Bool
    public let supportsCheckpointableLinux: Bool
    public let backKeyName: String
    public let usesPointCoordinates: Bool
    public let supportsDirectSemanticTap: Bool
    public let supportsDirectSemanticType: Bool
    public let syntheticRootAutomationId: String?
    public let logHeaderPrefixes: [String]
    public let installSupported: Bool
    public let remediationCommand: String

    public init(
        platform: LivePlatform,
        faberPlatform: FaberPlatform,
        family: PlatformFamily,
        observationDriver: ObservationDriverKind,
        vmBackend: PlatformVMBackend?,
        defaultVMName: String,
        supportsLocalVM: Bool,
        supportsCheckpointableLinux: Bool = false,
        backKeyName: String = "back",
        usesPointCoordinates: Bool = false,
        supportsDirectSemanticTap: Bool = false,
        supportsDirectSemanticType: Bool = false,
        syntheticRootAutomationId: String? = nil,
        logHeaderPrefixes: [String] = [],
        installSupported: Bool = true,
        remediationCommand: String
    ) {
        self.platform = platform
        self.faberPlatform = faberPlatform
        self.family = family
        self.observationDriver = observationDriver
        self.vmBackend = vmBackend
        self.defaultVMName = defaultVMName
        self.supportsLocalVM = supportsLocalVM
        self.supportsCheckpointableLinux = supportsCheckpointableLinux
        self.backKeyName = backKeyName
        self.usesPointCoordinates = usesPointCoordinates
        self.supportsDirectSemanticTap = supportsDirectSemanticTap
        self.supportsDirectSemanticType = supportsDirectSemanticType
        self.syntheticRootAutomationId = syntheticRootAutomationId
        self.logHeaderPrefixes = logHeaderPrefixes
        self.installSupported = installSupported
        self.remediationCommand = remediationCommand
    }

    /// Canonical ordered descriptor table for all 7 Faber platforms.
    public static let all: [PlatformCapabilityMetadata] = [
        PlatformCapabilityMetadata(
            platform: .web,
            faberPlatform: .web,
            family: .web,
            observationDriver: .web,
            vmBackend: nil,
            defaultVMName: "faber-web",
            supportsLocalVM: false,
            backKeyName: "back",
            usesPointCoordinates: true,
            supportsDirectSemanticTap: true,
            supportsDirectSemanticType: true,
            installSupported: false,
            remediationCommand: "npm i -D playwright"
        ),
        PlatformCapabilityMetadata(
            platform: .ios,
            faberPlatform: .ios,
            family: .mobile,
            observationDriver: .mobile,
            vmBackend: nil,
            defaultVMName: "faber-ios",
            supportsLocalVM: false,
            backKeyName: "back",
            usesPointCoordinates: true,
            syntheticRootAutomationId: "ios-root",
            logHeaderPrefixes: [
                "Filtering the log data using ",
                "Skipping info and debug messages",
                "Timestamp ",
                "Timestamp\t",
                "Log      - ",
                "Activity - ",
            ],
            installSupported: true,
            remediationCommand: "xcode-select --install"
        ),
        PlatformCapabilityMetadata(
            platform: .android,
            faberPlatform: .android,
            family: .mobile,
            observationDriver: .mobile,
            vmBackend: nil,
            defaultVMName: "faber-android",
            supportsLocalVM: false,
            backKeyName: "KEYCODE_BACK",
            usesPointCoordinates: false,
            syntheticRootAutomationId: "android-root",
            logHeaderPrefixes: [
                "--------- beginning of ",
                "--------- switch to ",
            ],
            installSupported: true,
            remediationCommand: "faber target setup android"
        ),
        PlatformCapabilityMetadata(
            platform: .harmony,
            faberPlatform: .harmony,
            family: .mobile,
            observationDriver: .mobile,
            vmBackend: nil,
            defaultVMName: "faber-harmony",
            supportsLocalVM: false,
            backKeyName: "Back",
            usesPointCoordinates: false,
            supportsDirectSemanticType: true,
            installSupported: true,
            remediationCommand: "faber target setup harmony"
        ),
        PlatformCapabilityMetadata(
            platform: .macos,
            faberPlatform: .macos,
            family: .desktop,
            observationDriver: .desktop,
            vmBackend: .tart,
            defaultVMName: MacOSLiveAdapter.defaultVMName,
            supportsLocalVM: true,
            backKeyName: "back",
            usesPointCoordinates: true,
            installSupported: true,
            remediationCommand: "faber vm setup macos"
        ),
        PlatformCapabilityMetadata(
            platform: .linux,
            faberPlatform: .linux,
            family: .desktop,
            observationDriver: .desktop,
            vmBackend: .lima,
            defaultVMName: LinuxLiveAdapter.defaultInstanceName,
            supportsLocalVM: true,
            supportsCheckpointableLinux: true,
            backKeyName: "XF86Back",
            usesPointCoordinates: true,
            syntheticRootAutomationId: "linux-desktop",
            installSupported: true,
            remediationCommand: "faber vm setup linux"
        ),
        PlatformCapabilityMetadata(
            platform: .windows,
            faberPlatform: .windows,
            family: .desktop,
            observationDriver: .desktop,
            vmBackend: .qemuHVF,
            defaultVMName: "faber-windows",
            supportsLocalVM: true,
            backKeyName: "BrowserBack",
            usesPointCoordinates: false,
            supportsDirectSemanticTap: true,
            supportsDirectSemanticType: true,
            installSupported: false,
            remediationCommand: "faber vm setup windows"
        ),
    ]

    private static let byLivePlatform: [LivePlatform: PlatformCapabilityMetadata] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.platform, $0) }
    )

    private static let byFaberPlatform: [FaberPlatform: PlatformCapabilityMetadata] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.faberPlatform, $0) }
    )

    /// Returns the canonical descriptor for a `LivePlatform`.
    public static func descriptor(for platform: LivePlatform) -> PlatformCapabilityMetadata {
        byLivePlatform[platform]!
    }

    /// Returns the canonical descriptor for a `FaberPlatform`.
    public static func descriptor(for platform: FaberPlatform) -> PlatformCapabilityMetadata {
        byFaberPlatform[platform]!
    }

    /// All platforms backed by local isolated VMs (`macos`, `linux`, `windows`).
    public static var localVMPlatforms: [LivePlatform] {
        all.filter(\.supportsLocalVM).map(\.platform)
    }

    /// Resolves a normalized `"back"` key action to the platform's native key symbol.
    public func resolvedBackKey(for action: LiveInputAction) -> LiveInputAction {
        guard case .key(let name) = action, name.lowercased() == "back" else {
            return action
        }
        return .key(name: backKeyName)
    }

    /// Returns `true` if `line` is a tool-emitted log header that should be filtered out of rolling log captures.
    public func isLogHeaderLine(_ line: Substring) -> Bool {
        if logHeaderPrefixes.contains(where: { line.hasPrefix($0) }) {
            return true
        }
        if platform == .ios && line.allSatisfy({ $0 == "-" }) {
            return true
        }
        return false
    }
}
