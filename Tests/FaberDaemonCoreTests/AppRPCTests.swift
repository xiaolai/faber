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
        for payload in [request("install"), request("build", target: "phone")] {
            #expect(throws: JSONRPCError.self) {
                try router.app(payload) { _, _ in
                    Issue.record("Unsafe command reached host")
                    return 0
                }
            }
        }
        // on: target seed requires a matching local-host session; fails closed when absent or on a named guest.
        #expect(throws: JSONRPCError.self) {
            try router.app(request("seed", fixture: "seeded")) { _, _ in
                Issue.record("Seed hook should execute via executeSeed, not execute")
                return 0
            }
        }
        _ = try router.ledger.startSession(targetId: "desktop", platform: .web, manifestPath: manifest.path)
        let seedReply = try router.app(
            request("seed", fixture: "seeded"),
            execute: { _, _ in
                Issue.record("Seed hook should execute via executeSeed, not execute")
                return 0
            },
            executeSeed: { command, timeout, seedData in
                #expect(command.executable == "seed")
                #expect(command.workingDirectory == root.resolvingSymlinksInPath().path)
                #expect(timeout == 100)
                #expect(seedData == nil)
                return 17
            }
        )
        guard case .object(let seedReceipt) = seedReply else { Issue.record("Missing seed receipt"); return }
        #expect(seedReceipt["ok"] == .bool(false))
        #expect(seedReceipt["exitCode"] == .integer(17))
        #expect(seedReceipt["commands"] == .array([.string("manifest.seed")]))
        #expect(seedReceipt["detail"] == .string("Command failed."))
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

    @Test("Target launchArgs are forwarded after on: target seed hooks and rejected on unsupported platforms")
    func launchArgsAndPreLaunchSeed() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let surface = Surface(image: root.appendingPathComponent("frame.png"))
        let router = try DaemonRouter(paths: DaemonPaths(rootURL: root), runtime: surface)
        let secret = "loopback-token-never-log"
        let seedDataSecret = "seed-secret-never-log"
        let scriptURL = root.appendingPathComponent("seed.sh")
        let markerURL = root.appendingPathComponent("seed-marker.txt")
        let envDumpURL = root.appendingPathComponent("seed-env.txt")
        try """
        #!/bin/sh
        printf '%s\n' "${FABER_SEED_DATA:-}" > "\(markerURL.path)"
        env > "\(envDumpURL.path)"
        exit "${1:-0}"
        """.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        try """
        version: 1
        project: {id: demo, name: Demo}
        targets:
          native:
            platform: macos
            app: com.example.native
            launchArgs: ["--loopback-port", "18432", "--token", "\(secret)"]
          webCustom:
            platform: web
            app: "http://127.0.0.1:3000"
            launchArgs: ["--loopback-port", "18432"]
        fixtures:
          okSeed:
            native: {seed: {on: target, argv: ["./seed.sh", "0"], timeoutMs: 2000}}
          failSeed:
            native: {seed: {on: target, argv: ["./seed.sh", "9"], timeoutMs: 2000}}
          timeoutSeed:
            native: {seed: {on: target, argv: ["/bin/sleep", "2"], timeoutMs: 120}}
          webSeed:
            webCustom: {seed: {on: target, argv: ["./seed.sh", "0"], timeoutMs: 2000}}
        routes:
          home:
            title: Home
            native:
              open: /home
              fixtures:
                okSeed: {seedData: "\(seedDataSecret)"}
            webCustom: {open: /home}
        """.write(to: manifest, atomically: true, encoding: .utf8)

        _ = try router.ledger.startSession(targetId: "native", platform: .macos, manifestPath: manifest.path)
        _ = try router.ledger.startSession(targetId: "webCustom", platform: .web, manifestPath: manifest.path)

        // Unsupported platform fails closed without executing seed or applyTarget.
        #expect(throws: JSONRPCError.self) {
            try router.app(
                request("launch", target: "webCustom", route: "home", fixture: "webSeed"),
                executeSeed: { _, _, _ in
                    Issue.record("Seed must not run for unsupported launchArgs platform")
                    return 0
                },
                launchTarget: { _, _, _ in
                    Issue.record("Unsupported platform must not launch")
                }
            )
        }
        #expect(surface.applied.withLock { $0.isEmpty })

        // Pre-launch seed failure aborts launch and applyTarget cleanly.
        let failReply = try router.app(
            request("launch", target: "native", route: "home", fixture: "failSeed"),
            launchTarget: { _, _, _ in
                Issue.record("Target must not launch when seed hook fails")
            }
        )
        guard case .object(let failObj) = failReply else { Issue.record("Missing fail seed receipt"); return }
        #expect(failObj["ok"] == .bool(false))
        #expect(failObj["exitCode"] == .integer(9))
        #expect(surface.applied.withLock { $0.isEmpty })

        // Pre-launch seed timeout fails closed without launching.
        #expect(throws: JSONRPCError.self) {
            try router.app(
                request("launch", target: "native", route: "home", fixture: "timeoutSeed"),
                launchTarget: { _, _, _ in
                    Issue.record("Target must not launch when seed hook times out")
                }
            )
        }

        // Successful seed runs in isolated temp dir, then launchArgs are forwarded verbatim, and receipt redacts secrets.
        let events = Mutex<[String]>([])
        let okReply = try router.app(
            request("launch", target: "native", route: "home", fixture: "okSeed"),
            launchTarget: { target, _, args in
                #expect(target.platform == .macos)
                #expect(args == ["--loopback-port", "18432", "--token", secret])
                let marker = try String(contentsOf: markerURL, encoding: .utf8)
                #expect(marker.trimmingCharacters(in: .whitespacesAndNewlines) == seedDataSecret)
                events.withLock { $0.append("launched") }
            }
        )
        guard case .object(let okObj) = okReply else { Issue.record("Missing ok launch receipt"); return }
        #expect(okObj["ok"] == .bool(true))
        #expect(okObj["exitCode"] == .integer(0))
        #expect(okObj["effect"] == .string("verified"))
        #expect(events.withLock { $0 } == ["launched"])
        #expect(surface.applied.withLock { $0.count } == 1)
        let encoded = String(decoding: try JSONEncoder().encode(okReply), as: UTF8.self)
        #expect(!encoded.contains(secret))
        #expect(!encoded.contains(seedDataSecret))
        let envDump = try String(contentsOf: envDumpURL, encoding: .utf8)
        let envMap = Dictionary(uniqueKeysWithValues: envDump.split(separator: "\n").compactMap { line -> (String, String)? in
            guard let eq = line.firstIndex(of: "=") else { return nil }
            return (String(line[..<eq]), String(line[line.index(after: eq)...]))
        })
        let seedDir = try #require(envMap["FABER_SEED_DIR"])
        #expect(envMap["HOME"] == seedDir)
        #expect(envMap["TMPDIR"] == seedDir)
        #expect(envMap["FABER_HOME"] == seedDir + "/.faber")
        // Verify parent process environment variables were stripped (not just a single dummy variable).
        let allowedSeedKeys: Set<String> = [
            "HOME", "TMPDIR", "FABER_HOME", "FABER_SEED_DIR", "FABER_SEED_DATA",
            "PATH", "PWD", "SHLVL", "_", "LC_CTYPE", "__CF_USER_TEXT_ENCODING",
        ]
        let leakedParentKeys = Set(envMap.keys).subtracting(allowedSeedKeys)
        #expect(leakedParentKeys.isEmpty)
        let parentOnlyKeys = Set(ProcessInfo.processInfo.environment.keys).subtracting(allowedSeedKeys)
        #expect(!parentOnlyKeys.isEmpty)
        #expect(envMap["HOME"] != ProcessInfo.processInfo.environment["HOME"])
        #expect(!FileManager.default.fileExists(atPath: seedDir))

        // Failing seed hook redacts both flag-bound and positional opaque arguments from FaberErrorLog stderr tail.
        let opaqueArgSecret = "opaque-seed-arg-948271"
        let positionalSecret = "positional-seed-arg-552198"
        let leakScript = root.appendingPathComponent("leak-seed.sh")
        try "#!/bin/sh\necho \"boom $1 $3\" >&2\nexit 5\n".write(to: leakScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: leakScript.path)
        let leakExit = try ManifestHookRunner.runSeedHook(
            RuntimeCommandSpec(executable: "./leak-seed.sh", arguments: [positionalSecret, "--token", opaqueArgSecret], workingDirectory: root.path),
            timeoutMs: 2000,
            seedData: seedDataSecret
        )
        #expect(leakExit == 5)
        let recentLogs = FaberErrorLog.read(source: .daemon, limit: 20)
        #expect(recentLogs.allSatisfy { !$0.message.contains(opaqueArgSecret) && !$0.message.contains(positionalSecret) })
        #expect(recentLogs.contains { $0.component == "app.seedHook" && $0.message.contains("[REDACTED_ARG]") })

        // on: target seed on a named guest device fails closed instead of executing locally.
        _ = try router.ledger.startSession(targetId: "guestOnly", platform: .macos, device: "faber-macos", manifestPath: manifest.path)
        try """
        version: 1
        project: {id: demo, name: Demo}
        targets:
          guestOnly: {platform: macos, app: com.example.native}
        fixtures:
          okSeed:
            guestOnly: {seed: {on: target, argv: ["./seed.sh", "0"], timeoutMs: 2000}}
        routes:
          home: {title: Home, guestOnly: {open: /home}}
        """.write(to: manifest, atomically: true, encoding: .utf8)
        #expect(throws: JSONRPCError.self) {
            try router.app(
                request("seed", target: "guestOnly", fixture: "okSeed"),
                executeSeed: { _, _, _ in
                    Issue.record("on: target seed must not run locally for a named guest device")
                    return 0
                }
            )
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
                revision: session.epoch, platform: session.platform, routeObserved: route.withLock { $0 }, frame: frame,
                nodes: [], consistency: .instrumented, settle: .stable)
        }
    }
}
