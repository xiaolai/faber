import CoreGraphics
import FaberProtocol
import FaberRuntime
import Foundation
import ImageIO
import Synchronization
import Testing
@testable import FaberDaemonCore

@Suite("Wave 2 #3169 P1: web session.list host and W3C act compatibility")
struct WebSessionHostAndW3CActTests {
    private static func makePNG(width: Int = 2048, height: Int = 1440) -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(red: 0.95, green: 0.96, blue: 0.98, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let img = ctx.makeImage()!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    private actor RecordingW3CTransport: WebDriverHTTPTransport {
        struct ActionEvent: Sendable {
            let payload: String
            let timeoutSeconds: TimeInterval?
        }

        private var nextSession = 0
        private var currentURL = "http://127.0.0.1:4173/form"
        private(set) var events: [ActionEvent] = []
        private var clickCount = 0
        private var keyCount = 0
        private let pngBase64 = WebSessionHostAndW3CActTests.makePNG().base64EncodedString()

        func send(_ request: WebDriverHTTPRequest) async throws -> WebDriverHTTPResponse {
            let path = request.url.path
            let parts = path.split(separator: "/").map(String.init)
            if request.method == "POST" && path == "/session" {
                nextSession += 1
                return try json(["value": [
                    "sessionId": "wd-\(nextSession)",
                    "capabilities": [
                        "browserName": "chrome",
                        "browserVersion": "134.0.6998.89",
                        "chrome": ["chromedriverVersion": "134.0.6998.89 (abc)"],
                    ],
                ]])
            }
            if request.method == "DELETE" && parts.count == 2 && parts[0] == "session" {
                return try json(["value": NSNull()])
            }
            if request.method == "POST" && path.hasSuffix("/url") {
                if let body = request.body,
                   let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                   let url = obj["url"] as? String {
                    currentURL = url
                }
                return try json(["value": NSNull()])
            }
            if request.method == "GET" && path.hasSuffix("/url") {
                return try json(["value": currentURL])
            }
            if request.method == "POST" && path.hasSuffix("/actions") {
                let text = request.body.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                events.append(ActionEvent(payload: text, timeoutSeconds: request.timeoutSeconds))
                if text.contains("\"type\":\"pointer\"") || text.contains("\"type\": \"pointer\"") {
                    clickCount += 1
                }
                if text.contains("\"type\":\"key\"") || text.contains("\"type\": \"key\"") {
                    keyCount += 1
                }
                return try json(["value": NSNull()])
            }
            if request.method == "POST" && path.hasSuffix("/execute/sync") {
                let bodyText = request.body.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if bodyText.contains("__faberInteractionProbeInstalled") {
                    return try json(["value": [
                        "url": currentURL,
                        "activeElement": clickCount > 0 ? "input#email" : "body",
                        "keyCount": keyCount,
                        "clickCount": clickCount,
                        "lastClicked": clickCount > 0 ? "input#email" : "",
                    ]])
                }
                return try json(["value": [
                    "readyState": "complete",
                    "innerWidth": 1024, "innerHeight": 720,
                    "outerWidth": 1040, "outerHeight": 800,
                    "devicePixelRatio": 2.0,
                ]])
            }
            if request.method == "POST" && path.hasSuffix("/execute/async") {
                return try json(["value": [
                    "url": currentURL,
                    "readyState": "complete",
                    "fontsStatus": "loaded",
                    "stableAcrossTwoFrames": true,
                    "observedSettings": ["theme": "light"],
                    "viewport": [
                        "innerWidth": 1024, "innerHeight": 720,
                        "outerWidth": 1040, "outerHeight": 800,
                        "devicePixelRatio": 2.0,
                    ],
                    "elements": [[
                        "selector": "#email", "elementID": "email", "role": "textbox",
                        "enabled": true, "interactive": true, "found": true,
                        "x": 20.0, "y": 40.0, "width": 200.0, "height": 40.0,
                        "visible": true,
                    ]],
                ]])
            }
            if request.method == "GET" && path.hasSuffix("/screenshot") {
                return try json(["value": pngBase64])
            }
            return try json(["value": NSNull()])
        }

        private func json(_ object: [String: Any]) throws -> WebDriverHTTPResponse {
            WebDriverHTTPResponse(statusCode: 200, body: try JSONSerialization.data(withJSONObject: object))
        }
    }

    @Test("session.list exposes host=local for real W3C web sessions and W3C act handles targeted type, swipe, and wait")
    func webSessionListHostAndW3CActions() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-w3c-wave2-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let transport = RecordingW3CTransport()
        let paths = DaemonPaths(rootURL: root)
        let runtime = RuntimeSessions(
            paths: paths,
            windows: LocalVMManager(vmRootDirectory: root),
            w3cClient: W3CWebDriverClient(transport: transport),
            w3cEndpoints: [.chrome: URL(string: "http://127.0.0.1:9515")!],
            w3cGuestBundles: [.chrome: .init(bundleIdentifier: "com.google.Chrome")]
        )
        let router = try DaemonRouter(
            paths: paths,
            runtime: runtime,
            governor: ResourceGovernor(physicalRAM: 64 << 30, capacity: { _ in 200 << 30 })
        )

        let started = try router.handle("session.start", .object([
            "targetId": .string("web-chrome"),
            "platform": .string("web"),
            "url": .string("http://127.0.0.1:4173/form"),
            "device": .string("chrome"),
            "viewport": .array([.integer(1024), .integer(720)]),
        ])).decode(DaemonSessionSummary.self)
        defer { _ = try? router.handle("session.stop", .object(["session": .string(started.session)])) }

        // P1 #2: session.list must include host="local" for real W3C web sessions.
        struct Envelope: Decodable { let sessions: [DaemonSessionSummary] }
        let listed = try router.handle("session.list", .object(["platform": .string("web")])).decode(Envelope.self)
        let webSummary = try #require(listed.sessions.first(where: { $0.session == started.session }))
        #expect(webSummary.host == "local")

        let sessionRecord = try #require(try router.ledger.sessions().first(where: { $0.session == started.session }))
        let initial = try runtime.inspect(
            try InspectRequest(session: started.session, epoch: sessionRecord.epoch, timeoutMs: 10_000),
            session: sessionRecord
        )

        // P1 #4: Targeted type clicks focus point then dispatches keyboard actions.
        let typeReq = try ActRequest(
            session: started.session, epoch: sessionRecord.epoch, snapshot: initial.snapshot,
            actionId: "w3c-type-1",
            action: try ActRequest.Action(op: .type, target: "email", text: "hi"),
            timeoutMs: 10_000, thenInspect: true
        )
        let typeReceipt = try runtime.act(typeReq, session: sessionRecord, previous: initial)
        #expect(typeReceipt.dispatch == .sent)
        #expect(typeReceipt.settle == .stable)
        let eventsAfterType = await transport.events.filter { !$0.payload.contains("\"id\":\"probe\"") }
        try #require(eventsAfterType.count == 2)
        #expect(eventsAfterType[0].payload.contains("\"pointerDown\""))
        #expect(eventsAfterType[1].payload.contains("\"keyDown\""))

        // P1 #4: In-bounds swipe dispatches pointer drag with timeout > 30s for 30s duration.
        let swipeReq = try ActRequest(
            session: started.session, epoch: sessionRecord.epoch, snapshot: initial.snapshot,
            actionId: "w3c-swipe-1",
            action: try ActRequest.Action(op: .swipe, xy: [50, 50], endXY: [200, 300], durationMs: 30_000),
            timeoutMs: 35_000, thenInspect: false
        )
        let swipeReceipt = try runtime.act(swipeReq, session: sessionRecord, previous: initial)
        #expect(swipeReceipt.dispatch == .sent)
        let swipeEvent = try #require(await transport.events.last)
        #expect(swipeEvent.payload.contains("\"duration\":30000"))
        #expect((swipeEvent.timeoutSeconds ?? 0) >= 40.0)

        // Out-of-bounds swipe returns dispatch=rejected without dispatching.
        let eventCountBeforeReject = await transport.events.count
        let badSwipeReq = try ActRequest(
            session: started.session, epoch: sessionRecord.epoch, snapshot: initial.snapshot,
            actionId: "w3c-swipe-bad",
            action: try ActRequest.Action(op: .swipe, xy: [50, 50], endXY: [5000, 300], durationMs: 200),
            timeoutMs: 10_000, thenInspect: false
        )
        let badSwipeReceipt = try runtime.act(badSwipeReq, session: sessionRecord, previous: initial)
        #expect(badSwipeReceipt.dispatch == .rejected)
        #expect(await transport.events.count == eventCountBeforeReject)

        // P1 #4: Short wait succeeds cleanly.
        let waitReq = try ActRequest(
            session: started.session, epoch: sessionRecord.epoch, snapshot: initial.snapshot,
            actionId: "w3c-wait-1",
            action: try ActRequest.Action(op: .wait, durationMs: 20),
            timeoutMs: 10_000, thenInspect: false
        )
        let waitReceipt = try runtime.act(waitReq, session: sessionRecord, previous: initial)
        #expect(waitReceipt.dispatch == .sent)
        #expect(waitReceipt.settle == .stable)
    }

