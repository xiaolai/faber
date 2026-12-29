import FaberRust

public struct AuditFinding: Codable, Hashable, Sendable {
    public enum Tier: String, Codable, Sendable { case `static`, runtime, rubric }
    public enum Severity: String, Codable, Sendable { case error, warning, info }
    public enum Confidence: String, Codable, Sendable { case measured, inferred, advisory }

    public let ruleId: String
    public let legacyAlias: String?
    public let tier: Tier
    public let severity: Severity
    public let confidence: Confidence
    public let message: String
    public let path: String?
    public let line: Int?
    public let snippet: String?
    public let ref: String?
    public let bounds: AgentRect?
    public let mutedReason, officialCitation, nativeFix: String?

    public var isBlocking: Bool {
        faber_audit_blocks_v1(confidence == .measured ? 1 : 0, tier == .rubric ? 1 : 0,
                              severity == .error ? 1 : 0, mutedReason == nil ? 0 : 1) == 1
    }

    public init(ruleId: String, tier: Tier, severity: Severity, confidence: Confidence, message: String,
                path: String? = nil, line: Int? = nil, snippet: String? = nil, legacyAlias: String? = nil,
                ref: String? = nil, bounds: AgentRect? = nil, mutedReason: String? = nil,
                officialCitation: String? = nil, nativeFix: String? = nil) throws {
        guard faber_finding_v1(!ruleId.isEmpty, ref.map(isElementRef) != false, Int64(line ?? 0),
                              mutedReason?.allSatisfy(\.isWhitespace) != true,
                              tier == .rubric, confidence == .advisory) else {
            throw AgentContractError.invalid("invalid audit identity, suppression reason or rubric confidence")
        }
        self.ruleId = ruleId
        self.legacyAlias = legacyAlias
        self.tier = tier
        self.severity = severity
        self.confidence = confidence
        self.message = message
        self.path = path
        self.line = line
        self.snippet = snippet
        self.ref = ref
        self.bounds = bounds
        self.mutedReason = mutedReason
        self.officialCitation = officialCitation
        self.nativeFix = nativeFix
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(
            ruleId: c.decode(String.self, forKey: .ruleId), tier: c.decode(Tier.self, forKey: .tier),
            severity: c.decode(Severity.self, forKey: .severity), confidence: c.decode(Confidence.self, forKey: .confidence),
            message: c.decode(String.self, forKey: .message),
            path: c.decodeIfPresent(String.self, forKey: .path),
            line: c.decodeIfPresent(Int.self, forKey: .line),
            snippet: c.decodeIfPresent(String.self, forKey: .snippet),
            legacyAlias: c.decodeIfPresent(String.self, forKey: .legacyAlias),
            ref: c.decodeIfPresent(String.self, forKey: .ref),
            bounds: c.decodeIfPresent(AgentRect.self, forKey: .bounds),
            mutedReason: c.decodeIfPresent(String.self, forKey: .mutedReason),
            officialCitation: c.decodeIfPresent(String.self, forKey: .officialCitation),
            nativeFix: c.decodeIfPresent(String.self, forKey: .nativeFix)
        )
    }
}

/// The verdict and CLI exit status are computed from the evidence. Unsettled or
/// unavailable captures are infrastructure skips, never passing measurements.
public struct AuditReceipt: Codable, Hashable, Sendable {
    public enum Status: String, Codable, Sendable {
        case pass = "PASS", fail = "FAIL", skipped = "SKIPPED"
    }

    public struct SuppressionBudget: Codable, Hashable, Sendable {
        public let inlineCount: Int
        public let allowlistCount: Int
        public let totalSuppressed: Int
        public let maxAllowed: Int?
        public let exceeded: Bool
        public let byRule: [String: Int]

        public init(
            inlineCount: Int,
            allowlistCount: Int,
            totalSuppressed: Int,
            maxAllowed: Int? = nil,
            exceeded: Bool = false,
            byRule: [String: Int] = [:]
        ) {
            self.inlineCount = inlineCount
            self.allowlistCount = allowlistCount
            self.totalSuppressed = totalSuppressed
            self.maxAllowed = maxAllowed
            self.exceeded = exceeded
            self.byRule = byRule
        }
    }

    public struct Summary: Codable, Hashable, Sendable {
        public let totalFindings: Int
        public let measuredCount: Int
        public let inferredCount: Int
        public let advisoryCount: Int
        public let suppressedCount: Int
        public let filesScanned: Int
        public let elementsInspected: Int

