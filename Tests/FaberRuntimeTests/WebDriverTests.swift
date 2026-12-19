import CoreGraphics
import Foundation
import Testing
import FaberProtocol
@testable import FaberRuntime

@Suite("WebDriver single-path inspect and act")
struct WebDriverTests {
    #if !FABER_APP_STORE
    @Test("CDP frame dimensions determine the input transform independently of display DPR")
    func downsampledCapture() throws {
        var payload: [String: Any] = [
            "nodes": [[String: Any]](), "dpr": 2, "cssWidth": 180, "cssHeight": 100,
            "png": InMemoryWebTransport.solidPNG(width: 180, height: 100).base64EncodedString()
        ]
        #expect(try PlaywrightBridge.decode(payload).devicePixelRatio == 1)
        payload["png"] = InMemoryWebTransport.solidPNG(width: 360, height: 200).base64EncodedString()
        #expect(try PlaywrightBridge.decode(payload).devicePixelRatio == 2)
        payload["cssHeight"] = 140
        #expect(throws: (any Error).self) { try PlaywrightBridge.decode(payload) }
    }
    #endif

    @Test("Two contexts share one browser and keep separate cookies")
    func isolatesContexts() async throws {
        let harness = try Harness()
        try await harness.driver.open(session: "desktop", url: "http://fixture.test/desktop", width: 220, height: 180)
        try await harness.driver.open(session: "phone", url: "http://fixture.test/phone", width: 120, height: 220)
        #expect(await harness.driver.launches() == 1)
        #expect(try await harness.driver.cookies(session: "desktop")["lane"] == "desktop")
        #expect(try await harness.driver.cookies(session: "phone")["lane"] == "phone")
        let desktop = try await harness.inspect("desktop", som: true, logs: true)
        let phone = try await harness.inspect("phone", som: false, logs: false)
        #expect(desktop.nodes.map(\.ref) == ["@e1", "@e2"])
        #expect(desktop.nodes[0].name == "DesktopGo")
        #expect(phone.nodes[0].name == "PhoneGo")
        #expect(desktop.frame.unit == .csspx)
        #expect(desktop.frame.captureKind == .continuousVideo)
        #expect(desktop.frame.toPx == [1, 0, 0, 1, 0, 0])
        #expect(desktop.consistency == .instrumented)
        #expect(desktop.frame.som?.px == desktop.frame.clean.px)
        #expect(desktop.frame.som?.image != desktop.frame.clean.image)
        let logged = try #require(desktop.logs).lines.map(\.message).joined(separator: "\n")
        #expect(!logged.contains("sk-"))
        #expect(!logged.contains("ghp_"))
        #expect(!logged.contains("10" + ".1.2.3"))
        #expect(logged.contains("[REDACTED]"))
        #expect(logged.contains("[REDACTED_IP]"))
        let pills = await harness.driver.lastPills
        try #require(pills.count == 2)
        #expect(!pills[0].rect.intersects(pills[1].rect))
    }

