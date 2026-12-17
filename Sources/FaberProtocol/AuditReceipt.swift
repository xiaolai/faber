public struct AuditFinding: Codable, Hashable, Sendable {
    public enum Tier: String, Codable, Sendable { case `static`, runtime, rubric }
    public enum Severity: String, Codable, Sendable { case error, warning, info }
    public enum Confidence: String, Codable, Sendable { case measured, inferred, advisory }

    public let ruleId: String
    public let tier: Tier
    public let severity: Severity
    public let confidence: Confidence
    public let message: String
    public let ref: String?
    public let bounds: AgentRect?
    public let mutedReason, officialCitation, nativeFix: String?

    public var isBlocking: Bool {
        confidence == .measured && tier != .rubric && severity == .error && mutedReason == nil
    }

    public init(ruleId: String, tier: Tier, severity: Severity, confidence: Confidence, message: String,
                ref: String? = nil, bounds: AgentRect? = nil, mutedReason: String? = nil,
                officialCitation: String? = nil, nativeFix: String? = nil) throws {
        guard !ruleId.isEmpty, ref.map(isElementRef) != false,
              mutedReason?.allSatisfy(\.isWhitespace) != true,
              tier != .rubric || confidence == .advisory else {
            throw AgentContractError.invalid("invalid audit identity, suppression reason or rubric confidence")
        }
        self.ruleId = ruleId
        self.tier = tier
        self.severity = severity
        self.confidence = confidence
        self.message = message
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
            message: c.decode(String.self, forKey: .message), ref: c.decodeIfPresent(String.self, forKey: .ref),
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

    public let platform: FaberPlatform
    public let findings: [AuditFinding]
    public let skipReason: String?
    public let rubric: JSONValue?
    public let status: Status
    public let exitCode: Int

    public init(platform: FaberPlatform, findings: [AuditFinding], skipReason: String? = nil,
                rubric: JSONValue? = nil) throws {
        guard skipReason?.allSatisfy(\.isWhitespace) != true else {
            throw AgentContractError.invalid("a skipped audit requires a reason")
        }
        self.platform = platform
        self.findings = findings
        self.skipReason = skipReason
        self.rubric = rubric
        if skipReason != nil {
            (status, exitCode) = (.skipped, 3)
        } else if findings.contains(where: \.isBlocking) {
            (status, exitCode) = (.fail, 1)
        } else {
            (status, exitCode) = (.pass, 0)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(platform: c.decode(FaberPlatform.self, forKey: .platform),
                      findings: c.decode([AuditFinding].self, forKey: .findings),
                      skipReason: c.decodeIfPresent(String.self, forKey: .skipReason),
                      rubric: c.decodeIfPresent(JSONValue.self, forKey: .rubric))
        guard try c.decode(Status.self, forKey: .status) == status,
              try c.decode(Int.self, forKey: .exitCode) == exitCode else {
            throw AgentContractError.invalid("audit status does not match the findings")
        }
    }
}
