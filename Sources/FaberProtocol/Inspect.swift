import FaberRust
import Foundation

/// A protocol violation discovered while constructing or decoding an agent message.
public enum AgentContractError: Error, LocalizedError, Equatable, Sendable {
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let message):
            return message
        }
    }
}

func isElementRef(_ value: String) -> Bool {
    let bytes = Array(value.utf8)
    return faber_inspect_token_v1(bytes, bytes.count, false, false)
}

public struct InspectRequest: Codable, Hashable, Sendable {
    public struct LogCursor: Codable, Hashable, Sendable {
        public let after: UInt64?
        public let limit: Int

        public init(after: UInt64? = nil, limit: Int) {
            self.after = after
            self.limit = limit
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.strictFields(CodingKeys.self)
            after = try c.decodeIfPresent(UInt64.self, forKey: .after)
            limit = try c.decode(Int.self, forKey: .limit)
        }
    }

    public let session: String
    public let epoch: UInt64
    public let interactive: Bool?
    public let depth: UInt?
    public let som: Bool?
    public let logs: LogCursor?
    public let timeoutMs: UInt
    /// Opt in so strict legacy clients continue receiving the original wire shape.
    public let includeURLDigest: Bool?
    /// Optional execution mode (`"fast"` skips double-bracket SSIM/3x DOM walks; `"evidence"` preserves strict verification).
    public let mode: String?
    /// When `false`, requests an AX/DOM-only snapshot without capturing or persisting a screenshot.
    public let includeImage: Bool?
    /// Optional image encoding format (`"png"`, `"jpeg"`, `"webp"`) for fast exploration captures.
    public let imageFormat: String?
    /// Optional downscale factor in `(0.1, 2.0]` for lightweight exploration captures.
    public let scale: Double?
    /// Optional logical crop region `[x, y, width, height]`.
    public let roi: [Double]?
    /// Optional previous snapshot ID for computing delta responses.
    public let sinceSnapshot: String?

    public init(session: String, epoch: UInt64, interactive: Bool? = nil, depth: UInt? = nil,
                som: Bool? = nil, logs: LogCursor? = nil, timeoutMs: UInt, includeURLDigest: Bool? = nil,
                mode: String? = nil, includeImage: Bool? = nil, imageFormat: String? = nil,
                scale: Double? = nil, roi: [Double]? = nil, sinceSnapshot: String? = nil) throws {
        guard faber_inspect_request_v1(!session.isEmpty, UInt64(timeoutMs), Int64(logs?.limit ?? 1)) else {
            throw AgentContractError.invalid("inspect requires a session, positive timeout and a log limit of 1...200")
        }
        if let mode, mode != "fast", mode != "evidence" {
            throw AgentContractError.invalid("inspect mode must be 'fast' or 'evidence'")
        }
        if let imageFormat, imageFormat != "png", imageFormat != "jpeg", imageFormat != "webp" {
            throw AgentContractError.invalid("inspect imageFormat must be 'png', 'jpeg', or 'webp'")
        }
        if let scale, !(scale.isFinite && scale >= 0.1 && scale <= 2.0) {
            throw AgentContractError.invalid("inspect scale must be within 0.1...2.0")
        }
        if let roi, !(roi.count == 4 && roi.allSatisfy(\.isFinite) && roi[2] > 0 && roi[3] > 0) {
            throw AgentContractError.invalid("inspect roi must be [x, y, width, height] with positive size")
        }
        self.session = session
        self.epoch = epoch
        self.interactive = interactive
        self.depth = depth
        self.som = som
        self.logs = logs
        self.timeoutMs = timeoutMs
        self.includeURLDigest = includeURLDigest
        self.mode = mode
        self.includeImage = includeImage
        self.imageFormat = imageFormat
        self.scale = scale
        self.roi = roi
        self.sinceSnapshot = sinceSnapshot
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(session: c.decode(String.self, forKey: .session), epoch: c.decode(UInt64.self, forKey: .epoch),
                      interactive: c.decodeIfPresent(Bool.self, forKey: .interactive), depth: c.decodeIfPresent(UInt.self, forKey: .depth),
                      som: c.decodeIfPresent(Bool.self, forKey: .som), logs: c.decodeIfPresent(LogCursor.self, forKey: .logs),
                      timeoutMs: c.decode(UInt.self, forKey: .timeoutMs),
                      includeURLDigest: c.decodeIfPresent(Bool.self, forKey: .includeURLDigest),
                      mode: c.decodeIfPresent(String.self, forKey: .mode),
                      includeImage: c.decodeIfPresent(Bool.self, forKey: .includeImage),
                      imageFormat: c.decodeIfPresent(String.self, forKey: .imageFormat),
                      scale: c.decodeIfPresent(Double.self, forKey: .scale),
                      roi: c.decodeIfPresent([Double].self, forKey: .roi),
                      sinceSnapshot: c.decodeIfPresent(String.self, forKey: .sinceSnapshot))
    }
}

