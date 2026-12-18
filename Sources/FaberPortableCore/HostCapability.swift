import FaberSpecRegistry
import Foundation

/// Separates the control-plane host (where CLI/MCP parses requests),
/// the executor host (where operations run), and observed target evidence.
public struct HostEnvironment: Codable, Equatable, Sendable {
    public let controllerOS: String
    public let controllerArch: String
    public let executorOS: String
    public let isolation: String
    public let supportsDaemon: Bool
    public let supportsLocalVM: Bool
    public let supportsBrowserExecution: Bool

    public init(
        controllerOS: String,
        controllerArch: String,
        executorOS: String,
        isolation: String = "in-process",
        supportsDaemon: Bool = false,
        supportsLocalVM: Bool = false,
        supportsBrowserExecution: Bool = false
    ) {
        self.controllerOS = controllerOS
        self.controllerArch = controllerArch
        self.executorOS = executorOS
        self.isolation = isolation
        self.supportsDaemon = supportsDaemon
        self.supportsLocalVM = supportsLocalVM
        self.supportsBrowserExecution = supportsBrowserExecution
    }

    public static var currentOSName: String {
        #if os(macOS)
        return "macos"
        #elseif os(Linux)
        return "linux"
        #elseif os(Windows)
        return "windows"
        #else
        return "unknown"
        #endif
    }

    public static var currentArchName: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    /// Offline in-process portable probe environment: zero daemon, zero VM, zero browser launch.
    public static var currentPortable: HostEnvironment {
        let os = currentOSName
        return HostEnvironment(
            controllerOS: os,
            controllerArch: currentArchName,
            executorOS: os,
            isolation: "in-process",
            supportsDaemon: false,
            supportsLocalVM: false,
            supportsBrowserExecution: false
        )
    }
}

public enum CapabilityAvailability: String, Codable, Equatable, Sendable {
    case available
    case unavailable
    case unverified
}

/// Target evidence populated strictly after real execution against a target.
/// Must remain empty before execution (never copied from controllerOS or requested parameters).
public struct ObservedTargetEvidence: Codable, Equatable, Sendable {
    public let target: String
    public let product: String
    public let observedOS: String
    public let observedArch: String
    public let observedVersion: String
    public let evidenceDigest: String

    public init(
        target: String,
        product: String,
        observedOS: String,
        observedArch: String,
        observedVersion: String,
        evidenceDigest: String
    ) {
        self.target = target
        self.product = product
        self.observedOS = observedOS
        self.observedArch = observedArch
        self.observedVersion = observedVersion
        self.evidenceDigest = evidenceDigest
    }
}

public struct CapabilityEntry: Codable, Equatable, Sendable {
    public let controllerOS: String
    public let controllerArch: String
    public let executorOS: String
    public let isolation: String
    public let target: String
    public let product: String
    public let operation: String
    public let availability: CapabilityAvailability
    public let reason: String
    public let remediation: String
    public let observed: [ObservedTargetEvidence]

    public init(
        controllerOS: String,
        controllerArch: String,
        executorOS: String,
        isolation: String,
        target: String,
        product: String,
        operation: String,
        availability: CapabilityAvailability,
        reason: String,
        remediation: String,
        observed: [ObservedTargetEvidence] = []
    ) {
        self.controllerOS = controllerOS
        self.controllerArch = controllerArch
        self.executorOS = executorOS
        self.isolation = isolation
        self.target = target
        self.product = product
        self.operation = operation
        self.availability = availability
        self.reason = reason
        self.remediation = remediation
        self.observed = observed
    }
}

public struct DesignDescribeReceipt: Codable, Equatable, Sendable {
    public let ok: Bool
    public let mode: String
    public let controllerOS: String
    public let controllerArch: String
    public let executorOS: String
    public let isolation: String
    public let guidelinesRelease: String
    public let guidelinesSHA256: String
    public let supportedOperations: [String]
    public let capabilities: [CapabilityEntry]
    public let observed: [ObservedTargetEvidence]

    public init(
        ok: Bool = true,
        mode: String = "in-process",
        controllerOS: String,
        controllerArch: String,
        executorOS: String,
        isolation: String,
        guidelinesRelease: String,
        guidelinesSHA256: String,
        supportedOperations: [String],
        capabilities: [CapabilityEntry],
        observed: [ObservedTargetEvidence] = []
    ) {
        self.ok = ok
        self.mode = mode
        self.controllerOS = controllerOS
        self.controllerArch = controllerArch
        self.executorOS = executorOS
        self.isolation = isolation
        self.guidelinesRelease = guidelinesRelease
        self.guidelinesSHA256 = guidelinesSHA256
        self.supportedOperations = supportedOperations
        self.capabilities = capabilities
        self.observed = observed
    }
}

public enum HostCapabilityEvaluator {
    public static let portableSupportedOperations = [
        "hig/list",
        "design/describe",
    ]

    public static let readOnlyOperations: Set<String> = [
        "hig/list",
        "design/describe",
        "list",
        "describe",
    ]

