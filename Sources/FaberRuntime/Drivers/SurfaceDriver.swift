import FaberProtocol
import Foundation

public protocol SurfaceDriver: Sendable {
    func inspect(_ request: InspectRequest) async throws -> InspectObservation
    func act(_ request: ActRequest) async throws -> ActReceipt
}

public struct WebConsoleLine: Sendable, Equatable {
    public var level: String
    public var message: String

    public init(level: String, message: String) {
        self.level = level
        self.message = message
    }
}

public struct WebPageSnapshot: Sendable {
    public var nodes: [RawAccessibilityNode]
    public var png: Data
    public var href: String
    public var devicePixelRatio: Double
    public var console: [WebConsoleLine]
    /// Number of older lines evicted before this drained console batch.
    public var droppedConsoleLines: UInt64
    public var quietFrames: Int
    /// Collected in the DOM stability loop that brackets the PNG.
    package var observedSettings: [String: String] = [:]
    public var cookies: [String: String]

    public init(
        nodes: [RawAccessibilityNode],
        png: Data,
        href: String,
        devicePixelRatio: Double,
        console: [WebConsoleLine] = [],
        droppedConsoleLines: UInt64 = 0,
        quietFrames: Int,
        cookies: [String: String] = [:]
    ) {
        self.nodes = nodes
        self.png = png
        self.href = href
        self.devicePixelRatio = devicePixelRatio
        self.console = console
        self.droppedConsoleLines = droppedConsoleLines
        self.quietFrames = quietFrames
        self.cookies = cookies
    }
}

public enum WebTransportFault: Error, LocalizedError, Equatable, Sendable {
    /// The action was handed to the page and the reply never came back. Do not send it again.
    case outcomeUnknown(String)
    case unavailable(String)

    public var errorDescription: String? {
        switch self {
        case .outcomeUnknown(let message): return "OUTCOME_UNKNOWN: \(message)"
        case .unavailable(let message): return message
        }
    }
}

/// Per-call options controlling fast vs evidence mode, image omission, format, downscale, and ROI crop.
public struct WebSnapshotOptions: Sendable, Equatable {
    public var mode: String
    public var includeImage: Bool
    public var imageFormat: String
    public var scale: Double?
    public var roi: [Double]?

    public init(
        mode: String = "evidence",
        includeImage: Bool = true,
        imageFormat: String = "png",
        scale: Double? = nil,
        roi: [Double]? = nil
    ) {
        self.mode = mode
        self.includeImage = includeImage
        self.imageFormat = imageFormat
        self.scale = scale
        self.roi = roi
    }
}

public protocol WebContextTransport: Sendable {
    func open(session: String, url: String, width: Int, height: Int) async throws
    func navigate(session: String, url: String, width: Int, height: Int, theme: String?) async throws
    func close(session: String) async
    func snapshot(session: String) async throws -> WebPageSnapshot
    func snapshot(session: String, options: WebSnapshotOptions) async throws -> WebPageSnapshot
    func perform(session: String, action: ActRequest.Action) async throws -> WebPageSnapshot
    func launches() async -> Int
    func dispatches() async -> Int
    /// Cookie read must not drain console lines that inspect has not returned yet.
    func cookies(session: String) async throws -> [String: String]
}

public extension WebContextTransport {
    func navigate(session: String, url: String, width: Int, height: Int, theme: String?) async throws {
        try await open(session: session, url: url, width: width, height: height)
    }

    func snapshot(session: String, options: WebSnapshotOptions) async throws -> WebPageSnapshot {
        try await snapshot(session: session)
    }

    func close(session: String) async {}
}

public protocol WebFaultInjection: Sendable {
    func mutatePrimaryButton(session: String) async throws
    func armDroppedReply(session: String) async
}
