import Darwin
import FaberProtocol
@testable import FaberRuntime
import Foundation
import Testing
@testable import FaberDaemonCore

/// Minimal loopback TCP RFB 3.8 / 3.3 mock server for deterministic end-to-end tests.
private final class MockRFBTCPServer: @unchecked Sendable {
    let port: Int
    private let listenFD: Int32
    private let thread: Thread

    enum Mode: Sendable {
        case rfb38None(width: UInt16, height: UInt16, expectTap: Bool)
        case rfb33None(width: UInt16, height: UInt16)
        case rfb38VncAuthReject
        case rfb38AppleDH
        case rfb38VeNCrypt
    }

    init(mode: Mode) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, 2) == 0 else {
            close(fd)
            throw POSIXError(.EADDRINUSE)
        }
        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len)
            }
        }
        self.listenFD = fd
        self.port = Int(UInt16(bigEndian: actual.sin_port))
        self.thread = Thread {
            defer { close(fd) }
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            defer { close(client) }
            Self.serve(client, mode: mode)
        }
        self.thread.start()
    }

    private static func writeAll(_ fd: Int32, _ bytes: [UInt8]) {
        bytes.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = Darwin.write(fd, raw.baseAddress!.advanced(by: sent), raw.count - sent)
                if n <= 0 { return }
                sent += n
            }
        }
    }

    private static func readExact(_ fd: Int32, _ count: Int) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: count)
        var got = 0
        while got < count {
            let n = buf.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress!.advanced(by: got), count - got)
            }
            if n <= 0 { return [] }
            got += n
        }
        return buf
    }

    private static func serve(_ fd: Int32, mode: Mode) {
        switch mode {
        case .rfb38None(let w, let h, let expectTap):
            writeAll(fd, Array("RFB 003.008\n".utf8))
            _ = readExact(fd, 12)
            writeAll(fd, [1, 1]) // Auth None
            _ = readExact(fd, 1)
            writeAll(fd, [0, 0, 0, 0]) // SecurityResult OK
            _ = readExact(fd, 1) // ClientInit
            writeAll(fd, [UInt8(w >> 8), UInt8(w & 0xff), UInt8(h >> 8), UInt8(h & 0xff)])
            writeAll(fd, [UInt8](repeating: 0, count: 20))
            _ = readExact(fd, 20) // SetPixelFormat
            _ = readExact(fd, 8)  // SetEncodings
            if expectTap {
                _ = readExact(fd, 18) // 3 pointer packets (move, down, up)
            }
            _ = readExact(fd, 10) // FramebufferUpdateRequest
            var reply: [UInt8] = [
                0, 0, 0, 1,
                0, 0, 0, 0,
                UInt8(w >> 8), UInt8(w & 0xff), UInt8(h >> 8), UInt8(h & 0xff),
                0, 0, 0, 0,
            ]
            reply.append(contentsOf: [UInt8](repeating: 128, count: Int(w) * Int(h) * 4))
            writeAll(fd, reply)
        case .rfb33None(let w, let h):
            writeAll(fd, Array("RFB 003.003\n".utf8))
            _ = readExact(fd, 12)
            writeAll(fd, [0, 0, 0, 1]) // Auth None in RFB 3.3
            _ = readExact(fd, 1)
            writeAll(fd, [UInt8(w >> 8), UInt8(w & 0xff), UInt8(h >> 8), UInt8(h & 0xff)])
            writeAll(fd, [UInt8](repeating: 0, count: 20))
            _ = readExact(fd, 20)
            _ = readExact(fd, 8)
            _ = readExact(fd, 10)
            var reply: [UInt8] = [
                0, 0, 0, 1,
                0, 0, 0, 0,
                UInt8(w >> 8), UInt8(w & 0xff), UInt8(h >> 8), UInt8(h & 0xff),
                0, 0, 0, 0,
            ]
            reply.append(contentsOf: [UInt8](repeating: 64, count: Int(w) * Int(h) * 4))
            writeAll(fd, reply)
        case .rfb38VncAuthReject:
            writeAll(fd, Array("RFB 003.008\n".utf8))
            _ = readExact(fd, 12)
            writeAll(fd, [1, 2]) // VncAuth
            _ = readExact(fd, 1)
            writeAll(fd, [UInt8](repeating: 0xAA, count: 16))
            _ = readExact(fd, 16)
            writeAll(fd, [0, 0, 0, 1, 0, 0, 0, 0]) // SecurityResult Failed
        case .rfb38AppleDH:
            writeAll(fd, Array("RFB 003.889\n".utf8))
            _ = readExact(fd, 12)
            writeAll(fd, [1, 30]) // AppleDH
        case .rfb38VeNCrypt:
            writeAll(fd, Array("RFB 003.008\n".utf8))
            _ = readExact(fd, 12)
            writeAll(fd, [1, 19]) // VeNCrypt
        }
    }
}

