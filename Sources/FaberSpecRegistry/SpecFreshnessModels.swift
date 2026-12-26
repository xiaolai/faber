import Foundation

/// Output returned by invoking a local developer toolchain command.
public struct ToolchainCommandOutput: Hashable, Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    public var succeeded: Bool { exitCode == 0 }
}

/// Abstraction over local subprocess invocation so `SpecFreshnessAuditor` is deterministic and testable.
public protocol ToolchainCommandRunner: Sendable {
    func run(executablePath: String, arguments: [String]) -> ToolchainCommandOutput
}

/// Portable placeholder `ToolchainCommandRunner` keeping `FaberSpecRegistry` free of OS imports.
/// Host callers should pass `SafeSubprocessToolchainRunner()` from `FaberProtocol`.
public struct SystemToolchainRunner: ToolchainCommandRunner {
    public init() {}

    public func run(executablePath: String, arguments: [String]) -> ToolchainCommandOutput {
        ToolchainCommandOutput(
            exitCode: 127,
            stdout: "",
            stderr: "Host SafeSubprocessToolchainRunner is required to execute '\(executablePath)'."
        )
    }
}

/// Overall freshness verdict for local OS SDK & icon compiler tools.
public enum FreshnessStatus: String, Codable, Hashable, Sendable {
    case fresh
    case stale
    case unavailable
}

/// Probe result for a single local tool or SDK.
public struct ToolProbeResult: Codable, Hashable, Sendable, Identifiable {
    public var id: String { toolName }
    public let toolName: String
    public let available: Bool
    public let version: String?
    public let rawOutput: String

    public init(toolName: String, available: Bool, version: String?, rawOutput: String) {
        self.toolName = toolName
        self.available = available
        self.version = version
        self.rawOutput = rawOutput
    }
}

/// Structured report produced by `SpecFreshnessAuditor`.
public struct SpecFreshnessReport: Codable, Hashable, Sendable {
    public let auditedAt: String
    public let status: FreshnessStatus
    public let xcodeVersion: String?
    public let macosSDKVersion: String?
    public let iosSDKVersion: String?
    public let probes: [ToolProbeResult]
    public let warnings: [String]

    public init(
        auditedAt: String,
        status: FreshnessStatus,
        xcodeVersion: String?,
        macosSDKVersion: String?,
        iosSDKVersion: String?,
        probes: [ToolProbeResult],
        warnings: [String]
    ) {
        self.auditedAt = auditedAt
        self.status = status
        self.xcodeVersion = xcodeVersion
        self.macosSDKVersion = macosSDKVersion
        self.iosSDKVersion = iosSDKVersion
        self.probes = probes
        self.warnings = warnings
    }
}
