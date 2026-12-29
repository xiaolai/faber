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
        case rfb38VncAuthOfferOnly
        case rfb38VncAuthReject
        case rfb38AppleDH
        case rfb38VeNCrypt
        case tcpAcceptOnly
        case rdpTPKTConfirm
        case rdpTPKTConfirmWithNegRsp
        case rdpRawBytes([UInt8])
        case rdpEchoRequest
        case rdpSlowDrip1024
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
        case .rfb38VncAuthOfferOnly:
            writeAll(fd, Array("RFB 003.008\n".utf8))
            _ = readExact(fd, 12)
            writeAll(fd, [1, 2]) // VncAuth offered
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
        case .tcpAcceptOnly:
            break
        case .rdpTPKTConfirm:
            _ = readExact(fd, 19)
            writeAll(fd, [0x03, 0x00, 0x00, 0x0b, 0x06, 0xd0, 0x00, 0x00, 0x00, 0x00, 0x00])
        case .rdpTPKTConfirmWithNegRsp:
            _ = readExact(fd, 19)
            writeAll(fd, [
                0x03, 0x00, 0x00, 0x13,
                0x0e, 0xd0, 0x00, 0x00, 0x12, 0x34, 0x00,
                0x02, 0x00, 0x08, 0x00, 0x02, 0x00, 0x00, 0x00,
            ])
        case .rdpRawBytes(let bytes):
            _ = readExact(fd, 19)
            writeAll(fd, bytes)
        case .rdpEchoRequest:
            let req = readExact(fd, 19)
            if !req.isEmpty {
                writeAll(fd, req)
            }
        case .rdpSlowDrip1024:
            _ = readExact(fd, 19)
            // Delay header (0.45s) AND payload (0.45s) with valid 11-byte CC prefix so independent 0.6s timeouts
            // would accept in ~0.9s, while a shared 0.6s monotonic deadline MUST abort before 0.8s.
            var oneSig: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &oneSig, socklen_t(MemoryLayout<Int32>.size))
            var headerPart: [UInt8] = [0x03, 0x00]
            if Darwin.write(fd, &headerPart, 2) <= 0 { return }
            Thread.sleep(forTimeInterval: 0.45)
            var headerRest: [UInt8] = [0x00, 0x0b, 0x06, 0xd0]
            if Darwin.write(fd, &headerRest, 4) <= 0 { return }
            Thread.sleep(forTimeInterval: 0.45)
            var payloadRest: [UInt8] = [0x00, 0x00, 0x00, 0x00, 0x00]
            _ = Darwin.write(fd, &payloadRest, 5)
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
        let streamed = try client.streamFrame(endpoint: endpoint, to: router.media, session: session, seq: 1, allowLoopback: true)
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
        let res33 = try client.exchange(endpoint: RealMachineRFBEndpoint(host: "127.0.0.1", port: server33.port), allowLoopback: true)
        #expect(res33.result.status == 0)
        #expect(res33.result.rfb_minor == 3)

        let serverTap = try MockRFBTCPServer(mode: .rfb38None(width: 4, height: 4, expectTap: true))
        let resTap = try client.exchange(
            endpoint: RealMachineRFBEndpoint(host: "127.0.0.1", port: serverTap.port),
            width: 4,
            height: 4,
            action: .tap(x: 2, y: 2, target: nil),
            allowLoopback: true
        )
        #expect(resTap.result.status == 0)
    }

    @Test("Unsupported AppleDH and VeNCrypt return structured errors with Screen Sharing fallback")
    func unsupportedAuthRecommendsScreenSharing() throws {
        let client = RealMachineRFBClient(keychain: VNCKeychainStore(backend: InMemoryVNCKeychainBackend()))

        let appleServer = try MockRFBTCPServer(mode: .rfb38AppleDH)
        do {
            _ = try client.exchange(endpoint: RealMachineRFBEndpoint(host: "127.0.0.1", port: appleServer.port), allowLoopback: true)
            Issue.record("Expected AppleDH error")
        } catch let error as RealMachineRFBError {
            #expect(error.suggestScreenSharingFallback)
            #expect(error.localizedDescription.contains("Screen Sharing"))
        }

        let venServer = try MockRFBTCPServer(mode: .rfb38VeNCrypt)
        do {
            _ = try client.exchange(endpoint: RealMachineRFBEndpoint(host: "127.0.0.1", port: venServer.port), allowLoopback: true)
            Issue.record("Expected VeNCrypt error")
        } catch let error as RealMachineRFBError {
            // Honest guidance: macOS Screen Sharing often rejects TLS-only VeNCrypt on Linux.
            #expect(!error.suggestScreenSharingFallback)
            #expect(error.localizedDescription.contains("VeNCrypt"))
            #expect(error.localizedDescription.contains("SSH tunnel"))
        }
    }

    @Test("ScreenSharingPreflight classifies VncAuth, Windows RDP-only, Linux VeNCrypt, and AppleDH accurately")
    func preflightClassifiesAuthAndRDP() throws {
        // (a) Valid RFB VncAuth
        let vncServer = try MockRFBTCPServer(mode: .rfb38VncAuthOfferOnly)
        let vncReport = ScreenSharingPreflight.probe(
            host: "127.0.0.1",
            port: vncServer.port,
            platform: .linux,
            viaSSHTunnel: true,
            checkRDP: false
        )
        #expect(vncReport.status == .readyVncAuth)
        #expect(vncReport.canOpenScreenSharing)
        #expect(vncReport.preferredProtocol == .vnc)
        #expect(vncReport.securityTypes == [2])

        // (b) Windows RDP-only (closed VNC port + open mock RDP port speaking X.224 TPKT)
        let closedPort = try SSHPortTunnelLease.allocateEphemeralLoopbackPort()
        let mockRDP = try MockRFBTCPServer(mode: .rdpTPKTConfirm)
        let rdpReport = ScreenSharingPreflight.probe(
            host: "127.0.0.1",
            port: closedPort,
            platform: .windows,
            viaSSHTunnel: false,
            checkRDP: true,
            rdpPort: mockRDP.port
        )
        #expect(rdpReport.status == .rdpOnly)
        #expect(rdpReport.rdpPortOpen)
        #expect(!rdpReport.canOpenScreenSharing)
        #expect(!rdpReport.suggestScreenSharingFallback)
        #expect(rdpReport.preferredProtocol == .rdp)
        #expect(rdpReport.summary.contains("not compatible with macOS Screen Sharing"))
        #expect(rdpReport.remediation?.contains("Windows App") == true)

        // (b2) Non-tunnel probe must require X.224 TPKT, never classifying bare TCP SYN-ACK as rdp_only.
        let bareTCPPort = try SSHPortTunnelLease.allocateEphemeralLoopbackPort()
        let bareTCPRDP = try MockRFBTCPServer(mode: .tcpAcceptOnly)
        let bareReport = ScreenSharingPreflight.probe(
            host: "127.0.0.1",
            port: bareTCPPort,
            platform: .windows,
            viaSSHTunnel: false,
            checkRDP: true,
            rdpPort: bareTCPRDP.port
        )
        #expect(bareReport.status == .unreachable)
        #expect(!bareReport.rdpPortOpen)

        // (c) Linux VeNCrypt (type 19) gives honest non-fallback guidance
        let venServer = try MockRFBTCPServer(mode: .rfb38VeNCrypt)
        let venReport = ScreenSharingPreflight.probe(
            host: "127.0.0.1",
            port: venServer.port,
            platform: .linux,
            viaSSHTunnel: true,
            checkRDP: false
        )
        #expect(venReport.status == .vencryptOnly)
        #expect(!venReport.suggestScreenSharingFallback)
        #expect(!venReport.canOpenScreenSharing)
        #expect(venReport.remediation?.contains("gnome-remote-desktop") == true)
        #expect(venReport.remediation?.contains("VncAuth") == true)

        // (d) AppleDH (type 30) gives genuine Screen Sharing fallback
        let appleServer = try MockRFBTCPServer(mode: .rfb38AppleDH)
        let appleReport = ScreenSharingPreflight.probe(
            host: "127.0.0.1",
            port: appleServer.port,
            platform: .macos,
            viaSSHTunnel: false,
            checkRDP: false
        )
        #expect(appleReport.status == .appleDHOnly)
        #expect(appleReport.suggestScreenSharingFallback)
        #expect(appleReport.canOpenScreenSharing)
        #expect(appleReport.preferredProtocol == .vnc)

        // (e) Behind ssh -L, immediate 0-byte EOF means remote port refused (never non_rfb or fake rdp_only).
        let eofVNC = try MockRFBTCPServer(mode: .tcpAcceptOnly)
        let eofRDP = try MockRFBTCPServer(mode: .tcpAcceptOnly)
        #expect(!ScreenSharingPreflight.probeRDPOverTCP(host: "127.0.0.1", port: eofRDP.port, timeoutSeconds: 1.5))
        let tunnelClosedReport = ScreenSharingPreflight.probe(
            host: "127.0.0.1",
            port: eofVNC.port,
            platform: .windows,
            viaSSHTunnel: true,
            checkRDP: true,
            rdpProbe: { ScreenSharingPreflight.probeRDPOverTCP(host: "127.0.0.1", port: eofRDP.port, timeoutSeconds: 1.5) }
        )
        #expect(tunnelClosedReport.status == .unreachable)
        #expect(!tunnelClosedReport.rdpPortOpen)

        // (f) Behind ssh -L, immediate 0-byte EOF on VNC + genuine X.224 TPKT CC reply classifies as rdp_only.
        let eofVNC2 = try MockRFBTCPServer(mode: .tcpAcceptOnly)
        let tpktRDP = try MockRFBTCPServer(mode: .rdpTPKTConfirm)
        #expect(ScreenSharingPreflight.probeRDPOverTCP(host: "127.0.0.1", port: tpktRDP.port, timeoutSeconds: 1.5))
        let tpktRDPNeg = try MockRFBTCPServer(mode: .rdpTPKTConfirmWithNegRsp)
        #expect(ScreenSharingPreflight.probeRDPOverTCP(host: "127.0.0.1", port: tpktRDPNeg.port, timeoutSeconds: 1.5))
        let tpktRDP2 = try MockRFBTCPServer(mode: .rdpTPKTConfirm)
        let tunnelRDPOnlyReport = ScreenSharingPreflight.probe(
            host: "127.0.0.1",
            port: eofVNC2.port,
            platform: .windows,
            viaSSHTunnel: true,
            checkRDP: true,
            rdpProbe: { ScreenSharingPreflight.probeRDPOverTCP(host: "127.0.0.1", port: tpktRDP2.port, timeoutSeconds: 1.5) }
        )
        #expect(tunnelRDPOnlyReport.status == .rdpOnly)
        #expect(tunnelRDPOnlyReport.rdpPortOpen)
        #expect(tunnelRDPOnlyReport.preferredProtocol == .rdp)

        // (g) Truncated, single-byte, malformed, or echoed X.224 responses MUST be rejected.
        let badModes: [MockRFBTCPServer.Mode] = [
            .rdpRawBytes([0x03]),
            .rdpRawBytes([0x03, 0x00, 0x00]),
            .rdpRawBytes([0x03, 0x00, 0x00, 0x0b, 0x06, 0xd0]),
            .rdpRawBytes([0x03, 0x01, 0x00, 0x0b, 0x06, 0xd0, 0x00, 0x00, 0x00, 0x00, 0x00]),
            .rdpRawBytes([0x03, 0x00, 0x00, 0x0b, 0x05, 0xd0, 0x00, 0x00, 0x00, 0x00, 0x00]),
            .rdpRawBytes([0x03, 0x00, 0x00, 0x0b, 0x06, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00]),
            .rdpRawBytes([0x03, 0x00, 0x00, 0x0a, 0x06, 0xd0, 0x00, 0x00, 0x00, 0x00]),
            .rdpRawBytes([0x03, 0x00, 0x00, 0x0c, 0x07, 0xd0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02]),
            .rdpRawBytes([
                0x03, 0x00, 0x00, 0x13,
                0x06, 0xd0, 0x00, 0x00, 0x00, 0x00, 0x00,
                0xde, 0xad, 0xbe, 0xef, 0x00, 0x00, 0x00, 0x00,
            ]),
            .rdpRawBytes([
                0x03, 0x00, 0x00, 0x13,
                0x0e, 0xd0, 0x00, 0x00, 0x12, 0x34, 0x00,
                0x02, 0x00, 0x07, 0x00, 0x02, 0x00, 0x00, 0x00,
            ]),
            .rdpEchoRequest,
        ]
        for mode in badModes {
            let badServer = try MockRFBTCPServer(mode: mode)
            #expect(!ScreenSharingPreflight.probeRDPOverTCP(host: "127.0.0.1", port: badServer.port, timeoutSeconds: 1.5))
        }

        // (h) Header (0.45s) + payload (0.45s) = 0.90s MUST abort under a shared 0.6s deadline (< 0.8s).
        let slowServer = try MockRFBTCPServer(mode: .rdpSlowDrip1024)
        let slowStart = ContinuousClock.now
        #expect(!ScreenSharingPreflight.probeRDPOverTCP(host: "127.0.0.1", port: slowServer.port, timeoutSeconds: 0.6))
        #expect(ContinuousClock.now - slowStart < .milliseconds(800))
    }

    @Test("SSHPortTunnelLease validates hosts, tears down child cleanly on close, and redacts early failures")
    func sshPortTunnelLeaseLifecycle() throws {
        // Reject dangerous/malformed host inputs.
        for bad in ["", "   ", "-oProxyCommand=id", "host;rm -rf /", "host name", "user@host\n"] {
            #expect(throws: SSHVNCTunnelError.self) {
                _ = try SSHPortTunnelLease.open(host: bad, remotePort: 5900, executablePath: "/usr/bin/true")
            }
        }
        #expect(throws: SSHVNCTunnelError.self) {
            _ = try SSHPortTunnelLease.open(host: "safe-alias", remotePort: 0, executablePath: "/usr/bin/true")
        }

        // Mock ssh binary that binds the requested 127.0.0.1:<localPort> and waits for SIGTERM.
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-ssh-mock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let mockSSH = tempDir.appendingPathComponent("mock-ssh.py")
        let script = """
        #!/usr/bin/env python3
        import signal, socket, sys, time
        args = sys.argv[1:]
        port = None
        for i, a in enumerate(args):
            if a == "-L" and i + 1 < len(args):
                port = int(args[i + 1].split(":")[1])
        if port is None:
            sys.stderr.write("missing -L\\n")
            sys.exit(2)
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind(("127.0.0.1", port))
        s.listen(4)
        stop = False
        def handle(_sig, _frame):
            global stop
            stop = True
        signal.signal(signal.SIGTERM, handle)
        s.settimeout(0.1)
        while not stop:
            try:
                c, _ = s.accept()
                c.close()
            except socket.timeout:
                pass
        s.close()
        """
        try Data(script.utf8).write(to: mockSSH)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockSSH.path)

        let lease = try SSHPortTunnelLease.open(
            host: "mock-host",
            remotePort: 5900,
            startupTimeout: 5.0,
            executablePath: mockSSH.path
        )
        let pid = lease.pid
        #expect(pid > 1)
        #expect(lease.isActive)
        #expect(SSHPortTunnelLease.probeLoopbackTCP(port: lease.localPort, timeoutMs: 250))
        #expect(SSHPortTunnelLease.isLoopbackTCPPortOwnedByPID(pid: pid, port: lease.localPort))

        lease.close()
        #expect(!lease.isActive)
        // Confirm child is reaped (no zombie/live process left behind).
        #expect(Darwin.kill(pid, 0) != 0)

        // Port-squatter race: attempt 0 hands out a port owned by this test process (different PID).
        // SSHPortTunnelLease must reject the squatter via real proc_pidinfo ownership check and retry.
        let squatterFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        try #require(squatterFD >= 0)
        defer { Darwin.close(squatterFD) }
        var squatterAddr = sockaddr_in()
        squatterAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        squatterAddr.sin_family = sa_family_t(AF_INET)
        squatterAddr.sin_addr.s_addr = inet_addr("127.0.0.1")
        squatterAddr.sin_port = 0
        let bound = withUnsafePointer(to: &squatterAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(squatterFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        try #require(bound == 0)
        try #require(Darwin.listen(squatterFD, 4) == 0)
        var actualAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        try #require(withUnsafeMutablePointer(to: &actualAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(squatterFD, $0, &addrLen)
            }
        } == 0)
        let squatterPort = Int(UInt16(bigEndian: actualAddr.sin_port))
        #expect(SSHPortTunnelLease.isLoopbackTCPPortOwnedByPID(pid: getpid(), port: squatterPort))

        // Build SSH args check runs below; negative ownership uses live retriedLease.pid > 1 against squatterPort.

        // Build SSH args must disable ControlMaster/ControlPath multiplexing so the spawned PID owns the listener.
        let sshSpec = try SSHConnectionSpec.parse("mock-host")
        let builtArgs = SSHPortTunnelLease.buildSSHArguments(spec: sshSpec, localPort: 15900, remotePort: 5900)
        #expect(builtArgs.contains("ControlMaster=no"))
        #expect(builtArgs.contains("ControlPath=none"))
        #expect(builtArgs.contains("ControlPersist=no"))

        // Attempt 0 keeps the mock child ALIVE without binding squatterPort so rejection MUST come from
        // proc_pidinfo ownership verification (never from bind-failure exit).
        let squatterAwareSSH = tempDir.appendingPathComponent("mock-ssh-squatter.py")
        let firstPIDFile = tempDir.appendingPathComponent("first-child.pid")
        let squatterScript = """
        #!/usr/bin/env python3
        import os, signal, socket, sys, time
        args = sys.argv[1:]
        port = None
        for i, a in enumerate(args):
            if a == "-L" and i + 1 < len(args):
                port = int(args[i + 1].split(":")[1])
        stop = False
        def handle(_sig, _frame):
            global stop
            stop = True
        signal.signal(signal.SIGTERM, handle)
        if port == \(squatterPort):
            with open(\(firstPIDFile.path.debugDescription), "w") as f:
                f.write(str(os.getpid()))
            while not stop:
                time.sleep(0.05)
            sys.exit(0)
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind(("127.0.0.1", port))
        s.listen(4)
        s.settimeout(0.1)
        while not stop:
            try:
                c, _ = s.accept()
                c.close()
            except socket.timeout:
                pass
        s.close()
        """
        try Data(squatterScript.utf8).write(to: squatterAwareSSH)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: squatterAwareSSH.path)

        let retryFreePort = try SSHPortTunnelLease.allocateEphemeralLoopbackPort()
        var allocatedCount = 0
        let retriedLease = try SSHPortTunnelLease.open(
            host: "mock-host",
            remotePort: 5900,
            startupTimeout: 5.0,
            executablePath: squatterAwareSSH.path,
            portAllocator: {
                defer { allocatedCount += 1 }
                return allocatedCount == 0 ? squatterPort : retryFreePort
            }
        )
        defer { retriedLease.close() }
        let firstPIDText = try String(contentsOf: firstPIDFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let firstPID = try #require(Int32(firstPIDText))
        #expect(firstPID != retriedLease.pid)
        #expect(Darwin.kill(firstPID, 0) != 0)
        #expect(allocatedCount == 2)
        #expect(retriedLease.localPort == retryFreePort)
        #expect(retriedLease.localPort != squatterPort)
        #expect(SSHPortTunnelLease.isLoopbackTCPPortOwnedByPID(pid: retriedLease.pid, port: retriedLease.localPort))
        // Explicit negative ownership check using a live unrelated PID > 1 (never rejected by pid > 1 guard).
        #expect(retriedLease.pid > 1)
        #expect(!SSHPortTunnelLease.isLoopbackTCPPortOwnedByPID(pid: retriedLease.pid, port: squatterPort))

        // Surviving descendant spamming stderr continuously: verify it is actively writing before close()
        // and observes pipe closure (BrokenPipeError / EPIPE) after close() without forced termination.
        let spamWriter = tempDir.appendingPathComponent("spam-writer.py")
        let spamStartedFile = tempDir.appendingPathComponent("spam-started.flag")
        let spamClosedFile = tempDir.appendingPathComponent("spam-closed.flag")
        let spamWriterScript = """
        #!/usr/bin/env python3
        import errno, os, signal, sys, time
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        started_path = sys.argv[1]
        closed_path = sys.argv[2]
        deadline = time.monotonic() + 8.0
        buf = b"E" * 1024
        wrote = 0
        while time.monotonic() < deadline:
            try:
                n = os.write(2, buf)
                wrote += n
                if wrote >= 4096 and not os.path.exists(started_path):
                    with open(started_path, "w") as f:
                        f.write(str(wrote))
            except OSError as exc:
                if exc.errno == errno.EPIPE:
                    with open(closed_path, "w") as f:
                        f.write("PIPE_CLOSED")
                break
        """
        try Data(spamWriterScript.utf8).write(to: spamWriter)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: spamWriter.path)

        let spamSSH = tempDir.appendingPathComponent("mock-ssh-spam.py")
        let spammerPIDFile = tempDir.appendingPathComponent("spammer.pid")
        let spamScript = """
        #!/usr/bin/env python3
        import signal, socket, subprocess, sys
        args = sys.argv[1:]
        port = None
        for i, a in enumerate(args):
            if a == "-L" and i + 1 < len(args):
                port = int(args[i + 1].split(":")[1])
        child = subprocess.Popen(
            [sys.executable, \(spamWriter.path.debugDescription), \(spamStartedFile.path.debugDescription), \(spamClosedFile.path.debugDescription)],
            stdout=subprocess.DEVNULL,
            stderr=sys.stderr,
            start_new_session=True,
        )
        with open(\(spammerPIDFile.path.debugDescription), "w") as f:
            f.write(str(child.pid))
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind(("127.0.0.1", port))
        s.listen(4)
        stop = False
        def handle(_sig, _frame):
            global stop
            stop = True
        signal.signal(signal.SIGTERM, handle)
        s.settimeout(0.1)
        while not stop:
            try:
                c, _ = s.accept()
                c.close()
            except socket.timeout:
                pass
        s.close()
        """
        try Data(spamScript.utf8).write(to: spamSSH)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: spamSSH.path)

        let spamLease = try SSHPortTunnelLease.open(
            host: "mock-host",
            remotePort: 5900,
            startupTimeout: 5.0,
            executablePath: spamSSH.path
        )
        // Writer self-terminates on EPIPE or its 8s deadline, so no blind deferred numeric-PID SIGKILL is needed.
        _ = spammerPIDFile
        let waitStart = ContinuousClock.now
        while !FileManager.default.fileExists(atPath: spamStartedFile.path) && ContinuousClock.now - waitStart < .seconds(2) {
            Thread.sleep(forTimeInterval: 0.02)
        }
        try #require(FileManager.default.fileExists(atPath: spamStartedFile.path))
        let closeStart = ContinuousClock.now
        spamLease.close()
        let closeElapsed = ContinuousClock.now - closeStart
        #expect(closeElapsed < .seconds(2))
        #expect(!spamLease.isActive)
        // Confirm worker genuinely stopped draining and closed the read end (causing writer EPIPE).
        let pipeWait = ContinuousClock.now
        while !FileManager.default.fileExists(atPath: spamClosedFile.path) && ContinuousClock.now - pipeWait < .seconds(2) {
            Thread.sleep(forTimeInterval: 0.02)
        }
        #expect(FileManager.default.fileExists(atPath: spamClosedFile.path))

        // Large stderr burst (> 4KB) followed by a tail diagnostic MUST preserve the final diagnostic.
        let burstSSH = tempDir.appendingPathComponent("mock-ssh-burst.py")
        let burstScript = """
        #!/usr/bin/env python3
        import sys
        sys.stderr.write(("X" * 16384) + chr(10) + "Permission denied (publickey) TAIL-MARKER" + chr(10))
        sys.stderr.flush()
        sys.exit(255)
        """
        try Data(burstScript.utf8).write(to: burstSSH)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: burstSSH.path)
        do {
            _ = try SSHPortTunnelLease.open(host: "mock-host", remotePort: 5900, startupTimeout: 3.0, executablePath: burstSSH.path)
            Issue.record("Expected tunnel failure for burst stderr")
        } catch let error as SSHVNCTunnelError {
            #expect(error.localizedDescription.contains("TAIL-MARKER"))
            #expect(error.localizedDescription.contains("Permission denied"))
        }

        // Early failure reports redacted stderr cleanly.
        let failSSH = tempDir.appendingPathComponent("fail-ssh.sh")
        try Data("#!/bin/sh\necho 'Permission denied (publickey)' >&2\nexit 255\n".utf8).write(to: failSSH)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failSSH.path)
        do {
            _ = try SSHPortTunnelLease.open(host: "mock-host", remotePort: 5900, startupTimeout: 3.0, executablePath: failSSH.path)
            Issue.record("Expected tunnel failure")
        } catch let error as SSHVNCTunnelError {
            #expect(error.localizedDescription.contains("Permission denied"))
        }
    }

    @Test("ScreenSharing RDP file builder sanitizes inputs, omits passwords, and writes 0600 file")
    func rdpFileBuilderAndFindApp() throws {
        let content = try ScreenSharing.buildRDPFileContents(host: "win-box.example.invalid", port: 3390, username: "alice")
        #expect(content.contains("full address:s:win-box.example.invalid:3390\n"))
        #expect(content.contains("prompt for credentials:i:1\n"))
        #expect(content.contains("username:s:alice\n"))
        #expect(!content.lowercased().contains("password"))

        let ipv6 = try ScreenSharing.buildRDPFileContents(host: "::1", port: 3389)
        #expect(ipv6.contains("full address:s:[::1]:3389\n"))

        for badHost in ["user:secret@example.invalid", "rdp://host", "host\ninjected:s:1", "host\r\n"] {
            #expect(throws: Error.self) {
                _ = try ScreenSharing.buildRDPFileContents(host: badHost, port: 3389)
            }
        }
        #expect(throws: Error.self) {
            _ = try ScreenSharing.buildRDPFileContents(host: "example.invalid", port: 3389, username: "bob\npassword:s:x")
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-rdp-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fakeApp = tempDir.appendingPathComponent("Windows App.app", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeApp, withIntermediateDirectories: true)
        let found = ScreenSharing.findRDPApp(searchPaths: [fakeApp.path])
        #expect(found?.path == fakeApp.path)
        #expect(ScreenSharing.findRDPApp(searchPaths: [tempDir.appendingPathComponent("Missing.app").path]) == nil)

        let rdpURL = try ScreenSharing.openRDP(
            host: "127.0.0.1",
            port: 3389,
            username: "tester",
            rdpAppURL: fakeApp,
            temporaryDirectory: tempDir,
            launch: false
        )
        let attrs = try FileManager.default.attributesOfItem(atPath: rdpURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)
        let saved = try String(contentsOf: rdpURL, encoding: .utf8)
        #expect(saved.contains("full address:s:127.0.0.1:3389"))
        #expect(!saved.lowercased().contains("password"))

        // Symlink guard: pre-existing faber-rdp symlink must be rejected without modifying target permissions.
        let symlinkParent = tempDir.appendingPathComponent("symlink-case", isDirectory: true)
        let victimDir = tempDir.appendingPathComponent("victim-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: symlinkParent, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: victimDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try FileManager.default.createSymbolicLink(
            at: symlinkParent.appendingPathComponent("faber-rdp"),
            withDestinationURL: victimDir
        )
        #expect(throws: Error.self) {
            _ = try ScreenSharing.openRDP(
                host: "127.0.0.1",
                port: 3389,
                rdpAppURL: fakeApp,
                temporaryDirectory: symlinkParent,
                launch: false
            )
        }
        let victimAttrs = try FileManager.default.attributesOfItem(atPath: victimDir.path)
        let victimPerms = (victimAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(victimPerms == 0o755)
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
            _ = try client.exchange(endpoint: rejectEndpoint, allowLoopback: true)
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
            "allowHostWindow": .bool(true),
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
