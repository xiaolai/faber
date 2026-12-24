import Darwin
import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("faberd Unix sockets", .serialized)
struct DaemonControlMediaTests {
    @Test func cachedLinuxSubscriptionDoesNotRequireLiveRegistration() throws {
        let root = URL(fileURLWithPath: "/tmp/faber-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
        defer { router.media.stop() }
        let session = try router.ledger.startSession(targetId: "linux", platform: .linux, device: "unmanaged")
        let params = JSONValue.object(["session": .string(session.session), "binding": .string("token")])
        try router.media.publish(frame(1, session: session.session, generation: session.epoch))
        _ = try router.handle("media.subscribe", params)
    }

    @Test("P1-5: media.subscribe records downgraded .sampledPreview in ledger when preview frame arrives as .settledStill")
    func subscribeRecordsDowngradedSampledPreviewInLedger() throws {
        struct SettledNative: NativeObservationDriver {
            let png: Data
            func frame(_ session: LiveSession) throws -> NativeFrame {
                NativeFrame(png: png, scale: 2, captureKind: .settledStill)
            }
            func tree(_ session: LiveSession) throws -> [RawAccessibilityNode] { [] }
            func logs(_ session: LiveSession) throws -> [WebConsoleLine] { [] }
            func send(_ action: LiveInputAction, session: LiveSession) throws {}
        }
        let root = URL(fileURLWithPath: "/tmp/faber-p15-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = DaemonPaths(rootURL: root)
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let runtime = RuntimeSessions(paths: paths, nativeDriver: SettledNative(png: png))
        let router = try DaemonRouter(paths: paths, runtime: runtime)
        defer { router.media.stop() }

        let session = try router.ledger.startSession(
            targetId: "ios-sim",
            platform: .ios,
            device: "booted",
            captureKind: .continuousVideo
        )
        let live = LiveSession(
            sessionId: session.session,
            platform: .ios,
            device: "booted",
            posture: .phone,
            host: "local",
            status: "running",
            startedAt: "2026-12-21T00:00:00Z",
            metadata: ["udid": "00000000-0000-0000-0000-000000000001"]
        )
        let sessionsFile = paths.databaseURL.deletingLastPathComponent().appendingPathComponent("live-sessions.json")
        try FileManager.default.createDirectory(at: sessionsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode([live]).write(to: sessionsFile)

        let reply = try router.handle("media.subscribe", .object([
            "session": .string(session.session),
            "binding": .string("token"),
        ]))
        guard case .object(let fields) = reply, case .string(let token) = fields["streamToken"] else {
            Issue.record("Expected streamToken in media.subscribe reply")
            return
        }
        router.media.detach(token)
        let persisted = try #require(router.ledger.sessions().first { $0.session == session.session })
        #expect(persisted.captureKind == .sampledPreview)
    }

    @Test("P1-6: media.subscribe enforces capture capability before capturing first frame")
    func subscribeRejectsWhenCaptureCapabilityQuarantined() throws {
        let root = URL(fileURLWithPath: "/tmp/faber-p16-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = DaemonPaths(rootURL: root)
        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
        defer { router.media.stop() }
        let session = try router.ledger.startSession(targetId: "ios-sim", platform: .ios, device: "booted")
        let reqs = CanaryRequirements(.ios)
        let captureChecks = CapabilityOperation.capture.requirements(for: .ios)
        let quarantined = Array(captureChecks).sorted()
        try router.ledger.saveRuntimeCapability(RuntimeCapability(
            platform: .ios,
            fingerprint: String(repeating: "a", count: 64),
            checkedAt: "2026-12-21T00:00:00Z",
            status: "INCOMPATIBLE",
            passed: reqs.all.subtracting(captureChecks).sorted(),
            quarantined: quarantined,
            remediation: nil
        ))
        #expect(throws: JSONRPCError.self) {
            _ = try router.handle("media.subscribe", .object([
                "session": .string(session.session),
                "binding": .string("token"),
            ]))
        }
    }

    @Test("P1-7: media.subscribe without registered native guest enforces inspect fallback capability")
    func subscribeWithoutNativeGuestFallsBackToInspect() throws {
        let root = URL(fileURLWithPath: "/tmp/faber-p17-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = DaemonPaths(rootURL: root)
        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
        defer { router.media.stop() }
        let session = try router.ledger.startSession(targetId: "android-emu", platform: .android, device: "emulator-5554")
        let reqs = CanaryRequirements(.android)
        let inspectOnly = CapabilityOperation.inspect.requirements(for: .android)
            .subtracting(CapabilityOperation.capture.requirements(for: .android))
        try router.ledger.saveRuntimeCapability(RuntimeCapability(
            platform: .android,
            fingerprint: String(repeating: "b", count: 64),
            checkedAt: "2026-12-21T00:00:00Z",
            status: "INCOMPATIBLE",
            passed: reqs.all.subtracting(inspectOnly).sorted(),
            quarantined: inspectOnly.sorted(),
            remediation: nil
        ))
        do {
            _ = try router.handle("media.subscribe", .object([
                "session": .string(session.session),
                "binding": .string("token"),
            ]))
            Issue.record("Expected inspect fallback capability denial when nativeGuest is missing")
        } catch let error as JSONRPCError {
            guard case .object(let data) = error.data else {
                Issue.record("Expected structured capability error, got: \(error.message)")
                return
            }
            #expect(data["operation"] == .string("inspect"))
        }
    }

    @Test func managedDesktopSubscriptionsKeepPublishingAfterTheInitialFrame() {
        for desktop in LinuxDesktop.allCases {
            #expect(DaemonRouter.needsPreviewProducer(.linux, device: desktop.defaultDevice))
        }
        #expect(!DaemonRouter.needsPreviewProducer(.linux, device: "unmanaged"))
        #expect(DaemonRouter.needsPreviewProducer(.linux, device: "external", remote: true))
        #expect(!DaemonRouter.needsPreviewProducer(.web, device: LinuxDesktop.kde.defaultDevice))
        #expect(DaemonRouter.needsPreviewProducer(.ios, device: nil))
        #expect(DaemonRouter.needsPreviewProducer(.android, device: nil))
        for platform in [FaberPlatform.macos, .windows, .harmony] {
            #expect(DaemonRouter.needsPreviewProducer(platform, device: nil))
        }
    }

    @Test func mobilePreviewSeedIsBoundAndNeverClaimsSettledEvidence() throws {
        for platform in [FaberPlatform.ios, .android, .harmony] {
            #expect(DaemonRouter.isMobilePreview(platform))
        }
        for platform in [FaberPlatform.web, .linux, .windows, .macos] {
            #expect(!DaemonRouter.isMobilePreview(platform))
        }
        let image = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let packet = try DaemonRouter.previewFrame(.init(png: image, scale: 3, captureKind: .continuousVideo),
                                                    session: "mobile", epoch: 9)
        #expect(packet.payload == image && packet.header.flags == [.keyframe])
        #expect(packet.header.captureKind == .continuousVideo && packet.header.codec == .png)
        #expect(packet.header.sessionHash == MediaFrameHeader.sessionHash("mobile") && packet.header.generation == 9)
        #expect(packet.header.width == 1 && packet.header.height == 1)
        // Preview frames must clamp .settledStill to .sampledPreview so unverified previews
        // can never claim settled audit evidence.
        let clamped = try DaemonRouter.previewFrame(.init(png: image, scale: 3, captureKind: .settledStill),
                                                    session: "mobile", epoch: 9)
        #expect(clamped.header.captureKind == .sampledPreview)
        #expect(throws: JSONRPCError.self) {
            try DaemonRouter.previewFrame(.init(png: Data(), scale: 3, captureKind: .continuousVideo),
                                          session: "mobile", epoch: 9)
        }
    }

    @Test func firstFrameBudgetCoversColdStartupWithoutChangingControlDeadlines() {
        let client = FaberDaemonClient()
        #expect(client.mediaHandshakeTimeout >= 45 + 21 + 8 + 9)
        #expect(client.timeout == 30)
        #expect(FaberDaemonClient(timeout: 120).mediaHandshakeTimeout == 120)
    }

    @Test(arguments: [false, true]) func delayedListenerEOFDoesNotRemoveReplacementStream(controlFirst: Bool) throws {
        func pair() throws -> (UnixSocket, UnixSocket) {
            var fds: [Int32] = [-1, -1]
            try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
            return try (UnixSocket(descriptor: fds[0], timeout: 2), UnixSocket(descriptor: fds[1], timeout: 2))
        }
        let hub = MediaHub(allowsListeners: true)
        defer { hub.stop() }
        let peer = Data([1])
        let (old, reader) = try pair()
        let (new, next) = try pair()
        #expect(hub.attachListener(old, peer: peer))
        #expect(!hub.attachListener(new, peer: peer))
        _ = try hub.subscribe(session: "s1", generation: 1, maxFps: nil, peer: peer, dedicated: false)
        try hub.publish(frame(1))
        #expect(try reader.readFrame() == frame(1))
        reader.close()
        if controlFirst {
            _ = try hub.subscribe(session: "s1", generation: 1, maxFps: nil, peer: peer, dedicated: false)
            hub.detachListener(peer, socket: old)
        }
        try #require(hub.attachListener(new, peer: peer))
        hub.detachListener(peer, socket: old)
        #expect(try next.readFrame() == frame(1))
        try hub.publish(frame(2))
        #expect(try next.readFrame() == frame(2))
        hub.detachListener(peer, socket: new)
        #expect(!hub.hasSubscribers(session: "s1"))
    }

    @Test func previewRetriesOnlyTransientCaptureAndKeepsRPCDetails() {
        let timeout = LiveRuntimeError.ioFailed("No fresh mobile video frame.")
        #expect(PreviewFailure(timeout, consecutive: 1).retry)
        #expect(PreviewFailure(timeout, consecutive: 2).retry)
        #expect(!PreviewFailure(timeout, consecutive: 3).retry)
        let rpc = JSONRPCError(code: -32003, message: "ios capture requires wdaMJPEG")
        let denied = PreviewFailure(rpc, consecutive: 1)
        #expect(!denied.retry)
        #expect(denied.code == "-32003")
        #expect(denied.message.contains(rpc.message))
    }

    @Test("Private sockets, checked credentials, fragmented requests and notification-safe batches")
    func control() throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        for url in [fixture.control, fixture.media] {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        }
        let client = try UnixSocket.connect(to: fixture.control)
        try client.verifyPeer(uid: geteuid())
        #expect(throws: POSIXError(.EACCES)) { try client.verifyPeer(uid: geteuid() &+ 1) }

        let params: JSONValue = .object(["target": .string("窗口")])
        let request = try JSONRPCCodec.encode(.batch([
            .request(method: "echo"), .request(id: .integer(42), method: "echo", params: params),
            .request(id: .null, method: "unknown")
        ]))
        try client.write(request.prefix(2))
        try client.write(request.dropFirst(2))
        let length = try client.readExactly(4)
        let count = length.reduce(0) { $0 << 8 | Int($1) }
        #expect(count > 0 && count < 1_000)
        let response = try JSONRPCCodec.decode(length + client.readExactly(count))
        guard case .batch(let replies) = response, replies.count == 2,
              replies[0] == .result(id: .integer(42), value: params),
              case .error(id: .null, error: let rpcErr) = replies[1] else {
            Issue.record("Unexpected batch response: \(response)")
            return
        }
        #expect(rpcErr.code == -32601)
        #expect(rpcErr.message == "Method not found")
        if case .object(let dataObj) = rpcErr.data,
           case .string(let reqId) = dataObj["requestId"],
           case .string(let corrId) = dataObj["correlationId"] {
            #expect(!reqId.isEmpty)
            #expect(reqId == corrId)
        } else {
            Issue.record("Expected requestId/correlationId on RPC error data: \(String(describing: rpcErr.data))")
        }
        try client.write(JSONRPCCodec.encode(.request(method: "echo")))
        try fixture.ping(client)
        fixture.server.stop()
        #expect(!FileManager.default.fileExists(atPath: fixture.control.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.media.path))
        #expect(throws: (any Error).self) { try client.readExactly(1) }
    }

    @Test("Parse errors, oversize declarations and an extra server cannot disrupt the first owner")
    func malformed() throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        let second = DaemonServer(controlURL: fixture.control, mediaURL: fixture.media) { _, _ in .null }
        #expect(throws: (any Error).self) { try second.start() }
        second.stop()

        let client = try UnixSocket.connect(to: fixture.control)
        try client.write(Data([0, 0, 0, 1, 123]))
        guard case .error(.null, let error) = try client.readRPC() else {
            Issue.record("invalid JSON was accepted")
            return
        }
        #expect(error.code == -32700)
        try fixture.ping(client)
        try client.write(Data([1, 0, 0, 1]))
        #expect(throws: (any Error).self) { try client.readExactly(1) }
        try fixture.ping(UnixSocket.connect(to: fixture.control))
    }

    @Test("Invalid batch members do not suppress valid requests or turn notifications into replies")
    func mixedBatch() throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        let client = try UnixSocket.connect(to: fixture.control, timeout: 2)
        let batch = Data(#"[42,{"jsonrpc":"2.0","method":"echo"},{"jsonrpc":"2.0","method":"echo","id":3}]"#.utf8)
        try client.write(withUnsafeBytes(of: UInt32(batch.count).bigEndian) { Data($0) } + batch)
        #expect(try client.readRPC() == .batch([
            .error(id: .null, error: .init(code: -32600, message: "Invalid Request")),
            .result(id: .integer(3), value: .null)
        ]))
        try client.write(Data([0, 0, 0, 1, 255]))
        #expect(try client.readRPC() == .error(id: .null, error: .init(code: -32700, message: "Parse error")))
        try fixture.ping(client)
    }

    @Test("A partial control header cannot stall other clients in the accept backlog")
    func simultaneousClients() throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        let peers = try (0..<8).map { _ in try UnixSocket.connect(to: fixture.control, timeout: 2) }
        let request = try JSONRPCCodec.encode(.request(id: .integer(1), method: "echo"))
        try peers[0].write(request.prefix(1))
        for peer in peers.dropFirst() { try peer.write(request) }
        for peer in peers.dropFirst() {
            #expect(try peer.readRPC() == .result(id: .integer(1), value: .null))
        }
        try peers[0].write(request.dropFirst())
        #expect(try peers[0].readRPC() == .result(id: .integer(1), value: .null))
    }

    @Test("Never unlink an unrelated filesystem entry, even on a partial startup")
    func startupRollback() throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        fixture.server.stop()
        let sentinel = Data("not a socket".utf8)
        try sentinel.write(to: fixture.media)
        #expect(throws: (any Error).self) { try fixture.server.start() }
        #expect(try Data(contentsOf: fixture.media) == sentinel)
        #expect(!FileManager.default.fileExists(atPath: fixture.control.path))
        try FileManager.default.removeItem(at: fixture.media)
        try fixture.server.start()
        try fixture.ping(UnixSocket.connect(to: fixture.control))
    }

    @Test("Restart reclaims an orphaned socket and refuses an insecure socket directory")
    func staleSocket() throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        fixture.server.stop()
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)
        do {
            defer { Darwin.close(fd) }
            try UnixSocket.withAddress(fixture.control) { address, size in
                try #require(Darwin.bind(fd, address, size) == 0)
            }
        }
        try fixture.server.start()
        try fixture.ping(UnixSocket.connect(to: fixture.control))
        fixture.server.stop()
        try #require(chmod(fixture.directory.path, 0o755) == 0)
        #expect(throws: POSIXError(.EACCES)) { try fixture.server.start() }
    }

    @Test("Closing a stream interrupts a blocked read and idle peers surrender their slots")
    func idleMedia() throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        try fixture.hub.publish(frame(1))
        let stream = try fixture.attach(fixture.subscribe())
        #expect(try stream.readFrame() == frame(1))
        let started = DispatchSemaphore(value: 0)
        let stopped = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            started.signal()
            _ = try? stream.readFrame()
            stopped.signal()
        }
        try #require(started.wait(timeout: .now() + 1) == .success)
        stream.close()
        #expect(stopped.wait(timeout: .now() + 1) == .success)
        // Cycle through more than the total subscription budget without
        // publishing another frame. EOF alone must release each old slot.
        for _ in 0..<40 {
            let next = try fixture.attach(fixture.subscribe())
            #expect(try next.readFrame() == frame(1))
            next.close()
        }
    }

    @Test("Control subscription, 48-byte FBM1, one-use stream tokens and independent depth-two rings")
    func media() throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        let slow = try fixture.subscribe()
        let other = try fixture.subscribe(session: "s2")
        for seq: UInt64 in 1...4 { try fixture.hub.publish(frame(seq)) }
        try fixture.hub.publish(frame(7, session: "s2"))
        let reader = try fixture.attach(slow)
        let header = try reader.readExactly(48)
        #expect(header.prefix(4) == Data("FBM1".utf8))
        #expect(header[24] == 3 && header[25] == 0)
        #expect(try MediaFrameHeader.decode(header) == frame(3).header)
        #expect(try reader.readExactly(3) == frame(3).payload)
        #expect(try reader.readFrame() == frame(4))
        #expect(try fixture.attach(other).readFrame() == frame(7, session: "s2"))
        #expect(throws: (any Error).self) { try fixture.attach(slow).readFrame() }
        #expect(throws: (any Error).self) { try fixture.attach(UUID().uuidString).readFrame() }

        let late = try fixture.attach(fixture.subscribe())
        #expect(try late.readFrame() == frame(4))
        try fixture.hub.publish(frame(2)) // stale sequence
        try fixture.hub.publish(frame(1, generation: 2))
        try fixture.hub.publish(frame(5)) // stale generation
        #expect(try late.readFrame() == frame(1, generation: 2))
        fixture.hub.end(session: "s1")
        #expect(throws: (any Error).self) { try late.readFrame() }
    }

    @Test("An unread media socket never blocks publication, control RPC or shutdown")
    func backpressure() throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        let blocked = try fixture.attach(fixture.subscribe())
        try fixture.hub.publish(frame(1))
        #expect(try blocked.readFrame() == frame(1))
        let start = ContinuousClock.now
        for seq: UInt64 in 2...40 { try fixture.hub.publish(frame(seq, size: 512 * 1_024)) }
        try fixture.ping(UnixSocket.connect(to: fixture.control, timeout: 2))
        var received: [UInt64] = []
        while received.last != 40 {
            let seq = try blocked.readFrame().header.seq
            try #require(seq > (received.last ?? 1) && seq <= 40)
            received.append(seq)
        }
        #expect(received.count < 39)
        #expect(received.suffix(2) == [39, 40])
        fixture.server.stop()
        #expect(start.duration(to: .now) < .seconds(3))
        blocked.close()
    }

    private func frame(_ seq: UInt64, session: String = "s1", generation: UInt64 = 1,
                       size: Int = 3) throws -> MediaFrame {
        let header = try MediaFrameHeader(
            codec: .png, captureKind: .settledStill, flags: [.keyframe, .settled],
            sessionHash: MediaFrameHeader.sessionHash(session), generation: generation,
            seq: seq, ptsNs: seq * 1_000_000, width: 300, height: 600, payloadLen: UInt32(size)
        )
        return MediaFrame(header: header, payload: Data(repeating: UInt8(seq), count: size))
    }
}

