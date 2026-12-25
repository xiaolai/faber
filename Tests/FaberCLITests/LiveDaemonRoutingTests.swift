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
        let calls = Mutex<[CallRecord]>([])

        init(available: Bool = true, sessions: [DaemonSessionSummary]) {
            self.available = available
            self.sessions = sessions
        }

        func isAvailable() -> Bool { available }

        func listSessions(platform: FaberPlatform) throws -> [DaemonSessionSummary] {
            calls.withLock { $0.append(CallRecord(method: "session.list", params: .object(["platform": .string(platform.rawValue)]))) }
            return sessions.filter { $0.platform == platform.rawValue }
        }

        func call(_ method: String, params: JSONValue?) throws -> JSONValue {
            calls.withLock { $0.append(CallRecord(method: method, params: params)) }
            switch method {
            case "target.set":
                let sid = sessions.first?.session ?? "sess-1"
                return .object([
                    "resultsBySession": .object([
                        sid: .object(["status": .string("settled"), "epoch": .unsigned(2)])
                    ])
                ])
            case "inspect":
                let sid = sessions.first?.session ?? "sess-1"
                return .object([
                    "session": .string(sid),
                    "epoch": .unsigned(1),
                    "snapshot": .string("snap-abc"),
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
                    "nodes": .array([
                        .object([
                            "ref": .string("@e1"),
                            "role": .string("button"),
                            "name": .string("Continue"),
                            "nativeId": .string("btn-continue"),
                            "bounds": .object(["x": .integer(10), "y": .integer(20), "width": .integer(80), "height": .integer(32)]),
                            "interactive": .bool(true),
                            "enabled": .bool(true)
                        ])
                    ]),
                    "settle": .string("stable")
                ])
            case "act":
                let sid = sessions.first?.session ?? "sess-1"
                return .object([
                    "session": .string(sid),
                    "epoch": .unsigned(1),
                    "snapshot": .string("snap-abc"),
                    "actionId": .string("act-1"),
                    "dispatch": .string("sent"),
                    "effect": .string("verified"),
                    "settle": .string("stable")
                ])
            default:
                return .object(["ok": .bool(true)])
            }
        }
    }

    private func makeManager(in root: URL) -> LiveSessionManager {
        let sessionsURL = root.appendingPathComponent("live-sessions.json")
        let wallURL = root.appendingPathComponent("live-wall-state.json")
        return LiveSessionManager(sessionsFileURL: sessionsURL, liveWallStateURL: wallURL)
    }

    @Test("route/tap/type/key/swipe/posture/ax-tree dispatch via faberd RPC without writing live-sessions.json or polluting errors")
    func routesThroughDaemonRPC() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-bug7-rpc-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let manager = makeManager(in: root)
        let session = DaemonSessionSummary(
            session: "web-daemon-1",
            targetId: "web",
            platform: "web",
            epoch: 1,
            snapshot: "snap-abc",
            device: "chromium",
            routeId: "home",
            host: "local"
        )
        let stub = StubDaemonClient(sessions: [session])

        let routeOut = try LiveCommands.run(
            .route(
                routeId: "settings", repoPath: root.path, platform: .web, theme: .dark,
                fixture: "Populated", device: nil, host: nil, port: nil, proxyJump: nil,
                allowHostWindow: false, json: true
            ),
            manager: manager,
            daemonClient: stub
        )
        #expect(routeOut.exitCode == 0)
        #expect(routeOut.stdout.contains("faberd:target.set"))

        let tapOut = try LiveCommands.run(
            .tap(
                platform: .web, x: 40, y: 50, target: nil, device: nil, host: nil,
                port: nil, proxyJump: nil, allowHostWindow: false, json: true
            ),
            manager: manager,
            daemonClient: stub
        )
        #expect(tapOut.exitCode == 0)
        #expect(tapOut.stdout.contains("faberd:act"))

        let typeOut = try LiveCommands.run(
            .typeText(
                platform: .web, text: "hello", target: "email", device: nil, host: nil,
                port: nil, proxyJump: nil, allowHostWindow: false, json: true
            ),
            manager: manager,
            daemonClient: stub
        )
        #expect(typeOut.exitCode == 0)

        let keyOut = try LiveCommands.run(
            .key(
                platform: .web, name: "Enter", device: nil, host: nil,
                port: nil, proxyJump: nil, allowHostWindow: false, json: true
            ),
            manager: manager,
            daemonClient: stub
        )
        #expect(keyOut.exitCode == 0)

        let swipeOut = try LiveCommands.run(
            .swipe(
                platform: .web, x1: 10, y1: 10, x2: 10, y2: 100, durationMs: 200,
                device: nil, host: nil, port: nil, proxyJump: nil, allowHostWindow: false, json: true
            ),
            manager: manager,
            daemonClient: stub
        )
        #expect(swipeOut.exitCode == 0)

        let postureOut = try LiveCommands.run(
            .posture(platform: .web, state: .tablet, device: nil, host: nil, json: true),
            manager: manager,
            daemonClient: stub
        )
        #expect(postureOut.exitCode == 0)

        let axOut = try LiveCommands.run(
            .axTree(
                platform: .web, process: nil, title: nil, maxDepth: 4,
                device: nil, host: nil, port: nil, proxyJump: nil, allowHostWindow: false, json: true
            ),
            manager: manager,
            daemonClient: stub
        )
        #expect(axOut.exitCode == 0)
        #expect(axOut.stdout.contains("Continue"))

        let methods = stub.calls.withLock { $0.map(\.method) }
        #expect(methods.contains("session.list"))
        #expect(methods.contains("target.set"))
        #expect(methods.contains("act"))
        #expect(methods.contains("inspect"))
        #expect(!FileManager.default.fileExists(atPath: manager.sessionsFileURL.path))
        #expect(manager.wallStateReport().activeErrorCount == 0)
    }

    @Test("writer.lock contention refuses direct write without polluting live-wall-state activeErrorCount")
    func writerLockRefusalDoesNotPolluteWallState() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-bug7-lock-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let lockURL = root.appendingPathComponent("faber.db.writer.lock")
        let fd = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        #expect(fd >= 0)
        defer {
            _ = flock(fd, LOCK_UN)
            Darwin.close(fd)
        }
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)

        let manager = makeManager(in: root)
        let offlineStub = StubDaemonClient(available: false, sessions: [])

        #expect(throws: CLIError.self) {
            _ = try LiveCommands.run(
                .route(
                    routeId: "home", repoPath: root.path, platform: .web, theme: nil,
                    fixture: nil, device: nil, host: nil, port: nil, proxyJump: nil,
                    allowHostWindow: false, json: true
                ),
                manager: manager,
                daemonClient: offlineStub
            )
        }
        #expect(!FileManager.default.fileExists(atPath: manager.sessionsFileURL.path))
        #expect(manager.wallStateReport().activeErrorCount == 0)

        // Direct LiveSessionManager navigate hitting writer.lock also must not pollute wall state.
        struct SucceedingWebAdapter: LiveSurfaceAdapter {
            let platform: LivePlatform = .web
            let isImplemented = true
            func probe(host: String?) -> LiveCapabilityStatus {
                LiveCapabilityStatus(platform: .web, tier: 1, available: true, implemented: true, host: "local", tools: [], devices: [])
            }
            func start(options: LiveStartOptions) throws -> LiveSession {
                LiveSession(sessionId: "web-stub", platform: .web, device: "chromium", posture: .desktop, host: "local", status: "running", startedAt: "2026-12-25T00:00:00Z")
            }
            func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
                LiveActionReceipt(ok: true, platform: .web, sessionId: sessionId, action: "stop", detail: "ok", commands: [])
            }
            func navigate(route: RouteDefinition, deepLink: String, fixture: String?, theme: LiveTheme?, session: LiveSession?) throws -> LiveActionReceipt {
                LiveActionReceipt(ok: true, platform: .web, sessionId: session?.sessionId, action: "navigate", detail: "ok", commands: [])
            }
            func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
                LiveActionReceipt(ok: true, platform: .web, sessionId: session?.sessionId, action: action.actionName, detail: "ok", commands: [])
            }
            func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
                LiveCaptureReceipt(ok: true, platform: .web, routeId: nil, theme: nil, fixture: nil, outputPath: outputPath, bytes: 0, commands: [])
            }
        }
        let stubManager = LiveSessionManager(
            sessionsFileURL: root.appendingPathComponent("live-sessions.json"),
            customAdapters: [.web: SucceedingWebAdapter()],
            liveWallStateURL: root.appendingPathComponent("live-wall-state.json")
        )
        let manifest = RouteManifest(
            app: "Demo",
            deepLinkScheme: "demo",
            routes: [RouteDefinition(id: "home", title: "Home", group: "Main", deepLink: "http://127.0.0.1:4173/", fixtures: [], platforms: [.web])]
        )
        #expect(throws: LiveRuntimeError.self) {
            _ = try stubManager.navigate(
                manifest: manifest, routeId: "home", platform: .web,
                repoPath: root.path, allowHostWindow: false
            )
        }
        #expect(stubManager.wallStateReport().activeErrorCount == 0)
    }
}
