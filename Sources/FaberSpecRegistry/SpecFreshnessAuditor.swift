#if FABER_RUST_CORE
import FaberRust
#endif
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

/// Default `Process`-backed toolchain runner with safe fallback when binaries are missing.
public struct SystemToolchainRunner: ToolchainCommandRunner {
    public init() {}

    public func run(executablePath: String, arguments: [String]) -> ToolchainCommandOutput {
        #if FABER_APP_STORE
        _ = (executablePath, arguments)
        return ToolchainCommandOutput(
            exitCode: 126,
            stdout: "",
            stderr: "Subprocess toolchain probing is disabled in Mac App Store sandboxed builds."
        )
        #else
        guard FileManager.default.isExecutableFile(atPath: executablePath) else {
            return ToolchainCommandOutput(
                exitCode: 127,
                stdout: "",
                stderr: "Executable not found: \(executablePath)"
            )
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
            process.waitUntilExit()
            let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let out = String(data: outData, encoding: .utf8) ?? ""
            let err = String(data: errData, encoding: .utf8) ?? ""
            return ToolchainCommandOutput(exitCode: process.terminationStatus, stdout: out, stderr: err)
        } catch {
            return ToolchainCommandOutput(
                exitCode: 126,
                stdout: "",
                stderr: error.localizedDescription
            )
        }
        #endif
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

/// Probes local `actool`, `ictool`, `xcodebuild`, and Apple SDK versions with safe fallback when tools are absent.
public struct SpecFreshnessAuditor: Sendable {
    private let runner: any ToolchainCommandRunner
    private let xcrunPath: String

    public init(
        runner: any ToolchainCommandRunner = SystemToolchainRunner(),
        xcrunPath: String = "/usr/bin/xcrun"
    ) {
        self.runner = runner
        self.xcrunPath = xcrunPath
    }

    public func audit(
        expectedMinMacOSSDK: Double = 26.0,
        timestamp: String = ISO8601DateFormatter().string(from: Date())
    ) -> SpecFreshnessReport {
        var probes: [ToolProbeResult] = []
        var warnings: [String] = []

        // 1. xcodebuild -version
        let xcodeOut = runner.run(executablePath: xcrunPath, arguments: ["xcodebuild", "-version"])
        let xcodeVersion = xcodeOut.succeeded ? Self.parseFirstVersionLine(xcodeOut.stdout) : nil
        probes.append(ToolProbeResult(
            toolName: "xcodebuild",
            available: xcodeOut.succeeded,
            version: xcodeVersion,
            rawOutput: Self.trimmedSummary(xcodeOut)
        ))

        // 2. macOS SDK version
        let macSDKOut = runner.run(executablePath: xcrunPath, arguments: ["--sdk", "macosx", "--show-sdk-version"])
        let macSDKVersion = macSDKOut.succeeded ? Self.parseNumericVersion(macSDKOut.stdout) : nil
        probes.append(ToolProbeResult(
            toolName: "sdk:macosx",
            available: macSDKOut.succeeded && macSDKVersion != nil,
            version: macSDKVersion,
            rawOutput: Self.trimmedSummary(macSDKOut)
        ))

        // 3. iOS SDK version
        let iosSDKOut = runner.run(executablePath: xcrunPath, arguments: ["--sdk", "iphoneos", "--show-sdk-version"])
        let iosSDKVersion = iosSDKOut.succeeded ? Self.parseNumericVersion(iosSDKOut.stdout) : nil
        probes.append(ToolProbeResult(
            toolName: "sdk:iphoneos",
            available: iosSDKOut.succeeded && iosSDKVersion != nil,
            version: iosSDKVersion,
            rawOutput: Self.trimmedSummary(iosSDKOut)
        ))

        // 4. actool availability & version
        let actoolOut = runner.run(executablePath: xcrunPath, arguments: ["actool", "--version"])
        let actoolVersion = actoolOut.succeeded ? Self.parseActoolVersion(actoolOut.stdout) : nil
        probes.append(ToolProbeResult(
            toolName: "actool",
            available: actoolOut.succeeded,
            version: actoolVersion,
            rawOutput: Self.trimmedSummary(actoolOut)
        ))

        // 5. ictool availability (optional Icon Composer CLI introduced in Xcode 26+)
        let ictoolOut = runner.run(executablePath: xcrunPath, arguments: ["--find", "ictool"])
        let ictoolAvailable = ictoolOut.succeeded && !ictoolOut.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        probes.append(ToolProbeResult(
            toolName: "ictool",
            available: ictoolAvailable,
            version: ictoolAvailable ? "present" : nil,
            rawOutput: Self.trimmedSummary(ictoolOut)
        ))

        let anyAppleToolAvailable = probes.contains { $0.available }
        let sdk = macSDKVersion.flatMap { Double($0.split(separator: ".").prefix(2).joined(separator: ".")) }
        let belowFloor = sdk.map { $0 < expectedMinMacOSSDK } ?? false
        let status: FreshnessStatus
        #if FABER_RUST_CORE
        switch faber_spec_freshness_v1(anyAppleToolAvailable ? 1 : 0, actoolOut.succeeded ? 1 : 0,
                                      sdk == nil ? 0 : 1, belowFloor ? 1 : 0) {
        case 0: status = .fresh
        case 1: status = .stale
        default: status = .unavailable
        }
        #else
        if !anyAppleToolAvailable {
            status = .unavailable
        } else {
            status = !actoolOut.succeeded || sdk == nil || belowFloor ? .stale : .fresh
        }
        #endif
        if status == .unavailable {
            warnings.append("No Apple Xcode/SDK tools available via \(xcrunPath); spec freshness check fell back to unavailable.")
            return SpecFreshnessReport(
                auditedAt: timestamp,
                status: .unavailable,
                xcodeVersion: nil,
                macosSDKVersion: nil,
                iosSDKVersion: nil,
                probes: probes,
                warnings: warnings
            )
        }

        if !actoolOut.succeeded {
            warnings.append("xcrun actool is unavailable; .icon / Assets.car compilation cannot be verified locally.")
        }

        if let macSDKVersion, sdk != nil {
            if belowFloor {
                warnings.append("Local macOS SDK \(macSDKVersion) is older than required baseline \(expectedMinMacOSSDK).")
            }
        } else {
            warnings.append("Unable to determine local macOS SDK version via xcrun --sdk macosx --show-sdk-version.")
        }

        if !ictoolAvailable {
            warnings.append("xcrun ictool not found (optional; actool handles .icon compilation).")
        }

        return SpecFreshnessReport(
            auditedAt: timestamp,
            status: status,
            xcodeVersion: xcodeVersion,
            macosSDKVersion: macSDKVersion,
            iosSDKVersion: iosSDKVersion,
            probes: probes,
            warnings: warnings
        )
    }

    private static func trimmedSummary(_ output: ToolchainCommandOutput) -> String {
        let primary = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if !primary.isEmpty {
            return String(primary.prefix(400))
        }
        return String(output.stderr.trimmingCharacters(in: .whitespacesAndNewlines).prefix(400))
    }

    private static func parseFirstVersionLine(_ text: String) -> String? {
        let first = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        return first
    }

    private static func parseNumericVersion(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let token = trimmed.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).first.map(String.init)
        guard let token, token.first?.isNumber == true else { return nil }
        return token
    }

    private static func parseActoolVersion(_ text: String) -> String? {
        // actool --version outputs plist XML containing <key>short-bundle-version</key><string>...</string>
        if let range = text.range(of: "<key>short-bundle-version</key>") {
            let tail = text[range.upperBound...]
            if let start = tail.range(of: "<string>"), let end = tail.range(of: "</string>") {
                return String(tail[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return parseFirstVersionLine(text)
    }
}
