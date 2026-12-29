import Darwin
import FaberProtocol
import Foundation
import Synchronization
import Testing
@testable import FaberRuntime

// MARK: - Deterministic POSIX Mock Servers for Headless Protocol Testing

private final class MockSocketHarness: @unchecked Sendable {
    let socketPath: String
    private let listenFD: Int32
    private let stopFlag = Mutex(false)
    let acceptCount = Mutex(0)
    let receivedMethods = Mutex<[String]>([])
    private let done = DispatchSemaphore(value: 0)

    init(handler: @escaping @Sendable (Int, Int, String, [String: Any], Int32) -> Bool) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wg-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        self.socketPath = dir.appendingPathComponent("guest.sock").path

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0, listen(fd, 8) == 0 else {
            Darwin.close(fd)
            throw POSIXError(.EIO)
        }
        self.listenFD = fd

        Thread.detachNewThread { [weak self] in
            guard let self else { return }
            defer { self.done.signal() }
            while !self.stopFlag.withLock({ $0 }) {
                var pfd = pollfd(fd: self.listenFD, events: Int16(POLLIN), revents: 0)
                if poll(&pfd, 1, 50) <= 0 { continue }
                let clientFD = accept(self.listenFD, nil, nil)
                if clientFD < 0 { continue }
                var one: Int32 = 1
                setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                let connNumber = self.acceptCount.withLock { count -> Int in
                    count += 1
                    return count
                }
                var buf = Data()
                var chunk = [UInt8](repeating: 0, count: 4096)
                var reqNumber = 0
                while !self.stopFlag.withLock({ $0 }) {
                    if let nl = buf.firstIndex(of: 0x0A) {
                        let line = Data(buf[buf.startIndex..<nl])
                        buf.removeSubrange(buf.startIndex...nl)
                        guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                              let method = obj["method"] as? String else {
                            break
                        }
                        reqNumber += 1
                        self.receivedMethods.withLock { $0.append(method) }
                        if !handler(connNumber, reqNumber, method, obj, clientFD) { break }
                        continue
                    }
                    var cpfd = pollfd(fd: clientFD, events: Int16(POLLIN), revents: 0)
                    let ready = poll(&cpfd, 1, 50)
                    if ready == 0 { continue }
                    if ready < 0 { break }
                    let n = Darwin.read(clientFD, &chunk, chunk.count)
                    if n <= 0 { break }
                    buf.append(contentsOf: chunk.prefix(n))
                }
                Darwin.close(clientFD)
            }
        }
    }

    static func writeJSON(_ fd: Int32, _ obj: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        data.append(0x0A)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = Darwin.send(fd, base, data.count, 0)
        }
    }

    func stop() {
        stopFlag.withLock { $0 = true }
        Darwin.close(listenFD)
        _ = done.wait(timeout: .now() + 2.0)
        let dir = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        try? FileManager.default.removeItem(at: dir)
    }
}

private final class MockLoopbackTCPHarness: @unchecked Sendable {
    let port: UInt16
    private let listenFD: Int32
    private let stopFlag = Mutex(false)
    let acceptCount = Mutex(0)
    let receivedMethods = Mutex<[String]>([])
    private let done = DispatchSemaphore(value: 0)

    init(handler: @escaping @Sendable (Int, Int, String, [String: Any], Int32) -> Bool) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0, listen(fd, 8) == 0 else {
            Darwin.close(fd)
            throw POSIXError(.EIO)
        }
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len)
            }
        }
        self.port = UInt16(bigEndian: bound.sin_port)
        self.listenFD = fd

        Thread.detachNewThread { [weak self] in
            guard let self else { return }
            defer { self.done.signal() }
            while !self.stopFlag.withLock({ $0 }) {
                var pfd = pollfd(fd: self.listenFD, events: Int16(POLLIN), revents: 0)
                if poll(&pfd, 1, 50) <= 0 { continue }
                let clientFD = accept(self.listenFD, nil, nil)
                if clientFD < 0 { continue }
                var one: Int32 = 1
                setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                let connNumber = self.acceptCount.withLock { count -> Int in
                    count += 1
                    return count
                }
                var buf = Data()
                var chunk = [UInt8](repeating: 0, count: 4096)
                var reqNumber = 0
                while !self.stopFlag.withLock({ $0 }) {
                    if let nl = buf.firstIndex(of: 0x0A) {
                        let line = Data(buf[buf.startIndex..<nl])
                        buf.removeSubrange(buf.startIndex...nl)
                        guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                              let method = obj["method"] as? String else {
                            break
                        }
                        reqNumber += 1
                        self.receivedMethods.withLock { $0.append(method) }
                        if !handler(connNumber, reqNumber, method, obj, clientFD) { break }
                        continue
                    }
                    var cpfd = pollfd(fd: clientFD, events: Int16(POLLIN), revents: 0)
                    let ready = poll(&cpfd, 1, 50)
                    if ready == 0 { continue }
                    if ready < 0 { break }
                    let n = Darwin.read(clientFD, &chunk, chunk.count)
                    if n <= 0 { break }
                    buf.append(contentsOf: chunk.prefix(n))
                }
                Darwin.close(clientFD)
            }
        }
    }

    func stop() {
        stopFlag.withLock { $0 = true }
        Darwin.close(listenFD)
        _ = done.wait(timeout: .now() + 2.0)
    }
}

