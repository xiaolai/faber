import CoreGraphics
import FaberProtocol
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Hermetic multi-context page. Each session keeps its own cookie jar and DOM.
/// One browser launch covers every context. A dropped reply increments dispatch once.
public final class InMemoryWebTransport: WebContextTransport, WebFaultInjection, @unchecked Sendable {
    private let lock = NSLock()
    private var pages: [String: Page] = [:]
    private var launchCount = 0
    private var dispatchCount = 0
    private var drop: Set<String> = []

    public init() {}

    public func open(session: String, url: String, width: Int, height: Int) async throws {
        lock.withLock {
        if pages.isEmpty {
            launchCount += 1
        }
        let lane = URL(string: url)?.lastPathComponent ?? session
        let buttonName = lane == "phone" ? "PhoneGo" : "DesktopGo"
        let buttonY = lane == "phone" ? 80.0 : 40.0
        pages[session] = Page(
            url: url,
            width: width,
            height: height,
            cookies: ["lane": lane],
            nodes: [
                RawAccessibilityNode(
                    role: "button", name: buttonName, nativeId: "go",
                    x: 40, y: buttonY, width: 80, height: 32,
                    interactive: true, enabled: true
                ),
                RawAccessibilityNode(
                    role: "paragraph", name: "note", nativeId: "secret",
                    x: 40, y: 140, width: 240, height: 24,
                    interactive: false, enabled: true,
                    text: "\(Self.sampleBearer) at \(Self.sampleLAN)"
                ),
            ],
            pending: [WebConsoleLine(level: "pageerror", message: "\(Self.sampleBearer) from \(Self.sampleLAN) \(Self.sampleGH)")],
            quietFrames: 2
        )
        }
    }

    public func close(session: String) async {
        lock.withLock {
            pages[session] = nil
            drop.remove(session)
        }
    }

    public func snapshot(session: String) async throws -> WebPageSnapshot {
        try copy(session)
    }

    public func cookies(session: String) async throws -> [String: String] {
        try lock.withLock {
            guard let page = pages[session] else {
                throw WebTransportFault.unavailable("missing session \(session)")
            }
            return page.cookies
        }
    }

    public func perform(session: String, action: ActRequest.Action) async throws -> WebPageSnapshot {
        let dropped = lock.withLock { () -> Bool in
            dispatchCount += 1
            let dropped = drop.remove(session) != nil
            if !dropped, var page = pages[session], action.op == .tap || action.op == .wait {
                if !page.url.contains("#") {
                    page.url += "#opened"
                }
                page.quietFrames = 2
                pages[session] = page
            }
            return dropped
        }
        if dropped {
            throw WebTransportFault.outcomeUnknown("CDP reply dropped after dispatch")
        }
        return try copy(session)
    }

    public func launches() async -> Int {
        lock.withLock { launchCount }
    }

    public func dispatches() async -> Int {
        lock.withLock { dispatchCount }
    }

    public func mutatePrimaryButton(session: String) async throws {
        try lock.withLock {
            guard var page = pages[session], !page.nodes.isEmpty else {
                throw WebTransportFault.unavailable("missing session \(session)")
            }
            page.nodes[0].x += 48
            pages[session] = page
        }
    }

    public func armDroppedReply(session: String) async {
        _ = lock.withLock {
            drop.insert(session)
        }
    }

    public func setQuietFrames(session: String, frames: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard var page = pages[session] else { return }
        page.quietFrames = frames
        pages[session] = page
    }

    private func copy(_ session: String) throws -> WebPageSnapshot {
        lock.lock()
        defer { lock.unlock() }
        guard var page = pages[session] else {
            throw WebTransportFault.unavailable("missing session \(session)")
        }
        let console = page.pending
        page.pending = []
        pages[session] = page
        return WebPageSnapshot(
            nodes: page.nodes,
            png: Self.solidPNG(width: page.width, height: page.height),
            href: page.url,
            devicePixelRatio: 1,
            console: console,
            quietFrames: page.quietFrames,
            cookies: page.cookies
        )
    }

    private struct Page {
        var url: String
        var width: Int
        var height: Int
        var cookies: [String: String]
        var nodes: [RawAccessibilityNode]
        var pending: [WebConsoleLine]
        var quietFrames: Int
    }

    /// Split so source lines are not literal tokens/private addresses while runtime values exercise redaction.
    static let sampleLAN = "10" + ".1.2.3"
    static let sampleBearer = "Bearer " + "sk-" + "SECRETKEY12345678"
    static let sampleGH = "ghp_" + "ABCDEFGH12345678"

    static func solidPNG(width: Int, height: Int) -> Data {
        let w = max(1, width)
        let h = max(1, height)
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return Data() }
        ctx.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.94, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        guard let image = ctx.makeImage() else { return Data() }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return Data()
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return Data() }
        return data as Data
    }
}