    @Test("act settles, then a moved ref is STALE_REF and is not sent")
    func rejectsDriftWithoutReplay() async throws {
        let harness = try Harness()
        try await harness.driver.open(session: "desktop", url: "http://fixture.test/desktop", width: 220, height: 140)
        let observation = try await harness.inspect("desktop", som: false, logs: false)
        let tap = try ActRequest.Action(op: .tap, ref: "@e1")
        let receipt = try await harness.driver.act(try ActRequest(
            session: "desktop", epoch: observation.epoch, snapshot: observation.snapshot,
            actionId: "tap-1", action: tap, expect: ActRequest.Expectation(route: "opened"), timeoutMs: 1_000
        ))
        #expect(receipt.effect == .verified)
        #expect(receipt.settle == .stable)
        #expect(receipt.routeObserved == "opened")
        #expect(await harness.driver.dispatches() == 1)

        try await harness.driver.open(session: "phone", url: "http://fixture.test/phone", width: 120, height: 220)
        let phone = try await harness.inspect("phone", som: false, logs: false)
        try await harness.transport.mutatePrimaryButton(session: "phone")
        let before = await harness.driver.dispatches()
        let stale = try ActRequest(
            session: "phone", epoch: phone.epoch, snapshot: phone.snapshot,
            actionId: "stale-1", action: try ActRequest.Action(op: .tap, ref: "@e1"), timeoutMs: 1_000
        )
        await #expect(throws: AgentFailure.self) {
            try await harness.driver.act(stale)
        }
        do {
            _ = try await harness.driver.act(stale)
        } catch let failure as AgentFailure {
            #expect(failure.code == .staleRef)
            #expect(failure.retry == .inspect)
            #expect(failure.dispatch == .notSent)
        }
        #expect(await harness.driver.dispatches() == before)
    }

    @Test("a dropped reply is OUTCOME_UNKNOWN and the same action is not sent again")
    func droppedReplyIsNotReplayed() async throws {
        let harness = try Harness()
        try await harness.driver.open(session: "desktop", url: "http://fixture.test/desktop", width: 220, height: 140)
        let observation = try await harness.inspect("desktop", som: false, logs: false)
        await harness.transport.armDroppedReply(session: "desktop")
        let request = try ActRequest(
            session: "desktop", epoch: observation.epoch, snapshot: observation.snapshot,
            actionId: "drop-1", action: try ActRequest.Action(op: .tap, ref: "@e1"), timeoutMs: 1_000
        )
        do {
            _ = try await harness.driver.act(request)
            Issue.record("expected OUTCOME_UNKNOWN")
        } catch let failure as AgentFailure {
            #expect(failure.code == .outcomeUnknown)
            #expect(failure.retry == .never)
            #expect(failure.dispatch == .unknown)
            #expect(failure.effect == .unknown)
        }
        let once = await harness.driver.dispatches()
        #expect(once == 1)
        do {
            _ = try await harness.driver.act(request)
        } catch let failure as AgentFailure {
            #expect(failure.code == .outcomeUnknown)
        }
        #expect(await harness.driver.dispatches() == once)
        #expect(await harness.driver.launches() == 1)
    }

    @Test("fewer than two quiet frames settle as timeout")
    func reportsUnsettledFrames() async throws {
        let harness = try Harness()
        try await harness.driver.open(session: "desktop", url: "http://fixture.test/desktop", width: 80, height: 60)
        harness.transport.setQuietFrames(session: "desktop", frames: 0)
        let observation = try await harness.inspect("desktop", som: false, logs: false)
        #expect(observation.settle == .timeout)
    }

    @Test("Credential separators and UTF-8 log boundaries are safe across drivers")
    func logByteLimits() throws {
        var ring = LogRingBuffer()
        let key = ["sk", "proj", "Example_1234", "test"].joined(separator: "-")
        ring.append(level: key, message: "error " + key)
        ring.append(level: "info", message: String(repeating: "界", count: 1365) + "😀")
        ring.append(level: "info", message: String(repeating: " ", count: 4086) + key)
        let rows = try ring.page(after: 0, limit: 3).lines
        #expect(rows[0].level == "[REDACTED]" && rows[0].message == "error [REDACTED]")
        #expect(rows[1].message.utf8.count == 4095 && !rows[1].message.contains("�"))
        #expect(rows[2].message.hasSuffix("[REDACTED]"))
    }

    @Test("normalizer, redactor, log cursor, and pill placement")
    func observabilityContracts() throws {
        let child = RawAccessibilityNode(role: "button", name: "Go", x: 4, y: 4, width: 20, height: 20, interactive: true, enabled: true)
        let root = RawAccessibilityNode(role: "main", name: "Home", x: 0, y: 0, width: 100, height: 80, interactive: false, enabled: true, children: [child])
        let full = try AXNormalizer.normalize([root])
        #expect(full.map(\.ref) == ["@e1", "@e2"])
        #expect(full[1].parentRef == "@e1")
        #expect(full[1].hit?.width == 20)
        #expect(try AXNormalizer.normalize([root], depth: 1).count == 1)

        var ring = LogRingBuffer(capacity: 2)
        ring.append(level: "log", message: "ok")
        ring.append(level: "error", message: "Bearer " + "sk-" + "SECRETKEY12345678")
        ring.append(level: "log", message: "AIza" + "SY_examplekeyvalue")
        let page = try ring.page(after: 0, limit: 50)
        #expect(page.lost == 1)
        #expect(page.lines.count == 2)
        let logged = page.lines.map(\.message).joined(separator: "\n")
        #expect(!logged.contains("AIza"))
        #expect(!logged.contains("sk-"))
        #expect(logged.contains("[REDACTED]"))

        let png = InMemoryWebTransport.solidPNG(width: 180, height: 100)
        let nodes = try AXNormalizer.normalize([
            RawAccessibilityNode(role: "button", name: "A", x: 8, y: 8, width: 30, height: 16, interactive: true, enabled: true),
            RawAccessibilityNode(role: "button", name: "B", x: 10, y: 10, width: 30, height: 16, interactive: true, enabled: true),
        ])
        let rendered = try SetOfMarkRenderer().render(cleanPNG: png, nodes: nodes, toPx: [2, 0, 0, 2, 0, 0])
        #expect(rendered.pills.count == 2)
        #expect(!rendered.pills[0].rect.intersects(rendered.pills[1].rect))
        #expect(rendered.png != png)

        let clipped = try AXNormalizer.normalize([
            RawAccessibilityNode(role: "button", name: "Hidden", x: 1, y: 1, width: 12, height: 12, interactive: true, enabled: true, visible: false),
            RawAccessibilityNode(role: "button", name: "Outside", x: 300, y: 1, width: 12, height: 12, interactive: true, enabled: true),
            RawAccessibilityNode(role: "button", name: "Visible", x: 24, y: 12, width: 20, height: 20, interactive: true, enabled: true),
        ])
        let marks = try SetOfMarkRenderer().render(cleanPNG: png, nodes: clipped, toPx: [0, 1, -1, 0, 100, 0])
        #expect(marks.pills.map(\.ref) == ["@e3"])
        #expect(marks.pills.first?.rect.minX == 68)
    }

    @Test("BUG-02: a failed daemon exec is OUTCOME_UNKNOWN and does not launch a second browser")
    func failedDaemonExecIsNotReplayed() throws {
        #if FABER_APP_STORE
        return
        #else
        let node = Self.nodeExecutable()
        guard let node else { return }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("faber-bug02-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let hits = root.appendingPathComponent("hits.log")
        let launches = root.appendingPathComponent("launches.log")
        let port = 27_000 + Int.random(in: 0..<8_000)
        let server = Process()
        server.executableURL = URL(fileURLWithPath: node)
        server.arguments = ["-e", Self.fakeDaemon, String(port), hits.path]
        try server.run()
        defer { server.terminate() }
        Thread.sleep(forTimeInterval: 0.2)
        let daemonDir = root.appendingPathComponent("daemon", isDirectory: true)
        try FileManager.default.createDirectory(at: daemonDir, withIntermediateDirectories: true)
        let state = #"{"pid":1,"port":\#(port),"token":"t"}"#
        try Data(state.utf8).write(to: daemonDir.appendingPathComponent("daemon.json"))
        let modules = root.appendingPathComponent("node_modules/playwright", isDirectory: true)
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        let shim = """
        const fs = require('fs');
        module.exports = { chromium: { executablePath() { return '/mock/chromium'; }, async launch() { fs.appendFileSync(\(String(reflecting: launches.path)), 'launch\\n'); return { isConnected() { return true; }, async close() {} }; } } };
        """
        try Data(shim.utf8).write(to: modules.appendingPathComponent("index.js"))
        let adapter = WebLiveAdapter(daemonDirectory: daemonDir, usePersistentDaemon: true)
        let spec = try adapter.buildPlaywrightActionCommand(
            url: "http://127.0.0.1:\(port)/desktop",
            theme: .light,
            viewportWidth: 320,
            viewportHeight: 240,
            actionPayload: ["kind": "tap", "x": "10", "y": "10"],
            outputPath: nil,
            host: nil
        )
        #expect(spec.arguments[1].contains("OUTCOME_UNKNOWN"))
        #expect(spec.arguments[1].contains("retry: 'never'"))
        let client = Process()
        client.executableURL = URL(fileURLWithPath: node)
        client.arguments = spec.arguments
        var env = ProcessInfo.processInfo.environment
        env["NODE_PATH"] = root.appendingPathComponent("node_modules").path
        client.environment = env
        let stderr = Pipe()
        client.standardError = stderr
        try client.run()
        client.waitUntilExit()
        let err = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(client.terminationStatus == 1)
        #expect(err.contains("OUTCOME_UNKNOWN"))
        #expect(err.contains("\"retry\":\"never\""))
        let hitLog = (try? String(contentsOf: hits, encoding: .utf8)) ?? ""
        #expect(hitLog.components(separatedBy: "/exec").count - 1 == 1)
        let launchLog = (try? String(contentsOf: launches, encoding: .utf8)) ?? ""
        #expect(!launchLog.contains("launch"))
        #endif
    }

    private static func nodeExecutable() -> String? {
        let fixed = ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"]
        if let found = fixed.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return found
        }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for directory in path.split(separator: ":") {
            let candidate = "\(directory)/node"
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private static let fakeDaemon = """
    const http = require('http');
    const fs = require('fs');
    const port = Number(process.argv[1]);
    const log = process.argv[2];
    const server = http.createServer((req, res) => {
      fs.appendFileSync(log, req.url + '\\n');
      if (req.url === '/health') {
        res.writeHead(200, {'Content-Type':'application/json'});
        res.end(JSON.stringify({ok:true}));
        return;
      }
      let body = '';
      req.on('data', (c) => { body += c; });
      req.on('end', () => {
        res.writeHead(500, {'Content-Type':'application/json'});
        res.end(JSON.stringify({error:'dropped after dispatch'}));
      });
    });
    server.listen(port, '127.0.0.1');
    """

    @Test("Preview input rejects stale epochs and resized viewports before dispatch")
    func previewInputFence() async throws {
        let harness = try Harness()
        try await harness.driver.open(session: "preview", url: "http://fixture.test/desktop",
                                      width: 220, height: 180, epoch: 8)
        let tap = try ActRequest.Action(op: .tap, norm: [0.5, 0.5])
        for (epoch, width) in [(7, 220), (8, 221)] {
            let request = try PreviewInputRequest(session: "preview", epoch: UInt64(epoch),
                                                  width: width, height: 180, action: tap)
            await #expect(throws: AgentContractError.self) { try await harness.driver.previewInput(request) }
        }
        #expect(await harness.driver.dispatches() == 0)
        let good = try PreviewInputRequest(session: "preview", epoch: 8, width: 220, height: 180, action: tap)
        let png = try await harness.driver.previewInput(good)
        #expect(!png.isEmpty)
        #expect(await harness.driver.dispatches() == 1)
    }

    @Test("An older preview snapshot cannot authorize input after another dispatch")
    func supersededInput() async throws {
        let transport = SuspendedSnapshot()
        let driver = WebDriver(transport: transport, artifacts: FileManager.default.temporaryDirectory)
        try await driver.open(session: "preview", url: "http://fixture.test/desktop",
                              width: 220, height: 180, epoch: 8)
        let tap = try ActRequest.Action(op: .tap, norm: [0.5, 0.5])
        let request = try PreviewInputRequest(session: "preview", epoch: 8, width: 220, height: 180, action: tap)
        let old = Task { try await driver.previewInput(request) }
        defer { transport.release.continuation.finish() }
        for await _ in transport.started.stream {}
        _ = try await driver.previewInput(request)
        transport.release.continuation.finish()
        await #expect(throws: AgentContractError.self) { try await old.value }
        #expect(await driver.dispatches() == 1)
    }

    @Test("Changing epoch preserves the outstanding input until the transport finishes")
    func epochDuringInput() async throws {
        let transport = SuspendedSnapshot(pauseDispatch: true)
        let driver = WebDriver(transport: transport, artifacts: FileManager.default.temporaryDirectory)
        try await driver.open(session: "preview", url: "http://fixture.test/desktop",
                              width: 220, height: 180, epoch: 8)
        let tap = try ActRequest.Action(op: .tap, norm: [0.5, 0.5])
        func request(_ epoch: UInt64) throws -> PreviewInputRequest {
            try PreviewInputRequest(session: "preview", epoch: epoch, width: 220, height: 180, action: tap)
        }
        let old = try request(8)
        let next = try request(9)
        let task = Task { try await driver.previewInput(old) }
        defer { transport.release.continuation.finish() }
        for await _ in transport.started.stream {}
        await driver.syncEpoch(9, for: "preview")
        await #expect(throws: AgentContractError.self) { try await driver.previewInput(next) }
        transport.release.continuation.finish()
        await #expect(throws: AgentContractError.self) { try await task.value }
        _ = try await driver.previewInput(next)
        #expect(await driver.dispatches() == 2)
    }

    private actor SuspendedSnapshot: WebContextTransport {
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let base = InMemoryWebTransport()
        var first = true
        let pauseDispatch: Bool

        init(pauseDispatch: Bool = false) { self.pauseDispatch = pauseDispatch }

        func open(session: String, url: String, width: Int, height: Int) async throws {
            try await base.open(session: session, url: url, width: width, height: height)
        }

        func snapshot(session: String) async throws -> WebPageSnapshot {
            let pause = first && !pauseDispatch
            if pause { first = false }
            if pause { started.continuation.finish() }
            let page = try await base.snapshot(session: session)
            if pause { for await _ in release.stream {} }
            return page
        }

        func perform(session: String, action: ActRequest.Action) async throws -> WebPageSnapshot {
            if first && pauseDispatch {
                first = false
                started.continuation.finish()
                for await _ in release.stream {}
            }
            return try await base.perform(session: session, action: action)
        }

        func launches() async -> Int { await base.launches() }
        func dispatches() async -> Int { await base.dispatches() }
        func cookies(session: String) async throws -> [String: String] { try await base.cookies(session: session) }
    }

    private struct Harness {
        let transport = InMemoryWebTransport()
        let driver: WebDriver
        init() throws {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-wd-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            driver = WebDriver(transport: transport, artifacts: dir)
        }

        func inspect(_ session: String, som: Bool, logs: Bool) async throws -> InspectObservation {
            let epoch = try #require(await driver.epoch(of: session))
            let cursor = logs ? InspectRequest.LogCursor(after: 0, limit: 20) : nil
            return try await driver.inspect(try InspectRequest(session: session, epoch: epoch, som: som, logs: cursor, timeoutMs: 1_000))
        }
    }
}
