import FaberSpecRegistry
import Foundation

/// Canonical visual/conformance audit verdict from `conformance/runner.py` & `grader.py`.
public enum AuditVerdict: String, Codable, Hashable, Sendable {
    case pass = "PASS"
    case fail = "FAIL"
    case skipped = "SKIPPED"
    case infraError = "INFRA_ERROR"
    case reviewRequired = "REVIEW_REQUIRED"
}

/// Single phase record in the deterministic 10-phase audit lifecycle.
public struct AuditPhaseRecord: Codable, Hashable, Sendable {
    public let phase: String
    public let status: String
    public let durationMS: Int
    public let detail: String
    public let commands: [String]

    enum CodingKeys: String, CodingKey {
        case phase
        case status
        case durationMS = "duration_ms"
        case detail
        case commands
    }

    public init(
        phase: String,
        status: String,
        durationMS: Int,
        detail: String = "",
        commands: [String] = []
    ) {
        self.phase = phase
        self.status = status
        self.durationMS = durationMS
        self.detail = detail
        self.commands = commands
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.phase = try container.decode(String.self, forKey: .phase)
        self.status = try container.decode(String.self, forKey: .status)
        self.durationMS = try container.decodeIfPresent(Int.self, forKey: .durationMS) ?? 0
        self.detail = try container.decodeIfPresent(String.self, forKey: .detail) ?? ""
        self.commands = try container.decodeIfPresent([String].self, forKey: .commands) ?? []
    }
}

/// Machine-readable receipt returned by `conformance/runner.py --json`.
public struct AuditReceipt: Codable, Hashable, Sendable {
    public let schemaVersion: String
    public let runID: String
    public let timestamp: String
    public let target: String
    public let platform: String
    public let remoteHost: String?
    public let spikeDir: String
    public let bundleDir: String
    public let verdict: AuditVerdict
    public let reason: String?
    public let lifecycle: [AuditPhaseRecord]
    public let artifacts: [String: String]
    public let bundleDigestSHA256: String

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case runID = "runId"
        case timestamp
        case target
        case platform
        case remoteHost
        case spikeDir
        case bundleDir
        case verdict
        case reason
        case lifecycle
        case artifacts
        case bundleDigestSHA256
    }

    public init(
        schemaVersion: String = "1.0",
        runID: String,
        timestamp: String,
        target: String,
        platform: String,
        remoteHost: String? = nil,
        spikeDir: String,
        bundleDir: String,
        verdict: AuditVerdict,
        reason: String? = nil,
        lifecycle: [AuditPhaseRecord] = [],
        artifacts: [String: String] = [:],
        bundleDigestSHA256: String = ""
    ) {
        self.schemaVersion = schemaVersion
        self.runID = runID
        self.timestamp = timestamp
        self.target = target
        self.platform = platform
        self.remoteHost = remoteHost
        self.spikeDir = spikeDir
        self.bundleDir = bundleDir
        self.verdict = verdict
        self.reason = reason
        self.lifecycle = lifecycle
        self.artifacts = artifacts
        self.bundleDigestSHA256 = bundleDigestSHA256
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(String.self, forKey: .schemaVersion) ?? "1.0"
        self.runID = try container.decode(String.self, forKey: .runID)
        self.timestamp = try container.decode(String.self, forKey: .timestamp)
        self.target = try container.decode(String.self, forKey: .target)
        self.platform = try container.decodeIfPresent(String.self, forKey: .platform) ?? target
        self.remoteHost = try container.decodeIfPresent(String.self, forKey: .remoteHost)
        self.spikeDir = try container.decode(String.self, forKey: .spikeDir)
        self.bundleDir = try container.decode(String.self, forKey: .bundleDir)
        self.verdict = try container.decode(AuditVerdict.self, forKey: .verdict)
        self.reason = try container.decodeIfPresent(String.self, forKey: .reason)
        self.lifecycle = try container.decodeIfPresent([AuditPhaseRecord].self, forKey: .lifecycle) ?? []
        self.artifacts = try container.decodeIfPresent([String: String].self, forKey: .artifacts) ?? [:]
        self.bundleDigestSHA256 = try container.decodeIfPresent(String.self, forKey: .bundleDigestSHA256) ?? ""
    }
}

