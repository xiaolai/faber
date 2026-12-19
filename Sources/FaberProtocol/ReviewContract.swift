import FaberRust
import Foundation

public enum ReviewOp: String, Codable, CaseIterable, Sendable {
    case describe, status, list, get, events, evidence, context, export
    case open, follow, unfollow, stop, revokeAccess, mark, reply, claim, renew, release, deliver, observe

    // Stable ABI tags are independent of the declaration order.
    fileprivate var tag: UInt8 {
        switch self {
        case .describe: 0
        case .status: 1
        case .list: 2
        case .get: 3
        case .events: 4
        case .evidence: 5
        case .context: 6
        case .export: 7
        case .open: 8
        case .follow: 9
        case .unfollow: 10
        case .stop: 11
        case .revokeAccess: 12
        case .mark: 13
        case .reply: 14
        case .claim: 15
        case .renew: 16
        case .release: 17
        case .deliver: 18
        case .observe: 19
        }
    }

    public var isReadOnly: Bool { faber_review_access_v1(tag) == 1 }
    public var isLocalOnly: Bool { faber_review_access_v1(tag) == 0 }
    public var toolName: String? {
        switch faber_review_access_v1(tag) {
        case 1: "faber_review_read"
        case 2: "faber_review_run"
        default: nil
        }
    }

    fileprivate var allowed: Set<ReviewRequest.CodingKeys> {
        Set(ReviewRequest.CodingKeys.allCases.filter { faber_review_field_v1(tag, $0.tag) != 0 })
    }

    fileprivate var required: Set<ReviewRequest.CodingKeys> {
        Set(ReviewRequest.CodingKeys.allCases.filter { faber_review_field_v1(tag, $0.tag) == 2 })
    }
}

/// Generated from the validator's field sets, so the offline tool catalog
/// advertises exactly the call shapes accepted by both transports.
public struct ReviewOperationDescriptor: Codable, Equatable, Sendable {
    public let op: ReviewOp
    public let tool: String?
    public let required: [String]
    public let optional: [String]

    init(_ op: ReviewOp) {
        self.op = op
        tool = op.toolName
        required = op.required.map(\.rawValue).sorted()
        optional = op.allowed.subtracting(op.required).map(\.rawValue).sorted()
    }
}

public struct ReviewValidationError: LocalizedError {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

/// A closed request shape shared by local clients and the daemon.
public struct ReviewRequest: Codable, Equatable, Sendable {
    public var op: ReviewOp
    public var operationId: String?
    public var outputId: String?
    public var path: String?
    public var revisionId: String?
    public var issueId: String?
    public var note: String?
    public var x: Double?
    public var y: Double?
    public var agent: String?
    public var generation: Int?
    public var after: Int?
    public var digest: String?
    public var following: Bool?
    public var zoom: Double?
    public var foreground: Bool?
    public var offset: Int?

    public init(
        op: ReviewOp,
        operationId: String? = nil,
        outputId: String? = nil,
        path: String? = nil,
        revisionId: String? = nil,
        issueId: String? = nil,
        note: String? = nil,
        x: Double? = nil,
        y: Double? = nil,
        agent: String? = nil,
        generation: Int? = nil,
        after: Int? = nil,
        digest: String? = nil,
        following: Bool? = nil,
        zoom: Double? = nil,
        foreground: Bool? = nil,
        offset: Int? = nil
    ) {
        self.op = op
        self.operationId = operationId
        self.outputId = outputId
        self.path = path
        self.revisionId = revisionId
        self.issueId = issueId
        self.note = note
        self.x = x
        self.y = y
        self.agent = agent
        self.generation = generation
        self.after = after
        self.digest = digest
        self.following = following
        self.zoom = zoom
        self.foreground = foreground
        self.offset = offset
    }

