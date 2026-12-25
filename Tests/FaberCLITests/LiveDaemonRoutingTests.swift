import Darwin
import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization
import Testing
@testable import FaberCLI

@Suite("Bug #7: LiveCommands daemon RPC routing & writer.lock hygiene")
struct LiveDaemonRoutingTests {
    private final class StubDaemonClient: LiveDaemonRPCClient, @unchecked Sendable {
        struct CallRecord: Equatable, Sendable {
            let method: String
            let params: JSONValue?
            let timeout: TimeInterval?
        }
        let available: Bool
        let sessions: [DaemonSessionSummary]
        let actDispatch: String
        let actEffectOverride: String?
        let actSettle: String
        let forceMismatchedActionId: Bool
        let targetSetStatus: String?
        let targetSetUnverified: [String]
        let calls = Mutex<[CallRecord]>([])

        init(
            available: Bool = true,
            sessions: [DaemonSessionSummary],
            actDispatch: String = "sent",
            actEffectOverride: String? = nil,
            actSettle: String = "stable",
            forceMismatchedActionId: Bool = false,
            targetSetStatus: String? = "settled",
            targetSetUnverified: [String] = []
        ) {
            self.available = available
            self.sessions = sessions
            self.actDispatch = actDispatch
            self.actEffectOverride = actEffectOverride
            self.actSettle = actSettle
            self.forceMismatchedActionId = forceMismatchedActionId
            self.targetSetStatus = targetSetStatus
            self.targetSetUnverified = targetSetUnverified
        }

        func isAvailable() -> Bool { available }

        func listSessions(platform: FaberPlatform) throws -> [DaemonSessionSummary] {
            calls.withLock { $0.append(CallRecord(method: "session.list", params: .object(["platform": .string(platform.rawValue)]), timeout: nil)) }
            return sessions.filter { $0.platform == platform.rawValue }
        }

        func call(_ method: String, params: JSONValue?) throws -> JSONValue {
            try call(method, params: params, timeout: nil)
        }

        func call(_ method: String, params: JSONValue?, timeout: TimeInterval?) throws -> JSONValue {
            calls.withLock { $0.append(CallRecord(method: method, params: params, timeout: timeout)) }
            let sid = sessions.first?.session ?? "sess-1"
            switch method {
            case "target.set":
                var item: [String: JSONValue] = ["epoch": .unsigned(2)]
                if let targetSetStatus { item["status"] = .string(targetSetStatus) }
                if !targetSetUnverified.isEmpty {
                    item["unverifiedSettings"] = .array(targetSetUnverified.map(JSONValue.string))
                }
                return .object(["resultsBySession": .object([sid: .object(item)])])
            case "inspect":
                var includeImage = true
                if case .object(let dict)? = params, case .bool(let flag)? = dict["includeImage"] {
                    includeImage = flag
                }
                let nodes: [JSONValue] = [
                    .object([
                        "ref": .string("@e2"),
                        "role": .string("group"),
                        "name": .string("Panel"),
                        "nativeId": .string("panel-1"),
                        "bounds": .object(["x": .integer(0), "y": .integer(0), "width": .integer(200), "height": .integer(100)]),
                        "interactive": .bool(false),
                        "enabled": .bool(true)
                    ]),
                    .object([
                        "ref": .string("@e1"),
                        "parentRef": .string("@e2"),
                        "role": .string("button"),
                        "name": .string("Continue"),
                        "nativeId": .string("btn-continue"),
                        "bounds": .object(["x": .integer(10), "y": .integer(20), "width": .integer(80), "height": .integer(32)]),
                        "interactive": .bool(true),
                        "enabled": .bool(true)
                    ])
                ]
                if !includeImage {
                    // Exact TreeOnlySnapshot wire shape (no frame, no expiresInMs).
                    return .object([
                        "session": .string(sid),
                        "epoch": .unsigned(1),
                        "snapshot": .string("snap-tree"),
                        "revision": .unsigned(1),
                        "platform": .string("web"),
                        "settle": .string("stable"),
                        "nodes": .array(nodes),
                        "includeImage": .bool(false),
                        "imageOmitted": .bool(true),
                        "consistency": .string("instrumented")
                    ])
                }
                return .object([
                    "session": .string(sid),
                    "epoch": .unsigned(1),
                    "snapshot": .string("snap-full"),
                    "revision": .unsigned(1),
                    "expiresInMs": .unsigned(5000),
                    "platform": .string("web"),
                    "consistency": .string("instrumented"),
                    "frame": .object([
                        "clean": .object(["image": .string("aGVsbG8="), "px": .array([.integer(100), .integer(100)])]),
                        "unit": .string("csspx"),
                        "toPx": .array([.integer(1), .integer(0), .integer(0), .integer(1), .integer(0), .integer(0)]),
                        "captureKind": .string("settledStill")
                    ]),
                    "nodes": .array(nodes),
                    "settle": .string("stable")
                ])
            case "act":
                var reqSession = sid
                var reqEpoch: UInt64 = 1
                var reqSnapshot = "snap-abc"
                var reqActionId = "act-1"
                if case .object(let p)? = params {
                    if case .string(let s)? = p["session"] { reqSession = s }
                    if case .unsigned(let e)? = p["epoch"] { reqEpoch = e }
                    else if case .integer(let e)? = p["epoch"], e >= 0 { reqEpoch = UInt64(e) }
                    if case .string(let snap)? = p["snapshot"] { reqSnapshot = snap }
                    if case .string(let aid)? = p["actionId"] { reqActionId = aid }
                }
                if forceMismatchedActionId {
                    reqActionId = "wrong-action-id"
                }
                let effect = actEffectOverride ?? (actDispatch == "rejected" ? "unverified" : "verified")
                return .object([
                    "session": .string(reqSession),
                    "epoch": .unsigned(reqEpoch),
                    "snapshot": .string(reqSnapshot),
                    "actionId": .string(reqActionId),
                    "dispatch": .string(actDispatch),
                    "effect": .string(effect),
                    "settle": .string(actSettle)
                ])
            case "session.stop":
                return .object(["ok": .bool(true)])
            default:
                return .object(["ok": .bool(true)])
            }
        }
    }