public struct AgentRect: Codable, Hashable, Sendable {
    public let x, y, width, height: Double

    public init(x: Double, y: Double, width: Double, height: Double) throws {
        guard faber_inspect_rect_v1(x, y, width, height) else {
            throw AgentContractError.invalid("non-finite rectangle or negative size")
        }
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(x: c.decode(Double.self, forKey: .x), y: c.decode(Double.self, forKey: .y),
                      width: c.decode(Double.self, forKey: .width), height: c.decode(Double.self, forKey: .height))
    }
}

public struct InspectImage: Codable, Hashable, Sendable {
    public let image: String
    public let px: [Int]

    public init(image: String, px: [Int]) throws {
        guard faber_inspect_image_v1(!image.isEmpty, px.count, Int64(px.first ?? 0), Int64(px.last ?? 0)) else {
            throw AgentContractError.invalid("expected an image path and pixel dimensions [width, height]")
        }
        self.image = image
        self.px = px
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(image: c.decode(String.self, forKey: .image), px: c.decode([Int].self, forKey: .px))
    }
}

public struct InspectFrame: Codable, Hashable, Sendable {
    public enum Unit: String, Codable, Sendable { case pt, dp, dip, vp, csspx }

    public let clean: InspectImage
    public let som: InspectImage?
    public let unit: Unit
    /// [a, b, c, d, tx, ty] maps both bounds and hit areas to the clean image.
    public let toPx: [Double]
    public let captureKind: CaptureKind

    public init(clean: InspectImage, som: InspectImage? = nil, unit: Unit, toPx: [Double],
                captureKind: CaptureKind) throws {
        let frame = faber_inspect_frame_v1(toPx.count, toPx.allSatisfy(\.isFinite),
            som != nil, som?.px == clean.px, som?.image == clean.image)
        if frame == 1 {
            throw AgentContractError.invalid("toPx must have six finite components")
        }
        if frame != 0 {
            throw AgentContractError.invalid("Set-of-Mark must be a separate image of the same dimensions")
        }
        self.clean = clean
        self.som = som
        self.unit = unit
        self.toPx = toPx
        self.captureKind = captureKind
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(clean: c.decode(InspectImage.self, forKey: .clean), som: c.decodeIfPresent(InspectImage.self, forKey: .som),
                      unit: c.decode(Unit.self, forKey: .unit), toPx: c.decode([Double].self, forKey: .toPx),
                      captureKind: c.decode(CaptureKind.self, forKey: .captureKind))
    }
}

/// Optional measurements retain the geometry and style evidence used by the HIG grader.
/// Missing evidence is distinct from a measured zero, false, or empty accessible name.
public struct InspectNode: Codable, Hashable, Sendable {
    public let ref: String?
    public let role, name: String
    public let nativeId: String?
    public let bounds: AgentRect
    public let hit: AgentRect?
    public let interactive, enabled: Bool
    public var parentRef: String?
    public var text, fullText, rowGroup: String?
    public var container: AgentRect?
    public var scrollWidth, clientWidth, scrollHeight, clientHeight: Double?
    public var overflowX, overflowY: String?
    public var isInline, decorative: Bool?
    public var truncated, visible: Bool?
    public var fontSizePt, lineHeightPt: Double?
    public var fgColor, bgColor: String?
    public var isLargeText, isUIComponent: Bool?
    public var fontCJKVerified: Bool?
    public var toggleState: ToggleState?