// MARK: - Test Suite

@Suite("Track C (#356 Phase 2): Warm Guest Helpers")
struct WarmGuestHelpersTests {
    private static let samplePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])

    // MARK: Framing & Error Taxonomy

    @Test("JSON-RPC framing rejects NUL, empty, malformed, mismatched ID, and oversized frames")
    func framingValidation() throws {
        let req = WarmGuestRPCRequest(id: 7, method: "ping")
        let encoded = try WarmGuestJSONLineFraming.encodeRequest(req, platform: .macos)
        #expect(encoded.last == 0x0A)

        #expect(throws: WarmGuestError.self) {
            _ = try WarmGuestJSONLineFraming.encodeRequest(WarmGuestRPCRequest(id: 1, method: ""), platform: .macos)
        }
        #expect(throws: WarmGuestError.self) {
            _ = try WarmGuestJSONLineFraming.encodeRequest(WarmGuestRPCRequest(id: 1, method: "a\0b"), platform: .macos)
        }
        #expect(throws: WarmGuestError.self) {
            _ = try WarmGuestJSONLineFraming.decodeResponse(Data(), expectedId: 7, platform: .macos)
        }
        #expect(throws: WarmGuestError.self) {
            _ = try WarmGuestJSONLineFraming.decodeResponse(Data("{not json".utf8), expectedId: 7, platform: .macos)
        }
        #expect(throws: WarmGuestError.self) {
            let wrongID = Data(#"{"jsonrpc":"2.0","id":99,"result":{"ok":true}}"#.utf8)
            _ = try WarmGuestJSONLineFraming.decodeResponse(wrongID, expectedId: 7, platform: .macos)
        }
        do {
            let big = Data(repeating: 0x61, count: 128)
            _ = try WarmGuestJSONLineFraming.decodeResponse(big, expectedId: 7, platform: .windows, maxBytes: 64)
            Issue.record("Expected oversized protocol error")
        } catch let err as WarmGuestError {
            #expect(err.code == .protocolError)
        }

        // Mapped RPC error codes
        do {
            let errFrame = Data(#"{"jsonrpc":"2.0","id":7,"error":{"code":-32004,"message":"missing"}}"#.utf8)
            _ = try WarmGuestJSONLineFraming.decodeResponse(errFrame, expectedId: 7, platform: .macos)
            Issue.record("Expected helperUnavailable error")
        } catch let err as WarmGuestError {
            #expect(err.code == .helperUnavailable)
            #expect(err.remediation?.contains("faber target provision macos") == true)
        }
    }

    // MARK: macOS Warm Guest Daemon

    @Test("MacOSGuestDaemonPool reuses one Unix socket across calls, tracks hits, and drains cleanly")
    func macOSUnixSocketReuseAndTelemetry() throws {
        let server = try MockSocketHarness { _, reqIdx, method, obj, fd in
            let id = obj["id"] ?? 0
            switch method {
            case "ping":
                MockSocketHarness.writeJSON(fd, ["jsonrpc": "2.0", "id": id, "result": ["ok": true, "protocolVersion": 3, "seq": reqIdx]])
            case "capture":
                MockSocketHarness.writeJSON(fd, ["jsonrpc": "2.0", "id": id, "result": ["ok": true, "base64": Self.samplePNG.base64EncodedString()]])
            case "ax-tree":
                MockSocketHarness.writeJSON(fd, ["jsonrpc": "2.0", "id": id, "result": ["ok": true, "tree": ["automationId": "root", "name": "Demo", "controlType": "AXWindow", "bounds": ["x": 0, "y": 0, "width": 800, "height": 600], "isEnabled": true, "hasKeyboardFocus": true, "children": []]]])
            default:
                MockSocketHarness.writeJSON(fd, ["jsonrpc": "2.0", "id": id, "result": ["ok": true]])
            }
            return true
        }
        defer { server.stop() }

        let pool = MacOSGuestDaemonPool()
        let mode = MacOSGuestTransportMode.unixSocket(path: server.socketPath)
        let first = try pool.call(mode: mode, method: "ping")
        #expect(!first.reused)
        let second = try pool.call(mode: mode, method: "capture")
        #expect(second.reused)
        let third = try pool.call(mode: mode, method: "ax-tree")
        #expect(third.reused)
        let pingReceipt = pool.ping(mode: mode)
        #expect(pingReceipt.ok)
        #expect(pingReceipt.reusedConnection)
        #expect(pingReceipt.protocolVersion == "3")

        #expect(server.acceptCount.withLock { $0 } == 1)
        let status = pool.status()
        #expect(status.misses == 1)
        #expect(status.hits == 3)
        #expect(status.pooledConnections == 1)
        #expect(pool.drain() == 1)
        #expect(pool.status().pooledConnections == 0)
    }

    @Test("MacOSGuestDaemonPool enforces Decision #254 host isolation and honest vsock fallback")
    func macOSHostIsolationAndVsock() throws {
        let bareLocal = LiveSession(
            sessionId: "mac-local",
            platform: .macos,
            device: nil,
            posture: .desktop,
            host: "local",
            status: "running",
            startedAt: "2026-12-23T00:00:00Z",
            metadata: [:]
        )
        do {
            _ = try MacOSGuestDaemonPool.resolveTransport(for: bareLocal)
            Issue.record("Expected HOST_ISOLATION_REFUSED for unisolated local macOS session")
        } catch let err as WarmGuestError {
            #expect(err.code == .hostIsolationRefused)
            #expect(err.remediation?.contains("faber target provision macos") == true)
        }

        let localWindow = LiveSession(
            sessionId: "mac-window",
            platform: .macos,
            device: nil,
            posture: .desktop,
            host: "local",
            status: "running",
            startedAt: "2026-12-23T00:00:00Z",
            metadata: ["mode": "local-window"]
        )
        do {
            _ = try MacOSGuestDaemonPool.resolveTransport(for: localWindow)
            Issue.record("Expected HOST_ISOLATION_REFUSED for local-window without allowHostWindow")
        } catch let err as WarmGuestError {
            #expect(err.code == .hostIsolationRefused)
        }

        // Sticky persisted metadata["allowHostWindow"] == "1" MUST NOT bypass per-request consent.
        let stickyLocalWindow = LiveSession(
            sessionId: "mac-window-sticky",
            platform: .macos,
            device: nil,
            posture: .desktop,
            host: "local",
            status: "running",
            startedAt: "2026-12-23T00:00:00Z",
            metadata: ["mode": "local-window", "allowHostWindow": "1"]
        )
        do {
            _ = try MacOSGuestDaemonPool.resolveTransport(for: stickyLocalWindow, allowHostWindow: false)
            Issue.record("Expected HOST_ISOLATION_REFUSED for sticky allowHostWindow metadata without explicit consent")
        } catch let err as WarmGuestError {
            #expect(err.code == .hostIsolationRefused)
        }
        let optedIn = try MacOSGuestDaemonPool.resolveTransport(for: stickyLocalWindow, allowHostWindow: true)
        if case .stdio = optedIn {
            // Expected only with explicit per-request allowHostWindow: true.
        } else {
            Issue.record("Expected stdio host transport when explicit allowHostWindow: true is supplied")
        }

        // PlaywrightBridge private script dir/file must be 0o700 / 0o600.
        let (scriptURL, scriptDirURL) = try PlaywrightBridge.writePrivateDriverScript()
        defer { try? FileManager.default.removeItem(at: scriptDirURL) }
        let dirMode = ((try FileManager.default.attributesOfItem(atPath: scriptDirURL.path)[.posixPermissions]) as? NSNumber)?.intValue
        let fileMode = ((try FileManager.default.attributesOfItem(atPath: scriptURL.path)[.posixPermissions]) as? NSNumber)?.intValue
        #expect(dirMode == 0o700)
        #expect(fileMode == 0o600)

        // sweepStaleScripts reaps stale faber-webdriver-<uuid>/ dirs and legacy .cjs files while keeping fresh ones.
        let sweepRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-sweep-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sweepRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sweepRoot) }
        let (staleScript, staleDir) = try PlaywrightBridge.writePrivateDriverScript(baseDirectory: sweepRoot)
        let (_, freshDir) = try PlaywrightBridge.writePrivateDriverScript(baseDirectory: sweepRoot)
        let legacyStale = sweepRoot.appendingPathComponent("faber-webdriver-legacy.cjs")
        try "legacy".write(to: legacyStale, atomically: true, encoding: .utf8)
        let unrelatedDir = sweepRoot.appendingPathComponent("faber-webdriver-reports", isDirectory: true)
        try FileManager.default.createDirectory(at: unrelatedDir, withIntermediateDirectories: true)
        let oldDate = Date().addingTimeInterval(-600)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: staleDir.path)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: legacyStale.path)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: unrelatedDir.path)
        #expect(FileManager.default.fileExists(atPath: staleScript.path))
        let reaped = PlaywrightBridge.sweepStaleScripts(in: sweepRoot, olderThan: 300)
        #expect(reaped == 2)
        #expect(!FileManager.default.fileExists(atPath: staleDir.path))
        #expect(!FileManager.default.fileExists(atPath: legacyStale.path))
        #expect(FileManager.default.fileExists(atPath: freshDir.path))
        #expect(FileManager.default.fileExists(atPath: unrelatedDir.path))

        let vmSession = LiveSession(
            sessionId: "mac-vm",
            platform: .macos,
            device: "faber-macos",
            posture: .desktop,
            host: "local",
            status: "running",
            startedAt: "2026-12-23T00:00:00Z",
            metadata: ["vmName": "faber-macos"]
        )
        let resolved = try MacOSGuestDaemonPool.resolveTransport(for: vmSession)
        if case .stdio(let cmd) = resolved {
            #expect(cmd.executable == "tart")
            #expect(cmd.arguments.contains("--serve"))
            #expect(cmd.arguments.contains("--stdio"))
        } else {
            Issue.record("Expected tart stdio warm transport")
        }

        do {
            _ = try MacOSGuestDaemonClient.connect(mode: .vsock(cid: 3, port: 5000))
            Issue.record("Expected honest AF_VSOCK helperUnavailable error")
        } catch let err as WarmGuestError {
            #expect(err.code == .helperUnavailable)
            #expect(err.message.contains("AF_VSOCK"))
        }
    }

    @Test("MacOSGuestDaemonPool reconnects on pre-write EOF for ping, NEVER retries mutating input after disconnect")
    func macOSPreWriteReconnectAndOutcomeUnknown() throws {
        let server = try MockSocketHarness { connIdx, _, method, obj, fd in
            let id = obj["id"] ?? 0
            if method == "input" {
                // Drop connection after reading mutating input without replying -> must raise OUTCOME_UNKNOWN with zero retry!
                return false
            }
            if method == "ping" {
                MockSocketHarness.writeJSON(fd, ["jsonrpc": "2.0", "id": id, "result": ["ok": true, "conn": connIdx]])
                if connIdx == 1 {
                    // Wait briefly so the client checks the healthy connection into the pool,
                    // then close from the server side so the next call exercises pre-write EOF detection.
                    Thread.sleep(forTimeInterval: 0.05)
                    return false
                }
                return true
            }
            return true
        }
        defer { server.stop() }

        let pool = MacOSGuestDaemonPool()
        let mode = MacOSGuestTransportMode.unixSocket(path: server.socketPath)
        _ = try pool.call(mode: mode, method: "ping")
        #expect(pool.status().pooledConnections == 1)
        Thread.sleep(forTimeInterval: 0.12)

        let second = try pool.call(mode: mode, method: "ping")
        #expect(!second.reused)
        #expect(pool.status().reconnects >= 1)

        do {
            _ = try pool.call(mode: mode, method: "input", params: ["action": .init(.string("tap")), "x": .init(.string("10")), "y": .init(.string("20"))], mutating: true)
            Issue.record("Expected OUTCOME_UNKNOWN on dropped mutating input")
        } catch let err as WarmGuestError {
            #expect(err.code == .outcomeUnknown)
            #expect(err.mutating)
        }
        let inputCount = server.receivedMethods.withLock { $0.filter { $0 == "input" }.count }
        #expect(inputCount == 1)
        #expect(pool.status().outcomeUnknownCount == 1)
    }

    @Test("MacOSGuestDaemonClient supports persistent stdio JSON-RPC child process")
    func macOSStdioRoundTrip() throws {
        let script = """
        while IFS= read -r line; do
          id=$(echo "$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
          printf '{"jsonrpc":"2.0","id":%s,"result":{"ok":true,"pong":true}}\\n' "$id"
        done
        """
        let client = try MacOSGuestDaemonClient.connect(
            mode: .stdio(command: RuntimeCommandSpec(executable: "/bin/sh", arguments: ["-c", script])),
            timeout: 5.0
        )
        defer { client.close() }
        let r1 = try client.ping()
        let r2 = try client.ping()
        #expect(r1.id == 1)
        #expect(r2.id == 2)
        #expect(client.requestCount == 2)
    }

    @Test("DesktopObservationDriver routes macOS warm guestSocket fast path and falls back cleanly when missing")
    func desktopDriverMacOSWarmFastPathAndFallback() throws {
        let server = try MockSocketHarness { _, _, method, obj, fd in
            let id = obj["id"] ?? 0
            if method == "capture" {
                MockSocketHarness.writeJSON(fd, ["jsonrpc": "2.0", "id": id, "result": ["ok": true, "base64": Self.samplePNG.base64EncodedString()]])
            } else if method == "ax-tree" {
                MockSocketHarness.writeJSON(fd, ["jsonrpc": "2.0", "id": id, "result": ["ok": true, "tree": ["automationId": "w1", "name": "WarmWin", "controlType": "AXWindow", "bounds": ["x": 0, "y": 0, "width": 500, "height": 400], "isEnabled": true, "hasKeyboardFocus": true, "children": []]]])
            }
            return true
        }
        defer { server.stop() }

        let pool = MacOSGuestDaemonPool()
        final class FallbackExec: RuntimeCommandExecutor, Sendable {
            let counter = Mutex(0)
            func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                counter.withLock { $0 += 1 }
                return RuntimeCommandOutput(exitCode: 0, stdout: WarmGuestHelpersTests.samplePNG)
            }
        }
        let exec = FallbackExec()
        let driver = DesktopObservationDriver(executor: exec, macOSWarmPool: pool)
        let warmSession = LiveSession(
            sessionId: "mac-warm",
            platform: .macos,
            device: "faber-macos",
            posture: .desktop,
            host: "local",
            status: "running",
            startedAt: "2026-12-23T00:00:00Z",
            metadata: ["vmName": "faber-macos", "guestSocket": server.socketPath]
        )
        let frame = try driver.frame(warmSession)
        #expect(frame.png == Self.samplePNG)
        let tree = try driver.tree(warmSession)
        #expect(tree.first?.name == "WarmWin")
        #expect(exec.counter.withLock { $0 } == 0)
        #expect(pool.status().hits == 1)

        // Missing socket falls back cleanly to one-shot executor for reads.
        let missingSession = LiveSession(
            sessionId: "mac-miss",
            platform: .macos,
            device: "faber-macos",
            posture: .desktop,
            host: "local",
            status: "running",
            startedAt: "2026-12-23T00:00:00Z",
            metadata: ["vmName": "faber-macos", "guestSocket": "/tmp/does-not-exist-\(UUID().uuidString).sock"]
        )
        let fallbackFrame = try driver.frame(missingSession)
        #expect(fallbackFrame.png == Self.samplePNG)
        #expect(exec.counter.withLock { $0 } == 1)
        #expect(pool.status().fallbacks == 1)
    }

    // MARK: Windows Persistent Pipe & Loopback TCP

    @Test("WindowsAgentPipePool reuses loopback TCP socket, refuses non-loopback hosts, and protects mutating tap")
    func windowsLoopbackReuseIsolationAndOutcomeUnknown() throws {
        // Non-loopback host MUST fail closed (RFC 5737 TEST-NET-1).
        do {
            _ = try WindowsAgentPipeClient.connect(endpoint: .tcpLoopback(host: "203.0.113.50", port: 5050))
            Issue.record("Expected HOST_ISOLATION_REFUSED for non-loopback Windows TCP host")
        } catch let err as WarmGuestError {
            #expect(err.code == .hostIsolationRefused)
        }
        // Invalid pipe paths MUST fail closed.
        #expect(throws: WarmGuestError.self) {
            _ = try WindowsAgentEndpoint.validatePipePath("\\\\.\\pipe\\..\\evil")
        }
        #expect(try WindowsAgentEndpoint.validatePipePath("\\\\.\\pipe\\faber-win-1") == "\\\\.\\pipe\\faber-win-1")

        let server = try MockLoopbackTCPHarness { _, _, method, obj, fd in
            let id = obj["id"] ?? 0
            if method == "tap" {
                return false // Drop after receiving mutating tap
            }
            if method == "ping" {
                MockSocketHarness.writeJSON(fd, ["jsonrpc": "2.0", "id": id, "result": ["ok": true, "agentVersion": "1.0.0"]])
            } else if method == "health" {
                MockSocketHarness.writeJSON(fd, ["jsonrpc": "2.0", "id": id, "result": ["ok": true, "dpiScale": 1.5, "theme": "dark"]])
            }
            return true
        }
        defer { server.stop() }

        let pool = WindowsAgentPipePool()
        let ep = WindowsAgentEndpoint.tcpLoopback(host: "127.0.0.1", port: server.port)
        let r1 = try pool.call(endpoint: ep, method: "health")
        #expect(!r1.reused)
        let r2 = try pool.call(endpoint: ep, method: "ping")
        #expect(r2.reused)
        #expect(server.acceptCount.withLock { $0 } == 1)

        let ping = pool.ping(endpoint: ep)
        #expect(ping.ok)
        #expect(ping.protocolVersion == "1.0.0")
        #expect(ping.reusedConnection)

        do {
            _ = try pool.call(endpoint: ep, method: "tap", params: ["x": .init(.int(10)), "y": .init(.int(20))], mutating: true)
            Issue.record("Expected OUTCOME_UNKNOWN on dropped Windows tap")
        } catch let err as WarmGuestError {
            #expect(err.code == .outcomeUnknown)
            #expect(err.mutating)
        }
        #expect(server.receivedMethods.withLock { $0.filter { $0 == "tap" }.count } == 1)
        #expect(pool.status().outcomeUnknownCount == 1)
        _ = pool.drain()
    }

    @Test("WindowsAgentPipeClient handles Unix-socket-backed pipe forwarding and timeout recovery")
    func windowsPipeTimeoutAndDisconnect() throws {
        let server = try MockSocketHarness { _, _, method, obj, fd in
            if method == "slow" {
                Thread.sleep(forTimeInterval: 0.4)
                MockSocketHarness.writeJSON(fd, ["jsonrpc": "2.0", "id": obj["id"] ?? 0, "result": ["ok": true]])
                return true
            }
            MockSocketHarness.writeJSON(fd, ["jsonrpc": "2.0", "id": obj["id"] ?? 0, "result": ["ok": true, "agentVersion": "1.0.0"]])
            return true
        }
        defer { server.stop() }

        let client = try WindowsAgentPipeClient.connect(endpoint: .namedPipe(path: server.socketPath), timeout: 1.0)
        defer { client.close() }
        let okResp = try client.call(method: "ping")
        #expect(okResp.result?.objectValue?["ok"]?.boolValue == true)

        do {
            _ = try client.call(method: "slow", timeout: 0.1, mutating: false)
            Issue.record("Expected TIMEOUT on slow read")
        } catch let err as WarmGuestError {
            #expect(err.code == .timeout)
        }
    }

    // MARK: Multiplexed adb / hdc Shell Pool

    @Test("MobileShellPool multiplexes Android and HarmonyOS shells with byte-exact output, spoof resistance, and exit codes")
    func mobileShellMultiplexAndSpoofResistance() throws {
        let pool = MobileShellPool()
        let androidTarget = try MobileShellTarget(
            platform: .android,
            device: "emulator-5554",
            customCommand: RuntimeCommandSpec(executable: "/bin/sh", arguments: [])
        )
        let harmonyTarget = try MobileShellTarget(
            platform: .harmony,
            device: "127.0.0.1:12345",
            customCommand: RuntimeCommandSpec(executable: "/bin/sh", arguments: [])
        )
        defer { _ = pool.drain() }

        let r1 = try pool.execute(target: androidTarget, command: "printf 'no-newline'")
        let pid1 = pool.currentPID(for: androidTarget)
        #expect(r1.exitCode == 0)
        #expect(r1.stdoutString == "no-newline")
        #expect(!r1.reusedSession)

        let r2 = try pool.execute(target: androidTarget, command: "echo with-newline")
        let pid2 = pool.currentPID(for: androidTarget)
        #expect(r2.exitCode == 0)
        #expect(r2.stdoutString == "with-newline\n")
        #expect(r2.reusedSession)
        #expect(pid1 != nil && pid1 == pid2)

        // Spoofed sentinel must NOT terminate framing early.
        let r3 = try pool.execute(target: androidTarget, command: "echo '__FABER_END_deadbeef_1_0__'; echo 'after-spoof'")
        #expect(r3.exitCode == 0)
        #expect(r3.stdoutString.contains("after-spoof"))

        // Non-zero exit code propagates accurately.
        let r4 = try pool.execute(target: androidTarget, command: "echo failing; exit 42")
        #expect(r4.exitCode == 42)
        #expect(r4.stdoutString == "failing\n")

        // HarmonyOS ping reuses its own multiplexed shell.
        let hp1 = pool.ping(target: harmonyTarget)
        let hp2 = pool.ping(target: harmonyTarget)
        #expect(hp1.ok && !hp1.reusedConnection)
        #expect(hp2.ok && hp2.reusedConnection)

        let androidStatus = pool.status(platform: .android)
        #expect(androidStatus.misses == 1)
        #expect(androidStatus.hits == 3)
        #expect(androidStatus.pooledConnections == 1)
        #expect(pool.drain(platform: .android) == 1)
        if let pid1 {
            Thread.sleep(forTimeInterval: 0.05)
            #expect(kill(pid1, 0) != 0)
        }
        #expect(pool.status(platform: .harmony).pooledConnections == 1)
    }

    @Test("MobileShellPool enforces deterministic timeout and raises OUTCOME_UNKNOWN on hung mutating command")
    func mobileShellTimeoutAndOutcomeUnknown() throws {
        let pool = MobileShellPool()
        let target = try MobileShellTarget(
            platform: .android,
            device: "emulator-5556",
            customCommand: RuntimeCommandSpec(executable: "/bin/sh", arguments: [])
        )
        defer { _ = pool.drain() }

        let first = try pool.execute(target: target, command: "echo warm")
        #expect(first.exitCode == 0)
        let oldPID = pool.currentPID(for: target)

        do {
            _ = try pool.execute(target: target, command: "sleep 5", timeout: 0.15, mutating: false)
            Issue.record("Expected TIMEOUT on hung read command")
        } catch let err as WarmGuestError {
            #expect(err.code == .timeout)
        }
        if let oldPID {
            Thread.sleep(forTimeInterval: 0.05)
            #expect(kill(oldPID, 0) != 0)
        }

        // Mutating hang raises OUTCOME_UNKNOWN and poisons session (no retry).
        do {
            _ = try pool.execute(target: target, command: "sleep 5", timeout: 0.15, mutating: true)
            Issue.record("Expected OUTCOME_UNKNOWN on hung mutating command")
        } catch let err as WarmGuestError {
            #expect(err.code == .outcomeUnknown)
            #expect(err.mutating)
        }
        #expect(pool.status(platform: .android).outcomeUnknownCount == 1)
    }

    @Test("WarmGuestHelperRegistry aggregates status and drains scoped platforms")
    func registryAggregationAndDrain() throws {
        let macPool = MacOSGuestDaemonPool()
        let winPool = WindowsAgentPipePool()
        let mobPool = MobileShellPool()
        let registry = WarmGuestHelperRegistry(macOSPool: macPool, windowsPool: winPool, mobilePool: mobPool)

        let report = registry.report()
        #expect(report.ok)
        #expect(report.protocolVersion == "json-rpc-2.0")
        #expect(report.isolationPolicy == "local-first-no-host-hijack")
        #expect(report.helpers.map(\.platform) == [.macos, .windows, .android, .harmony])

        let filtered = registry.report(platform: .windows)
        #expect(filtered.helpers.count == 1)
        #expect(filtered.helpers.first?.platform == .windows)

        let drained = registry.drain(platform: .android)
        #expect(drained.drainedPlatforms == [.android])
    }
}