    fileprivate enum CodingKeys: String, CodingKey, CaseIterable {
        case op, operationId, outputId, path, revisionId, issueId, note, x, y
        case agent, generation, after, digest, following, zoom, foreground, offset

        var tag: UInt8 {
            switch self {
            case .op: 0
            case .operationId: 1
            case .outputId: 2
            case .path: 3
            case .revisionId: 4
            case .issueId: 5
            case .note: 6
            case .x: 7
            case .y: 8
            case .agent: 9
            case .generation: 10
            case .after: 11
            case .digest: 12
            case .following: 13
            case .zoom: 14
            case .foreground: 15
            case .offset: 16
            }
        }
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.strictFields(CodingKeys.self)
        op = try values.decode(ReviewOp.self, forKey: .op)
        operationId = try values.decodeIfPresent(String.self, forKey: .operationId)
        outputId = try values.decodeIfPresent(String.self, forKey: .outputId)
        path = try values.decodeIfPresent(String.self, forKey: .path)
        revisionId = try values.decodeIfPresent(String.self, forKey: .revisionId)
        issueId = try values.decodeIfPresent(String.self, forKey: .issueId)
        note = try values.decodeIfPresent(String.self, forKey: .note)
        x = try values.decodeIfPresent(Double.self, forKey: .x)
        y = try values.decodeIfPresent(Double.self, forKey: .y)
        agent = try values.decodeIfPresent(String.self, forKey: .agent)
        generation = try values.decodeIfPresent(Int.self, forKey: .generation)
        after = try values.decodeIfPresent(Int.self, forKey: .after)
        digest = try values.decodeIfPresent(String.self, forKey: .digest)
        following = try values.decodeIfPresent(Bool.self, forKey: .following)
        zoom = try values.decodeIfPresent(Double.self, forKey: .zoom)
        foreground = try values.decodeIfPresent(Bool.self, forKey: .foreground)
        offset = try values.decodeIfPresent(Int.self, forKey: .offset)
        try validate()
    }

    public func validate() throws {
        let allowed = op.allowed
        var present: Set<CodingKeys> = [.op]
        if operationId != nil { present.insert(.operationId) }
        if outputId != nil { present.insert(.outputId) }
        if path != nil { present.insert(.path) }
        if revisionId != nil { present.insert(.revisionId) }
        if issueId != nil { present.insert(.issueId) }
        if note != nil { present.insert(.note) }
        if x != nil { present.insert(.x) }
        if y != nil { present.insert(.y) }
        if agent != nil { present.insert(.agent) }
        if generation != nil { present.insert(.generation) }
        if after != nil { present.insert(.after) }
        if digest != nil { present.insert(.digest) }
        if following != nil { present.insert(.following) }
        if zoom != nil { present.insert(.zoom) }
        if foreground != nil { present.insert(.foreground) }
        if offset != nil { present.insert(.offset) }
        if let offset, !faber_review_offset_v1(Int64(offset)) {
            throw ReviewValidationError("Use a nonnegative history offset.")
        }
        if let extra = present.subtracting(allowed).min(by: { $0.rawValue < $1.rawValue }) {
            throw ReviewValidationError("\(extra.rawValue) is invalid for \(op.rawValue).")
        }
        if let missing = op.required.subtracting(present).min(by: { $0.rawValue < $1.rawValue }) {
            throw ReviewValidationError("Missing \(missing.rawValue) for \(op.rawValue).")
        }
        func valid(_ value: String, _ kind: UInt8) -> Bool {
            faber_review_text_v1(kind, value.utf8.count,
                                 value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                 value.rangeOfCharacter(from: .controlCharacters) != nil,
                                 value.utf8.contains(0), value.hasPrefix("/"))
        }
        for id in [operationId, outputId, revisionId, issueId, agent].compactMap({ $0 }) {
            guard valid(id, 0) else {
                throw ReviewValidationError("Use a nonempty identifier of up to 128 bytes.")
            }
        }
        if let path, !valid(path, 1) {
            throw ReviewValidationError("Choose an absolute local PNG path.")
        }
        if let note, !valid(note, 2) {
            throw ReviewValidationError("Provide feedback of 1–8192 bytes.")
        }
        guard faber_review_values_v1(x != nil, y != nil, x ?? 0, y ?? 0, zoom ?? 1,
                                     Int64(after ?? 0), Int64(generation ?? 1)) else {
            throw ReviewValidationError("Use x and y in 0–1, zoom in 1–8, a nonnegative cursor and a positive generation.")
        }
        if let digest {
            let bytes = Array(digest.utf8)
            guard faber_registry_digest_v1(bytes, bytes.count) else {
                throw ReviewValidationError("Provide the observed file's lowercase SHA-256 hex digest.")
            }
        }
    }
}

public struct ReviewOutput: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var following: Bool
    public var revisionId: String?
    public var problem: String?
    public var foregroundOnly: Bool?

