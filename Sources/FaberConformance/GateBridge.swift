import Foundation

/// Canonical verdict emitted by `conformance/gate.py`.
public enum GateVerdict: String, Codable, Hashable, Sendable {
    case pass = "PASS"
    case fail = "FAIL"
    case skipped = "SKIPPED"
}

/// Individual finding reported by `conformance/gate.py`.
public struct GateFinding: Codable, Hashable, Sendable {
    public let ruleID: String
    public let tier: String
    public let severity: String
    public let message: String
    public let path: String
    public let line: Int
    public let snippet: String

    enum CodingKeys: String, CodingKey {
        case ruleID = "rule_id"
        case ruleId
        case tier
        case severity
        case message
        case path
        case line
        case snippet
    }

    public init(
        ruleID: String,
        tier: String,
        severity: String,
        message: String,
        path: String,
        line: Int = 0,
        snippet: String = ""
    ) {
        self.ruleID = ruleID
        self.tier = tier
        self.severity = severity
        self.message = message
        self.path = path
        self.line = line
        self.snippet = snippet
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let legacy = try container.decodeIfPresent(String.self, forKey: .ruleID) {
            self.ruleID = legacy
        } else {
            self.ruleID = try container.decode(String.self, forKey: .ruleId)
        }
        self.tier = try container.decode(String.self, forKey: .tier)
        self.severity = try container.decode(String.self, forKey: .severity)
        self.message = try container.decode(String.self, forKey: .message)
        self.path = try container.decode(String.self, forKey: .path)
        self.line = try container.decodeIfPresent(Int.self, forKey: .line) ?? 0
        self.snippet = try container.decodeIfPresent(String.self, forKey: .snippet) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ruleID, forKey: .ruleID)
        try container.encode(ruleID, forKey: .ruleId)
        try container.encode(tier, forKey: .tier)
        try container.encode(severity, forKey: .severity)
        try container.encode(message, forKey: .message)
        try container.encode(path, forKey: .path)
        try container.encode(line, forKey: .line)
        try container.encode(snippet, forKey: .snippet)
    }
}

/// Per-file SHA-256 verification status reported in Tier 0 provenance.
public struct VerifiedFileRecord: Codable, Hashable, Sendable {
    public let expected: String
    public let actual: String
    public let match: Bool

    public init(expected: String, actual: String, match: Bool) {
        self.expected = expected
        self.actual = actual
        self.match = match
    }
}

/// Tier 0 provenance metadata decoded from `conformance/gate.py --json`.
public struct GateProvenanceInfo: Codable, Hashable, Sendable {
    public let lockfileFound: Bool
    public let uiIRFound: Bool
    public let verifiedFiles: [String: VerifiedFileRecord]

    enum CodingKeys: String, CodingKey {
        case lockfileFound = "lockfile_found"
        case uiIRFound = "ui_ir_found"
        case verifiedFiles = "verified_files"
    }

    public init(
        lockfileFound: Bool = false,
        uiIRFound: Bool = false,
        verifiedFiles: [String: VerifiedFileRecord] = [:]
    ) {
        self.lockfileFound = lockfileFound
        self.uiIRFound = uiIRFound
        self.verifiedFiles = verifiedFiles
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.lockfileFound = try container.decodeIfPresent(Bool.self, forKey: .lockfileFound) ?? false
        self.uiIRFound = try container.decodeIfPresent(Bool.self, forKey: .uiIRFound) ?? false
        self.verifiedFiles = try container.decodeIfPresent([String: VerifiedFileRecord].self, forKey: .verifiedFiles) ?? [:]
    }
}

/// Baseline ratchet summary emitted by `conformance/gate.py --baseline`.
public struct GateBaselineInfo: Codable, Hashable, Sendable {
    public let path: String
    public let suppressedCount: Int
    public let newFindingsCount: Int
    public let resolvedCount: Int

    enum CodingKeys: String, CodingKey {
        case path
        case suppressedCount = "suppressed_count"
        case newFindingsCount = "new_findings_count"
        case resolvedCount = "resolved_count"
    }

    public init(path: String, suppressedCount: Int, newFindingsCount: Int, resolvedCount: Int) {
        self.path = path
        self.suppressedCount = suppressedCount
        self.newFindingsCount = newFindingsCount
        self.resolvedCount = resolvedCount
    }
}

/// Machine-readable 3-tier receipt returned by `conformance/gate.py --json`.
public struct GateReceipt: Codable, Hashable, Sendable {
    public let verdict: GateVerdict
    public let strict: Bool
    public let target: String
    public let filesScanned: Int
    public let tiers: [String: String]
    public let provenance: GateProvenanceInfo
    public let rulesTotal: Int
    public let findings: [GateFinding]
    public let changedOnly: Bool?
    public let gitRef: String?
    public let baseline: GateBaselineInfo?
    public let platform: String?