    public init(ref: String? = nil, role: String, name: String, nativeId: String? = nil, bounds: AgentRect,
                hit: AgentRect? = nil, interactive: Bool, enabled: Bool) {
        self.ref = ref
        self.role = role
        self.name = name
        self.nativeId = nativeId
        self.bounds = bounds
        self.hit = hit
        self.interactive = interactive
        self.enabled = enabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(
            ref: c.decodeIfPresent(String.self, forKey: .ref), role: c.decode(String.self, forKey: .role),
            name: c.decode(String.self, forKey: .name), nativeId: c.decodeIfPresent(String.self, forKey: .nativeId),
            bounds: c.decode(AgentRect.self, forKey: .bounds), hit: c.decodeIfPresent(AgentRect.self, forKey: .hit),
            interactive: c.decode(Bool.self, forKey: .interactive), enabled: c.decode(Bool.self, forKey: .enabled)
        )
        parentRef = try c.decodeIfPresent(String.self, forKey: .parentRef)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        fullText = try c.decodeIfPresent(String.self, forKey: .fullText)
        rowGroup = try c.decodeIfPresent(String.self, forKey: .rowGroup)
        container = try c.decodeIfPresent(AgentRect.self, forKey: .container)
        scrollWidth = try c.decodeIfPresent(Double.self, forKey: .scrollWidth)
        clientWidth = try c.decodeIfPresent(Double.self, forKey: .clientWidth)
        scrollHeight = try c.decodeIfPresent(Double.self, forKey: .scrollHeight)
        clientHeight = try c.decodeIfPresent(Double.self, forKey: .clientHeight)
        overflowX = try c.decodeIfPresent(String.self, forKey: .overflowX)
        overflowY = try c.decodeIfPresent(String.self, forKey: .overflowY)
        isInline = try c.decodeIfPresent(Bool.self, forKey: .isInline)
        decorative = try c.decodeIfPresent(Bool.self, forKey: .decorative)
        truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated)
        visible = try c.decodeIfPresent(Bool.self, forKey: .visible)
        fontSizePt = try c.decodeIfPresent(Double.self, forKey: .fontSizePt)
        lineHeightPt = try c.decodeIfPresent(Double.self, forKey: .lineHeightPt)
        fgColor = try c.decodeIfPresent(String.self, forKey: .fgColor)
        bgColor = try c.decodeIfPresent(String.self, forKey: .bgColor)
        isLargeText = try c.decodeIfPresent(Bool.self, forKey: .isLargeText)
        isUIComponent = try c.decodeIfPresent(Bool.self, forKey: .isUIComponent)
        fontCJKVerified = try c.decodeIfPresent(Bool.self, forKey: .fontCJKVerified)
        toggleState = try c.decodeIfPresent(ToggleState.self, forKey: .toggleState)
    }
}

public struct InspectLogs: Codable, Hashable, Sendable {
    public struct Line: Codable, Hashable, Sendable {
        public let seq: UInt64
        public let level, message: String

        public init(seq: UInt64, level: String, message: String) {
            self.seq = seq
            self.level = level
            self.message = message
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.strictFields(CodingKeys.self)
            seq = try c.decode(UInt64.self, forKey: .seq)
            level = try c.decode(String.self, forKey: .level)
            message = try c.decode(String.self, forKey: .message)
        }
    }

    public let after, next, lost: UInt64
    public let lines: [Line]

    public init(after: UInt64, next: UInt64, lost: UInt64, lines: [Line]) throws {
        guard faber_logs_valid_v1(lines.count, next, after) else {
            throw AgentContractError.invalid("invalid log cursor or more than 200 log lines")
        }
        var previous = after
        for line in lines {
            guard faber_log_sequence_v1(previous, line.seq, next) else {
                throw AgentContractError.invalid("log sequence must increase within (after, next]")
            }
            previous = line.seq
        }
        self.after = after
        self.next = next
        self.lost = lost
        self.lines = lines
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(after: c.decode(UInt64.self, forKey: .after), next: c.decode(UInt64.self, forKey: .next),
                      lost: c.decode(UInt64.self, forKey: .lost), lines: c.decode([Line].self, forKey: .lines))
    }
}

public struct InspectObservation: Codable, Hashable, Sendable {
    public enum Consistency: String, Codable, Sendable { case instrumented, bracketed, unstable }

    public let session: String
    public let epoch: UInt64
    public let snapshot: String
    public let revision: UInt64
    public let expiresInMs: UInt
    public let platform: FaberPlatform
    public let routeObserved: String?
    /// Only the guest's explicit UIA marker provides the Windows input profile.
    /// A missing or ambiguous marker cannot be inferred from the device class.
    public enum InputMode: String, Codable, Sendable { case pointer, touch }
    public let inputMode: InputMode?

    private static func observedMode(_ platform: FaberPlatform, _ nodes: [InspectNode]) -> InputMode? {
        guard platform == .windows else { return nil }
        let markers = nodes.filter { $0.nativeId == "faber.inputMode" }
        guard markers.count == 1, let marker = markers.first, marker.visible == true, !marker.interactive else { return nil }
        func tag(_ value: String?) -> UInt8 {
            switch value {
            case nil, "": 0
            case "pointer": 1
            case "touch": 2
            default: 3
            }
        }
        switch faber_windows_marker_v1(tag(marker.name), tag(marker.text)) {
        case 1: return .pointer
        case 2: return .touch
        default: return nil
        }
    }
    /// SHA-256 of the exact observed page href, including query and fragment.
    public let observedURLSHA256: String?
    public let frame: InspectFrame
    public let nodes: [InspectNode]
    public let consistency: Consistency
    public let settle: ActReceipt.Settle
    public let viewport: AgentRect?
    public let skewBoundMs: UInt?
    public let logs: InspectLogs?
    public let expectedApp: String?
    public let foregroundApp: String?
    public let foregroundWindowTitle: String?
    public let launchError: String?

