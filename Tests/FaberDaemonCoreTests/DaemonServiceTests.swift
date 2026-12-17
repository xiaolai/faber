#if !FABER_APP_STORE
import Foundation
import FaberProtocol
import Synchronization
import Testing
@testable import FaberDaemonCore

@Suite("Daemon client and RPC dispatch")
struct DaemonServiceTests {
    let root = URL(fileURLWithPath: "/tmp/faberd-\(UUID().uuidString)")
    var paths: DaemonPaths { DaemonPaths(rootURL: root) }

    @Test("Health-checked startup, same-platform isolation, restart and selective shutdown")
    func lifecycle() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let service = try FaberDaemonService(paths: paths)
        defer { service.stop() }
        let client = FaberDaemonClient(paths: paths, timeout: 2, launch: { try service.start() })
        try client.ensureDaemonRunning()
        try client.ensureDaemonRunning()
        let health = try client.call("daemon.health")
        guard case .object(let fields) = health else { throw POSIXError(.EPROTO) }
        #expect(fields["pid"] == .integer(Int64(getpid())))
        #expect(fields["sessionsCount"] == .integer(0))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("state/faber.db").path))

        func open(_ target: String) throws -> SQLiteLedger.Session {
            try client.call("session.start", params: .object([
                "targetId": .string(target), "platform": .string("web"),
                "posture": .string(target == "webPhone" ? "phone" : "desktop")
            ])).decode(SQLiteLedger.Session.self)
        }
        let desktop = try open("webDesktop")
        let phone = try open("webPhone")
        #expect(phone.session != desktop.session)
        let filter: JSONValue = .object(["targetId": .string("webPhone")])
        #expect(try client.call("session.list", params: filter) == .object(["sessions": .array([try JSONValue(encoding: phone)])]))
        let stop: JSONValue = .object(["session": .string(desktop.session)])
        #expect(try client.call("session.stop", params: stop) == .object(["ok": .bool(true), "verifiedDead": .bool(true)]))
        #expect(try client.call("session.list") == client.call("session.list", params: filter))
        service.stop()
        let reopened = try FaberDaemonService(paths: paths)
        try reopened.start()
        defer { reopened.stop() }
        #expect(try client.call("session.list") == .object(["sessions": .array([try JSONValue(encoding: phone)])]))
        #expect(throws: JSONRPCError.self) { try client.call("session.stop", params: stop) }
        #expect(throws: JSONRPCError.self) { try client.call("session.start", params: .object([:])) }
        #expect(throws: JSONRPCError.self) { try client.call("nonexistent") }
    }

    @Test("A lost reply after sending an action never triggers startup or a replay")
    func noRetry() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let count = Mutex(0)
        let server = DaemonServer(controlURL: paths.controlURL, mediaURL: paths.mediaURL) { _, _ in
            count.withLock { $0 += 1 }
            Thread.sleep(forTimeInterval: 0.4)
            return .null
        }
        try server.start()
        defer { server.stop() }
        let client = FaberDaemonClient(paths: paths, timeout: 0.1, launch: { Issue.record("relaunch after dispatch") })
        do {
            _ = try client.call("act", params: .object(["actionId": .string("a1")]))
            Issue.record("Expected lost reply")
        } catch let failure as AgentFailure {
            #expect(failure.actionId == "a1")
            #expect(failure.code == .outcomeUnknown)
            #expect(failure.retry == .never)
        }
        #expect(count.withLock { $0 } == 1)
    }

    @Test("Packaged LaunchAgent matches the on-demand job")
    func agentTemplate() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let template = repo.appendingPathComponent("packaging/com.lixiaolai.faber.daemon.plist")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: template), format: nil)
        let job = try #require(plist as? NSDictionary)
        #expect(job == DaemonLaunchAgent.job(executable: "__FABERD_PATH__") as NSDictionary)
    }
}
#endif
