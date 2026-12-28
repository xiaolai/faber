import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization
import Testing
@testable import FaberDaemonCore

@Suite("Declared matrix captures")
struct MatrixRPCTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var manifest: URL { root.appendingPathComponent("faber.yaml") }

    private func router(_ runtime: Surface) throws -> DaemonRouter {
        let router = try DaemonRouter(paths: DaemonPaths(rootURL: root), runtime: runtime)
        try """
        version: 1
        project: {id: project, name: Test}
        targets:
          desktop: {platform: web, viewport: [100, 60]}
          phone: {platform: web}
        fixtures:
          seeded:
            desktop: {seed: {on: target, argv: [unavailable], timeoutMs: 1000}}
        routes:
          home:
            title: Home
            desktop: {open: /index, ready: loaded}
            phone: {open: /phone}
        matrix:
          wide: {target: desktop, route: home, theme: dark}
          narrow: {target: phone, route: home, theme: light}
          seeded: {target: desktop, route: home, fixture: seeded}
          unsupported: {target: desktop, route: home, locale: en-US}
        """.write(to: manifest, atomically: true, encoding: .utf8)
        try router.ledger.startSession(targetId: "desktop", platform: .web, sessionId: "s1", manifestPath: manifest.path)
        return router
    }

    private struct Result: Decodable {
        let runId, artifactsDir, receiptSha256: String
        let exitCode: Int
        let ok: Bool
        let cells: [Cell]
        struct Cell: Decodable {
            let id, target, scenario, route: String
            let session, afterPath, frameSha256, theme, error: String?
            let passed: Bool
            let seedExecuted: Bool?
            let ssim: Double?
        }
    }

    private func run(_ router: DaemonRouter, _ filters: [String: [String]]) throws -> Result {
        var params = filters.mapValues { JSONValue.array($0.map(JSONValue.string)) }
        params["manifestPath"] = .string(manifest.path)
        return try router.handle("matrix.run", .object(params)).decode(Result.self)
    }

    @Test("Filters select declared scenarios on their own sessions, with immutable image and run receipts")
    func selectedScenarios() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = Surface()
        let router = try router(runtime)
        try router.ledger.startSession(targetId: "phone", platform: .web, sessionId: "s2", manifestPath: manifest.path)
        let result = try run(router, ["scenarios": ["wide", "narrow"], "routes": ["home"]])
        #expect(result.ok && result.exitCode == 0)
        #expect(result.cells.map(\.id) == ["narrow", "wide"])
        #expect(result.cells.map(\.session) == ["s2", "s1"])
        #expect(result.cells.map(\.theme) == ["light", "dark"])
        #expect(runtime.applied.withLock { $0.map { $0["routeId"] } } == [.string("home"), .string("home")])
        #expect(runtime.applied.withLock { $0.map { $0["theme"] } } == [.string("light"), .string("dark")])
        for cell in result.cells {
            #expect(cell.passed && cell.ssim == nil)
            let hash = try #require(cell.frameSha256)
            #expect(try router.artifacts.url(for: hash).path == cell.afterPath)
            #expect(try router.artifacts.read(hash) == runtime.png)
        }
        let receipt = try JSONDecoder().decode(JSONValue.self, from: router.artifacts.read(result.receiptSha256))
        guard case .object(let fields) = receipt else { Issue.record("Missing run receipt"); return }
        #expect(fields["runId"] == .string(result.runId))
        #expect(result.artifactsDir == router.paths.artifactsURL.path)
    }

    @Test("Missing, foreign, ambiguous and unsupported targets never dispatch")
    func unavailableTargets() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = Surface()
        let router = try router(runtime)
        let other = root.appendingPathComponent("other.yaml")
        try FileManager.default.copyItem(at: manifest, to: other)
        try router.ledger.startSession(targetId: "phone", platform: .web, manifestPath: other.path)
        try router.ledger.startSession(targetId: "desktop", platform: .web, manifestPath: manifest.path)
        let result = try run(router, [:])
        #expect(!result.ok && result.exitCode == 3)
        #expect(result.cells.count == 4)
        #expect(result.cells.allSatisfy { !$0.passed && $0.afterPath == nil && $0.error != nil })
        #expect(runtime.applied.withLock { $0.isEmpty })
    }

    @Test("Unsupported settings, seed commands and empty or misspelled filters cannot silently pass")
    func unsupported() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = Surface()
        let router = try router(runtime)
        let result = try run(router, ["scenarios": ["seeded", "unsupported"]])
        #expect(!result.ok && result.exitCode == 3)
        #expect(result.cells.allSatisfy { !$0.passed && $0.error != nil })
        for filters in [["targets": ["desktop", "typo"]], ["scenarios": []], ["routes": ["missing"]],
                        ["targets": ["phone"], "scenarios": ["wide"]]] {
            #expect(throws: JSONRPCError.self) { try run(router, filters) }
        }
        #expect(runtime.applied.withLock { $0.isEmpty })
    }

    @Test("Matrix executes declared fixture.seed hooks before capture, redacts receipts, and fails closed on errors")
    func fixtureSeedExecution() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = Surface()
        let router = try DaemonRouter(paths: DaemonPaths(rootURL: root), runtime: runtime)
        let secret = "matrix-seed-secret"
        let markerURL = root.appendingPathComponent("matrix-seeded.txt")
        runtime.markerPath.withLock { $0 = markerURL.path }
        let scriptURL = root.appendingPathComponent("seed.sh")
        try """
        #!/bin/sh
        printf '%s' "${FABER_SEED_DATA:-}" > "\(markerURL.path)"
        exit "${1:-0}"
        """.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        try """
        version: 1
        project: {id: project, name: Test}
        targets:
          desktop: {platform: web, viewport: [100, 60]}
        fixtures:
          okSeed:
            desktop: {seed: {on: target, argv: ["./seed.sh", "0"], timeoutMs: 2000}}
          failSeed:
            desktop: {seed: {on: target, argv: ["./seed.sh", "4"], timeoutMs: 2000}}
          timeoutSeed:
            desktop: {seed: {on: target, argv: ["/bin/sleep", "2"], timeoutMs: 120}}
          escapeSeed:
            desktop: {seed: {on: target, argv: ["./seed.sh", "0"], cwd: "..", timeoutMs: 2000}}
          seedDataOnly:
            desktop: {}
        routes:
          home:
            title: Home
            desktop:
              open: /index
              ready: loaded
              fixtures:
                okSeed: {seedData: "\(secret)"}
                seedDataOnly: {seedData: "legacy-only"}
        matrix:
          seededOk: {target: desktop, route: home, fixture: okSeed}
          seededFail: {target: desktop, route: home, fixture: failSeed}
          seededTimeout: {target: desktop, route: home, fixture: timeoutSeed}
          seededEscape: {target: desktop, route: home, fixture: escapeSeed}
          legacySeedDataOnly: {target: desktop, route: home, fixture: seedDataOnly}
        """.write(to: manifest, atomically: true, encoding: .utf8)
        try router.ledger.startSession(targetId: "desktop", platform: .web, sessionId: "s1", manifestPath: manifest.path)

        let okResult = try run(router, ["scenarios": ["seededOk"]])
        #expect(okResult.ok && okResult.exitCode == 0)
        let okCell = try #require(okResult.cells.first)
        #expect(okCell.passed)
        #expect(okCell.seedExecuted == true)
        #expect(okCell.error == nil)
        #expect(runtime.markerSeenAtApply.withLock { $0 } == secret)
        #expect(try String(contentsOf: markerURL, encoding: .utf8) == secret)
        #expect(runtime.applied.withLock { $0.count } == 1)
        let receiptRaw = String(decoding: try router.artifacts.read(okResult.receiptSha256), as: UTF8.self)
        #expect(!receiptRaw.contains(secret))
        #expect(!receiptRaw.contains("./seed.sh"))

        // Unverified fixture after seed fails closed without a declared fixtureReady marker,
        // passes when fixtureReady is observed with no contradictory fixture node,
        // and fails closed when an explicit faber.fixture node contradicts the requested fixture.
        runtime.unverifiedSettings.withLock { $0 = ["fixture"] }
        let unverifiedNoReady = try run(router, ["scenarios": ["seededOk"]])
        #expect(!unverifiedNoReady.ok && unverifiedNoReady.exitCode == 3)
        #expect(unverifiedNoReady.cells.first?.error == "UNVERIFIED_FIXTURE")

        try """
        version: 1
        project: {id: project, name: Test}
        targets:
          desktop: {platform: web, viewport: [100, 60]}
        fixtures:
          readySeed:
            desktop: {ready: loaded, seed: {on: target, argv: ["./seed.sh", "0"], timeoutMs: 2000}}
        routes:
          home:
            title: Home
            desktop: {open: /index, ready: loaded}
        matrix:
          seededReady: {target: desktop, route: home, fixture: readySeed}
        """.write(to: manifest, atomically: true, encoding: .utf8)
        let readyPass = try run(router, ["scenarios": ["seededReady"]])
        #expect(readyPass.ok && readyPass.exitCode == 0)
        #expect(readyPass.cells.first?.seedExecuted == true)
        #expect(readyPass.cells.first?.passed == true)

        runtime.contradictoryFixtureName.withLock { $0 = "wrong-fixture" }
        let readyContradicted = try run(router, ["scenarios": ["seededReady"]])
        #expect(!readyContradicted.ok && readyContradicted.exitCode == 3)
        #expect(readyContradicted.cells.first?.error == "UNVERIFIED_FIXTURE")
        runtime.contradictoryFixtureName.withLock { $0 = nil }
        runtime.unverifiedSettings.withLock { $0 = [] }

        // on: target seed hook on a named non-host device fails closed instead of executing locally.
        try router.ledger.startSession(targetId: "guest", platform: .macos, device: "faber-macos", sessionId: "s-guest", manifestPath: manifest.path)
        try """
        version: 1
        project: {id: project, name: Test}
        targets:
          desktop: {platform: web, viewport: [100, 60]}
          guest: {platform: macos, viewport: [100, 60]}
        fixtures:
          okSeed:
            desktop: {seed: {on: target, argv: ["./seed.sh", "0"], timeoutMs: 2000}}
            guest: {seed: {on: target, argv: ["./seed.sh", "0"], timeoutMs: 2000}}
          failSeed:
            desktop: {seed: {on: target, argv: ["./seed.sh", "4"], timeoutMs: 2000}}
          timeoutSeed:
            desktop: {seed: {on: target, argv: ["/bin/sleep", "2"], timeoutMs: 120}}
          escapeSeed:
            desktop: {seed: {on: target, argv: ["./seed.sh", "0"], cwd: "..", timeoutMs: 2000}}
          seedDataOnly:
            desktop: {}
        routes:
          home:
            title: Home
            desktop:
              open: /index
              ready: loaded
              fixtures:
                okSeed: {seedData: "\(secret)"}
                seedDataOnly: {seedData: "legacy-only"}
            guest: {open: /index, ready: loaded}
        matrix:
          seededOk: {target: desktop, route: home, fixture: okSeed}
          seededGuest: {target: guest, route: home, fixture: okSeed}
          seededFail: {target: desktop, route: home, fixture: failSeed}
          seededTimeout: {target: desktop, route: home, fixture: timeoutSeed}
          seededEscape: {target: desktop, route: home, fixture: escapeSeed}
          legacySeedDataOnly: {target: desktop, route: home, fixture: seedDataOnly}
        """.write(to: manifest, atomically: true, encoding: .utf8)
        let guestResult = try run(router, ["scenarios": ["seededGuest"]])
        #expect(!guestResult.ok && guestResult.exitCode == 3)
        #expect(guestResult.cells.first?.error == "UNSUPPORTED_TARGET_SEED")

        runtime.applied.withLock { $0.removeAll() }
        let failed = try run(router, ["scenarios": ["seededFail", "seededTimeout", "seededEscape", "legacySeedDataOnly"]])
        #expect(!failed.ok && failed.exitCode == 3)
        let byId = Dictionary(uniqueKeysWithValues: failed.cells.map { ($0.id, $0) })
        #expect(byId["seededFail"]?.error == "SEED_FAILED")
        #expect(byId["seededTimeout"]?.error == "SEED_TIMEOUT")
        #expect(byId["seededEscape"]?.error == "INVALID_SEED")
        #expect(byId["legacySeedDataOnly"]?.error == "UNSUPPORTED_FIXTURE")
        #expect(failed.cells.allSatisfy { !$0.passed })
        #expect(runtime.applied.withLock { $0.isEmpty })
    }

    @Test("Only settled evidence matching the declared route, readiness and viewport qualifies",
          arguments: [Surface.Mode.unobserved, .wrongRoute, .timeout, .wrongViewport, .missingMarker, .offline])
    func unverified(mode: Surface.Mode) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = Surface(mode: mode)
        let router = try router(runtime)
        let result = try run(router, ["targets": ["desktop"], "scenarios": ["wide"]])
        #expect(result.exitCode == 3 && !result.ok)
        #expect(result.cells.count == 1 && result.cells.first?.passed == false)
        #expect(result.cells.first?.ssim == nil)
        #expect(runtime.applied.withLock { $0.count } == 1)
    }

    final class Surface: SessionRuntime {
        enum Mode: Sendable { case stable, unobserved, wrongRoute, timeout, wrongViewport, missingMarker, offline }
        let mode: Mode
        let applied = Mutex<[[String: JSONValue]]>([])
        let unverifiedSettings = Mutex<[String]>([])
        let markerPath = Mutex<String?>(nil)
        let markerSeenAtApply = Mutex<String?>(nil)
        let contradictoryFixtureName = Mutex<String?>(nil)
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        init(mode: Mode = .stable) { self.mode = mode }

        func prepareTarget(_ values: [String: JSONValue], session: Session) throws -> TargetUpdate {
            TargetUpdate(unverifiedSettings: unverifiedSettings.withLock { $0 }) {
                if let path = self.markerPath.withLock({ $0 }),
                   let contents = try? String(contentsOfFile: path, encoding: .utf8) {
                    self.markerSeenAtApply.withLock { $0 = contents }
                }
                self.applied.withLock { $0.append(values) }
                if self.mode == .offline { throw JSONRPCError.offline("Lost runtime") }
            }
        }

        func inspect(_ request: InspectRequest, session: Session) throws -> InspectObservation {
            let path = try #require(session.manifestPath)
            let image = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("live.png")
            try png.write(to: image)
            let frame = try InspectFrame(clean: .init(image: image.path, px: [1, 1]), unit: .csspx,
                                         toPx: [1, 0, 0, 1, 0, 0], captureKind: .settledStill)
            let viewport = try AgentRect(x: 0, y: 0, width: mode == .wrongViewport ? 10 : 100, height: 60)
            let marker = InspectNode(ref: "@e1", role: "region", name: "", nativeId: "loaded", bounds: viewport,
                                     interactive: false, enabled: true)
            var nodes = mode == .missingMarker ? [] : [marker]
            if let wrong = contradictoryFixtureName.withLock({ $0 }) {
                nodes.append(InspectNode(ref: "@e2", role: "staticText", name: wrong, nativeId: "faber.fixture",
                                         bounds: viewport, interactive: false, enabled: true))
            }
            let route = session.targetId == "phone" ? "/phone" : "/index"
            return try InspectObservation(session: session.session, epoch: session.epoch, snapshot: "p1", revision: 1,
                platform: .web, routeObserved: mode == .unobserved ? nil : (mode == .wrongRoute ? "/other" : route),
                frame: frame, nodes: nodes, consistency: .instrumented,
                settle: mode == .timeout ? .timeout : .stable, viewport: viewport)
        }
        func start(_ request: SessionStart) throws -> LiveSession { throw JSONRPCError.invalid() }
        func stop(_ session: Session) throws -> StopOutcome { throw JSONRPCError.invalid() }
        func act(_ request: ActRequest, session: Session, previous: InspectObservation) throws -> ActReceipt {
            throw JSONRPCError.invalid()
        }
    }
}