    enum CodingKeys: String, CodingKey {
        case verdict
        case strict
        case target
        case filesScanned = "files_scanned"
        case tiers
        case provenance
        case rulesTotal = "rules_total"
        case findings
        case changedOnly = "changed_only"
        case gitRef = "git_ref"
        case baseline
        case platform
    }

    public var passed: Bool {
        verdict == .pass
    }

    public init(
        verdict: GateVerdict,
        strict: Bool,
        target: String,
        filesScanned: Int,
        tiers: [String: String],
        provenance: GateProvenanceInfo = GateProvenanceInfo(),
        rulesTotal: Int = 21,
        findings: [GateFinding] = [],
        changedOnly: Bool? = nil,
        gitRef: String? = nil,
        baseline: GateBaselineInfo? = nil,
        platform: String? = nil
    ) {
        self.verdict = verdict
        self.strict = strict
        self.target = target
        self.filesScanned = filesScanned
        self.tiers = tiers
        self.provenance = provenance
        self.rulesTotal = rulesTotal
        self.findings = findings
        self.changedOnly = changedOnly
        self.gitRef = gitRef
        self.baseline = baseline
        self.platform = platform
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.verdict = try container.decode(GateVerdict.self, forKey: .verdict)
        self.strict = try container.decode(Bool.self, forKey: .strict)
        self.target = try container.decode(String.self, forKey: .target)
        self.filesScanned = try container.decode(Int.self, forKey: .filesScanned)
        self.tiers = try container.decode([String: String].self, forKey: .tiers)
        self.provenance = try container.decodeIfPresent(GateProvenanceInfo.self, forKey: .provenance) ?? GateProvenanceInfo()
        self.rulesTotal = try container.decodeIfPresent(Int.self, forKey: .rulesTotal) ?? 0
        self.findings = try container.decodeIfPresent([GateFinding].self, forKey: .findings) ?? []
        self.changedOnly = try container.decodeIfPresent(Bool.self, forKey: .changedOnly)
        self.gitRef = try container.decodeIfPresent(String.self, forKey: .gitRef)
        self.baseline = try container.decodeIfPresent(GateBaselineInfo.self, forKey: .baseline)
        self.platform = try container.decodeIfPresent(String.self, forKey: .platform)
    }
}

/// Options passed to `conformance/gate.py`.
public struct GateOptions: Hashable, Sendable {
    public let strict: Bool
    public let requireTier2: Bool
    public let allowlistURL: URL?
    public let changedOnly: Bool
    public let gitRef: String
    public let baselineURL: URL?
    public let platform: String?

    public init(
        strict: Bool = true,
        requireTier2: Bool = false,
        allowlistURL: URL? = nil,
        changedOnly: Bool = false,
        gitRef: String = "HEAD",
        baselineURL: URL? = nil,
        platform: String? = nil
    ) {
        self.strict = strict
        self.requireTier2 = requireTier2
        self.allowlistURL = allowlistURL
        self.changedOnly = changedOnly
        self.gitRef = gitRef
        self.baselineURL = baselineURL
        self.platform = platform
    }
}

/// Swift bridge wrapping `conformance/gate.py` with typed JSON decoding.
public struct GateBridge: Sendable {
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

    /// Runs `conformance/gate.py` against `targetURL` (a spike directory or single source file)
    /// and decodes the structured `GateReceipt` (note: a `FAIL` verdict returns a decoded `GateReceipt`
    /// with `verdict == .fail`, rather than throwing).
    public func run(
        targetURL: URL,
        options: GateOptions = GateOptions()
    ) throws -> GateReceipt {
        var args: [String] = [targetURL.path, "--json"]
        if options.strict {
            args.append("--strict")
        }
        if options.requireTier2 {
            args.append("--require-tier2")
        }
        if let allowlistURL = options.allowlistURL {
            args.append(contentsOf: ["--allowlist", allowlistURL.path])
        }
        if options.changedOnly {
            args.append("--changed-only")
            if !options.gitRef.isEmpty {
                args.append(contentsOf: ["--git-ref", options.gitRef])
            }
        }
        if let baselineURL = options.baselineURL {
            args.append(contentsOf: ["--baseline", baselineURL.path])
        }
        if let platform = options.platform, !platform.isEmpty {
            args.append(contentsOf: ["--platform", platform])
        }

        let output = try runner.run(scriptName: "gate.py", arguments: args)

        // gate.py exits 0 for PASS, 1 for FAIL and 3 for SKIPPED while emitting valid JSON receipt on stdout.
        guard !output.stdout.isEmpty else {
            throw ConformanceBridgeError.executionFailed(
                script: "gate.py",
                exitCode: output.exitCode,
                stderr: output.stderrString,
                stdout: output.stdoutString
            )
        }

        do {
            return try JSONDecoder().decode(GateReceipt.self, from: output.stdout)
        } catch {
            throw ConformanceBridgeError.invalidJSONOutput(
                script: "gate.py",
                detail: error.localizedDescription,
                rawOutput: output.stdoutString
            )
        }
    }
}
