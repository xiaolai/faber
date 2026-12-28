import Foundation
import FaberProtocol
import Synchronization
import Testing
@testable import FaberDaemonCore

@Suite("Daemon client and RPC dispatch", .serialized)
struct DaemonServiceTests {
    let root = URL(fileURLWithPath: "/tmp/faberd-\(UUID().uuidString)")
    var paths: DaemonPaths { DaemonPaths(rootURL: root) }

    @Test("Health-checked startup, same-platform isolation, restart and selective shutdown")
    func lifecycle() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let service = try FaberDaemonService(paths: paths)
        defer { service.stop() }
        let client = FaberDaemonClient(paths: paths, timeout: 10, launch: { try service.start() })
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
        var expectedPhone = try JSONValue(encoding: phone)
        if case .object(var fields) = expectedPhone {
            fields["host"] = .string("local")
            expectedPhone = .object(fields)
        }
        #expect(try client.call("session.list", params: filter) == .object(["sessions": .array([expectedPhone])]))
        let stop: JSONValue = .object(["session": .string(desktop.session)])
        #expect(try client.call("session.stop", params: stop) == .object([
            "ok": .bool(true), "verifiedDead": .bool(false), "detached": .bool(true)
        ]))
        #expect(try client.call("session.list") == client.call("session.list", params: filter))
        service.stop()
        let reopened = try FaberDaemonService(paths: paths)
        try reopened.start()
        defer { reopened.stop() }
        struct List: Decodable { let sessions: [SQLiteLedger.Session] }
        let restored = try client.call("session.list").decode(List.self).sessions
        #expect(restored.map(\.session) == [phone.session])
        #expect(restored.first?.epoch == phone.epoch + 1)
        let contender = try FaberDaemonService(paths: paths)
        #expect(throws: POSIXError.self) { try contender.start() }
        #expect(try client.call("session.list").decode(List.self).sessions == restored)
        #expect(throws: JSONRPCError.self) { try client.call("session.stop", params: stop) }
        #expect(throws: JSONRPCError.self) { try client.call("session.start", params: .object([:])) }
        #expect(throws: JSONRPCError.self) { try client.call("nonexistent") }
    }

    @Test("Unsupported target settings fail before epoch invalidation, and default settings stay unverified")
    func settingsPreflight() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
        let session = try router.handle("session.start", .object([
            "targetId": .string("webPhone"), "platform": .string("web"),
            "baseURL": .string("https://example.invalid")
        ])).decode(Session.self)
        let defaults: [String: JSONValue] = [
            "session": .string(session.session), "routeId": .string("/home"), "theme": .string("light"),
            "contrast": .string("normal"), "textScale": .integer(1), "locale": .string("en-US")
        ]
        let runtime = RuntimeSessions(paths: paths)
        let plan = try runtime.prepareTarget(defaults, session: session)
        #expect(plan.unverifiedSettings == ["contrast", "textScale", "locale"])
        var fixture = defaults
        fixture["fixture"] = .string("populated")
        #expect(try runtime.prepareTarget(fixture, session: session).unverifiedSettings.contains("fixture"))
        for (name, value) in ["contrast": JSONValue.string("increased"), "textScale": .number(1.5),
                              "locale": .string("zh-CN")] {
            var fields = defaults
            fields[name] = value
            #expect(throws: JSONRPCError.self) { try router.handle("target.set", .object(fields)) }
        }
        #expect(try router.ledger.sessions() == [session])
    }

    @Test("A lost reply after sending an action never triggers startup or a replay")
    func noRetry() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let count = Mutex(0)
        let dispatched = DispatchSemaphore(value: 0)
        let releaseReply = DispatchSemaphore(value: 0)
        let server = DaemonServer(controlURL: paths.controlURL, mediaURL: paths.mediaURL) { _, _ in
            count.withLock { $0 += 1 }
            dispatched.signal()
            _ = releaseReply.wait(timeout: .now() + 5)
            return .null
        }
        try server.start()
        defer { releaseReply.signal(); server.stop() }
        let client = FaberDaemonClient(paths: paths, timeout: 0.1, launch: { Issue.record("relaunch after dispatch") })
        do {
            _ = try client.call("act", params: .object(["actionId": .string("a1")]))
            Issue.record("Expected lost reply")
        } catch let failure as AgentFailure {
            #expect(failure.actionId == "a1")
            #expect(failure.code == .outcomeUnknown)
            #expect(failure.retry == .never)
        }
        try #require(dispatched.wait(timeout: .now() + 3) == .success)
        #expect(count.withLock { $0 } == 1)
    }

    @Test("Default socket keeps on-demand launch semantics and a custom socket stays isolated")
    func daemonPaths() {
        let defaults = DaemonPaths.standard
        #expect(DaemonPaths.fromEnvironment([:]) == defaults)
        #expect(DaemonPaths.fromEnvironment(["FABER_CONTROL_SOCK": defaults.controlURL.path]) == defaults)
        let other = root.appendingPathComponent("other.sock")
        let custom = DaemonPaths.fromEnvironment(["FABER_CONTROL_SOCK": other.path])
        #expect(custom != defaults)
        #expect(custom.controlURL == other.standardizedFileURL)
    }

    @Test("Packaged LaunchAgent matches the on-demand job")
    func agentTemplate() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let template = repo.appendingPathComponent("packaging/review.faber.daemon.plist")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: template), format: nil)
        let job = try #require(plist as? NSDictionary)
        #expect(job == DaemonLaunchAgent.job(executable: "__FABERD_PATH__", logsDirectoryPath: "__FABER_LOGS_DIR__") as NSDictionary)
    }

    @Test("Legacy LaunchAgent cleanup unloads and removes com.lixiaolai.faber.daemon plists")
    func legacyAgentCleanup() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("faber-legacy-agent-\(UUID().uuidString)", isDirectory: true)
        let daemonDir = tmp.appendingPathComponent("daemon", isDirectory: true)
        let launchAgentsDir = tmp.appendingPathComponent("LaunchAgents", isDirectory: true)
        try fm.createDirectory(at: daemonDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: launchAgentsDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let legacyDaemonPlist = daemonDir.appendingPathComponent("com.lixiaolai.faber.daemon.plist")
        let legacyUserPlist = launchAgentsDir.appendingPathComponent("com.lixiaolai.faber.daemon.plist")
        let currentDaemonPlist = daemonDir.appendingPathComponent("review.faber.daemon.plist")
        try Data("legacy".utf8).write(to: legacyDaemonPlist)
        try Data("legacy-user".utf8).write(to: legacyUserPlist)
        try Data("current".utf8).write(to: currentDaemonPlist)

        var recordedCommands: [[String]] = []
        DaemonLaunchAgent.cleanupLegacyAgents(
            domain: "gui/501",
            daemonDirectory: daemonDir,
            userLaunchAgentsDirectory: launchAgentsDir,
            runLaunchctl: { args in
                recordedCommands.append(args)
                return true
            }
        )

        #expect(recordedCommands == [["bootout", "gui/501/com.lixiaolai.faber.daemon"]])
        #expect(!fm.fileExists(atPath: legacyDaemonPlist.path))
        #expect(!fm.fileExists(atPath: legacyUserPlist.path))
        #expect(fm.fileExists(atPath: currentDaemonPlist.path))
    }
}
