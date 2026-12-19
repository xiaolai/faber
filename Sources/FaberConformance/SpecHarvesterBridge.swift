import FaberRust
import FaberProtocol
import Foundation

/// Read-only snapshot of `faber.lock.json` recorded by `conformance/harvest.py`.
public struct HarvestLockSnapshot: Codable, Hashable, Sendable {
    public let path: String
    public let sha256: String
    public let readOnly: Bool

    public init(path: String, sha256: String, readOnly: Bool = true) {
        self.path = path
        self.sha256 = sha256
        self.readOnly = readOnly
    }
}

/// Polymorphic JSON scalar/list value used for `current`/`proposed` fields in `HarvestProposal`.
public enum HarvestProposalValue: Codable, Hashable, Sendable {
    case string(String)
    case list([String])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let str = try? container.decode(String.self) {
            self = .string(str)
        } else if let arr = try? container.decode([String].self) {
            self = .list(arr)
        } else {
            self = .null
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s):
            try container.encode(s)
        case .list(let arr):
            try container.encode(arr)
        case .null:
            try container.encodeNil()
        }
    }

    public var displayString: String {
        switch self {
        case .string(let s): s
        case .list(let arr): arr.joined(separator: ", ")
        case .null: "null"
        }
    }
}

/// Single proposed non-mutating spec delta emitted by `conformance/harvest.py`.
public struct HarvestProposal: Codable, Hashable, Sendable {
    public let platform: String
    public let field: String
    public let current: HarvestProposalValue
    public let proposed: HarvestProposalValue
    public let source: String
    public let kind: String

    public init(
        platform: String,
        field: String,
        current: HarvestProposalValue,
        proposed: HarvestProposalValue,
        source: String,
        kind: String
    ) {
        self.platform = platform
        self.field = field
        self.current = current
        self.proposed = proposed
        self.source = source
        self.kind = kind
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.platform = try container.decode(String.self, forKey: .platform)
        self.field = try container.decode(String.self, forKey: .field)
        self.current = try container.decodeIfPresent(HarvestProposalValue.self, forKey: .current) ?? .null
        self.proposed = try container.decodeIfPresent(HarvestProposalValue.self, forKey: .proposed) ?? .null
        self.source = try container.decode(String.self, forKey: .source)
        self.kind = try container.decode(String.self, forKey: .kind)
    }
}

/// Read-only structured SDK harvest report returned by `conformance/harvest.py --json`.
public struct HarvestReport: Codable, Hashable, Sendable {
    public enum Status: String, Codable, Sendable {
        case clean = "CLEAN"
        case drift = "DRIFT"
        case unknown = "UNKNOWN"
    }

    public let status: Status
    public let checkedAt: String
    public let coverage: [String]
    public let sourceDigests: [String: String]
    public let findings: [String]
    public let remediation: String
    public let harvested: [String: [JSONValue]]
    public var exitCode: Int32 {
        faber_harvest_exit_v1(status == .unknown, status == .drift, mode == "CHECK_DRY_RUN")
    }

    public let schemaVersion: String
    public let generatedAt: String
    public let mode: String
    public let mutatedLockfiles: [String]
    public let stacksDir: String
    public let faberLock: HarvestLockSnapshot?
    public let pinsChecked: [String: String]
    public let proposalCount: Int
    public let proposals: [HarvestProposal]

    public init(
        schemaVersion: String = "1.0",
        generatedAt: String,
        mode: String = "PROPOSED_DIFF_ONLY",
        mutatedLockfiles: [String] = [],
        stacksDir: String,
        faberLock: HarvestLockSnapshot? = nil,
        pinsChecked: [String: String] = [:],
        proposalCount: Int = 0,
        proposals: [HarvestProposal] = [],
        status: Status = .unknown,
        coverage: [String] = [],
        sourceDigests: [String: String] = [:],
        findings: [String] = [],
        remediation: String = "",
        harvested: [String: [JSONValue]] = [:]
    ) {
        self.status = status
        self.checkedAt = generatedAt
        self.coverage = coverage
        self.sourceDigests = sourceDigests
        self.findings = findings
        self.remediation = remediation
        self.harvested = harvested
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.mode = mode
        self.mutatedLockfiles = mutatedLockfiles
        self.stacksDir = stacksDir
        self.faberLock = faberLock
        self.pinsChecked = pinsChecked
        self.proposalCount = proposalCount
        self.proposals = proposals
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.status = try container.decode(Status.self, forKey: .status)
        self.checkedAt = try container.decode(String.self, forKey: .checkedAt)
        self.coverage = try container.decode([String].self, forKey: .coverage)
        self.sourceDigests = try container.decode([String: String].self, forKey: .sourceDigests)
        self.findings = try container.decode([String].self, forKey: .findings)
        self.remediation = try container.decode(String.self, forKey: .remediation)
        self.harvested = try container.decode([String: [JSONValue]].self, forKey: .harvested)
        self.schemaVersion = try container.decodeIfPresent(String.self, forKey: .schemaVersion) ?? "1.0"
        self.generatedAt = try container.decode(String.self, forKey: .generatedAt)
        self.mode = try container.decode(String.self, forKey: .mode)
        self.mutatedLockfiles = try container.decodeIfPresent([String].self, forKey: .mutatedLockfiles) ?? []
        self.stacksDir = try container.decode(String.self, forKey: .stacksDir)
        self.faberLock = try container.decodeIfPresent(HarvestLockSnapshot.self, forKey: .faberLock)
        self.pinsChecked = try container.decodeIfPresent([String: String].self, forKey: .pinsChecked) ?? [:]
        self.proposalCount = try container.decodeIfPresent(Int.self, forKey: .proposalCount) ?? 0
        self.proposals = try container.decodeIfPresent([HarvestProposal].self, forKey: .proposals) ?? []
    }
}

