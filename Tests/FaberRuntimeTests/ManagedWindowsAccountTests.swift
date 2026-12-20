import Foundation
import Testing
@testable import FaberRuntime

@Suite("Managed Windows tools retain their guest endpoint")
struct ManagedWindowsAccountTests {
    private func session(_ user: String?, host: String = "127.0.0.1:2255", port: String = "2255",
                         pid: String = "321", proxy: String? = nil) -> LiveSession {
        var metadata = ["transport": "qemu-rfb", "vmName": "test-vm", "vmPID": pid, "port": port]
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
}