private struct Fixture {
    let directory = URL(fileURLWithPath: "/tmp/faber-\(UUID().uuidString)")
    let control: URL
    let media: URL
    let hub: MediaHub
    let server: DaemonServer

    init() throws {
        control = directory.appendingPathComponent("control.sock")
        media = directory.appendingPathComponent("media.sock")
        let hub = MediaHub(logsDirectory: directory.appendingPathComponent("logs", isDirectory: true))
        self.hub = hub
        server = DaemonServer(controlURL: control, mediaURL: media, mediaHub: hub) { [hub] method, params in
            switch method {
            case "echo": return params ?? .null
            case "media.subscribe":
                guard case .object(let fields) = params, case .string(let session) = fields["session"]
                else { throw JSONRPCError(code: -32602, message: "Invalid params") }
                return try hub.subscribe(session: session, generation: 1)
            default: throw JSONRPCError(code: -32601, message: "Method not found")
            }
        }
        try server.start()
    }

    func ping(_ client: UnixSocket) throws {
        try client.write(JSONRPCCodec.encode(.request(id: .integer(5), method: "echo")))
        #expect(try client.readRPC() == .result(id: .integer(5), value: .null))
    }

    func subscribe(session: String = "s1") throws -> String {
        let client = try UnixSocket.connect(to: control, timeout: 2)
        try client.write(JSONRPCCodec.encode(.request(
            id: .integer(1), method: "media.subscribe", params: .object(["session": .string(session)])
        )))
        guard case .result(.integer(1), .object(let fields)) = try client.readRPC(),
              case .string(let token) = fields["streamToken"], fields["generation"] == .integer(1)
        else { throw POSIXError(.EPROTO) }
        return token
    }

    func attach(_ token: String) throws -> UnixSocket {
        let socket = try UnixSocket.connect(to: media, timeout: 2)
        try socket.sendToken(token)
        return socket
    }

    func stop() {
        server.stop()
        try? FileManager.default.removeItem(at: directory)
    }
}