        public init(
            totalFindings: Int,
            measuredCount: Int,
            inferredCount: Int,
            advisoryCount: Int,
            suppressedCount: Int,
            filesScanned: Int,
            elementsInspected: Int
        ) {
            self.totalFindings = totalFindings
            self.measuredCount = measuredCount
            self.inferredCount = inferredCount
            self.advisoryCount = advisoryCount
            self.suppressedCount = suppressedCount
            self.filesScanned = filesScanned
            self.elementsInspected = elementsInspected
        }
    }

    public struct SuppressedItem: Codable, Hashable, Sendable {
        public let ruleId: String
        public let reason: String
        public let source: String
        public let path: String
        public let line: Int

        public init(ruleId: String, reason: String, source: String, path: String = "", line: Int = 0) {
            self.ruleId = ruleId
            self.reason = reason
            self.source = source
            self.path = path
            self.line = line
        }
    }

    public let platform: FaberPlatform
    public let findings: [AuditFinding]
    public let skipReason: String?
    public let rubric: JSONValue?
    public let status: Status
    public let exitCode: Int
    public let coverageStatus: String?
    public let unmeasuredTiers: [String]?
    public let suppressionBudget: SuppressionBudget?
    public let summary: Summary?
    public let suppressed: [SuppressedItem]?
    public let surfaceCoverage: JSONValue?
    public let evidenceFreshness: JSONValue?
    public let headSha: String?
    public let visualEvidenceSha: String?
    public let critique: JSONValue?

    public init(platform: FaberPlatform, findings: [AuditFinding], skipReason: String? = nil,
                rubric: JSONValue? = nil,
                coverageStatus: String? = nil,
                unmeasuredTiers: [String]? = nil,
                suppressionBudget: SuppressionBudget? = nil,
                summary: Summary? = nil,
                suppressed: [SuppressedItem]? = nil,
                surfaceCoverage: JSONValue? = nil,
                evidenceFreshness: JSONValue? = nil,
                headSha: String? = nil,
                visualEvidenceSha: String? = nil,
                critique: JSONValue? = nil) throws {
        guard skipReason?.allSatisfy(\.isWhitespace) != true else {
            throw AgentContractError.invalid("a skipped audit requires a reason")
        }
        self.platform = platform
        self.findings = findings
        self.skipReason = skipReason
        self.rubric = rubric
        self.coverageStatus = coverageStatus
        self.unmeasuredTiers = unmeasuredTiers
        self.suppressionBudget = suppressionBudget
        self.summary = summary
        self.suppressed = suppressed
        self.surfaceCoverage = surfaceCoverage
        self.evidenceFreshness = evidenceFreshness
        self.headSha = headSha
        self.visualEvidenceSha = visualEvidenceSha
        self.critique = critique
        let code = faber_audit_result_v1(skipReason == nil ? 0 : 1, findings.contains(where: \.isBlocking) ? 1 : 0)
        switch code {
        case 0: status = .pass
        case 1: status = .fail
        case 3: status = .skipped
        default: throw AgentContractError.invalid("unknown audit verdict")
        }
        exitCode = Int(code)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(platform: c.decode(FaberPlatform.self, forKey: .platform),
                      findings: c.decode([AuditFinding].self, forKey: .findings),
                      skipReason: c.decodeIfPresent(String.self, forKey: .skipReason),
                      rubric: c.decodeIfPresent(JSONValue.self, forKey: .rubric),
                      coverageStatus: c.decodeIfPresent(String.self, forKey: .coverageStatus),
                      unmeasuredTiers: c.decodeIfPresent([String].self, forKey: .unmeasuredTiers),
                      suppressionBudget: c.decodeIfPresent(SuppressionBudget.self, forKey: .suppressionBudget),
                      summary: c.decodeIfPresent(Summary.self, forKey: .summary),
                      suppressed: c.decodeIfPresent([SuppressedItem].self, forKey: .suppressed),
                      surfaceCoverage: c.decodeIfPresent(JSONValue.self, forKey: .surfaceCoverage),
                      evidenceFreshness: c.decodeIfPresent(JSONValue.self, forKey: .evidenceFreshness),
                      headSha: c.decodeIfPresent(String.self, forKey: .headSha),
                      visualEvidenceSha: c.decodeIfPresent(String.self, forKey: .visualEvidenceSha),
                      critique: c.decodeIfPresent(JSONValue.self, forKey: .critique))
        guard try c.decode(Status.self, forKey: .status) == status,
              try c.decode(Int.self, forKey: .exitCode) == exitCode else {
            throw AgentContractError.invalid("audit status does not match the findings")
        }
    }
}