    private func writeRouteManifest(in root: URL) throws -> URL {
        let contractsDir = root.appendingPathComponent("contracts", isDirectory: true)
        try FileManager.default.createDirectory(at: contractsDir, withIntermediateDirectories: true)
        let manifestURL = contractsDir.appendingPathComponent("faber.routes.json", isDirectory: false)
        let manifest = RouteManifest(
            app: "Demo",
            deepLinkScheme: "demo",
            routes: [
                RouteDefinition(id: "home", title: "Home", group: "Main", deepLink: "http://127.0.0.1:4173/", fixtures: [], platforms: [.web]),
                RouteDefinition(id: "settings", title: "Settings", group: "Main", deepLink: "http://127.0.0.1:4173/settings", fixtures: [], platforms: [.web])
            ]
        )
        try JSONEncoder().encode(manifest).write(to: manifestURL)
        return manifestURL
    }

    private func withWriterLockHeld<T>(in root: URL, _ body: () throws -> T) throws -> T {
        let lockURL = root.appendingPathComponent("faber.db.writer.lock")
        let fd = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        #expect(fd >= 0)
        defer {
            _ = flock(fd, LOCK_UN)
            Darwin.close(fd)
        }
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        return try body()
    }

    private func makeManager(in root: URL) -> LiveSessionManager {
        let sessionsURL = root.appendingPathComponent("live-sessions.json")
        let wallURL = root.appendingPathComponent("live-wall-state.json")
        return LiveSessionManager(sessionsFileURL: sessionsURL, liveWallStateURL: wallURL)
    }

    @Test("route/tap/type/key/swipe/wait/posture/ax-tree/stop dispatch via faberd RPC while writer.lock is held")
    func routesThroughDaemonRPC() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-bug7-rpc-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifestURL = try writeRouteManifest(in: root)

        let manager = makeManager(in: root)
        let session = DaemonSessionSummary(
            session: "web-daemon-1",
            targetId: "web",
            platform: "web",
            status: "running",
            epoch: 1,
            snapshot: "snap-abc",
            device: "chromium",
            routeId: "home",
            manifestPath: manifestURL.path,
            host: "local"
        )
        let stub = StubDaemonClient(sessions: [session])

