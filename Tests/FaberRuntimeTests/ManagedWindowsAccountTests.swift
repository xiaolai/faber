import Foundation
import Synchronization
import Testing
@testable import FaberRuntime

@Suite("Managed Windows tools retain their guest endpoint")
struct ManagedWindowsAccountTests {
    private func session(_ user: String?, host: String = "127.0.0.1:2255", port: String = "2255",
                         pid: String = "321", proxy: String? = nil) -> LiveSession {
        var metadata = ["transport": "qemu-rfb", "vmName": "test-vm", "vmPID": pid, "port": port]
        metadata["currentURL"] = "demo://home"
        metadata["sshUser"] = user
        metadata["proxyJump"] = proxy
        return LiveSession(sessionId: "win", platform: .windows, device: "test-vm", posture: .desktop,
                           host: host, status: "running", startedAt: "", metadata: metadata)
    }

    private func navigate(_ live: LiveSession, executor: MockCommandExecutor) throws {
        let route = RouteDefinition(id: "home", title: "Home", group: "Main",
                                    deepLink: "demo://home", fixtures: [], platforms: [.windows])
        _ = try WindowsLiveAdapter(executor: executor).navigate(route: route, deepLink: "demo://home",
                                                              fixture: nil, theme: nil, session: live)
    }

    @Test func configurationAndLegacyDecoding() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = FaberPaths.vmPlatformDirectory(.windows, vmRoot: root)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = directory.appendingPathComponent("sample.json")
        for user in [nil, "guest.qa-2", "", "bad@host"] as [String?] {
            let config = LocalWindowsVMConfig(vmName: "sample", diskImagePath: "disk", sshPort: 2255, sshUser: user)
            try JSONEncoder().encode(config).write(to: file)
            if user == nil || user == "guest.qa-2" {
                let loaded = try LocalWindowsVMConfig.load(name: "sample", root: root)
                #expect(loaded == config)
                let endpoint = try loaded.toolsEndpoint()
                #expect(endpoint.port == 2255 && endpoint.proxyJump == nil)
                #expect(endpoint.host == (user == nil ? "127.0.0.1" : "guest.qa-2@127.0.0.1"))
            } else {
                #expect(throws: LiveRuntimeError.self) { try LocalWindowsVMConfig.load(name: "sample", root: root) }
            }
        }
    }

    @Test func directAndInspectorCommands() throws {
        for user in [nil, "guest.qa-2"] as [String?] {
            let live = session(user)
            let executor = MockCommandExecutor { _ in .init(exitCode: 0) }
            try navigate(live, executor: executor)
            _ = try DesktopObservationDriver(executor: executor).logs(live)
            #expect(executor.executedSpecs.count == 2)
            for spec in executor.executedSpecs {
                #expect(spec.arguments.contains(user == nil ? "127.0.0.1" : "guest.qa-2@127.0.0.1"))
                #expect(spec.arguments.contains("2255"))
            }
            #expect(live.host == "127.0.0.1:2255")
        }
    }

    @Test func rejectBeforeDispatch() throws {
        let executor = MockCommandExecutor { _ in .init(exitCode: 0) }
        let malformed = ["", " user", "user ", "-o", "user@other", "user:22", "user\n", "a\u{0}b",
                         "user/path", String(repeating: "x", count: 119)]
        for live in malformed.map({ session($0) }) + [
            session("guest", host: "example.invalid:2255"), session("guest", port: "2256"),
            session("guest", pid: "0"), session("guest", proxy: "jump")] {
            #expect(throws: LiveRuntimeError.self) { try navigate(live, executor: executor) }
            #expect(throws: LiveRuntimeError.self) { try DesktopObservationDriver(executor: executor).logs(live) }
        }
        #expect(executor.executedSpecs.isEmpty)
    }

    private final class FailingGuest: RuntimeCommandExecutor, Sendable {
        let calls = Mutex(0)
        let throwAt: Int
        let cancel: Bool
        init(throwAt: Int, cancel: Bool) {
            self.throwAt = throwAt
            self.cancel = cancel
        }

        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            let index = calls.withLock { $0 += 1; return $0 }
            if index == throwAt {
                if cancel { throw CancellationError() }
                throw LiveRuntimeError.ioFailed("private " + spec.displayString)
            }
            return .init(exitCode: Int32(index + 2), stdoutString: "", stderrString: "private " + spec.displayString)
        }
    }

    @Test func desktopFailuresNeverEchoLaunchDetails() throws {
        for throwAt in [0, 1] {
            let guest = FailingGuest(throwAt: throwAt, cancel: false)
            do {
                _ = try DesktopObservationDriver(executor: guest).logs(session("guest.qa"))
                Issue.record("Expected inspection failure")
            } catch LiveRuntimeError.ioFailed(let detail) {
                let safe = !detail.contains("private") && !detail.contains("guest.qa")
                #expect(safe)
                if throwAt == 0 { #expect(detail.contains("exit 3")) }
            }
        }
        let cancelled = FailingGuest(throwAt: 1, cancel: true)
        #expect(throws: CancellationError.self) {
            try DesktopObservationDriver(executor: cancelled).logs(session("guest.qa"))
        }
    }

    @Test func captureRetriesOnlyGuestExits() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        for (index, cancel) in [(0, false), (1, false), (2, false), (1, true), (2, true)] {
            let guest = FailingGuest(throwAt: index, cancel: cancel)
            do {
                _ = try WindowsLiveAdapter(executor: guest, activationSettleMilliseconds: 0)
                    .capture(outputPath: path, session: session("guest.qa"))
                Issue.record("Expected capture failure")
            } catch is CancellationError {
                #expect(cancel)
            } catch LiveRuntimeError.ioFailed(let detail) {
                #expect(!cancel && index > 0)
                #expect(detail == "Could not execute Windows guest agent. Check the guest connection and agent.")
            } catch LiveRuntimeError.commandFailed(let command, let code, _) {
                #expect(index == 0 && code == 3 && command == "Windows guest agent")
            }
            #expect(guest.calls.withLock { $0 } == (index == 1 ? 1 : 2))
        }
    }

    @Test func managedSessionRejectsIdentityOverrides() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LiveSessionStore(sessionsFileURL: root.appendingPathComponent("sessions.json"), runnerRegistry: .init())
        let live = session("guest.qa")
        try store.mutateSessions { _ in [live] }
        for (host, device, port) in [(nil, "other", nil), ("127.0.0.1", nil, 2255), (nil, nil, 2222)] as [(String?, String?, Int?)] {
            #expect(throws: LiveRuntimeError.self) {
                try store.effectiveSession(for: .windows, sessionId: live.sessionId, host: host, device: device, port: port)
            }
        }
        #expect(try store.readActiveSessions() == [live])
    }
}
