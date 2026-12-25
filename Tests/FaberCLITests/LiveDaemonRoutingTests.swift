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
        }
        let available: Bool
        let sessions: [DaemonSessionSummary]
        let actDispatch: String
        let targetSetStatus: String?
        let targetSetUnverified: [String]
        let calls = Mutex<[CallRecord]>([])

        init(
            available: Bool = true,
            sessions: [DaemonSessionSummary],
            actDispatch: String = "sent",
            targetSetStatus: String? = "settled",
            targetSetUnverified: [String] = []
        ) {
            self.available = available
            self.sessions = sessions
            self.actDispatch = actDispatch
            self.targetSetStatus = targetSetStatus
            self.targetSetUnverified = targetSetUnverified
        }

        func isAvailable() -> Bool { available }

        func listSessions(platform: FaberPlatform) throws -> [DaemonSessionSummary] {
            calls.withLock { $0.append(CallRecord(method: "session.list", params: .object(["platform": .string(platform.rawValue)]))) }
            return sessions.filter { $0.platform == platform.rawValue }
        }

        func call(_ method: String, params: JSONValue?) throws -> JSONValue {
            calls.withLock { $0.append(CallRecord(method: method, params: params)) }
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
                return .object([
                    "session": .string(sid),
                    "epoch": .unsigned(1),
                    "snapshot": .string("snap-abc"),
                    "actionId": .string("act-1"),
                    "dispatch": .string(actDispatch),
                    "effect": .string(actDispatch == "rejected" ? "unverified" : "verified"),
                    "settle": .string("stable")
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
