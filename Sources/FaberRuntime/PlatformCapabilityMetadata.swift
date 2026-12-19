import FaberRust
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
    public static let all: [PlatformCapabilityMetadata] = (1...LivePlatform.allCases.count).map { index in
        let tag = UInt8(faber_adapter_live_order_v1(UInt8(index)))
        let name = AdapterWorkflow.label(.platform, tag)!
        let family = AdapterWorkflow.label(.family, UInt8(faber_adapter_live_family_v1(tag)))!
        let backend = AdapterWorkflow.label(.backend, UInt8(faber_adapter_live_backend_v1(tag)))
        let flags = faber_adapter_live_capabilities_v1(tag)
        return PlatformCapabilityMetadata(
            platform: LivePlatform(rawValue: name)!,
            faberPlatform: FaberPlatform(rawValue: name)!,
            family: PlatformFamily(rawValue: family)!,
            observationDriver: ObservationDriverKind(rawValue: family)!,
            vmBackend: backend.flatMap(PlatformVMBackend.init(rawValue:)),
            defaultVMName: "faber-" + name,
            supportsLocalVM: backend != nil,
            supportsCheckpointableLinux: flags & 2 != 0,
            backKeyName: AdapterWorkflow.label(.back, tag)!,
            usesPointCoordinates: flags & 1 != 0,
            supportsDirectSemanticTap: flags & 4 != 0,
            supportsDirectSemanticType: flags & 8 != 0,
            syntheticRootAutomationId: AdapterWorkflow.label(.syntheticRoot, tag),
            logHeaderPrefixes: AdapterWorkflow.headers(tag),
            installSupported: flags & 16 != 0,
            remediationCommand: AdapterWorkflow.label(.remediation, tag)!
        )
    }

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
        AdapterWorkflow.logHeader(
            prefix: logHeaderPrefixes.contains { line.hasPrefix($0) },
            ios: platform == .ios, dashes: line.allSatisfy { $0 == "-" }
        )
    }
}