    public init(
        id: String,
        title: String,
        following: Bool,
        revisionId: String?,
        problem: String? = nil
    ) {
        self.id = id
        self.title = title
        self.following = following
        self.revisionId = revisionId
        self.problem = problem
    }
}

public struct ReviewRevision: Codable, Equatable, Sendable {
    public var id: String
    public var outputId: String
    public var digest: String
    public var width: Int
    public var height: Int
    public var sequence: Int

    public init(
        id: String,
        outputId: String,
        digest: String,
        width: Int,
        height: Int,
        sequence: Int
    ) {
        self.id = id
        self.outputId = outputId
        self.digest = digest
        self.width = width
        self.height = height
        self.sequence = sequence
    }
}

public struct ReviewIssue: Codable, Equatable, Sendable {
    public var id: String
    public var revisionId: String
    public var note: String
    public var x: Double?
    public var y: Double?
    public var zoom: Double?
    public var agent: String?
    public var generation: Int
    public var expiresAt: Double?

    public init(
        id: String,
        revisionId: String,
        note: String,
        x: Double? = nil,
        y: Double? = nil,
        zoom: Double? = nil,
        agent: String? = nil,
        generation: Int = 0,
        expiresAt: Double? = nil
    ) {
        self.id = id
        self.revisionId = revisionId
        self.note = note
        self.x = x
        self.y = y
        self.zoom = zoom
        self.agent = agent
        self.generation = generation
        self.expiresAt = expiresAt
    }
}

public struct ReviewEvent: Codable, Equatable, Sendable {
    public var sequence: Int
    public var op: ReviewOp
    public var outputId: String
    public var revisionId: String?
    public var issueId: String?
    public var note: String?
    public var agent: String?
    public var digest: String?
    public var code: String?

    public init(
        sequence: Int,
        op: ReviewOp,
        outputId: String,
        revisionId: String? = nil,
        issueId: String? = nil,
        note: String? = nil,
        agent: String? = nil,
        digest: String? = nil,
        code: String? = nil
    ) {
        self.sequence = sequence
        self.op = op
        self.outputId = outputId
        self.revisionId = revisionId
        self.issueId = issueId
        self.note = note
        self.agent = agent
        self.digest = digest
        self.code = code
    }
}

public struct ReviewReceipt: Codable, Equatable, Sendable {
    public var schema = "review.v1"
    public var ok: Bool
    public var code: String
    public var message: String
    public var retry: Bool
    public var recovery: String
    public var outputId: String?
    public var revisionId: String?
    public var issueId: String?
    public var generation: Int?
    public var replayed = false
    public var current = true
    public var cursor = 0
    public var nextOffset: Int?
    public var outputs: [ReviewOutput] = []
    public var revisions: [ReviewRevision] = []
    public var issues: [ReviewIssue] = []
    public var events: [ReviewEvent] = []
    public var data: Data?
    public var operations: [ReviewOp]?
    public var descriptors: [ReviewOperationDescriptor]?
    public var humanOnly: [ReviewOp] = ReviewOp.allCases.filter(\.isLocalOnly)

    public init(ok: Bool = true, code: String = "ok", message: String = "", retry: Bool = false, recovery: String = "") {
        self.ok = ok
        self.code = code
        self.message = message
        self.retry = retry
        self.recovery = recovery
    }

    public static func failure(_ code: String, _ message: String, retry: Bool = false, recovery: String = "") -> Self {
        Self(ok: false, code: code, message: message, retry: retry, recovery: recovery)
    }

    public static var descriptionReceipt: Self {
        var result = Self(message: "Review a selected PNG. Only local open grants access. Agents edit externally. A delivery is a declaration until observed.")
        result.operations = ReviewOp.allCases
        result.descriptors = ReviewOp.allCases.map { ReviewOperationDescriptor($0) }
        return result
    }

    public var exitCode: Int32 {
        faber_review_exit_v1(ok, code == "invalidRequest" || code == "invalid",
                             code == "gap", code == "conflict")
    }
}
