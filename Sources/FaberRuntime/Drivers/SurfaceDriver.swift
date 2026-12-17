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
    public var quietFrames: Int
    public var cookies: [String: String]

    public init(
        nodes: [RawAccessibilityNode],
        png: Data,
        href: String,
        devicePixelRatio: Double,
        console: [WebConsoleLine] = [],
        quietFrames: Int,
        cookies: [String: String] = [:]
    ) {
        self.nodes = nodes
        self.png = png
        self.href = href
        self.devicePixelRatio = devicePixelRatio
        self.console = console
        self.quietFrames = quietFrames
        self.cookies = cookies
    }
}

public enum WebTransportFault: Error, Equatable, Sendable {
    /// The action was handed to the page and the reply never came back. Do not send it again.
    case outcomeUnknown(String)
    case unavailable(String)
}

public protocol WebContextTransport: Sendable {
    func open(session: String, url: String, width: Int, height: Int) async throws
    func snapshot(session: String) async throws -> WebPageSnapshot
    func perform(session: String, action: ActRequest.Action) async throws -> WebPageSnapshot
    func launches() async -> Int
    func dispatches() async -> Int
    /// Cookie read must not drain console lines that inspect has not returned yet.
    func cookies(session: String) async throws -> [String: String]
}

public protocol WebFaultInjection: Sendable {
    func mutatePrimaryButton(session: String) async throws
    func armDroppedReply(session: String) async
}
