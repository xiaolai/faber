#if !FABER_APP_STORE
import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization
import Testing
@testable import FaberDaemonCore

@Suite("Manifest app operations")
struct AppRPCTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var manifest: URL { root.appendingPathComponent("faber.yaml") }

    private func setup() throws -> (DaemonRouter, Surface) {
        let surface = Surface(image: root.appendingPathComponent("frame.png"))
        let router = try DaemonRouter(paths: DaemonPaths(rootURL: root), runtime: surface)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("web"), withIntermediateDirectories: true)
        try """
        version: 1
        project: {id: demo, name: Demo}
        targets:
          desktop:
            platform: web
            app: "https://example.com"
            build: {on: build, argv: ["npm", "run", "a b; echo"], cwd: web, timeoutMs: 1300}
            install: {on: target, argv: ["install"], timeoutMs: 100}
          phone:
            platform: web
            build: {on: build, argv: ["npm"], cwd: "..", timeoutMs: 100}
        fixtures:
          seeded:
            desktop: {seed: {on: target, argv: ["seed"], timeoutMs: 100}}
        routes:
          home:
            title: Home
            desktop: {open: /home}
        """.write(to: manifest, atomically: true, encoding: .utf8)
        return (router, surface)
    }

    private func request(_ op: String, target: String = "desktop", route: String? = nil, fixture: String? = nil) -> JSONValue {
        var fields: [String: JSONValue] = [
            "manifestPath": .string(manifest.path), "targetId": .string(target), "op": .string(op)
        ]
        fields["routeId"] = route.map(JSONValue.string)
        fields["fixture"] = fixture.map(JSONValue.string)
        return .object(fields)
    }

    @Test("Launch and route use only the matching project's unique session and update its epoch")
    func routing() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (router, surface) = try setup()
        let ledger = router.ledger
        let other = try ledger.startSession(targetId: "desktop", platform: .web, manifestPath: root.appendingPathComponent("other.yaml").path)
        #expect(throws: JSONRPCError.self) { try router.handle("app.run", request("route", route: "home")) }
        let session = try ledger.startSession(targetId: "desktop", platform: .web, manifestPath: manifest.path)
        #expect(throws: JSONRPCError.self) { try router.handle("app.run", request("route", route: "missing")) }
        #expect(throws: JSONRPCError.self) { try router.handle("app.run", request("kill")) }
        for payload in [request("launch", route: "home"), request("route", route: "home", fixture: "seeded")] {
            let result = try router.handle("app.run", payload)
            guard case .object(let reply) = result else { Issue.record("Missing app receipt"); return }
            #expect(reply["ok"] == .bool(true))
            #expect(reply["exitCode"] == .integer(0))
            #expect(reply["commands"] == .array([.string("target.set")]))
        }
        #expect(surface.applied.withLock { $0.map { $0["session"] } } == [.string(session.session), .string(session.session)])
        #expect(surface.applied.withLock { $0.last?["fixture"] } == .string("seeded"))
        #expect(try ledger.sessions().first { $0.session == other.session }?.epoch == 1)
        #expect(try ledger.sessions().first { $0.session == session.session }?.epoch == 3)
        for (route, effect) in [(nil, "unverified"), ("unexpected", "failed")] as [(String?, String)] {
            surface.route.withLock { $0 = route }
            let reply = try router.handle("app.run", request("route", route: "home"))
            guard case .object(let result) = reply else { Issue.record("Missing route receipt"); return }
            #expect(result["ok"] == .bool(false))
            #expect(result["effect"] == .string(effect))
        }
        _ = try ledger.startSession(targetId: "desktop", platform: .web, manifestPath: manifest.path)
        #expect(throws: JSONRPCError.self) { try router.handle("app.run", request("route", route: "home")) }
        #expect(surface.applied.withLock { $0.count } == 4)
    }

    @Test("Only explicitly build-side hooks may reach the local argv executor")
    func commands() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (router, _) = try setup()
        let result = try router.app(request("build")) { command, timeout in
            #expect(command.executable == "npm")
            #expect(command.arguments == ["run", "a b; echo"])
            #expect(command.workingDirectory == root.appendingPathComponent("web").resolvingSymlinksInPath().path)
            #expect(timeout == 1300)
            return 42
        }
        guard case .object(let reply) = result else { Issue.record("Missing build receipt"); return }
        #expect(reply["ok"] == .bool(false))
        #expect(reply["exitCode"] == .integer(42))
        for payload in [request("install"), request("seed", fixture: "seeded"), request("build", target: "phone")] {
            #expect(throws: JSONRPCError.self) {
                try router.app(payload) { _, _ in
                    Issue.record("Unsafe command reached host")
                    return 0
                }
            }
        }
        let yaml = try String(contentsOf: manifest, encoding: .utf8)
        for (old, new) in [("npm", "VAR=value"), ("1300", "3600001"), ("npm", #"npm\u0000"#)] {
            try yaml.replacingOccurrences(of: old, with: new).write(to: manifest, atomically: true, encoding: .utf8)
            #expect(throws: JSONRPCError.self) {
                try router.app(request("build")) { _, _ in
                    Issue.record("Invalid manifest command reached host")
                    return 0
                }
            }
        }
    }

    private final class Surface: SessionRuntime {
        let image: URL
        let applied = Mutex<[[String: JSONValue]]>([])
        let route = Mutex<String?>("/home")
        init(image: URL) { self.image = image }
        func start(_ request: SessionStart) throws -> LiveSession { throw JSONRPCError.invalid() }
        func stop(_ session: Session) throws -> StopOutcome { throw JSONRPCError.invalid() }
        func act(_ request: ActRequest, session: Session, previous: InspectObservation) throws -> ActReceipt {
            throw JSONRPCError.invalid()
        }
        func prepareTarget(_ values: [String: JSONValue], session: Session) throws -> TargetUpdate {
            TargetUpdate { self.applied.withLock { $0.append(values) } }
        }
        func inspect(_ request: InspectRequest, session: Session) throws -> InspectObservation {
            let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
            try png.write(to: image)
            let frame = try InspectFrame(clean: .init(image: image.path, px: [1, 1]), unit: .csspx,
                                         toPx: [1, 0, 0, 1, 0, 0], captureKind: .settledStill)
            return try InspectObservation(session: session.session, epoch: session.epoch, snapshot: "p\(session.epoch)",
                revision: session.epoch, platform: .web, routeObserved: route.withLock { $0 }, frame: frame,
                nodes: [], consistency: .instrumented, settle: .stable)
        }
    }
}
#endif