struct RealMachineRFBTests {
    @Test("External RFB 3.8 TCP streams live frame to MediaHub, supports freeze/annotate mutex, and replays")
    func rfbMediaHubStreamAndAnnotationMutex() throws {
        let server = try MockRFBTCPServer(mode: .rfb38None(width: 4, height: 4, expectTap: false))
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let runtime = RuntimeSessions(paths: paths, webTransportFactory: { InMemoryWebTransport() })
        let router = try DaemonRouter(paths: paths, runtime: runtime)
        let session = try router.ledger.startSession(targetId: "real-machine", platform: .macos)

        let endpoint = try RealMachineRFBEndpoint(host: "127.0.0.1", port: server.port)
        let client = RealMachineRFBClient(keychain: VNCKeychainStore(backend: InMemoryVNCKeychainBackend()))
        let streamed = try client.streamFrame(endpoint: endpoint, to: router.media, session: session, seq: 1)
        #expect(streamed.result.status == 0)
        #expect(streamed.result.rfb_minor == 8)
        #expect(streamed.result.width == 4 && streamed.result.height == 4)
        #expect(router.media.hasFrame(session: session.session, generation: session.epoch))

        // Activate freeze/annotate overlay (⇧⌘A) using the exact same ConsoleRPC + Rust console.rs mutex
        let activated = try router.console(
            .activate,
            ConsoleOverlayRequest(session: session.session, epoch: session.epoch)
        ).decode(ConsoleOverlayState.self)
        let token = try #require(activated.token)
        #expect(activated.width == 4 && activated.height == 4)

        // Direct input MUST be blocked while annotation layer is active
        #expect(throws: Error.self) {
            try router.requireLiveConsole(session)
        }

        // Save structured annotation pin on frozen frame
        let annotated = try router.console(
            .create,
            ConsoleOverlayRequest(
                session: session.session,
                epoch: session.epoch,
                token: token,
                x: 0.25,
                y: 0.5,
                width: 0.5,
                height: 0.25,
                note: "Check real-machine toolbar alignment"
            )
        ).decode(ConsoleOverlayState.self)
        #expect(annotated.notes.count == 1)
        #expect(annotated.notes[0].note == "Check real-machine toolbar alignment")

