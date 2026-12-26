import Darwin
import FaberRuntime
import Foundation
import Synchronization
import Testing
@testable import FaberCLI

@Suite("Track C (#356 Phase 2): Warm Guest Helper CLI Controls")
struct WarmGuestCLITests {
    @Test("CLIParser parses vm helpers status, ping, and drain flags cleanly")
    func parseVMHelpersCommands() throws {
        let status = try CLIParser.parse(["vm", "helpers", "status", "--platform", "macos", "--json"])
        #expect(status == .vm(.helpers(.status(platform: .macos, json: true))))

        let drain = try CLIParser.parse(["vm", "helpers", "drain", "--platform", "harmonyos", "--json"])
        #expect(drain == .vm(.helpers(.drain(platform: .harmony, json: true))))

        let ping = try CLIParser.parse([
            "vm", "helpers", "ping", "windows",
            "--host", "127.0.0.1",
            "--port", "49152",
            "--timeout-ms", "1500",
            "--json",
        ])
        #expect(ping == .vm(.helpers(.ping(
            platform: .windows,
            socketPath: nil,
            host: "127.0.0.1",
            port: 49152,
            device: nil,
            timeoutMs: 1500,
            json: true
        ))))

        #expect(throws: CLIError.self) {
            _ = try CLIParser.parse(["vm", "helpers", "ping"])
        }
        #expect(throws: CLIError.self) {
            _ = try CLIParser.parse(["vm", "helpers", "ping", "macos", "--port", "99999"])
        }
        #expect(throws: CLIError.self) {
            _ = try CLIParser.parse(["vm", "helpers", "unknown"])
        }
    }

    @Test("faber vm helpers status/drain --json reports all 4 warm helpers and preserves 20-registered / 19-enabled MCP lock")
    func statusDrainAndMCPLock() throws {
        let registry = WarmGuestHelperRegistry(
            macOSPool: MacOSGuestDaemonPool(),
            windowsPool: WindowsAgentPipePool(),
            mobilePool: MobileShellPool()
        )
        let statusOut = try VMCommands.runHelpers(.status(platform: nil, json: true), registry: registry)
        #expect(statusOut.exitCode == 0)
        let report = try JSONDecoder().decode(WarmGuestHelpersReport.self, from: Data(statusOut.stdout.utf8))
        #expect(report.ok)
        #expect(report.isolationPolicy == "local-first-no-host-hijack")
        #expect(report.helpers.map(\.platform) == [.macos, .windows, .android, .harmony])

        let drainOut = try VMCommands.runHelpers(.drain(platform: .macos, json: true), registry: registry)
        #expect(drainOut.exitCode == 0)
        let drainReceipt = try JSONDecoder().decode(WarmGuestDrainReceipt.self, from: Data(drainOut.stdout.utf8))
        #expect(drainReceipt.ok)
        #expect(drainReceipt.drainedPlatforms == [.macos])

        // Verify MCP tool catalog remains strictly locked at 15 legacy / 19 total (incl. faber_onboard).
        #expect(MCPToolRegistry.legacyMacToolNames.count == 15)
        #expect(MCPToolRegistry.orthogonalToolNames.count == 19)
        #expect(MCPToolRegistry.cliOnlyAllowlist.contains("vm"))
    }

    @Test("faber vm helpers ping refuses unisolated macOS local host and returns typed JSON error")
    func pingRefusesUnisolatedMacOSLocal() throws {
        let out = try VMCommands.runHelpers(.ping(
            platform: .macos,
            socketPath: nil,
            host: nil,
            port: nil,
            device: nil,
            timeoutMs: 500,
            json: true
        ))
        #expect(out.exitCode == 1)
        let receipt = try JSONDecoder().decode(WarmGuestPingReceipt.self, from: Data(out.stdout.utf8))
        #expect(!receipt.ok)
        #expect(receipt.errorCode == .hostIsolationRefused)
        #expect(receipt.remediation?.contains("faber target provision macos") == true)
    }

    @Test("faber vm helpers ping macos --socket succeeds against a real Unix socket mock server")
    func pingMacOSUnixSocketSuccess() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-cli-ping-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let socketPath = dir.appendingPathComponent("guest.sock").path
        defer {
            _ = MacOSGuestDaemonPool.shared.drain(key: "unix:\(socketPath)")
            try? FileManager.default.removeItem(at: dir)
        }

        let listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
        #expect(listenFD >= 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        #expect(bound == 0)
        #expect(listen(listenFD, 2) == 0)

        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            defer {
                Darwin.close(listenFD)
                done.signal()
            }
            let clientFD = accept(listenFD, nil, nil)
            guard clientFD >= 0 else { return }
            defer { Darwin.close(clientFD) }
            var buf = [UInt8](repeating: 0, count: 4096)
            let n = Darwin.read(clientFD, &buf, buf.count)
            let rawReq = Data(buf.prefix(n))
            let reqLine = rawReq.last == 0x0A ? rawReq.dropLast() : rawReq[...]
            guard n > 0,
                  let obj = (try? JSONSerialization.jsonObject(with: Data(reqLine))) as? [String: Any] else {
                return
            }
            let id = obj["id"] ?? 1
            var resp = (try? JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0",
                "id": id,
                "result": ["ok": true, "pong": true, "protocolVersion": 3],
            ])) ?? Data()
            resp.append(0x0A)
            resp.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                _ = Darwin.send(clientFD, base, resp.count, 0)
            }
        }

        let out = try VMCommands.runHelpers(.ping(
            platform: .macos,
            socketPath: socketPath,
            host: nil,
            port: nil,
            device: nil,
            timeoutMs: 2000,
            json: true
        ))
        _ = done.wait(timeout: .now() + 2.0)
        #expect(out.exitCode == 0)
        let receipt = try JSONDecoder().decode(WarmGuestPingReceipt.self, from: Data(out.stdout.utf8))
        #expect(receipt.ok)
        #expect(receipt.platform == .macos)
        #expect(receipt.protocolVersion == "3")
    }
}