    /// Evaluates host capabilities without launching any daemon, VM, browser, or network process.
    /// `observed` is always empty because `describe` performs zero target execution.
    public static func describe(
        environment: HostEnvironment = .currentPortable,
        registry: FaberSpecRegistry = .shared,
        target: String? = nil,
        product: String? = nil,
        operation: String? = nil
    ) -> DesignDescribeReceipt {
        let entries: [CapabilityEntry]
        if let target = normalizedNonEmpty(target)
            ?? (normalizedNonEmpty(product) != nil || normalizedNonEmpty(operation) != nil ? "unspecified" : nil)
        {
            let resolvedProduct = normalizedNonEmpty(product) ?? defaultProduct(for: target)
            let resolvedOperation = normalizedNonEmpty(operation) ?? "design/describe"
            entries = [
                evaluateSingle(
                    environment: environment,
                    target: target,
                    product: resolvedProduct,
                    operation: resolvedOperation
                ),
            ]
        } else {
            var defaultEntries: [CapabilityEntry] = [
                evaluateSingle(
                    environment: environment,
                    target: "guidelines",
                    product: "faber-guidelines",
                    operation: "hig/list"
                ),
                evaluateSingle(
                    environment: environment,
                    target: "host",
                    product: "faber-portable-probe",
                    operation: "design/describe"
                ),
            ]
            // Explicitly surface live execution targets as unavailable on offline portable hosts.
            defaultEntries.append(contentsOf: [
                evaluateSingle(
                    environment: environment,
                    target: "macos",
                    product: "macos-native",
                    operation: "design/open"
                ),
                evaluateSingle(
                    environment: environment,
                    target: "web-safari",
                    product: "safari",
                    operation: "design/verify"
                ),
                evaluateSingle(
                    environment: environment,
                    target: "web-chrome",
                    product: "chrome",
                    operation: "design/verify"
                ),
                evaluateSingle(
                    environment: environment,
                    target: "web-firefox",
                    product: "firefox",
                    operation: "design/verify"
                ),
            ])
            entries = defaultEntries
        }

        return DesignDescribeReceipt(
            ok: true,
            mode: "in-process",
            controllerOS: environment.controllerOS,
            controllerArch: environment.controllerArch,
            executorOS: environment.executorOS,
            isolation: environment.isolation,
            guidelinesRelease: registry.pin.guidelinesRelease,
            guidelinesSHA256: registry.pin.guidelinesSHA256,
            supportedOperations: portableSupportedOperations,
            capabilities: entries,
            observed: []
        )
    }

    public static func evaluateSingle(
        environment: HostEnvironment,
        target: String,
        product: String,
        operation: String
    ) -> CapabilityEntry {
        let opLower = operation.lowercased()
        let targetLower = target.lowercased()
        let productLower = product.lowercased()

        // Pure offline read-only operations are always available in-process on every supported OS.
        let isOfflineGuidelinesQuery = opLower == "hig/list"
            || (opLower == "list" && (targetLower == "guidelines" || PlatformID.allCases.map(\.guidelinesKey).contains(targetLower) || targetLower == "harmonyos"))
        if isOfflineGuidelinesQuery {
            return CapabilityEntry(
                controllerOS: environment.controllerOS,
                controllerArch: environment.controllerArch,
                executorOS: environment.executorOS,
                isolation: "in-process",
                target: target,
                product: product,
                operation: "hig/list",
                availability: .available,
                reason: "Offline read-only guidelines query runs in-process from verified bundled bytes without a host daemon or VM.",
                remediation: "",
                observed: []
            )
        }

        let isOfflineHostDescribe = (opLower == "design/describe" || opLower == "describe")
            && (targetLower == "host" || targetLower == "guidelines" || targetLower == "unspecified")
        if isOfflineHostDescribe {
            return CapabilityEntry(
                controllerOS: environment.controllerOS,
                controllerArch: environment.controllerArch,
                executorOS: environment.executorOS,
                isolation: "in-process",
                target: target,
                product: product,
                operation: "design/describe",
                availability: .available,
                reason: "Offline host capability discovery runs in-process with zero host daemon or VM activation.",
                remediation: "",
                observed: []
            )
        }

        // Any live target or non-read-only operation fails closed when executor capabilities are absent.
        let requiresMacOSExecutor = targetLower == "macos"
            || targetLower == "ios"
            || targetLower == "web-safari"
            || productLower == "safari"
            || productLower == "macos-native"
            || productLower == "ios-native"

        let reason: String
        let remediation: String
        if requiresMacOSExecutor && environment.executorOS != "macos" {
            reason = "Controller OS '\(environment.controllerOS)' / executor OS '\(environment.executorOS)' cannot execute Apple target '\(target)' ('\(product)') for operation '\(operation)'. No daemon, VM, or fallback browser was launched."
            remediation = "Run this operation on a macOS host with the full 'faber' CLI and a provisioned isolated macOS guest VM ('faber vm setup macos')."
        } else if !environment.supportsDaemon || !environment.supportsLocalVM {
            reason = "Offline portable probe on '\(environment.executorOS)' does not launch host daemons, VMs, or live browsers; target '\(target)' ('\(product)') operation '\(operation)' is unavailable."
            remediation = "Use the full macOS 'faber' CLI with 'faberd' and an isolated guest environment ('faber doctor --json' to verify prerequisites)."
        } else {
            reason = "Target '\(target)' ('\(product)') operation '\(operation)' has not been verified by a live probe."
            remediation = "Run 'faber doctor --platform \(targetLower) --json' on an authorized executor host."
        }

        return CapabilityEntry(
            controllerOS: environment.controllerOS,
            controllerArch: environment.controllerArch,
            executorOS: environment.executorOS,
            isolation: "none",
            target: target,
            product: product,
            operation: operation,
            availability: .unavailable,
            reason: reason,
            remediation: remediation,
            observed: []
        )
    }

    private static func normalizedNonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func defaultProduct(for target: String) -> String {
        switch target.lowercased() {
        case "web-safari": return "safari"
        case "web-chrome": return "chrome"
        case "web-firefox": return "firefox"
        case "macos": return "macos-native"
        case "ios": return "ios-native"
        case "android": return "android-native"
        case "windows": return "windows-native"
        case "linux": return "linux-native"
        case "harmony", "harmonyos": return "harmony-native"
        case "guidelines": return "faber-guidelines"
        case "host": return "faber-portable-probe"
        default: return target
        }
    }
}