    public var isGradable: Bool {
        faber_contrast_plan_v1(settle == .stable, consistency == .unstable, false, false) == 1
    }

    public init(session: String, epoch: UInt64, snapshot: String, revision: UInt64, expiresInMs: UInt = 30_000,
                platform: FaberPlatform, routeObserved: String? = nil, observedURLSHA256: String? = nil,
                frame: InspectFrame, nodes: [InspectNode],
                consistency: Consistency, settle: ActReceipt.Settle, viewport: AgentRect? = nil,
                skewBoundMs: UInt? = nil, logs: InspectLogs? = nil,
                expectedApp: String? = nil, foregroundApp: String? = nil,
                foregroundWindowTitle: String? = nil, launchError: String? = nil) throws {
        guard faber_snapshot_v1(!session.isEmpty && !snapshot.isEmpty, expiresInMs > 0, consistency == .bracketed, skewBoundMs != nil) else {
            throw AgentContractError.invalid("missing snapshot identity, expiration or bracketed skew")
        }
        var bytes = [UInt8]()
        var lengths = [Int]()
        for node in nodes {
            for field in [node.ref, node.parentRef] {
                lengths.append(field?.utf8.count ?? -1)
                if let field { bytes.append(contentsOf: field.utf8) }
            }
        }
        guard faber_snapshot_nodes_v1(bytes, bytes.count, lengths, lengths.count) else {
            throw AgentContractError.invalid("each observation node requires a unique @eN ref")
        }
        self.session = session
        self.epoch = epoch
        self.snapshot = snapshot
        self.revision = revision
        self.expiresInMs = expiresInMs
        self.platform = platform
        self.routeObserved = routeObserved
        self.inputMode = Self.observedMode(platform, nodes)
        if let observedURLSHA256 {
            let bytes = Array(observedURLSHA256.utf8)
            guard faber_inspect_token_v1(bytes, bytes.count, true, platform == .web) else {
                throw AgentContractError.invalid("invalid observed web URL digest")
            }
        }
        self.observedURLSHA256 = observedURLSHA256
        self.frame = frame
        self.nodes = nodes
        self.consistency = consistency
        self.settle = settle
        self.viewport = viewport
        self.skewBoundMs = skewBoundMs
        self.logs = logs
        self.expectedApp = expectedApp
        self.foregroundApp = foregroundApp
        self.foregroundWindowTitle = foregroundWindowTitle
        self.launchError = launchError
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(
            session: c.decode(String.self, forKey: .session), epoch: c.decode(UInt64.self, forKey: .epoch),
            snapshot: c.decode(String.self, forKey: .snapshot), revision: c.decode(UInt64.self, forKey: .revision),
            expiresInMs: c.decode(UInt.self, forKey: .expiresInMs), platform: c.decode(FaberPlatform.self, forKey: .platform),
            routeObserved: c.decodeIfPresent(String.self, forKey: .routeObserved),
            observedURLSHA256: c.decodeIfPresent(String.self, forKey: .observedURLSHA256),
            frame: c.decode(InspectFrame.self, forKey: .frame),
            nodes: c.decode([InspectNode].self, forKey: .nodes), consistency: c.decode(Consistency.self, forKey: .consistency),
            settle: c.decode(ActReceipt.Settle.self, forKey: .settle), viewport: c.decodeIfPresent(AgentRect.self, forKey: .viewport),
            skewBoundMs: c.decodeIfPresent(UInt.self, forKey: .skewBoundMs), logs: c.decodeIfPresent(InspectLogs.self, forKey: .logs),
            expectedApp: c.decodeIfPresent(String.self, forKey: .expectedApp),
            foregroundApp: c.decodeIfPresent(String.self, forKey: .foregroundApp),
            foregroundWindowTitle: c.decodeIfPresent(String.self, forKey: .foregroundWindowTitle),
            launchError: c.decodeIfPresent(String.self, forKey: .launchError)
        )
        // Older artifacts omit the derived field. If supplied, it must be a
        // concrete mode backed by the observed marker.
        if c.contains(.inputMode), try c.decode(InputMode.self, forKey: .inputMode) != inputMode {
            throw AgentContractError.invalid("Input mode differs from observed UIA evidence")
        }
    }
}
