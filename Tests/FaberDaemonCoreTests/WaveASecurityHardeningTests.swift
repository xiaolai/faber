import Darwin
import FaberProtocol
import FaberRuntime
import Foundation
import os
import Testing
@testable import FaberDaemonCore

@Suite("Wave A security & isolation hardening", .serialized)
struct WaveASecurityHardeningTests {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    private func connectLoopback(port: UInt16) throws -> Int32 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else {
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ECONNREFUSED)
        }
        return fd
    }

    private func sendHTTP(_ port: UInt16, raw: String) throws -> String {
        let fd = try connectLoopback(port: port)
        defer { Darwin.close(fd) }
        let bytes = Data(raw.utf8)
        try bytes.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var sent = 0
            while sent < bytes.count {
                let n = Darwin.write(fd, base.advanced(by: sent), bytes.count - sent)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EPIPE) }
                sent += n
            }
        }
        var out = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            out.append(contentsOf: chunk[0..<n])
        }
        return String(decoding: out, as: UTF8.self)
    }

    @Test("RuntimeSessions checkpoint/stop reject sticky allowHostWindow metadata before native.close and detach on explicit consent")
    func runtimeSessionsNonStickyAllowHostConsent() throws {
        let dir = try makeTempDir("faber-wavea-sticky")
        defer { try? FileManager.default.removeItem(at: dir) }

        final class SpyExecutor: RuntimeCommandExecutor, @unchecked Sendable {
            let lock = NSLock()
            var commands: [RuntimeCommandSpec] = []
            func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                lock.withLock { commands.append(spec) }
                throw LiveRuntimeError.ioFailed("spy executor must not be called")
            }
        }

        let paths = DaemonPaths(rootURL: dir)
        let ledger = try SQLiteLedger(url: paths.databaseURL)
        let session = try ledger.startSession(targetId: "mac-sticky", platform: .macos, device: "faber-macos")
        let live = LiveSession(
            sessionId: session.session,
            platform: .macos,
            device: "faber-macos",
            posture: .desktop,
            host: "local",
            status: "running",
            startedAt: "2026-12-29T00:00:00Z",
            metadata: ["vmName": "faber-macos", "allowHostWindow": "1", "cleanQuitOnClose": "1"]
        )
        try FileManager.default.createDirectory(at: paths.liveSessionsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode([live]).write(to: paths.liveSessionsURL)

        let spy = SpyExecutor()
        let runtime = RuntimeSessions(paths: paths, windows: LocalVMManager(executor: spy, vmRootDirectory: dir))
        #expect(throws: JSONRPCError.self) {
            try runtime.checkpoint(.snapshot, session: session, tag: "t1", allowHostWindow: false)
        }
        #expect(throws: JSONRPCError.self) {
            try runtime.checkpoint(.snapshot, session: session, tag: "t1", allowHostWindow: true)
        }
        // Unconsented host-bound stop must fail BEFORE native.close(live) / cleanQuit.
        #expect(throws: JSONRPCError.self) {
            _ = try runtime.stop(session, allowHostWindow: false)
        }
        #expect(spy.lock.withLock { spy.commands.isEmpty })

        // Explicit per-request consent detaches/forgets cleanly via ResourceControl/DaemonRouter
        // and settles the SQLite ledger for a sole non-web host-bound session without calling desktop.stop or cleanQuit.
        let router = try DaemonRouter(
            paths: paths,
            runtime: runtime
        )
        let stopReply = try router.handle("session.stop", .object([
            "session": .string(session.session),
            "allowHostWindow": .bool(true),
        ]))
        guard case .object(let stopFields) = stopReply else {
            Issue.record("Unexpected session.stop reply: \(stopReply)")
            return
        }
        #expect(stopFields["ok"] == .bool(true))
        #expect(stopFields["detached"] == .bool(true))
        #expect(stopFields["verifiedDead"] == .bool(false))
        #expect(spy.lock.withLock { spy.commands.isEmpty })
        let activeSessions = try router.ledger.sessions(includeSuspended: true)
        #expect(!activeSessions.contains { $0.session == session.session })
        let remaining = try JSONDecoder().decode([LiveSession].self, from: Data(contentsOf: paths.liveSessionsURL))
        #expect(remaining.isEmpty)
    }

    @Test("RealMachineRFB enforces Rust loopback rejection, trailing-dot normalization, and daemon-owned SSH tunnel leases")
    func rfbEndpointLoopbackAndMetadataHardening() throws {
        for loopback in ["127.0.0.1", "127.0.1.9", "0.0.0.0", "::1", "::", "::ffff:127.0.0.1", "localhost", "localhost.", "vnc.localhost", "vnc.localhost."] {
            let ep = try RealMachineRFBEndpoint(host: loopback, port: 5900)
            #expect(ep.isLoopback, Comment(rawValue: "Expected loopback for \(loopback)"))
        }
        for remoteHost in ["198.51.100.42", "203.0.113.9", "mini.local", "fe80::1"] {
            let ep = try RealMachineRFBEndpoint(host: remoteHost, port: 5900)
            #expect(!ep.isLoopback, Comment(rawValue: "Expected non-loopback for \(remoteHost)"))
        }

        // Direct Rust v2 loopback guard blocks alternate IPv4/IPv6/trailing-dot spellings when allowLoopback == false.
        let rfbClient = RealMachineRFBClient()
        for alias in ["127.1", "0177.0.0.1", "2130706433", "0x7f000001", "0", "::ffff:127.0.0.1", "localhost."] {
            let ep = try RealMachineRFBEndpoint(host: alias, port: 5999)
            do {
                _ = try rfbClient.exchange(endpoint: ep, allowLoopback: false)
                Issue.record("Expected Rust loopback guard to reject \(alias)")
            } catch let err as RealMachineRFBError {
                if case .invalidInput = err {
                    // Expected.
                } else {
                    Issue.record("Expected invalidInput for \(alias), got \(err)")
                }
            }
        }

        let remote = try RealMachineRFBEndpoint(host: "198.51.100.42", port: 5900)
        let session = RealMachineRFBClient.makeExternalSession(
            endpoint: remote,
            extraMetadata: ["mode": "local-window", "allowHostWindow": "1", "label": "Remote Mac"]
        )
        #expect(session.metadata["transport"] == RealMachineRFBClient.transportTag)
        #expect(session.metadata["mode"] == nil)
        #expect(session.metadata["allowHostWindow"] == nil)
        #expect(session.metadata["label"] == "Remote Mac")

        // Non-tunneled loopback RFB connect without allowHostWindow: true must fail closed before dialing.
        let dir = try makeTempDir("faber-wavea-rfb")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = DaemonPaths(rootURL: dir)
        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
        for target in ["127.0.0.1", "::1", "localhost", "localhost.", "127.1", "0177.0.0.1", "2130706433", "0x7f000001", "0"] {
            do {
                _ = try router.handle("session.connect_rfb", .object([
                    "host": .string(target),
                    "port": .integer(5999),
                ]))
                Issue.record("Expected unowned loopback RFB target \(target) to fail closed")
            } catch let err as JSONRPCError {
                #expect(err.message.contains("allowHostWindow") || err.code == -32602)
            }
        }

        // Daemon-owned SSH tunnel lease succeeds end-to-end on 127.0.0.1 and closes on session.stop.
        let mockSSH = dir.appendingPathComponent("mock-ssh-rfb.py")
        let mockSSHScript = """
        #!/usr/bin/env python3
        import socket, sys, threading
        # Parse -L 127.0.0.1:<local>:127.0.0.1:<remote>
        fwd = sys.argv[sys.argv.index("-L") + 1]
        local_port = int(fwd.split(":")[1])
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind(("127.0.0.1", local_port))
        srv.listen(4)
        def serve(conn):
            try:
                conn.sendall(b"RFB 003.008\\n")
                conn.recv(12)
                conn.sendall(bytes([1, 1]))
                conn.recv(1)
                conn.sendall(bytes([0, 0, 0, 0]))
                conn.recv(1)
                conn.sendall(bytes([0, 1, 0, 1]) + bytes(20))
                conn.recv(20)
                conn.recv(8)
                conn.recv(10)
                conn.sendall(bytes([0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0, 90, 90, 90, 0]))
            except Exception:
                pass
            finally:
                conn.close()
        while True:
            c, _ = srv.accept()
            threading.Thread(target=serve, args=(c,), daemon=True).start()
        """
        try mockSSHScript.write(to: mockSSH, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: mockSSH.path)

        let tunnelRouter = try DaemonRouter(
            paths: paths,
            runtime: RuntimeSessions(paths: paths),
            rfbTunnelOpener: { host, remotePort, sshPort, proxyJump in
                try SSHPortTunnelLease.open(
                    host: host,
                    remotePort: remotePort,
                    sshPort: sshPort,
                    proxyJump: proxyJump,
                    startupTimeout: 5.0,
                    executablePath: mockSSH.path
                )
            }
        )
        let tunneled = try tunnelRouter.handle("session.connect_rfb", .object([
            "host": .string("127.0.0.1"),
            "port": .integer(5900),
            "sshTunnelHost": .string("lab-mini"),
            "sshRemotePort": .integer(5900),
        ]))
        guard case .object(let fields) = tunneled,
              case .string(let sid) = fields["session"],
              case .string(let dev) = fields["device"] else {
            Issue.record("Unexpected tunneled connect_rfb reply: \(tunneled)")
            return
        }
        #expect(dev == "lab-mini:5900")
        let record = try #require(try tunnelRouter.ledger.sessions(includeSuspended: true).first { $0.session == sid })
        let live = try (tunnelRouter.runtime as! RuntimeSessions).nativeGuest(record)
        let boundEndpoint = try RealMachineRFBClient.endpoint(from: live)
        #expect(tunnelRouter.rfbTunnelRegistry.isLoopbackAuthorized(sessionId: sid, endpoint: boundEndpoint))

        // Repeated reconnect to the same SSH host:port retires the previous tunnel lease and ledger session.
        let tunneled2 = try tunnelRouter.handle("session.connect_rfb", .object([
            "host": .string("127.0.0.1"),
            "port": .integer(5900),
            "sshTunnelHost": .string("lab-mini"),
            "sshRemotePort": .integer(5900),
        ]))
        guard case .object(let fields2) = tunneled2,
              case .string(let sid2) = fields2["session"] else {
            Issue.record("Unexpected second tunneled connect_rfb reply: \(tunneled2)")
            return
        }
        #expect(sid2 != sid)
        #expect(!tunnelRouter.rfbTunnelRegistry.isLoopbackAuthorized(sessionId: sid, endpoint: boundEndpoint))
        let afterReconnect = try tunnelRouter.ledger.sessions(targetId: "real-machine-lab-mini-5900", platform: nil, includeSuspended: true)
        #expect(afterReconnect.map(\.session) == [sid2])

        // Daemon shutdown retires owned SSH RFB sessions from both live registry and SQLite ledger.
        let ownedIds = tunnelRouter.rfbTunnelRegistry.beginShutdown()
        #expect(ownedIds.contains(sid2))
        tunnelRouter.retireOwnedRFBSessions(ownedIds)
        #expect((try tunnelRouter.ledger.sessions(includeSuspended: true)).filter { $0.session == sid2 }.isEmpty)
        let liveAfterShutdown = try JSONDecoder().decode([LiveSession].self, from: Data(contentsOf: paths.liveSessionsURL))
        #expect(!liveAfterShutdown.contains { $0.sessionId == sid2 })

        // Late in-flight SSH connect during shutdown rolls back both live registration and SQLite ledger row.
        let lateCapturedLease = OSAllocatedUnfairLock<SSHPortTunnelLease?>(initialState: nil)
        let shutdownRouter = try DaemonRouter(
            paths: paths,
            runtime: RuntimeSessions(paths: paths),
            rfbTunnelOpener: { host, remotePort, sshPort, proxyJump in
                let l = try SSHPortTunnelLease.open(
                    host: host,
                    remotePort: remotePort,
                    sshPort: sshPort,
                    proxyJump: proxyJump,
                    startupTimeout: 5.0,
                    executablePath: mockSSH.path
                )
                lateCapturedLease.withLock { $0 = l }
                return l
            }
        )
        _ = shutdownRouter.rfbTunnelRegistry.beginShutdown()
        do {
            _ = try shutdownRouter.handle("session.connect_rfb", .object([
                "host": .string("127.0.0.1"),
                "port": .integer(5900),
                "sshTunnelHost": .string("lab-mini"),
                "sshRemotePort": .integer(5900),
            ]))
            Issue.record("Expected shutting-down router to reject late SSH RFB registration")
        } catch let err as JSONRPCError {
            #expect(err.code == -32003)
        }
        #expect(lateCapturedLease.withLock { $0 }?.isActive == false)
        #expect((try shutdownRouter.ledger.sessions(includeSuspended: true)).filter { $0.targetId == "real-machine-lab-mini-5900" }.isEmpty)
        let liveAfterRollback = try JSONDecoder().decode([LiveSession].self, from: Data(contentsOf: paths.liveSessionsURL))
        #expect(!liveAfterRollback.contains { $0.metadata["targetId"] == "real-machine-lab-mini-5900" })

        // Sibling router remains unaffected by shutdownRouter's beginShutdown().
        let siblingLease = try SSHPortTunnelLease.open(
            host: "lab-mini",
            remotePort: 5900,
            startupTimeout: 5.0,
            executablePath: mockSSH.path
        )
        defer { siblingLease.close() }
        let siblingRegistry = RealMachineRFBTunnelRegistry()
        let siblingEP = try RealMachineRFBEndpoint(host: siblingLease.localHost, port: siblingLease.localPort)
        #expect(siblingRegistry.registerTunnel(siblingLease, forSession: "sibling-rfb", endpoint: siblingEP))
        #expect(siblingRegistry.isLoopbackAuthorized(sessionId: "sibling-rfb", endpoint: siblingEP))

        // Keychain lookup uses (sshTunnelHost, sshRemotePort) rather than ephemeral loopback port.
        let kcBackend = InMemoryVNCKeychainBackend()
        let kcStore = VNCKeychainStore(backend: kcBackend)
        try kcStore.savePassword("tunnel-pw", host: "lab-mini", port: 5900)
        let mockAuthSSH = dir.appendingPathComponent("mock-ssh-rfb-auth.py")
        let mockAuthScript = """
        #!/usr/bin/env python3
        import socket, sys, threading
        fwd = sys.argv[sys.argv.index("-L") + 1]
        local_port = int(fwd.split(":")[1])
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind(("127.0.0.1", local_port))
        srv.listen(4)
        def serve(conn):
            try:
                conn.sendall(b"RFB 003.008\\n")
                conn.recv(12)
                conn.sendall(bytes([1, 2]))  # Require VncAuth
                conn.recv(1)
                conn.sendall(bytes([0x11] * 16))
                resp = conn.recv(16)
                # Accept any 16-byte response (proves non-empty Keychain secret was found under lab-mini:5900).
                conn.sendall(bytes([0, 0, 0, 0 if len(resp) == 16 else 1]))
                if len(resp) == 16:
                    conn.recv(1)
                    conn.sendall(bytes([0, 1, 0, 1]) + bytes(20))
                    conn.recv(20)
                    conn.recv(8)
                    conn.recv(10)
                    conn.sendall(bytes([0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0, 90, 90, 90, 0]))
            except Exception:
                pass
            finally:
                conn.close()
        while True:
            c, _ = srv.accept()
            threading.Thread(target=serve, args=(c,), daemon=True).start()
        """
        try mockAuthScript.write(to: mockAuthSSH, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: mockAuthSSH.path)
        let kcRouter = try DaemonRouter(
            paths: paths,
            runtime: RuntimeSessions(paths: paths),
            rfbClient: RealMachineRFBClient(keychain: kcStore),
            rfbTunnelOpener: { host, remotePort, sshPort, proxyJump in
                try SSHPortTunnelLease.open(
                    host: host,
                    remotePort: remotePort,
                    sshPort: sshPort,
                    proxyJump: proxyJump,
                    startupTimeout: 5.0,
                    executablePath: mockAuthSSH.path
                )
            }
        )
        let kcReply = try kcRouter.handle("session.connect_rfb", .object([
            "host": .string("127.0.0.1"),
            "port": .integer(5900),
            "sshTunnelHost": .string("lab-mini"),
            "sshRemotePort": .integer(5900),
        ]))
        guard case .object(let kcFields) = kcReply, case .string(let kcSid) = kcFields["session"] else {
            Issue.record("Expected SSH-tunneled VncAuth connect to use lab-mini:5900 Keychain key, got \(kcReply)")
            return
        }
        _ = try kcRouter.handle("session.stop", .object(["session": .string(kcSid)]))
    }

    @Test("ReviewServeServer allowlists /api/action, rejects duplicate CL/TE smuggling, and parses suffix byte ranges")
    func reviewServeServerWaveAHardening() throws {
        let dir = try makeTempDir("faber-wavea-serve")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("ledger.sqlite"))
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts"))
        let payload = Data("0123456789abcdef".utf8)
        let digest = try artifacts.put(payload)

        let pool = BladeWorkerPool()
        defer { pool.shutdownAll() }
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts, registry: BladeRegistry(pool: pool))
        let server = ReviewServeServer(engine: engine, artifacts: artifacts)
        try server.start()
        defer { server.stop() }

        // 1. Privileged host-filesystem ops rejected with 403 Forbidden.
        for op in ["open", "patch", "patchPreview", "promoteScar"] {
            let body = "{\"op\":\"\(op)\",\"path\":\"/tmp/x\"}"
            let req = "POST /api/action HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(server.sessionToken)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            let resp = try sendHTTP(server.port, raw: req)
            #expect(resp.hasPrefix("HTTP/1.1 403 Forbidden\r\n"), Comment(rawValue: "op=\(op) resp=\(resp)"))
        }

        // Safe op succeeds with 200 OK.
        let listBody = "{\"op\":\"list\"}"
        let listReq = "POST /api/action HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(server.sessionToken)\r\nContent-Type: application/json\r\nContent-Length: \(listBody.utf8.count)\r\nConnection: close\r\n\r\n\(listBody)"
        #expect(try sendHTTP(server.port, raw: listReq).hasPrefix("HTTP/1.1 200 OK\r\n"))

        // 2. Duplicate Content-Length, Transfer-Encoding, and signed-length rejected with specific error codes (valid JSON bodies).
        let validList = "{\"op\":\"list\"}"
        let dupCL = "POST /api/action HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(server.sessionToken)\r\nContent-Type: application/json\r\nContent-Length: \(validList.utf8.count)\r\nContent-Length: \(validList.utf8.count)\r\nConnection: close\r\n\r\n\(validList)"
        let dupResp = try sendHTTP(server.port, raw: dupCL)
        #expect(dupResp.hasPrefix("HTTP/1.1 400 Bad Request\r\n"))
        #expect(dupResp.contains("\"code\":\"duplicateContentLength\""))
        let commaCL = "POST /api/action HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(server.sessionToken)\r\nContent-Type: application/json\r\nContent-Length: \(validList.utf8.count), \(validList.utf8.count)\r\nConnection: close\r\n\r\n\(validList)"
        let commaResp = try sendHTTP(server.port, raw: commaCL)
        #expect(commaResp.hasPrefix("HTTP/1.1 400 Bad Request\r\n"))
        #expect(commaResp.contains("\"code\":\"duplicateContentLength\""))
        let teReq = "POST /api/action HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(server.sessionToken)\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n\(String(validList.utf8.count, radix: 16))\r\n\(validList)\r\n0\r\n\r\n"
        let teResp = try sendHTTP(server.port, raw: teReq)
        #expect(teResp.hasPrefix("HTTP/1.1 400 Bad Request\r\n"))
        #expect(teResp.contains("\"code\":\"unsupportedTransferEncoding\""))
        let clTeReq = "POST /api/action HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(server.sessionToken)\r\nContent-Type: application/json\r\nContent-Length: \(validList.utf8.count)\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n\(validList)"
        let clTeResp = try sendHTTP(server.port, raw: clTeReq)
        #expect(clTeResp.hasPrefix("HTTP/1.1 400 Bad Request\r\n"))
        #expect(clTeResp.contains("\"code\":\"unsupportedTransferEncoding\""))
        let plusCL = "POST /api/action HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(server.sessionToken)\r\nContent-Type: application/json\r\nContent-Length: +\(validList.utf8.count)\r\nConnection: close\r\n\r\n\(validList)"
        let plusResp = try sendHTTP(server.port, raw: plusCL)
        #expect(plusResp.hasPrefix("HTTP/1.1 400 Bad Request\r\n"))
        #expect(plusResp.contains("\"code\":\"invalidContentLength\""))

        // 3. Suffix byte range bytes=-6 returns last 6 bytes ("abcdef").
        let suffixReq = "GET /api/artifact/\(digest) HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(server.sessionToken)\r\nRange: bytes=-6\r\nConnection: close\r\n\r\n"
        let suffixResp = try sendHTTP(server.port, raw: suffixReq)
        #expect(suffixResp.hasPrefix("HTTP/1.1 206 Partial Content\r\n"))
        #expect(suffixResp.contains("Content-Range: bytes 10-15/16\r\n"))
        #expect(suffixResp.hasSuffix("abcdef"))

        // Huge suffix exceeding Int.max clamps cleanly to full resource per RFC 9110.
        #expect(ReviewServeServer.parseByteRange("-999999999999999999999999999", totalLength: 16) == 0...15)
        #expect(ReviewServeServer.parseByteRange("-000", totalLength: 16) == nil)

        // Open-ended range bytes=12- returns "cdef".
        let openReq = "GET /api/artifact/\(digest) HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(server.sessionToken)\r\nRange: bytes=12-\r\nConnection: close\r\n\r\n"
        let openResp = try sendHTTP(server.port, raw: openReq)
        #expect(openResp.hasPrefix("HTTP/1.1 206 Partial Content\r\n"))
        #expect(openResp.hasSuffix("cdef"))

        // Invalid ranges return 416.
        #expect(ReviewServeServer.parseByteRange("-", totalLength: 16) == nil)
        #expect(ReviewServeServer.parseByteRange("-0", totalLength: 16) == nil)
        #expect(ReviewServeServer.parseByteRange("0-1,2-3", totalLength: 16) == nil)
        #expect(ReviewServeServer.parseByteRange("16-20", totalLength: 16) == nil)
    }

    @Test("BladePacketMailbox accumulates maxBytes across all staged entries in one request")
    func mailboxTotalBytesAccumulatedAcrossRequest() throws {
        let dir = try makeTempDir("faber-wavea-mailbox")
        defer { try? FileManager.default.removeItem(at: dir) }

        let mailbox = dir.appendingPathComponent("mailbox", isDirectory: true)
        try FileManager.default.createDirectory(at: mailbox, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let f1 = dir.appendingPathComponent("a.bin")
        let f2 = dir.appendingPathComponent("b.bin")
        try Data(repeating: 0x41, count: 60).write(to: f1)
        try Data(repeating: 0x42, count: 60).write(to: f2)

        #expect(throws: BladeSandboxError.self) {
            _ = try BladePacketMailbox.stageRequestParams(
                [
                    "path": .string(f1.path),
                    "fixtureBundle": .object(["extra": .string(f2.path)]),
                ],
                mailboxDir: mailbox,
                requestId: 1,
                maxBytes: 100
            )
        }
    }

    @Test("ReviewV2Engine validates patch path, promoteScar projectRoot, and sanitizes Python env")
    func reviewV2EngineSecurityHardening() throws {
        let dir = try makeTempDir("faber-wavea-rev2")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("ledger.sqlite"))
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts"))
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts)

        let relPatch = engine.run(ReviewV2Request(op: .patch, path: "relative/file.md"))
        #expect(!relPatch.ok && relPatch.code == "invalidRequest")

        let nulPatch = engine.run(ReviewV2Request(op: .patch, path: "/tmp/a\0b.md"))
        #expect(!nulPatch.ok && nulPatch.code == "invalidRequest")

        let badProjFile = dir.appendingPathComponent("not-a-dir")
        try "hi".write(to: badProjFile, atomically: true, encoding: .utf8)
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let flywheelRegistry = BladeRegistry(repoRoot: repoRoot)
        let fwEngine = ReviewV2Engine(ledger: ledger, artifacts: artifacts, registry: flywheelRegistry)
        let badRoot = fwEngine.run(ReviewV2Request(
            op: .promoteScar,
            note: "test",
            projectRoot: "relative/root",
            apply: true
        ))
        #expect(!badRoot.ok && badRoot.code == "invalidRequest")

        let fileRoot = fwEngine.run(ReviewV2Request(
            op: .promoteScar,
            note: "test",
            projectRoot: badProjFile.path,
            apply: true
        ))
        #expect(!fileRoot.ok && fileRoot.code == "invalidRequest")

        let relBad = fwEngine.run(ReviewV2Request(op: .promoteScar, note: "test", badPath: "relative/bad.png"))
        #expect(!relBad.ok && relBad.code == "invalidRequest")
        let nulGood = fwEngine.run(ReviewV2Request(op: .promoteScar, note: "test", goodPath: "/tmp/a\0b.png"))
        #expect(!nulGood.ok && nulGood.code == "invalidRequest")
        let relClean = fwEngine.run(ReviewV2Request(op: .promoteScar, note: "test", cleanPath: "relative/clean.png"))
        #expect(!relClean.ok && relClean.code == "invalidRequest")

        let env = ReviewV2Engine.sanitizedPythonEnvironment(from: [
            "PATH": "/usr/bin:/bin",
            "HOME": "/tmp/home",
            "FABER_HOME": "/tmp/faber",
            "DEEPSEEK_API_KEY": "secret",
            "GITHUB_TOKEN": "ghp_secret",
            "HTTP_PROXY": "http://127.0.0.1:9999",
            "PYTHONPATH": "/tmp/evil",
        ])
        #expect(env["PATH"] == "/usr/bin:/bin")
        #expect(env["HOME"] == "/tmp/home")
        #expect(env["FABER_HOME"] == "/tmp/faber")
        #expect(env["PYTHONDONTWRITEBYTECODE"] == "1")
        #expect(env["DEEPSEEK_API_KEY"] == nil)
        #expect(env["GITHUB_TOKEN"] == nil)
        #expect(env["HTTP_PROXY"] == nil)
        #expect(env["PYTHONPATH"] == nil)
    }

    @Test("DaemonRouter skips onReviewMutated for read-only review.v2 ops and bounds artifact.read")
    func daemonRouterReviewMutationCallbackAndArtifactCap() throws {
        let dir = try makeTempDir("faber-wavea-router")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = DaemonPaths(rootURL: dir)
        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
        let count = NSLock()
        nonisolated(unsafe) var hits = 0
        router.onReviewMutated.withLock {
            $0 = {
                count.withLock { hits += 1 }
            }
        }
        for op in ["list", "attention", "blades"] {
            _ = try router.handle("review.v2.run", .object(["op": .string(op)]))
        }
        #expect(count.withLock { hits } == 0)
        // Mutating op triggers callback.
        _ = try router.handle("review.v2.run", .object(["op": .string("open"), "path": .string("relative.md")]))
        #expect(count.withLock { hits } == 1)

        // Over-cap artifact rejected directly via artifacts.read(digest, maxBytes:).
        let hugeDigest = try router.artifacts.put(Data(repeating: 0x33, count: 10 * 1024 * 1024 + 1))
        #expect(throws: JSONRPCError.self) {
            _ = try router.handle("artifact.read", .object(["digest": .string(hugeDigest)]))
        }
    }

    @Test("Third-party exec=true requires explicit execPaths and Seatbelt fails closed when allowedExecPaths is nil")
    func thirdPartyExecRequiresAllowlist() throws {
        let dir = try makeTempDir("faber-wavea-exec")
        defer { try? FileManager.default.removeItem(at: dir) }
        let trustURL = dir.appendingPathComponent("trusted.json")
        let bladeDir = dir.appendingPathComponent("execblade")
        try FileManager.default.createDirectory(at: bladeDir, withIntermediateDirectories: true)
        let manifestJSON = """
        {"schemaVersion":"1.0","id":"acme.exec","version":"0.1.0","displayName":"Exec","transport":{"kind":"stdio-jsonrpc","command":["python3","blade.py"]},"match":{"extensions":[".ex"],"priority":50},"anchorSchemes":["ext"],"capabilities":{"inspect":true,"renderIR":"review-view.v1","edit":false,"scar":false,"stream":false},"quotaPolicy":{"maxArtifactBytes":4096,"maxFolderBytes":8192},"permissions":{"fs":"none","network":false,"exec":true}}
        """
        try manifestJSON.write(to: bladeDir.appendingPathComponent("blade.json"), atomically: true, encoding: .utf8)
        try "pass\n".write(to: bladeDir.appendingPathComponent("blade.py"), atomically: true, encoding: .utf8)
        let digest = try BladeMerkleDigest.computeDirectoryDigest(directory: bladeDir)
        try JSONEncoder().encode(["acme.exec": digest, "acme.execdir": digest]).write(to: trustURL)

        let configNoAllow = BladeSandboxConfig(
            bladeId: "acme.exec",
            bladeDirectory: bladeDir,
            command: ["python3", "blade.py"],
            permissions: .init(fs: "none", network: false, exec: true),
            mailboxDirectory: nil,
            trustedBladesURL: trustURL,
            allowedExecPaths: nil
        )
        #expect(throws: BladeSandboxError.self) {
            _ = try SeatbeltSandboxRunner.buildProfile(config: configNoAllow, resolvedExe: "/usr/bin/python3")
        }

        let configSafe = BladeSandboxConfig(
            bladeId: "acme.exec",
            bladeDirectory: bladeDir,
            command: ["python3", "blade.py"],
            permissions: .init(fs: "none", network: false, exec: true, execPaths: ["/usr/bin/true"]),
            mailboxDirectory: nil,
            trustedBladesURL: trustURL,
            allowedExecPaths: ["/usr/bin/true"]
        )
        let profile = try SeatbeltSandboxRunner.buildProfile(config: configSafe, resolvedExe: "/usr/bin/python3")
        #expect(!profile.contains("\n(allow file-read-metadata)\n"))
        #expect(profile.contains("(deny process-exec)"))
        #expect(profile.contains("(allow process-exec (literal \"/usr/bin/true\"))"))

        let manifest = try JSONDecoder().decode(BladeManifestV1.self, from: Data(manifestJSON.utf8))
        let blade = RegisteredBlade(
            manifest: manifest,
            directory: bladeDir,
            executableDigest: digest,
            trusted: true,
            origin: "user",
            pinStatus: .pinned
        )
        let pool = BladeWorkerPool()
        defer { pool.shutdownAll() }
        let registry = BladeRegistry(trustStoreURL: trustURL, pool: pool)
        do {
            _ = try registry.invoke(blade: blade, method: "ping", params: [:])
            Issue.record("Expected sandboxDenied for missing execPaths")
        } catch BladeRegistryError.sandboxDenied(let msg) {
            #expect(msg.contains("execPaths"))
        }

        // Directory with +x traverse bit in execPaths MUST be rejected fail-closed with sandboxDenied.
        let execDir = dir.appendingPathComponent("exec-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: execDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let dirManifestJSON = """
        {"schemaVersion":"1.0","id":"acme.execdir","version":"0.1.0","displayName":"ExecDir","transport":{"kind":"stdio-jsonrpc","command":["python3","blade.py"]},"match":{"extensions":[".ed"],"priority":50},"anchorSchemes":["ext"],"capabilities":{"inspect":true,"renderIR":"review-view.v1","edit":false,"scar":false,"stream":false},"quotaPolicy":{"maxArtifactBytes":4096,"maxFolderBytes":8192},"permissions":{"fs":"none","network":false,"exec":true,"execPaths":["\(execDir.path)"]}}
        """
        let dirManifest = try JSONDecoder().decode(BladeManifestV1.self, from: Data(dirManifestJSON.utf8))
        let dirBlade = RegisteredBlade(
            manifest: dirManifest,
            directory: bladeDir,
            executableDigest: digest,
            trusted: true,
            origin: "user",
            pinStatus: .pinned
        )
        do {
            _ = try registry.invoke(blade: dirBlade, method: "ping", params: [:])
            Issue.record("Expected sandboxDenied for directory in execPaths")
        } catch BladeRegistryError.sandboxDenied(let msg) {
            #expect(msg.contains("execPaths"))
        }
        // Anchored Homebrew opt metadata regex check.
        let nodeProfile = try SeatbeltSandboxRunner.buildProfile(config: configSafe, resolvedExe: "/opt/homebrew/Cellar/node/22.0.0/bin/node")
        #expect(nodeProfile.contains("/opt/[^/]+(/lib(/|$))?$\""))
    }

    @Test("DaemonServer rejects group/world-readable parent directory with EACCES and creates 0o600 sockets")
    func daemonServerSocketDirPermissions() throws {
        // Short parent dirs to stay well under macOS 104-byte sun_path limit.
        let openDir = URL(fileURLWithPath: "/tmp/fbo-\(String(UUID().uuidString.prefix(8).lowercased()))", isDirectory: true)
        try FileManager.default.createDirectory(at: openDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: openDir) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: openDir.path)
        let openServer = DaemonServer(
            controlURL: openDir.appendingPathComponent("c.sock"),
            mediaURL: openDir.appendingPathComponent("m.sock"),
            handler: { _, _ in .object([:]) }
        )
        do {
            try openServer.start()
            Issue.record("Expected DaemonServer.start() to reject 0o755 parent directory")
        } catch let err as POSIXError {
            #expect(err.code == .EACCES)
        }

        // Short private dir to stay safely under macOS 104-byte sun_path limit.
        let privateDir = URL(fileURLWithPath: "/tmp/fb-\(String(UUID().uuidString.prefix(8).lowercased()))", isDirectory: true)
        try FileManager.default.createDirectory(at: privateDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: privateDir) }
        let cURL = privateDir.appendingPathComponent("c.sock")
        let mURL = privateDir.appendingPathComponent("m.sock")
        let server = DaemonServer(controlURL: cURL, mediaURL: mURL, handler: { _, _ in .object([:]) })
        try server.start()
        defer { server.stop() }
        for url in [cURL, mURL] {
            var info = stat()
            #expect(lstat(url.path, &info) == 0)
            #expect((info.st_mode & 0o777) == 0o600)
        }
    }
}