        // Dismiss overlay — direct input is allowed again
        _ = try router.console(
            .dismiss,
            ConsoleOverlayRequest(session: session.session, epoch: session.epoch, token: token)
        )
        try router.requireLiveConsole(session)
    }

    @Test("External RFB 3.3 TCP handshake and direct tap input succeed")
    func rfb33AndDirectTapInput() throws {
        let server33 = try MockRFBTCPServer(mode: .rfb33None(width: 2, height: 2))
        let client = RealMachineRFBClient(keychain: VNCKeychainStore(backend: InMemoryVNCKeychainBackend()))
        let res33 = try client.exchange(endpoint: RealMachineRFBEndpoint(host: "127.0.0.1", port: server33.port))
        #expect(res33.result.status == 0)
        #expect(res33.result.rfb_minor == 3)

        let serverTap = try MockRFBTCPServer(mode: .rfb38None(width: 4, height: 4, expectTap: true))
        let resTap = try client.exchange(
            endpoint: RealMachineRFBEndpoint(host: "127.0.0.1", port: serverTap.port),
            width: 4,
            height: 4,
            action: .tap(x: 2, y: 2, target: nil)
        )
        #expect(resTap.result.status == 0)
    }

    @Test("Unsupported AppleDH and VeNCrypt return structured errors with Screen Sharing fallback")
    func unsupportedAuthRecommendsScreenSharing() throws {
        let client = RealMachineRFBClient(keychain: VNCKeychainStore(backend: InMemoryVNCKeychainBackend()))

        let appleServer = try MockRFBTCPServer(mode: .rfb38AppleDH)
        do {
            _ = try client.exchange(endpoint: RealMachineRFBEndpoint(host: "127.0.0.1", port: appleServer.port))
            Issue.record("Expected AppleDH error")
        } catch let error as RealMachineRFBError {
            #expect(error.suggestScreenSharingFallback)
            #expect(error.localizedDescription.contains("Screen Sharing"))
        }

        let venServer = try MockRFBTCPServer(mode: .rfb38VeNCrypt)
        do {
            _ = try client.exchange(endpoint: RealMachineRFBEndpoint(host: "127.0.0.1", port: venServer.port))
            Issue.record("Expected VeNCrypt error")
        } catch let error as RealMachineRFBError {
            #expect(error.suggestScreenSharingFallback)
            #expect(error.localizedDescription.contains("VeNCrypt"))
        }
    }

    @Test("Zero credential leakage: VNC password never appears in serialized session, metadata, or error logs")
    func zeroCredentialLeakage() throws {
        let secret = "S3cr3t-VNC-P@ss-99182"
        let backend = InMemoryVNCKeychainBackend()
        let store = VNCKeychainStore(backend: backend)
        let endpoint = try RealMachineRFBEndpoint(host: "127.0.0.1", port: 5909)
        try store.savePassword(secret, host: endpoint.host, port: endpoint.port)

        // Verify metadata sanitization strips any accidentally passed credential keys
        let session = RealMachineRFBClient.makeExternalSession(
            endpoint: endpoint,
            extraMetadata: [
                "password": secret,
                "vncPassword": secret,
                "secret": secret,
                "credential": secret,
                "label": "Lab Mac mini",
            ]
        )
        let encodedSession = try String(decoding: JSONEncoder().encode(session), as: UTF8.self)
        #expect(!encodedSession.contains(secret))
        #expect(session.metadata["password"] == nil)
        #expect(session.metadata["vncPassword"] == nil)
        #expect(session.metadata["label"] == "Lab Mac mini")

        // Verify auth failure error message never leaks the password
        let rejectServer = try MockRFBTCPServer(mode: .rfb38VncAuthReject)
        let rejectEndpoint = try RealMachineRFBEndpoint(host: "127.0.0.1", port: rejectServer.port)
        try store.savePassword(secret, host: rejectEndpoint.host, port: rejectEndpoint.port)
        let client = RealMachineRFBClient(keychain: store)
        do {
            _ = try client.exchange(endpoint: rejectEndpoint)
            Issue.record("Expected authFailed error")
        } catch let error as RealMachineRFBError {
            let desc = error.localizedDescription
            #expect(!desc.contains(secret))
            #expect(desc.contains("authentication failed"))
        }

        // Verify Keychain delete wipes secret
        try store.deletePassword(host: endpoint.host, port: endpoint.port)
        #expect(try store.loadPasswordBytes(host: endpoint.host, port: endpoint.port) == nil)
    }

    @Test("Daemon session.connect_rfb registers tcp-rfb session, publishes to MediaHub, and detaches cleanly")
    func sessionConnectRFBRegistersPublishesMediaHubAndDetaches() throws {
        let server = try MockRFBTCPServer(mode: .rfb38None(width: 4, height: 4, expectTap: false))
        let backend = InMemoryVNCKeychainBackend()
        let store = VNCKeychainStore(backend: backend)
        let secret = "keychain-vnc-pw-42"
        try store.savePassword(secret, host: "127.0.0.1", port: server.port)

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("faber-rfb-daemon-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let paths = DaemonPaths(rootURL: tmp)
        let runtime = RuntimeSessions(paths: paths)
        let router = try DaemonRouter(
            paths: paths,
            runtime: runtime,
            rfbClient: RealMachineRFBClient(keychain: store)
        )

        let params: JSONValue = .object([
            "host": .string("127.0.0.1"),
            "port": .integer(Int64(server.port)),
        ])
        let response = try router.handle("session.connect_rfb", params)
        guard case .object(let fields) = response,
              case .string(let sessionId) = fields["session"],
              case .string(let targetId) = fields["targetId"],
              case .string(let device) = fields["device"],
              case .bool(let autoInspection) = fields["autoInspection"] else {
            Issue.record("Unexpected session.connect_rfb response: \(response)")
            return
        }

        #expect(targetId == "real-machine-127.0.0.1-\(server.port)")
        #expect(device == "127.0.0.1:\(server.port)")
        #expect(autoInspection == false)
        // Frame must be published directly into MediaHub at epoch 1 (never discarded).
        #expect(router.media.hasFrame(session: sessionId, generation: 1))

        // Verify LiveSession registration & zero credential leakage on disk.
        let record = try #require(
            try router.ledger.sessions(targetId: targetId, platform: nil, includeSuspended: true)
                .first(where: { $0.session == sessionId })
        )
        let live = try runtime.nativeGuest(record)
        #expect(live.metadata["transport"] == RealMachineRFBClient.transportTag)
        #expect(live.metadata["rfbHost"] == "127.0.0.1")
        #expect(live.metadata["rfbPort"] == String(server.port))
        let encodedLive = try String(decoding: JSONEncoder().encode(live), as: UTF8.self)
        #expect(!encodedLive.contains(secret))

        // Stopping detaches cleanly without attempting to stop a local VM.
        let stopParams: JSONValue = .object(["session": .string(sessionId)])
        let stopResponse = try router.handle("session.stop", stopParams)
        guard case .object(let stopFields) = stopResponse, case .bool(let ok) = stopFields["ok"] else {
            Issue.record("Unexpected session.stop response: \(stopResponse)")
            return
        }
        #expect(ok)
    }
}
