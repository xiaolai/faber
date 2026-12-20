import FaberRust

/// The confirmed selection and its reproducible agent brief. A nil node pins an area.
/// A verification result never changes the human-controlled resolution status.
public struct PinRecord: Codable, Hashable, Sendable {
    public enum DeviceClass: String, Codable, Sendable { case desktop, phone }
    public enum Status: String, Codable, Sendable { case open, resolved }
    public enum Verification: String, Codable, Sendable { case stillFailing, cleared, needsALook }

    public struct Scenario: Codable, Hashable, Sendable {
        public let name, appearance, type, locale: String
        public let viewport: [Int]
        public let posture: FaberPosture?

        public init(name: String, appearance: String, type: String, locale: String, viewport: [Int], posture: FaberPosture? = nil) {
            self.name = name
            self.appearance = appearance
            self.type = type
            self.locale = locale
            self.viewport = viewport
            self.posture = posture
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.strictFields(CodingKeys.self)
            try self.init(
                name: c.decode(String.self, forKey: .name), appearance: c.decode(String.self, forKey: .appearance),
                type: c.decode(String.self, forKey: .type), locale: c.decode(String.self, forKey: .locale),
                viewport: c.decode([Int].self, forKey: .viewport), posture: c.decodeIfPresent(FaberPosture.self, forKey: .posture)
            )
        }
    }

    public let pinId, projectId, session, targetId: String
    public let platform: FaberPlatform
    public let deviceClass: DeviceClass
    public let screenId: String
    public let scenario: Scenario
    public let nx, ny: Double
    public let node: InspectNode?
    /// An empty list means human taste, never an inferred failure.
    public let measuredRuleIds: [String]
    public let note: String?
    public let nodeCrop, contextCrop, reproduce, scope: String
    public let beforeSha256, afterSha256: String?
    public let verifyState: Verification?
    public let status: Status
    public let createdAt, resolvedAt, resolvedSha: String?

    public init(pinId: String, projectId: String, session: String, targetId: String, platform: FaberPlatform,
                deviceClass: DeviceClass, screenId: String, scenario: Scenario, nx: Double, ny: Double,
                node: InspectNode? = nil, measuredRuleIds: [String] = [], note: String? = nil,
                nodeCrop: String, contextCrop: String, reproduce: String,
                beforeSha256: String? = nil, afterSha256: String? = nil, verifyState: Verification? = nil,
                status: Status = .open, createdAt: String? = nil, resolvedAt: String? = nil, resolvedSha: String? = nil) throws {
        let identity = [pinId, projectId, session, targetId, screenId, nodeCrop, contextCrop, reproduce]
        let input = FaberPinInput(x: nx, y: ny, count: scenario.viewport.count,
                                  width: Int64(scenario.viewport.first ?? 0), height: Int64(scenario.viewport.last ?? 0),
                                  node: node?.ref.map(isElementRef) != false,
                                  parent: node?.parentRef.map(isElementRef) != false,
                                  empty_rule: measuredRuleIds.contains(""), empty_identity: identity.contains(""),
                                  newline: note?.contains(where: \.isNewline) == true)
        guard faber_pin_admit_v1(input) else {
            throw AgentContractError.invalid("invalid pin identity, location, note or reproduction evidence")
        }
        self.pinId = pinId
        self.projectId = projectId
        self.session = session
        self.targetId = targetId
        self.platform = platform
        self.deviceClass = deviceClass
        self.screenId = screenId
        self.scenario = scenario
        self.nx = nx
        self.ny = ny
        self.node = node
        self.measuredRuleIds = measuredRuleIds
        self.note = note
        self.nodeCrop = nodeCrop
        self.contextCrop = contextCrop
        self.reproduce = reproduce
        self.scope = "do not restyle unpinned elements"
        self.beforeSha256 = beforeSha256
        self.afterSha256 = afterSha256
        self.verifyState = verifyState
        self.status = status
        self.createdAt = createdAt
        self.resolvedAt = resolvedAt
        self.resolvedSha = resolvedSha
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(
            pinId: c.decode(String.self, forKey: .pinId), projectId: c.decode(String.self, forKey: .projectId),
            session: c.decode(String.self, forKey: .session), targetId: c.decode(String.self, forKey: .targetId),
            platform: c.decode(FaberPlatform.self, forKey: .platform), deviceClass: c.decode(DeviceClass.self, forKey: .deviceClass),
            screenId: c.decode(String.self, forKey: .screenId), scenario: c.decode(Scenario.self, forKey: .scenario),
            nx: c.decode(Double.self, forKey: .nx), ny: c.decode(Double.self, forKey: .ny),
            node: c.decodeIfPresent(InspectNode.self, forKey: .node), measuredRuleIds: c.decode([String].self, forKey: .measuredRuleIds),
            note: c.decodeIfPresent(String.self, forKey: .note), nodeCrop: c.decode(String.self, forKey: .nodeCrop),
            contextCrop: c.decode(String.self, forKey: .contextCrop), reproduce: c.decode(String.self, forKey: .reproduce),
            beforeSha256: c.decodeIfPresent(String.self, forKey: .beforeSha256),
            afterSha256: c.decodeIfPresent(String.self, forKey: .afterSha256),
            verifyState: c.decodeIfPresent(Verification.self, forKey: .verifyState), status: c.decode(Status.self, forKey: .status),
            createdAt: c.decodeIfPresent(String.self, forKey: .createdAt), resolvedAt: c.decodeIfPresent(String.self, forKey: .resolvedAt),
            resolvedSha: c.decodeIfPresent(String.self, forKey: .resolvedSha)
        )
        guard try c.decode(String.self, forKey: .scope) == scope else {
            throw AgentContractError.invalid("invalid pin scope")
        }
    }
}

extension PinRecord {
    package func matchingNode(in observation: InspectObservation) -> InspectNode? {
        guard let node, let stableID = node.nativeId else { return nil }
        let matches = observation.nodes.filter { $0.nativeId == stableID && $0.role == node.role }
        return faber_pin_match_v1(!stableID.isEmpty, matches.count, false, false, 0) != 0 ? matches.first : nil
    }

    package static func verdict(eligible: Bool, failed: Bool, complete: Bool) -> Verification {
        switch faber_pin_verdict_v1(eligible, failed, complete) {
        case 1: return .stillFailing
        case 2: return .cleared
        default: return .needsALook
        }
    }

    package static let windowsHit = "windows.target.hit-area"

    package func measurableRules(comparable: Bool, dip: Bool) -> [String] {
        measuredRuleIds.filter { faber_windows_rule_v1($0 == Self.windowsHit, comparable, dip) }
    }

    /// A cached audit can identify an outstanding finding. Only a fresh,
    /// comparable observation with positive measurements can clear one.
    package func cachedVerdict(observation: InspectObservation?, audit: AuditReceipt?) -> Verification {
        let match = observation.flatMap(matchingNode)
        let eligibility = faber_pin_match_v1(node?.nativeId?.isEmpty == false, match == nil ? 0 : 1,
                                             match?.ref != nil, audit != nil, measuredRuleIds.count)
        guard eligibility == 2, let current = match, let audit else { return .needsALook }
        // A cached finding has no before-profile to compare against.
        let rules = measurableRules(comparable: false, dip: false)
        let failed = WorkbenchWorkflow.pinRuleIDs(node: current, audit: audit).contains { rules.contains($0) }
        return Self.verdict(eligible: true, failed: failed, complete: false)
    }
}