/// Options passed to `conformance/harvest.py`.
public struct HarvestOptions: Hashable, Sendable {
    public let stacksDirectory: URL?
    public let lockfileURL: URL?
    public let swiftinterfaceURLs: [URL]
    public let girURLs: [URL]
    public let mavenURLs: [URL]
    public let mdnBCDURLs: [URL]
    public let winmdURLs: [URL]
    public let harmonySDKURLs: [URL]
    public let outputReportURL: URL?
    public let check: Bool
    public let platform: String?
    public let source: String

    public init(
        stacksDirectory: URL? = nil,
        lockfileURL: URL? = nil,
        swiftinterfaceURLs: [URL] = [],
        girURLs: [URL] = [],
        mavenURLs: [URL] = [],
        mdnBCDURLs: [URL] = [],
        winmdURLs: [URL] = [],
        harmonySDKURLs: [URL] = [],
        outputReportURL: URL? = nil,
        check: Bool = false,
        platform: String? = nil,
        source: String = "local"
    ) {
        self.stacksDirectory = stacksDirectory
        self.lockfileURL = lockfileURL
        self.swiftinterfaceURLs = swiftinterfaceURLs
        self.girURLs = girURLs
        self.mavenURLs = mavenURLs
        self.mdnBCDURLs = mdnBCDURLs
        self.winmdURLs = winmdURLs
        self.harmonySDKURLs = harmonySDKURLs
        self.outputReportURL = outputReportURL
        self.check = check
        self.platform = platform
        self.source = source
    }
}

/// Swift bridge wrapping `conformance/harvest.py` with typed JSON decoding.
public struct SpecHarvesterBridge: Sendable {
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

    /// Drift and insufficient evidence are structured outcomes, including in dry-run mode.
    public func run(options: HarvestOptions = HarvestOptions()) throws -> HarvestReport {
        var args = ["--json", "--source", options.source]
        if options.check { args.append("--check") }
        if let platform = options.platform { args += ["--platform", platform] }

        if let stacksDirectory = options.stacksDirectory {
            args.append(contentsOf: ["--stacks-dir", stacksDirectory.path])
        }
        if let lockfileURL = options.lockfileURL {
            args.append(contentsOf: ["--lockfile", lockfileURL.path])
        }
        for url in options.swiftinterfaceURLs {
            args.append(contentsOf: ["--swiftinterface", url.path])
        }
        for url in options.girURLs {
            args.append(contentsOf: ["--gir", url.path])
        }
        for url in options.mavenURLs {
            args.append(contentsOf: ["--maven", url.path])
        }
        for url in options.mdnBCDURLs {
            args.append(contentsOf: ["--mdn-bcd", url.path])
        }
        for url in options.winmdURLs {
            args.append(contentsOf: ["--winmd", url.path])
        }
        for url in options.harmonySDKURLs {
            args.append(contentsOf: ["--harmony-sdk", url.path])
        }
        if let outputReportURL = options.outputReportURL {
            args.append(contentsOf: ["--out", outputReportURL.path])
        }

        let output = try runner.run(scriptName: "harvest.py", arguments: args)
        guard faber_harvest_decodable_v1(output.exitCode, !output.stdout.isEmpty) else {
            throw ConformanceBridgeError.executionFailed(
                script: "harvest.py",
                exitCode: output.exitCode,
                stderr: output.stderrString,
                stdout: output.stdoutString
            )
        }

        do {
            let report = try JSONDecoder().decode(HarvestReport.self, from: output.stdout)
            guard faber_harvest_consistent_v1(
                report.exitCode == output.exitCode, (report.mode == "CHECK_DRY_RUN") == options.check,
                report.status == .unknown, !report.coverage.isEmpty, !report.sourceDigests.isEmpty)
            else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Inconsistent harvest receipt"))
            }
            return report
        } catch {
            throw ConformanceBridgeError.invalidJSONOutput(
                script: "harvest.py",
                detail: error.localizedDescription,
                rawOutput: output.stdoutString
            )
        }
    }
}