    @Test("GuestWebDriverTransport propagates request.timeoutSeconds into curl --max-time and command timeout")
    func guestWebDriverTransportHonorsTimeoutOverride() async throws {
        final class RecordingExecutor: RuntimeCommandExecutor, @unchecked Sendable {
            let lastSpec = Mutex<RuntimeCommandSpec?>(nil)
            func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                lastSpec.withLock { $0 = spec }
                return RuntimeCommandOutput(
                    exitCode: 0,
                    stdout: Data("{\"value\":null}\n200".utf8),
                    stderr: Data()
                )
            }
        }
        let executor = RecordingExecutor()
        let transport = GuestWebDriverTransport(executor: executor)
        _ = try await transport.send(WebDriverHTTPRequest(
            method: "POST",
            url: URL(string: "http://127.0.0.1:9515/session/s1/actions")!,
            body: Data("{}".utf8),
            timeoutSeconds: 40.0
        ))
        let longSpec = try #require(executor.lastSpec.withLock { $0 })
        #expect(longSpec.arguments.contains("--max-time"))
        if let idx = longSpec.arguments.firstIndex(of: "--max-time") {
            #expect(longSpec.arguments[idx + 1] == "40")
        }
        #expect((longSpec.timeout ?? 0) >= 45.0)

        _ = try await transport.send(WebDriverHTTPRequest(
            method: "GET",
            url: URL(string: "http://127.0.0.1:9515/status")!
        ))
        let defaultSpec = try #require(executor.lastSpec.withLock { $0 })
        if let idx = defaultSpec.arguments.firstIndex(of: "--max-time") {
            #expect(defaultSpec.arguments[idx + 1] == "30")
        }
        #expect((defaultSpec.timeout ?? 0) >= 35.0)
    }
}