        try withWriterLockHeld(in: root) {
            func lastCall(_ method: String) -> StubDaemonClient.CallRecord? {
                stub.calls.withLock { $0.last(where: { $0.method == method }) }
            }

            let routeOut = try LiveCommands.run(
                .route(
                    routeId: "settings", repoPath: root.path, platform: .web, theme: .dark,
                    fixture: "Populated", device: nil, host: "local", port: nil, proxyJump: nil,
                    allowHostWindow: false, json: true
                ),
                manager: manager, daemonClient: stub
            )
            #expect(routeOut.exitCode == 0)
            let routeCall = lastCall("target.set")
            #expect(routeCall?.params == .object([
                "session": .string("web-daemon-1"),
                "routeId": .string("settings"),
                "theme": .string("dark"),
                "fixture": .string("Populated")
            ]))

            let tapOut = try LiveCommands.run(
                .tap(platform: .web, x: 40, y: 50, target: nil, device: nil, host: nil, port: nil, proxyJump: nil, allowHostWindow: false, json: true),
                manager: manager, daemonClient: stub
            )
            #expect(tapOut.exitCode == 0)
            if case .object(let p)? = lastCall("act")?.params, case .object(let a)? = p["action"] {
                #expect(a["op"] == .string("tap"))
            } else { Issue.record("missing tap act payload") }

            let typeOut = try LiveCommands.run(
                .typeText(platform: .web, text: "hello", target: "email", device: nil, host: nil, port: nil, proxyJump: nil, allowHostWindow: false, json: true),
                manager: manager, daemonClient: stub
            )
            #expect(typeOut.exitCode == 0)
            if case .object(let p)? = lastCall("act")?.params, case .object(let a)? = p["action"] {
                #expect(a["op"] == .string("type"))
                #expect(a["text"] == .string("hello"))
                #expect(a["target"] == .string("email"))
            } else { Issue.record("missing type act payload") }

            let keyOut = try LiveCommands.run(
                .key(platform: .web, name: "Enter", device: nil, host: nil, port: nil, proxyJump: nil, allowHostWindow: false, json: true),
                manager: manager, daemonClient: stub
            )
            #expect(keyOut.exitCode == 0)
            if case .object(let p)? = lastCall("act")?.params, case .object(let a)? = p["action"] {
                #expect(a["op"] == .string("key"))
                #expect(a["key"] == .string("Enter"))
            } else { Issue.record("missing key act payload") }

            let swipeOut = try LiveCommands.run(
                .swipe(platform: .web, x1: 10, y1: 10, x2: 10, y2: 100, durationMs: 200, device: nil, host: nil, port: nil, proxyJump: nil, allowHostWindow: false, json: true),
                manager: manager, daemonClient: stub
            )
            #expect(swipeOut.exitCode == 0)
            if case .object(let p)? = lastCall("act")?.params, case .object(let a)? = p["action"] {
                #expect(a["op"] == .string("swipe"))
            } else { Issue.record("missing swipe act payload") }

            let waitOut = try LiveCommands.run(
                .wait(platform: .web, milliseconds: 15_000, device: nil, host: nil, port: nil, proxyJump: nil, json: true),
                manager: manager, daemonClient: stub
            )
            #expect(waitOut.exitCode == 0)
            if case .object(let p)? = lastCall("act")?.params, case .unsigned(let t)? = p["timeoutMs"] {
                #expect(t >= 20_000)
            } else if case .object(let p)? = lastCall("act")?.params, case .integer(let t)? = p["timeoutMs"] {
                #expect(t >= 20_000)
            } else {
                Issue.record("missing wait timeoutMs")
            }

            let postureOut = try LiveCommands.run(
                .posture(platform: .web, state: .tablet, device: nil, host: nil, json: true),
                manager: manager, daemonClient: stub
            )
            #expect(postureOut.exitCode == 0)
            #expect(lastCall("target.set")?.params == .object([
                "session": .string("web-daemon-1"),
                "posture": .string("tablet")
            ]))

            // ax-tree decodes TreeOnlySnapshot and preserves parentRef hierarchy.
            let axOut = try LiveCommands.run(
                .axTree(platform: .web, process: nil, title: nil, maxDepth: 4, device: nil, host: nil, port: nil, proxyJump: nil, allowHostWindow: false, json: true),
                manager: manager, daemonClient: stub
            )
            #expect(axOut.exitCode == 0)
            let axReceipt = try JSONDecoder().decode(LiveAXTreeReceipt.self, from: Data(axOut.stdout.utf8))
            #expect(axReceipt.tree.children.count == 1)
            #expect(axReceipt.tree.children.first?.name == "Panel")
            #expect(axReceipt.tree.children.first?.children.first?.name == "Continue")

            // stop routes to session.stop RPC cleanly.
            let stopOut = try LiveCommands.run(
                .stop(platform: .web, sessionId: nil, host: nil, json: true),
                manager: manager, daemonClient: stub
            )
            #expect(stopOut.exitCode == 0)
            #expect(lastCall("session.stop")?.params == .object(["session": .string("web-daemon-1")]))
        }

        #expect(!FileManager.default.fileExists(atPath: manager.sessionsFileURL.path))
        #expect(manager.wallStateReport().activeErrorCount == 0)
    }

    @Test("Daemon routing enforces snapshot includeImage=true, rejected dispatch, strict session matching, target.set verification, and legacy guards")
    func daemonContractStrictness() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-bug7-strict-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifestURL = try writeRouteManifest(in: root)
        let manager = makeManager(in: root)

        // 1. Missing session snapshot requests includeImage=true (not tree-only).
        let noSnap = DaemonSessionSummary(session: "web-nosnap", targetId: "web", platform: "web", status: "running", epoch: 1, snapshot: nil, manifestPath: manifestURL.path, host: "local")
        let noSnapStub = StubDaemonClient(sessions: [noSnap])
        _ = try LiveCommands.run(
            .tap(platform: .web, x: 1, y: 2, target: nil, device: nil, host: nil, port: nil, proxyJump: nil, allowHostWindow: false, json: true),
            manager: manager, daemonClient: noSnapStub
        )
        let inspectCall = noSnapStub.calls.withLock { $0.first(where: { $0.method == "inspect" }) }
        if case .object(let p)? = inspectCall?.params {
            #expect(p["includeImage"] == .bool(true))
        } else {
            Issue.record("expected inspect call with includeImage=true")
        }

        // 2. Rejected dispatch returns ok=false and exitCode=1.
        let snapSess = DaemonSessionSummary(session: "web-rej", targetId: "web", platform: "web", status: "running", epoch: 1, snapshot: "snap-1", manifestPath: manifestURL.path, host: "local")
        let rejectedStub = StubDaemonClient(sessions: [snapSess], actDispatch: "rejected")
        let rejOut = try LiveCommands.run(
            .tap(platform: .web, x: 9999, y: 9999, target: nil, device: nil, host: nil, port: nil, proxyJump: nil, allowHostWindow: false, json: true),
            manager: manager, daemonClient: rejectedStub
        )
        #expect(rejOut.exitCode == 1)
        #expect(rejOut.stdout.contains("\"ok\" : false"))

        // 3. target.set sampled / unverifiedSettings returns ok=false, exitCode=1.
        let sampledStub = StubDaemonClient(sessions: [snapSess], targetSetStatus: "sampled", targetSetUnverified: ["theme"])
        let sampledOut = try LiveCommands.run(
            .route(routeId: "home", repoPath: root.path, platform: .web, theme: .dark, fixture: nil, device: nil, host: nil, port: nil, proxyJump: nil, allowHostWindow: false, json: true),
            manager: manager, daemonClient: sampledStub
        )
        #expect(sampledOut.exitCode == 1)
        #expect(sampledOut.stdout.contains("unverified=[theme]"))

        // 4. --host local excludes remote sessions; suspended excluded; ambiguity fails closed.
        let remoteSess = DaemonSessionSummary(session: "web-remote", targetId: "web", platform: "web", status: "running", epoch: 1, snapshot: "s", host: "remote.example.test")
        #expect(throws: CLIError.self) {
            _ = try LiveDaemonRouter.resolveSession(client: StubDaemonClient(sessions: [remoteSess]), platform: .web, device: nil, host: "local")
        }
        let suspended = DaemonSessionSummary(session: "web-susp", targetId: "web", platform: "web", status: "suspended", epoch: 1, snapshot: "s", host: "local")
        #expect(throws: CLIError.self) {
            _ = try LiveDaemonRouter.resolveSession(client: StubDaemonClient(sessions: [suspended]), platform: .web, device: nil, host: nil)
        }
        let dupA = DaemonSessionSummary(session: "web-a", targetId: "web", platform: "web", status: "running", epoch: 1, snapshot: "s", host: "local")
        let dupB = DaemonSessionSummary(session: "web-b", targetId: "web", platform: "web", status: "running", epoch: 1, snapshot: "s", host: "local")
        #expect(throws: CLIError.self) {
            _ = try LiveDaemonRouter.resolveSession(client: StubDaemonClient(sessions: [dupA, dupB]), platform: .web, device: nil, host: nil)
        }

        // 5. Wrong --repo fails closed against session manifestPath.
        let otherRepo = root.appendingPathComponent("other", isDirectory: true)
        let otherManifest = try writeRouteManifest(in: otherRepo)
        #expect(throws: CLIError.self) {
            _ = try LiveDaemonRouter.resolveSession(
                client: StubDaemonClient(sessions: [snapSess]), platform: .web, device: nil, host: nil, repoPath: otherManifest.path
            )
        }

        // 6. Explicit window selectors on daemon ax-tree fail cleanly instead of dropping selectors.
        #expect(throws: CLIError.self) {
            _ = try LiveCommands.run(
                .axTree(platform: .windows, process: "notepad", title: "Doc", maxDepth: 4, device: nil, host: nil, port: nil, proxyJump: nil, allowHostWindow: false, json: true),
                manager: manager, daemonClient: noSnapStub
            )
        }
    }

    @Test("Wave 2 #3169 P1 polish: settle=timeout, physical: prefix, 30s RPC timeout, native thenInspect/refresh, and valid fallback hints")
    func wave2LiveCommandsPolish() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wave2-p1-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifestURL = try writeRouteManifest(in: root)
        let manager = makeManager(in: root)

        // P1 #1: isolate settle=timeout (effect=verified, settle=timeout => exitCode=1)
        // from effect=unverified+stable (outcome=unverified => exitCode=0).
        let webSess = DaemonSessionSummary(
            session: "web-settle", targetId: "web", platform: "web", status: "running",
            epoch: 1, snapshot: "snap-old", manifestPath: manifestURL.path, host: "local"
        )
        let timeoutStub = StubDaemonClient(sessions: [webSess], actDispatch: "sent", actEffectOverride: "verified", actSettle: "timeout")
        let timeoutOut = try LiveCommands.run(
            .tap(platform: .web, x: 10, y: 10, target: nil, device: nil, host: "local", port: nil, proxyJump: nil, allowHostWindow: false, json: true),
            manager: manager, daemonClient: timeoutStub
        )
        #expect(timeoutOut.exitCode == 1)
        let timeoutReceipt = try JSONDecoder().decode(LiveActionReceipt.self, from: Data(timeoutOut.stdout.utf8))
        #expect(!timeoutReceipt.ok)
        #expect(timeoutReceipt.detail.contains("settle=timeout"))

        let unverifiedStableStub = StubDaemonClient(sessions: [webSess], actDispatch: "sent", actEffectOverride: "unverified", actSettle: "stable")
        let unverifiedStableOut = try LiveCommands.run(
            .tap(platform: .web, x: 10, y: 10, target: nil, device: nil, host: "local", port: nil, proxyJump: nil, allowHostWindow: false, json: true),
            manager: manager, daemonClient: unverifiedStableStub
        )
        #expect(unverifiedStableOut.exitCode == 0)

        // Mismatched actionId fails closed via ActReceipt.outcome(for:).
        let mismatchStub = StubDaemonClient(sessions: [webSess], forceMismatchedActionId: true)
        let mismatchOut = try LiveCommands.run(
            .tap(platform: .web, x: 10, y: 10, target: nil, device: nil, host: "local", port: nil, proxyJump: nil, allowHostWindow: false, json: true),
            manager: manager, daemonClient: mismatchStub
        )
        #expect(mismatchOut.exitCode == 1)

        // P1 #3: physical: prefix matches stripped stored serials/endpoints/UDIDs, never emulators.
        let androidPhys = DaemonSessionSummary(session: "and-1", targetId: "android", platform: "android", status: "running", epoch: 1, snapshot: "s", device: "HW-SERIAL-01", host: "local")
        #expect(try LiveDaemonRouter.resolveSession(client: StubDaemonClient(sessions: [androidPhys]), platform: .android, device: "physical:HW-SERIAL-01", host: "local").session == "and-1")
        let harmonyPhys = DaemonSessionSummary(session: "har-1", targetId: "harmony", platform: "harmony", status: "running", epoch: 1, snapshot: "s", device: "198.51.100.10:5555", host: "local")
        #expect(try LiveDaemonRouter.resolveSession(client: StubDaemonClient(sessions: [harmonyPhys]), platform: .harmony, device: "physical:198.51.100.10:5555", host: "local").session == "har-1")
        let iosPhys = DaemonSessionSummary(session: "ios-1", targetId: "ios", platform: "ios", status: "running", epoch: 1, snapshot: "s", device: "00008110-0011223344556677", host: "local")
        #expect(try LiveDaemonRouter.resolveSession(client: StubDaemonClient(sessions: [iosPhys]), platform: .ios, device: "physical:00008110-0011223344556677", host: "local").session == "ios-1")
        let androidEmu = DaemonSessionSummary(session: "and-emu", targetId: "android", platform: "android", status: "running", epoch: 1, snapshot: "s", device: "emulator-5554", host: "local")
        #expect(throws: CLIError.self) {
            _ = try LiveDaemonRouter.resolveSession(client: StubDaemonClient(sessions: [androidEmu]), platform: .android, device: "physical:emulator-5554", host: "local")
        }
        let harmonyEmu = DaemonSessionSummary(session: "har-emu", targetId: "harmony", platform: "harmony", status: "running", epoch: 1, snapshot: "s", device: "emulator:local", host: "local")
        #expect(throws: CLIError.self) {
            _ = try LiveDaemonRouter.resolveSession(client: StubDaemonClient(sessions: [harmonyEmu]), platform: .harmony, device: "physical:emulator:local", host: "local")
        }
        let iosSim = DaemonSessionSummary(session: "ios-sim", targetId: "ios", platform: "ios", status: "running", epoch: 1, snapshot: "s", device: "11111111-2222-3333-4444-555555555555", host: "local")
        #expect(throws: CLIError.self) {
            _ = try LiveDaemonRouter.resolveSession(client: StubDaemonClient(sessions: [iosSim]), platform: .ios, device: "physical:11111111-2222-3333-4444-555555555555", host: "local")
        }

        // P1 #5: 30s wait & swipe propagate RPC timeout > 30s (45s for 35s action budget) and reject out-of-range durations.
        let waitStub = StubDaemonClient(sessions: [webSess])
        let waitOut = try LiveCommands.run(
            .wait(platform: .web, milliseconds: 30_000, device: nil, host: "local", port: nil, proxyJump: nil, json: true),
            manager: manager, daemonClient: waitStub
        )
        #expect(waitOut.exitCode == 0)
        let waitCall = waitStub.calls.withLock { $0.last(where: { $0.method == "act" }) }
        #expect((waitCall?.timeout ?? 0) >= 45.0)
        if case .object(let p)? = waitCall?.params, case .unsigned(let t)? = p["timeoutMs"] {
            #expect(t == 35_000)
        } else if case .object(let p)? = waitCall?.params, case .integer(let t)? = p["timeoutMs"] {
            #expect(t == 35_000)
        } else {
            Issue.record("expected wait timeoutMs=35000")
        }

        let swipeStub = StubDaemonClient(sessions: [webSess])
        let swipeOut = try LiveCommands.run(
            .swipe(platform: .web, x1: 10, y1: 10, x2: 10, y2: 200, durationMs: 30_000, device: nil, host: "local", port: nil, proxyJump: nil, allowHostWindow: false, json: true),
            manager: manager, daemonClient: swipeStub
        )
        #expect(swipeOut.exitCode == 0)
        let swipeCall = swipeStub.calls.withLock { $0.last(where: { $0.method == "act" }) }
        #expect((swipeCall?.timeout ?? 0) >= 45.0)
        #expect(throws: CLIError.self) {
            _ = try LiveDaemonRouter.performAction(client: swipeStub, platform: .web, action: .wait(durationMs: 30_001), device: nil, host: "local")
        }
        #expect(throws: CLIError.self) {
            _ = try LiveDaemonRouter.performAction(client: swipeStub, platform: .web, action: .wait(durationMs: -1), device: nil, host: "local")
        }
        #expect(throws: CLIError.self) {
            _ = try LiveDaemonRouter.performAction(client: swipeStub, platform: .web, action: .swipe(x1: 0, y1: 0, x2: 10, y2: 10, durationMs: 30_001), device: nil, host: "local")
        }
        #expect(throws: CLIError.self) {
            _ = try LiveDaemonRouter.performAction(client: swipeStub, platform: .web, action: .swipe(x1: 0, y1: 0, x2: 10, y2: 10, durationMs: -5), device: nil, host: "local")
        }

        // P1 #6: Native actions refresh snapshot (do not reuse stale snap-old) and set thenInspect=true.
        let macSess = DaemonSessionSummary(
            session: "mac-1", targetId: "mac", platform: "macos", status: "running",
            epoch: 2, snapshot: "snap-old", manifestPath: manifestURL.path, host: "local"
        )
        let macStub = StubDaemonClient(sessions: [macSess])
        let macOut = try LiveCommands.run(
            .tap(platform: .macos, x: 50, y: 50, target: nil, device: nil, host: "local", port: nil, proxyJump: nil, allowHostWindow: false, json: true),
            manager: manager, daemonClient: macStub
        )
        #expect(macOut.exitCode == 0)
        let macInspect = macStub.calls.withLock { $0.first(where: { $0.method == "inspect" }) }
        #expect(macInspect != nil)
        let macAct = macStub.calls.withLock { $0.last(where: { $0.method == "act" }) }
        if case .object(let p)? = macAct?.params {
            #expect(p["snapshot"] == .string("snap-full"))
            #expect(p["thenInspect"] == .bool(true))
        } else {
            Issue.record("expected macOS act payload with refreshed snapshot and thenInspect=true")
        }

        // P1 #7: Fallback recovery instructions emit valid CLI invocations.
        let emptyStub = StubDaemonClient(sessions: [])
        do {
            _ = try LiveDaemonRouter.resolveSession(client: emptyStub, platform: .web, device: nil, host: "local")
            Issue.record("expected missing web session error")
        } catch {
            #expect(error.localizedDescription.contains("faber target up --id <target> --url <url> --platform web"))
        }
        do {
            _ = try LiveDaemonRouter.resolveSession(client: emptyStub, platform: .macos, device: nil, host: "local")
            Issue.record("expected missing macos session error")
        } catch {
            #expect(error.localizedDescription.contains("faber target up --id <target> --platform macos"))
        }
        do {
            _ = try LiveCommands.run(
                .start(platform: .web, device: nil, posture: nil, host: nil, port: nil, proxyJump: nil, baseURL: nil, bundleId: nil, allowHostWindow: false, json: true),
                manager: manager, daemonClient: emptyStub
            )
            Issue.record("expected live start refusal")
        } catch {
            #expect(error.localizedDescription.contains("faber target up --id <target> --url <url> --platform web"))
        }
        do {
            _ = try LiveCommands.run(
                .snapshot(platform: .web, outputPath: root.appendingPathComponent("out.png").path, theme: nil, waylandDisplay: nil, device: nil, host: nil, port: nil, proxyJump: nil, bundleId: nil, url: nil, repoPath: nil, allowHostWindow: false, verifyVisual: false, json: true),
                manager: manager, daemonClient: emptyStub
            )
            Issue.record("expected live snapshot refusal")
        } catch {
            #expect(error.localizedDescription.contains("faber inspect --target <id>"))
            #expect(!error.localizedDescription.contains("faber target inspect"))
        }
        do {
            _ = try LiveCommands.run(
                .flow(flowId: "f1", repoPath: root.path, platform: .web, outputDirectory: root.path, theme: nil, device: nil, host: nil, port: nil, proxyJump: nil, bundleId: nil, settleMs: nil, allowHostWindow: false, verifyVisual: false, json: true),
                manager: manager, daemonClient: emptyStub
            )
            Issue.record("expected live flow refusal")
        } catch {
            #expect(!error.localizedDescription.contains("faber app run"))
            #expect(error.localizedDescription.contains("faber app route"))
        }
    }

    @Test("writer.lock contention refuses direct writes before adapter calls without polluting live-wall-state activeErrorCount")
    func writerLockRefusalDoesNotPolluteWallState() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-bug7-lock-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        _ = try writeRouteManifest(in: root)

        let manager = makeManager(in: root)
        let offlineStub = StubDaemonClient(available: false, sessions: [])

        try withWriterLockHeld(in: root) {
            do {
                _ = try LiveCommands.run(
                    .route(
                        routeId: "home", repoPath: root.path, platform: .web, theme: nil,
                        fixture: nil, device: nil, host: nil, port: nil, proxyJump: nil,
                        allowHostWindow: false, json: true
                    ),
                    manager: manager,
                    daemonClient: offlineStub
                )
                Issue.record("expected writer.lock CLI refusal")
            } catch {
                #expect(error.localizedDescription.contains("writer.lock"))
            }
            #expect(!FileManager.default.fileExists(atPath: manager.sessionsFileURL.path))
            #expect(manager.wallStateReport().activeErrorCount == 0)

            // Direct LiveSessionManager navigate/start/stop must refuse BEFORE calling adapter!
            final class CallBox: Sendable {
                let items = Mutex<[String]>([])
            }
            let adapterCalls = CallBox()
            struct RecordingWebAdapter: LiveSurfaceAdapter {
                let calls: CallBox
                let platform: LivePlatform = .web
                let isImplemented = true
                func probe(host: String?) -> LiveCapabilityStatus {
                    LiveCapabilityStatus(platform: .web, tier: 1, available: true, implemented: true, host: "local", tools: [], devices: [])
                }
                func start(options: LiveStartOptions) throws -> LiveSession {
                    calls.items.withLock { $0.append("start") }
                    return LiveSession(sessionId: "web-stub", platform: .web, device: "chromium", posture: .desktop, host: "local", status: "running", startedAt: "2026-12-25T00:00:00Z")
                }
                func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
                    calls.items.withLock { $0.append("stop") }
                    return LiveActionReceipt(ok: true, platform: .web, sessionId: sessionId, action: "stop", detail: "ok", commands: [])
                }
                func navigate(route: RouteDefinition, deepLink: String, fixture: String?, theme: LiveTheme?, session: LiveSession?) throws -> LiveActionReceipt {
                    calls.items.withLock { $0.append("navigate") }
                    return LiveActionReceipt(ok: true, platform: .web, sessionId: session?.sessionId, action: "navigate", detail: "ok", commands: [])
                }
                func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
                    calls.items.withLock { $0.append("input:\(action.actionName)") }
                    return LiveActionReceipt(ok: true, platform: .web, sessionId: session?.sessionId, action: action.actionName, detail: "ok", commands: [])
                }
                func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
                    calls.items.withLock { $0.append("capture") }
                    return LiveCaptureReceipt(ok: true, platform: .web, routeId: nil, theme: nil, fixture: nil, outputPath: outputPath, bytes: 0, commands: [])
                }
            }
            let stubManager = LiveSessionManager(
                sessionsFileURL: root.appendingPathComponent("live-sessions.json"),
                customAdapters: [.web: RecordingWebAdapter(calls: adapterCalls)],
                liveWallStateURL: root.appendingPathComponent("live-wall-state.json")
            )
            let manifest = RouteManifest(
                app: "Demo",
                deepLinkScheme: "demo",
                routes: [RouteDefinition(id: "home", title: "Home", group: "Main", deepLink: "http://127.0.0.1:4173/", fixtures: [], platforms: [.web])]
            )
            do {
                _ = try stubManager.navigate(
                    manifest: manifest, routeId: "home", platform: .web,
                    repoPath: root.path, allowHostWindow: false
                )
                Issue.record("expected navigate writer.lock refusal")
            } catch {
                #expect(LiveSessionStore.isWriterLockRefusal(error))
            }
            do {
                _ = try stubManager.start(platform: .web)
                Issue.record("expected start writer.lock refusal")
            } catch {
                #expect(LiveSessionStore.isWriterLockRefusal(error))
            }
            do {
                _ = try stubManager.stop(platform: .web, sessionId: "web-stub")
                Issue.record("expected stop writer.lock refusal")
            } catch {
                #expect(LiveSessionStore.isWriterLockRefusal(error))
            }
            #expect(adapterCalls.items.withLock { $0 }.isEmpty)
            #expect(stubManager.wallStateReport().activeErrorCount == 0)
        }
    }
}