/// Options passed to `conformance/runner.py`.
public struct AuditOptions: Hashable, Sendable {
    public let target: PlatformID
    public let outputDirectory: URL
    public let remoteHost: String?
    public let baselineDirectory: URL?
    public let browser: String
    public let allowLocalHeadless: Bool
    public let cells: [String]
    public let limaInstance: String?
    public let appCmd: String?
    public let serial: String?
    public let udid: String?
    public let bundleId: String?
    public let url: String?
    public let windowsTransport: String?

    public init(
        target: PlatformID,
        outputDirectory: URL,
        remoteHost: String? = nil,
        baselineDirectory: URL? = nil,
        browser: String = "chromium",
        allowLocalHeadless: Bool = false,
        cells: [String] = [],
        limaInstance: String? = nil,
        appCmd: String? = nil,
        serial: String? = nil,
        udid: String? = nil,
        bundleId: String? = nil,
        url: String? = nil,
        windowsTransport: String? = nil
    ) {
        self.target = target
        self.outputDirectory = outputDirectory
        self.remoteHost = remoteHost
        self.baselineDirectory = baselineDirectory
        self.browser = browser
        self.allowLocalHeadless = allowLocalHeadless
        self.cells = cells
        self.limaInstance = limaInstance
        self.appCmd = appCmd
        self.serial = serial
        self.udid = udid
        self.bundleId = bundleId
        self.url = url
        self.windowsTransport = windowsTransport
    }
}

/// Swift bridge wrapping `conformance/runner.py` with typed JSON decoding.
public struct AuditRunnerBridge: Sendable {
    private let runner: ConformanceProcessRunner

    public init(
        conformanceDirectory: URL? = nil,
        pythonExecutable: String = "python3"
    ) {
        self.runner = ConformanceProcessRunner(
            conformanceDirectory: conformanceDirectory,
            pythonExecutable: pythonExecutable
        )
    }

    /// Executes `conformance/runner.py` for `spikeDirectory` and decodes the `AuditReceipt`.
    public func run(
        spikeDirectory: URL,
        options: AuditOptions
    ) throws -> AuditReceipt {
        var args: [String] = [
            spikeDirectory.path,
            "--target", options.target.rawValue,
            "--out", options.outputDirectory.path,
            "--browser", options.browser,
            "--json",
        ]
        if let remoteHost = options.remoteHost, !remoteHost.isEmpty {
            args.append(contentsOf: ["--remote", remoteHost])
        }
        if let baseline = options.baselineDirectory {
            args.append(contentsOf: ["--baseline", baseline.path])
        }
        if options.allowLocalHeadless {
            args.append("--allow-local-headless")
        }
        if !options.cells.isEmpty {
            args.append(contentsOf: ["--cells", options.cells.joined(separator: ",")])
        }
        if let lima = options.limaInstance, !lima.isEmpty {
            args.append(contentsOf: ["--lima-instance", lima])
        }
        if let appCmd = options.appCmd, !appCmd.isEmpty {
            args.append(contentsOf: ["--app-cmd", appCmd])
        }
        if let serial = options.serial, !serial.isEmpty {
            args.append(contentsOf: ["--serial", serial])
        }
        if let udid = options.udid, !udid.isEmpty {
            args.append(contentsOf: ["--udid", udid])
        }
        if let bundleId = options.bundleId, !bundleId.isEmpty {
            args.append(contentsOf: ["--bundle-id", bundleId])
        }
        if let url = options.url, !url.isEmpty {
            args.append(contentsOf: ["--url", url])
        }
        if let winTransport = options.windowsTransport, !winTransport.isEmpty {
            args.append(contentsOf: ["--windows-transport", winTransport])
        }

        let output = try runner.run(scriptName: "runner.py", arguments: args)
        guard !output.stdout.isEmpty else {
            throw ConformanceBridgeError.executionFailed(
                script: "runner.py",
                exitCode: output.exitCode,
                stderr: output.stderrString,
                stdout: output.stdoutString
            )
        }

        do {
            return try JSONDecoder().decode(AuditReceipt.self, from: output.stdout)
        } catch {
            throw ConformanceBridgeError.invalidJSONOutput(
                script: "runner.py",
                detail: error.localizedDescription,
                rawOutput: output.stdoutString
            )
        }
    }
}
