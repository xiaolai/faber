import Darwin
import Foundation
import Testing
import FaberProtocol
@testable import FaberRuntime
#if !FABER_APP_STORE
@testable import FaberDaemonCore
#endif

@Suite("Runtime isolation and verified outcomes")
struct RuntimeRegressionTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private struct StubExecutor: RuntimeCommandExecutor {
        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            if spec.executable == "adb" {
                if spec.arguments == ["devices"] {
                    return .init(exitCode: 0, stdoutString: "List of devices attached\nemulator-5554 device\nemulator-5556 device\n")
                }
                if spec.arguments.last == "print-state" { return .init(exitCode: 0, stdoutString: "2") }
                if spec.arguments.last == "sys.boot_completed" { return .init(exitCode: 0, stdoutString: "1") }
                if spec.arguments.last == "name" { return .init(exitCode: 0, stdoutString: "Fold\nOK\n") }
            }
            if spec.executable == "adb", spec.arguments.contains("screencap") {
                return RuntimeCommandOutput(exitCode: 0, stdout: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!)
            }
            return RuntimeCommandOutput(exitCode: spec.executable == "adb" ? 0 : 1)
        }
    }

    @Test("An expected destination or unchanged posture cannot prove a route")
    func unobservedRoute() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = LiveSessionManager(
            executor: StubExecutor(), sessionsFileURL: root.appendingPathComponent("sessions.json"),
            liveWallStateURL: root.appendingPathComponent("wall.json")
        )
        let starter = RouteManifest.starter(app: "Sample", deepLinkScheme: "sample")
        let manifest = RouteManifest(
            app: starter.app, deepLinkScheme: "sample", routes: starter.routes,
            flows: [
                RouteFlow(id: "tap", title: "Open", steps: [
                    RouteFlowStep(fromRoute: "home", action: RouteFlowAction(kind: .tap, x: 1, y: 1),
                                  toRoute: "settings", assertions: ["route == settings"])
                ]),
                RouteFlow(id: "stay", title: "Resize", steps: [
                    RouteFlowStep(fromRoute: "home", action: RouteFlowAction(kind: .posture, posture: .unfolded),
                                  toRoute: "home", assertions: ["currentRoute == home"])
                ]),
            ]
        )
        for flow in ["tap", "stay"] {
            let report = try manager.runFlow(manifest: manifest, flowId: flow, platform: .android, outputDirectory: root)
            #expect(!report.ok)
            let step = try #require(report.steps.first)
            #expect(step.assertionResults?.first?.passed == false)
            #expect(step.effect == "unverified")
            #expect(step.detail.contains("unverified"))
        }
        let verified = try manager.runFlow(
            manifest: manifest, flowId: "tap", platform: .android, outputDirectory: root,
            assertionFacts: ["observedRoute": "settings"]
        )
        #expect(verified.ok)
        let contradicted = try manager.runFlow(
            manifest: manifest, flowId: "tap", platform: .android, outputDirectory: root,
            assertionFacts: ["observedRoute": "home"]
        )
        #expect(!contradicted.ok)
    }

    @Test("Desktop and phone sessions on the same platform stay addressable by id")
    func samePlatformSessions() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let web = WebLiveAdapter(executor: StubExecutor(), daemonDirectory: root, usePersistentDaemon: false)
        let manager = LiveSessionManager(
            executor: StubExecutor(), sessionsFileURL: root.appendingPathComponent("sessions.json"),
            customAdapters: [.web: web], liveWallStateURL: root.appendingPathComponent("wall.json")
        )
        let desktop = try manager.start(platform: .web, options: .init(posture: .desktop), targetId: "webDesktop")
        let phone = try manager.start(platform: .web, options: .init(posture: .phone), targetId: "webPhone")
        #expect(desktop.sessionId != phone.sessionId)
        #expect(Set(manager.loadActiveSessions().compactMap { $0.metadata["targetId"] }) == ["webDesktop", "webPhone"])
        #expect(manager.activeSession(for: .web) == nil)
        #expect(throws: LiveRuntimeError.self) {
            try manager.input(platform: .web, action: .posture(.tablet))
        }
        _ = try manager.input(platform: .web, action: .posture(.tablet), sessionId: desktop.sessionId)
        #expect(manager.activeSession(for: .web, sessionId: desktop.sessionId)?.posture == .tablet)
        #expect(manager.activeSession(for: .web, sessionId: phone.sessionId) == phone)
        #expect(throws: LiveRuntimeError.self) { try manager.stop(platform: .web, sessionId: "missing") }
        let detached = try manager.stop(platform: .web, sessionId: phone.sessionId)
        #expect(detached.action == "detach")
        let isolated = try manager.start(platform: .web, options: .init(posture: .phone), targetId: "webPhone")
        let stopped = try manager.stop(platform: .web, sessionId: isolated.sessionId, adapterOwnsSession: true)
        #expect(stopped.action == "stop")
        #expect(manager.loadActiveSessions().map(\.sessionId) == [desktop.sessionId])
        #expect(throws: LiveRuntimeError.self) {
            try manager.input(platform: .web, action: .posture(.phone), sessionId: phone.sessionId)
        }
    }

    @Test("Stopping a named emulator never selects a different same-host emulator")
    func stopTargetsSelectedDevice() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = LiveSessionManager(
            executor: StubExecutor(), sessionsFileURL: root.appendingPathComponent("sessions.json"),
            liveWallStateURL: root.appendingPathComponent("wall.json")
        )
        let first = try manager.start(platform: .android, options: .init(device: "emulator-5554"))
        let second = try manager.start(platform: .android, options: .init(device: "emulator-5556"))
        #expect(throws: LiveRuntimeError.self) { try manager.stop(platform: .android) }
        let stopped = try manager.stop(platform: .android, sessionId: second.sessionId)
        #expect(stopped.commands == ["adb -s emulator-5556 emu kill"])
        #expect(manager.loadActiveSessions() == [first])
    }

    @Test("Independent managers serialize concurrent starts and preserve an unreadable session registry")
    func concurrentSessionWriters() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("sessions.json")
        let managers = (0..<8).map { _ in
            LiveSessionManager(executor: StubExecutor(), sessionsFileURL: file)
        }
        let started = try await withThrowingTaskGroup(of: String.self) { group in
            for (index, manager) in managers.enumerated() {
                group.addTask {
                    try manager.start(platform: .web, targetId: "web-\(index)", source: "studio").sessionId
                }
            }
            var ids = Set<String>()
            for try await id in group { ids.insert(id) }
            return ids
        }
        #expect(started.count == managers.count)
        #expect(Set(managers[0].loadActiveSessions().map(\.sessionId)) == started)
        let damaged = Data("[".utf8)
        try damaged.write(to: file)
        #expect(throws: LiveRuntimeError.self) { try managers[0].start(platform: .web, source: "studio") }
        #expect(try Data(contentsOf: file) == damaged)
    }

    private struct FlowAdapter: LiveSurfaceAdapter {
        let platform = LivePlatform.android
        let isImplemented = true
        let navigation: LiveActionReceipt

        func probe(host: String?) -> LiveCapabilityStatus {
            .init(platform: platform, tier: platform.tier, available: true, implemented: true, host: "local", tools: [])
        }

        func start(options: LiveStartOptions) throws -> LiveSession {
            .init(sessionId: options.device ?? "first", platform: platform, device: options.device,
                  posture: .phone, host: "local", status: "running", startedAt: "",
                  metadata: ["observedRoute": "settings"])
        }

        func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
            .init(ok: true, platform: platform, sessionId: sessionId, action: "stop", detail: "")
        }

        func navigate(route: RouteDefinition, deepLink: String, fixture: String?, theme: LiveTheme?,
                      session: LiveSession?) throws -> LiveActionReceipt {
            navigation
        }

        func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
            .init(ok: true, platform: platform, sessionId: session?.sessionId, action: "tap", detail: "",
                  commands: ["tap on " + (session?.sessionId ?? "none")])
        }

        func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
            let data = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
            try data.write(to: URL(fileURLWithPath: outputPath))
            return .init(ok: true, platform: platform, outputPath: outputPath, bytes: data.count)
        }
    }

    @Test("Stale route metadata cannot verify a new flow and a peer's receipt cannot redirect input")
    func flowReceiptsStayBoundToSession() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let starter = RouteManifest.starter(app: "Sample", deepLinkScheme: "sample")
        let manifest = RouteManifest(app: starter.app, deepLinkScheme: "sample", routes: starter.routes, flows: [
            .init(id: "open", title: "Open", steps: [
                .init(fromRoute: "home", action: .init(kind: .tap, x: 1, y: 1), toRoute: "settings",
                      assertions: ["route == settings"])
            ])
        ])
        for (id, ok) in [("first", true), ("second", true), ("first", false)] {
            let adapter = FlowAdapter(navigation: .init(ok: ok, platform: .android, sessionId: id,
                                                       action: "navigate", detail: "navigation"))
            let manager = LiveSessionManager(
                executor: StubExecutor(), sessionsFileURL: root.appendingPathComponent("\(id)-\(ok).json"),
                customAdapters: [.android: adapter], liveWallStateURL: root.appendingPathComponent("wall.json")
            )
            _ = try manager.start(platform: .android)
            _ = try manager.start(platform: .android, options: .init(device: "second"))
            let report = try manager.runFlow(manifest: manifest, flowId: "open", platform: .android,
                                             outputDirectory: root, sessionId: "first")
            #expect(!report.ok)
            let step = try #require(report.steps.first)
            if id == "first" && ok {
                #expect(step.commands == ["tap on first"])
                #expect(step.effect == "unverified")
                #expect(step.observedRoute == nil)
            } else {
                #expect(step.commands.isEmpty)
                #expect(step.screenshotPath == nil)
            }
        }
    }

    #if !FABER_APP_STORE
    private struct ListenerProbe: RuntimeCommandExecutor {
        let owners: String
        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            guard spec.executable == "/usr/sbin/lsof", spec.arguments.contains("-sTCP:LISTEN") else {
                throw POSIXError(.EINVAL)
            }
            return .init(exitCode: 0, stdoutString: owners)
        }
    }

    @Test("TPM and EFI guests reject all checkpoint operations before dispatch", arguments: [false, true])
    func secureWindowsCheckpoints(registrationChanged: Bool) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let ledger = try SQLiteLedger(url: paths.databaseURL)
        let session = try ledger.startSession(targetId: "attached", platform: .windows)
        let registry = paths.databaseURL.deletingLastPathComponent().appendingPathComponent("live-sessions.json")
        let live = LiveSession(sessionId: session.session, platform: .windows, device: "guest", posture: .desktop,
            host: "127.0.0.1:2222", status: "running", startedAt: "",
            metadata: ["vmName": "guest", "vmPID": "23456", "secureHardware": registrationChanged ? "1" : "", "transport": "qemu-rfb"])
        try JSONEncoder().encode([live]).write(to: registry)
        let dir = root.appendingPathComponent("windows")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "23456".write(to: dir.appendingPathComponent("guest.pid"), atomically: true, encoding: .utf8)
        var config = LocalWindowsVMConfig(vmName: "guest", diskImagePath: "disk.qcow2")
        config.secureHardware = !registrationChanged
        try JSONEncoder().encode(config).write(to: dir.appendingPathComponent("guest.json"))
        let process = FakeQEMU()
        var vm = LocalVMManager(executor: ListenerProbe(owners: "p23456\n"), vmRootDirectory: root)
        vm.qemu = process
        let runtime = RuntimeSessions(paths: paths, windows: vm)
        for operation in [CheckpointOperation.suspend, .resume, .snapshot, .restore] {
            do {
                try runtime.checkpoint(operation, session: session, tag: "guest")
                Issue.record("Unexpected secure Windows checkpoint")
            } catch let error as JSONRPCError {
                #expect(error.message.contains("TPM"))
            }
        }
        #expect(process.sent.isEmpty)
        #expect(try JSONDecoder().decode([LiveSession].self, from: Data(contentsOf: registry)) == [live])
    }

    @Test("External Windows consoles detach without checkpointing or terminating QEMU", arguments: [false, true])
    func externalWindowsConsole(legacy: Bool) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let ledger = try SQLiteLedger(url: paths.databaseURL)
        let session = try ledger.startSession(targetId: "attached", platform: .windows)
        let registry = paths.databaseURL.deletingLastPathComponent().appendingPathComponent("live-sessions.json")
        let live = LiveSession(sessionId: session.session, platform: .windows, device: "guest", posture: .desktop,
            host: "127.0.0.1:2222", status: "running", startedAt: "",
            metadata: ["vmName": "guest", "vmPID": "23456", "vmLifetime": legacy ? "" : "external", "transport": "qemu-rfb"])
        try JSONEncoder().encode([live]).write(to: registry)
        let dir = root.appendingPathComponent("windows")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "23456".write(to: dir.appendingPathComponent("guest.pid"), atomically: true, encoding: .utf8)
        var config = LocalWindowsVMConfig(vmName: "guest", diskImagePath: "disk.qcow2")
        config.attachOnlyPID = 23456
        try JSONEncoder().encode(config).write(to: dir.appendingPathComponent("guest.json"))
        let process = FakeQEMU()
        var vm = LocalVMManager(executor: ListenerProbe(owners: "p23456\n"), vmRootDirectory: root)
        vm.qemu = process
        let runtime = RuntimeSessions(paths: paths, windows: vm)
        for operation in [CheckpointOperation.suspend, .resume, .snapshot, .restore] {
            #expect(throws: JSONRPCError.self) { try runtime.checkpoint(operation, session: session, tag: "guest") }
        }
        #expect(try runtime.stop(session) == .externalDetached)
        #expect(try JSONDecoder().decode([LiveSession].self, from: Data(contentsOf: registry)).isEmpty)
        #expect(try !vm.stopWindowsQEMU(vmName: "guest", expectedPID: 23456).ok)
        try Data("invalid".utf8).write(to: dir.appendingPathComponent("guest.json"))
        #expect(try !vm.stopWindowsQEMU(vmName: "guest", expectedPID: 23456).ok)
        #expect(process.sent.isEmpty)
    }

    @Test("Concurrent Windows stops detach one peer and shut down only the verified last guest")
    func windowsLastOwner() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let ledger = try SQLiteLedger(url: paths.databaseURL)
        let sessions = try ["a", "b"].map { try ledger.startSession(targetId: $0, platform: .windows) }
        let registry = paths.databaseURL.deletingLastPathComponent().appendingPathComponent("live-sessions.json")
        let host = "127.0.0.1:2222"
        let entries = sessions.map {
            LiveSession(sessionId: $0.session, platform: .windows, device: nil, posture: .desktop, host: host,
                        status: "running", startedAt: "", metadata: ["vmName": "guest", "vmPID": "23456"])
        }
        try JSONEncoder().encode(entries).write(to: registry)
        let pidFile = root.appendingPathComponent("windows/guest.pid")
        try FileManager.default.createDirectory(at: pidFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "23456".write(to: pidFile, atomically: true, encoding: .utf8)
        let process = FakeQEMU()
        process.exitsAfter = SIGTERM
        var vm = LocalVMManager(executor: ListenerProbe(owners: "p23456\n"), vmRootDirectory: root)
        vm.qemu = process
        let runtime = RuntimeSessions(paths: paths, windows: vm)
        let config = root.appendingPathComponent("windows/guest.json")
        try Data("invalid".utf8).write(to: config)
        #expect(try runtime.stop(sessions[0]) == .detached)
        #expect(throws: DecodingError.self) { try runtime.stop(sessions[1]) }
        #expect(try JSONDecoder().decode([LiveSession].self, from: Data(contentsOf: registry)).map(\.sessionId) == [sessions[1].session])
        #expect(process.sent.isEmpty)
        try FileManager.default.removeItem(at: config)
        try JSONEncoder().encode(entries).write(to: registry)
        let stopped = try await withThrowingTaskGroup(of: Bool.self) { group in
            for session in sessions {
                group.addTask { try runtime.stop(session) == .stopped }
            }
            var count = 0
            for try await result in group where result { count += 1 }
            return count
        }
        #expect(stopped == 1)
        #expect(process.sent == [SIGTERM])
        #expect(try JSONDecoder().decode([LiveSession].self, from: Data(contentsOf: registry)).isEmpty)

        // A changed listener or ambiguous port ownership cannot authorize a signal.
        process.sent = []
        try "34567".write(to: pidFile, atomically: true, encoding: .utf8)
        let original = try JSONEncoder().encode([entries[0]])
        try original.write(to: registry)
        for owners in ["p34567\n", "p23456\np34567\n", ""] {
            var changed = LocalVMManager(executor: ListenerProbe(owners: owners), vmRootDirectory: root)
            changed.qemu = process
            let replacement = RuntimeSessions(paths: paths, windows: changed)
            #expect(throws: (any Error).self) { try replacement.stop(sessions[0]) }
            #expect(process.sent.isEmpty)
            #expect(try Data(contentsOf: registry) == original)
        }
    }

    @Test("QMP negotiates capabilities and requests quit over the guest monitor")
    func qmpWire() throws {
        let manager = LocalVMManager(executor: StubExecutor(), vmRootDirectory: root)
        let endpoint = try manager.qmpSocket(for: root.appendingPathComponent(String(repeating: "x", count: 150)))
        var address = sockaddr_un()
        let path = Array(endpoint.path.utf8) + [0]
        try #require(path.count <= MemoryLayout.size(ofValue: address.sun_path))
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(listener >= 0)
        defer { close(listener) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(result == 0)
        defer { try? FileManager.default.removeItem(at: endpoint) }
        try #require(listen(listener, 1) == 0)
        try #require(manager.qemu.quit(getpid(), socketURL: endpoint))
        let peer = accept(listener, nil, nil)
        try #require(peer >= 0)
        defer { close(peer) }
        let request = try FileHandle(fileDescriptor: peer, closeOnDealloc: false).readToEnd() ?? Data()
        let lines = request.split(separator: 10)
        let commands = try lines.map { try JSONDecoder().decode([String: String].self, from: Data($0))["execute"] }
        #expect(commands == ["qmp_capabilities", "quit"])
    }

    @Test("The system probe verifies ESRCH and rejects malformed PID files")
    func stalePID() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let pidFile = root.appendingPathComponent("windows/faber-windows.pid")
        try FileManager.default.createDirectory(at: pidFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let manager = LocalVMManager(executor: StubExecutor(), vmRootDirectory: root)
        try "0".write(to: pidFile, atomically: true, encoding: .utf8)
        #expect(try !manager.stop(platform: .windows).ok)
        #expect(FileManager.default.fileExists(atPath: pidFile.path))
        // Int32.max is outside Darwin's PID range and cannot identify a live guest.
        try String(Int32.max).write(to: pidFile, atomically: true, encoding: .utf8)
        #expect(try manager.stop(platform: .windows).ok)
        #expect(!FileManager.default.fileExists(atPath: pidFile.path))
    }
    #endif

    // Only this synchronous test owns the fake process. No real guest is started or signalled.
    private final class FakeQEMU: QEMUProcessControl, @unchecked Sendable {
        var sent: [Int32] = []
        var quitRequested = false
        var exitsAfter: Int32?
        var owned = true
        var signalError: Int32 = 0
        var probes = 0
        func signal(_ pid: pid_t, _ value: Int32) -> Int32 {
            if value == 0 {
                probes += 1
                if let exitsAfter, sent.contains(exitsAfter) { return ESRCH }
                return 0
            }
            sent.append(value)
            return signalError
        }
        func owns(_ pid: pid_t, pidFile: URL) -> Bool { owned }
        func quit(_ pid: pid_t, socketURL: URL) -> Bool { quitRequested = true; return true }
        func pause() {}
    }

    @Test("A live or unverified QEMU process retains its pid file")
    func refusedShutdown() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let pidFile = root.appendingPathComponent("windows/faber-windows.pid")
        try FileManager.default.createDirectory(at: pidFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "23456".write(to: pidFile, atomically: true, encoding: .utf8)
        var manager = LocalVMManager(executor: StubExecutor(), vmRootDirectory: root)
        let process = FakeQEMU()
        manager.qemu = process
        let refused = try manager.stop(platform: .windows)
        #expect(!refused.ok)
        #expect(refused.state != "stopped")
        #expect(process.quitRequested)
        #expect(process.sent == [SIGTERM, SIGKILL])
        #expect(process.probes > 2)
        #expect(FileManager.default.fileExists(atPath: pidFile.path))

        process.sent = []
        process.owned = false
        let reused = try manager.stop(platform: .windows)
        #expect(!reused.ok)
        #expect(process.sent.isEmpty)
        process.owned = true
        process.signalError = EPERM
        let denied = try manager.stop(platform: .windows)
        #expect(!denied.ok)
        #expect(FileManager.default.fileExists(atPath: pidFile.path))
    }

    @Test("Only ESRCH confirms shutdown, with escalation only when needed", arguments: [SIGTERM, SIGKILL])
    func verifiedShutdown(exitSignal: Int32) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let pidFile = root.appendingPathComponent("windows/faber-windows.pid")
        try FileManager.default.createDirectory(at: pidFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "23456".write(to: pidFile, atomically: true, encoding: .utf8)
        var manager = LocalVMManager(executor: StubExecutor(), vmRootDirectory: root)
        let process = FakeQEMU()
        process.exitsAfter = exitSignal
        manager.qemu = process
        let receipt = try manager.stop(platform: .windows)
        #expect(receipt.ok && receipt.state == "stopped")
        #expect(process.sent.last == exitSignal)
        #expect(!FileManager.default.fileExists(atPath: pidFile.path))
    }
}
