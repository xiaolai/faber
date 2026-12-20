import CoreGraphics
import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation
import ImageIO
import Testing
@testable import FaberDaemonCore

/// Generate a real PNG, using a tiny frame by default to exercise dimension rejection.
private func makeValidTestPNG(r: UInt8 = 12, g: UInt8 = 34, b: UInt8 = 56, width: Int = 2, height: Int = 2) -> Data {
    var pixels: [UInt8] = Array(repeating: 0, count: width * height * 4)
    for i in 0..<(width * height) {
        pixels[i * 4 + 0] = r
        pixels[i * 4 + 1] = g
        pixels[i * 4 + 2] = b
        pixels[i * 4 + 3] = 255
    }
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: &pixels,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    let cgImage = ctx.makeImage()!
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, cgImage, nil)
    CGImageDestinationFinalize(dest)
    return data as Data
}

@Suite("6-Cell A/B Web Browser Matrix Evaluator & 27-Case Spec Verification (WI-008)")
struct BrowserMatrixTests {
    // MARK: - Fixture Loader

    private struct WebCasesFixture {
        let required: WebMatrixRequiredSpec
        let cases: [[String: Any]]
    }

    private func loadFixture() throws -> WebCasesFixture {
        let url = try #require(
            Bundle.module.url(forResource: "web-cases", withExtension: "json", subdirectory: "Fixtures"),
            "Missing bundled Fixtures/web-cases.json"
        )
        let data = try Data(contentsOf: url)
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let requiredDict = try #require(root["required"] as? [String: Any])
        let requiredData = try JSONSerialization.data(withJSONObject: requiredDict)
        let required = try JSONDecoder().decode(WebMatrixRequiredSpec.self, from: requiredData)
        let cases = try #require(root["cases"] as? [[String: Any]])
        return WebCasesFixture(required: required, cases: cases)
    }

    private func baseRowDict(required: WebMatrixRequiredSpec, index: Int, side: String) -> [String: Any] {
        let key = required.orderedKeys[index]
        let targetSpec = required.targets[key.target]!
        let versionSpec = required.versions[key.target]!
        var row: [String: Any] = [
            "run": required.run,
            "fixture": required.fixture,
            "viewportCSS": required.viewportCSS,
            "target": key.target,
            "scene": key.scene,
            "side": side,
            "bundle": required.bundles[side]!,
            "product": targetSpec[0],
            "driver": targetSpec[1],
            "observedVersion": versionSpec[0],
            "driverVersion": versionSpec[1],
            "capture": "\(side)-\(index)",
            "freshCapture": true,
        ]
        for check in required.checks {
            row[check] = "passed"
        }
        return row
    }

    private func buildRows(
        required: WebMatrixRequiredSpec,
        caseDict: [String: Any]
    ) throws -> [WebMatrixObservationRow] {
        var grid: [String: [String: Any]] = [:]
        for idx in 0..<required.orderedKeys.count {
            for side in ["A", "B"] {
                grid["\(idx):\(side)"] = baseRowDict(required: required, index: idx, side: side)
            }
        }
        let mutations = caseDict["mutations"] as? [[Any]] ?? []
        for entry in mutations {
            let idx = try #require((entry[0] as? NSNumber)?.intValue)
            let side = try #require(entry[1] as? String)
            let slotKey = "\(idx):\(side)"
            if entry[2] is NSNull {
                grid.removeValue(forKey: slotKey)
            } else if let patch = entry[2] as? [String: Any] {
                var current = grid[slotKey] ?? baseRowDict(required: required, index: idx, side: side)
                for (k, v) in patch {
                    current[k] = v
                }
                grid[slotKey] = current
            }
        }

        var rawRows = Array(grid.values)
        if let appends = caseDict["append"] as? [[Any]] {
            for entry in appends {
                let idx = try #require((entry[0] as? NSNumber)?.intValue)
                let side = try #require(entry[1] as? String)
                let patch = entry[2] as? [String: Any] ?? [:]
                var row = baseRowDict(required: required, index: idx, side: side)
                for (k, v) in patch {
                    row[k] = v
                }
                rawRows.append(row)
            }
        }
        return rawRows.map { WebMatrixObservationRow.fromFlatDictionary($0, checkNames: required.checks) }
    }

    // MARK: - All 27 Spec Cases

    @Test("All 27 cases in web-cases.json match exact pass/fail/incomplete counts, rejected rows, gap count, and exit code")
    func all27WebCasesPass() throws {
        let fixture = try loadFixture()
        #expect(fixture.cases.count == 27)
        #expect(fixture.required.orderedKeys.count == 6)

        for caseDict in fixture.cases {
            let id = try #require(caseDict["id"] as? String)
            let rows = try buildRows(required: fixture.required, caseDict: caseDict)
            let jobOutcome = (caseDict["jobOutcome"] as? String) ?? "known"

            let result = WebMatrixEvaluator.evaluate(
                required: fixture.required,
                rows: rows,
                jobOutcome: jobOutcome
            )

            let expected = try #require(caseDict["expected"] as? [String: Int])
            let expectedCounts = WebMatrixCounts(
                pass: expected["pass"] ?? -1,
                fail: expected["fail"] ?? -1,
                incomplete: expected["incomplete"] ?? -1
            )
            let expectedExit = try #require((caseDict["expectedExit"] as? NSNumber)?.int32Value)
            let expectedRejected = (caseDict["expectedRejected"] as? NSNumber)?.intValue ?? 0
            let expectedGapCount = (caseDict["expectedGapCount"] as? NSNumber)?.intValue ?? expectedCounts.incomplete

            #expect(result.counts == expectedCounts, "Case '\(id)' counts mismatch: got \(result.counts), expected \(expectedCounts)")
            #expect(result.rejected == expectedRejected, "Case '\(id)' rejected mismatch")
            #expect(result.exitCode == expectedExit, "Case '\(id)' exitCode mismatch: got \(result.exitCode), expected \(expectedExit)")
            #expect(result.gapCount == expectedGapCount, "Case '\(id)' gapCount mismatch")
        }
    }

    // MARK: - Targeted Behavioral Invariants

    @Test("Safari unavailable produces 4/6 pass, 2/6 incomplete, exit 3 while Chrome and Firefox remain evaluated")
    func safariUnavailableIsolation() throws {
        let fixture = try loadFixture()
        let safariOffline = try #require(fixture.cases.first { ($0["id"] as? String) == "safari-offline" })
        let rows = try buildRows(required: fixture.required, caseDict: safariOffline)
        let result = WebMatrixEvaluator.evaluate(required: fixture.required, rows: rows)

        #expect(result.requiredCount == 6)
        #expect(result.counts == WebMatrixCounts(pass: 4, fail: 0, incomplete: 2))
        #expect(result.exitCode == 3)
        let safariCells = result.cells.filter { $0.target == "web-safari" }
        #expect(safariCells.count == 2)
        #expect(safariCells.allSatisfy { $0.outcome == .incomplete && $0.hasGap })
        let otherCells = result.cells.filter { $0.target != "web-safari" }
        #expect(otherCells.allSatisfy { $0.outcome == .pass })
    }

    @Test("Single-product defect isolation and confirmed B failure without A (no false regression attribution)")
    func singleProductDefectAndFailureWithoutA() throws {
        let fixture = try loadFixture()

        // 1. Firefox clipping isolates exclusively to web-firefox / filter-dialog
        let ffCase = try #require(fixture.cases.first { ($0["id"] as? String) == "firefox-clipping" })
        let ffResult = WebMatrixEvaluator.evaluate(
            required: fixture.required,
            rows: try buildRows(required: fixture.required, caseDict: ffCase)
        )
        #expect(ffResult.exitCode == 1)
        let failedFF = ffResult.cells.filter { $0.outcome == .fail }
        #expect(failedFF.count == 1)
        #expect(failedFF.first?.target == "web-firefox")
        #expect(failedFF.first?.scene == "filter-dialog")
        #expect(failedFF.first?.regressionAttributed == true)
        #expect(failedFF.first?.failedChecks == ["layout"])

        // 2. Confirmed B failure without A preserves failure (exit 1) WITHOUT claiming regression
        let noACase = try #require(fixture.cases.first { ($0["id"] as? String) == "confirmed-failure-without-A" })
        let noAResult = WebMatrixEvaluator.evaluate(
            required: fixture.required,
            rows: try buildRows(required: fixture.required, caseDict: noACase)
        )
        #expect(noAResult.exitCode == 1)
        #expect(noAResult.gapCount == 1)
        let failedSafari = try #require(noAResult.cells.first { $0.target == "web-safari" && $0.scene == "list" })
        #expect(failedSafari.outcome == .fail)
        #expect(failedSafari.baselineValid == false)
        #expect(failedSafari.regressionAttributed == false)
        #expect(failedSafari.failedChecks == ["keyboard"])
    }

    @Test("Capture reuse across A/B and across scenes invalidates all affected cells")
    func captureReuseInvalidatesAffectedCells() throws {
        let fixture = try loadFixture()
        let crossScene = try #require(fixture.cases.first { ($0["id"] as? String) == "reused-capture-between-scenes" })
        let result = WebMatrixEvaluator.evaluate(
            required: fixture.required,
            rows: try buildRows(required: fixture.required, caseDict: crossScene)
        )
        #expect(result.exitCode == 3)
        #expect(result.counts == WebMatrixCounts(pass: 4, fail: 0, incomplete: 2))
        let reusedCells = result.cells.filter(\.captureReused)
        #expect(reusedCells.count == 2)
    }

    @Test("Version drift and duplicate failing candidate B preserve diagnostics without picking a winner")
    func versionDriftAndDuplicateFailingCandidate() throws {
        let fixture = try loadFixture()
        let driftCase = try #require(fixture.cases.first { ($0["id"] as? String) == "nonempty-version-drift" })
        let driftResult = WebMatrixEvaluator.evaluate(
            required: fixture.required,
            rows: try buildRows(required: fixture.required, caseDict: driftCase)
        )
        #expect(driftResult.exitCode == 3)
        #expect(driftResult.counts == WebMatrixCounts(pass: 5, fail: 0, incomplete: 1))

        let dupCase = try #require(fixture.cases.first { ($0["id"] as? String) == "duplicate-failing-side" })
        let dupResult = WebMatrixEvaluator.evaluate(
            required: fixture.required,
            rows: try buildRows(required: fixture.required, caseDict: dupCase)
        )
        #expect(dupResult.exitCode == 3)
        #expect(dupResult.counts == WebMatrixCounts(pass: 5, fail: 0, incomplete: 1))
        let dupCell = try #require(dupResult.cells.first { $0.target == "web-firefox" && $0.scene == "filter-dialog" })
        #expect(dupCell.outcome == .incomplete)
        #expect(dupCell.preservedDuplicateFailures == ["layout"])
    }

    // MARK: - Blocker 3: 3 Codex Counterexamples (27 -> 30/30 Suite)

    @Test("Codex Counterexample 1: empty scenes and empty rows are rejected (exit 2, never exit 0)")
    func counterexample1EmptyScenesAndRowsRejected() throws {
        let fixture = try loadFixture()
        let emptySpec = WebMatrixRequiredSpec(
            targets: fixture.required.targets,
            scenes: [],
            viewportCSS: fixture.required.viewportCSS,
            fixture: fixture.required.fixture,
            checks: fixture.required.checks,
            bundles: fixture.required.bundles,
            versions: fixture.required.versions,
            run: fixture.required.run
        )
        let result = WebMatrixEvaluator.evaluate(required: emptySpec, rows: [])
        #expect(result.exitCode == 2)
        #expect(result.ok == false)
        #expect(!result.specErrors.isEmpty)
        #expect(result.counts == WebMatrixCounts(pass: 0, fail: 0, incomplete: 0))

        // Also reject empty targets even if scenes are non-empty
        let emptyTargetsSpec = WebMatrixRequiredSpec(
            targets: [:],
            scenes: fixture.required.scenes,
            viewportCSS: fixture.required.viewportCSS,
            fixture: fixture.required.fixture,
            checks: fixture.required.checks,
            bundles: fixture.required.bundles,
            versions: fixture.required.versions,
            run: fixture.required.run
        )
        let emptyTargetsResult = WebMatrixEvaluator.evaluate(required: emptyTargetsSpec, rows: [])
        #expect(emptyTargetsResult.exitCode == 2)
        #expect(emptyTargetsResult.ok == false)
        #expect(!emptyTargetsResult.specErrors.isEmpty)
    }

    @Test("Codex Counterexample 2: duplicate scene declaration with 6 rows is rejected (requires 6 distinct keys & 12 unique captures)")
    func counterexample2DuplicateSceneRejected() throws {
        let fixture = try loadFixture()
        let dupSceneSpec = WebMatrixRequiredSpec(
            targets: fixture.required.targets,
            scenes: ["list", "list"],
            viewportCSS: fixture.required.viewportCSS,
            fixture: fixture.required.fixture,
            checks: fixture.required.checks,
            bundles: fixture.required.bundles,
            versions: fixture.required.versions,
            run: fixture.required.run
        )
        // Build 6 observations (A & B for each of the 3 products on "list" only)
        var sixRows: [WebMatrixObservationRow] = []
        for (idx, target) in WebMatrixRequiredSpec.canonicalTargetOrder.enumerated() {
            let tSpec = fixture.required.targets[target]!
            let vSpec = fixture.required.versions[target]!
            for side in ["A", "B"] {
                sixRows.append(WebMatrixObservationRow(
                    run: fixture.required.run,
                    fixture: fixture.required.fixture,
                    viewportCSS: fixture.required.viewportCSS,
                    target: target,
                    scene: "list",
                    side: side,
                    bundle: fixture.required.bundles[side],
                    product: tSpec[0],
                    driver: tSpec[1],
                    observedVersion: vSpec[0],
                    driverVersion: vSpec[1],
                    capture: "\(side)-dup-\(idx)",
                    freshCapture: true,
                    checks: Dictionary(uniqueKeysWithValues: fixture.required.checks.map { ($0, "passed") })
                ))
            }
        }
        #expect(sixRows.count == 6)
        let result = WebMatrixEvaluator.evaluate(required: dupSceneSpec, rows: sixRows)
        #expect(result.exitCode == 2)
        #expect(result.ok == false)
        #expect(result.specErrors.contains { $0.contains("duplicate") })
    }

    @Test("Codex Counterexample 3: missing or empty bundle ID on both spec and observation never passes equality")
    func counterexample3MissingBundleRejected() throws {
        let fixture = try loadFixture()
        let missingABundleSpec = WebMatrixRequiredSpec(
            targets: fixture.required.targets,
            scenes: fixture.required.scenes,
            viewportCSS: fixture.required.viewportCSS,
            fixture: fixture.required.fixture,
            checks: fixture.required.checks,
            bundles: ["B": fixture.required.bundles["B"]!],
            versions: fixture.required.versions,
            run: fixture.required.run
        )
        let baseRows = try buildRows(required: fixture.required, caseDict: [:])
        let nilARows = baseRows.map { row in
            row.side == "A"
                ? WebMatrixObservationRow(
                    run: row.run, fixture: row.fixture, viewportCSS: row.viewportCSS,
                    target: row.target, scene: row.scene, side: row.side,
                    bundle: nil, product: row.product, driver: row.driver,
                    observedVersion: row.observedVersion, driverVersion: row.driverVersion,
                    capture: row.capture, freshCapture: row.freshCapture, checks: row.checks
                )
                : row
        }
        let missingResult = WebMatrixEvaluator.evaluate(required: missingABundleSpec, rows: nilARows)
        #expect(missingResult.exitCode == 2)
        #expect(missingResult.ok == false)
        #expect(missingResult.specErrors.contains { $0.contains("bundles[A]") })

        let emptyStringBundleSpec = WebMatrixRequiredSpec(
            targets: fixture.required.targets,
            scenes: fixture.required.scenes,
            viewportCSS: fixture.required.viewportCSS,
            fixture: fixture.required.fixture,
            checks: fixture.required.checks,
            bundles: ["A": "", "B": fixture.required.bundles["B"]!],
            versions: fixture.required.versions,
            run: fixture.required.run
        )
        let emptyResult = WebMatrixEvaluator.evaluate(required: emptyStringBundleSpec, rows: nilARows)
        #expect(emptyResult.exitCode == 2)
        #expect(emptyResult.ok == false)
    }

    // MARK: - Blocker 3: Server-Side runId Formal Evaluation & Strict jobOutcome

    @Test("matrix.web.evaluate enforces runId-backed formal evaluation, rejects self-reported counts, and never defaults omitted jobOutcome to known")
    func serverSideRunIdFormalEvaluation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("faber-matrix-formal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = PoolMockW3CTransport()
        let router = try router(root, transport: transport)
        let fixture = try loadFixture()
        let rows = try buildRows(required: fixture.required, caseDict: [:])

        // Relabeling a tiny PNG twelve times must fail. The independent sessions below
        // intentionally produce identical pixels at the correct measured dimensions.
        let sharedValidPNG = makeValidTestPNG(r: 20, g: 120, b: 220)
        var captureArtifacts: [String: String] = [:]
        for row in rows {
            if let cap = row.capture {
                captureArtifacts[cap] = try router.artifacts.put(sharedValidPNG)
            }
        }
        #expect(captureArtifacts.count == 12)

        let frozen = DaemonRouter.FrozenWebMatrixRun(
            runId: "run-formal-001",
            required: fixture.required,
            rows: rows,
            captureArtifacts: captureArtifacts,
            jobOutcome: "known"
        )
        #expect(throws: JSONRPCError.self) { _ = try router.freezeWebMatrixRun(frozen) }
        let measured = try router.handle("matrix.web.observe", plan())
        #expect(try measured.decode(WebMatrixEvaluationResult.self).counts.pass == 6)
        #expect(Set(await transport.deletedSessionIds).count == 12)

        // 0. Write-once enforcement: overwriting an existing runId pointer MUST be rejected.
        #expect(throws: JSONRPCError.self) {
            _ = try router.handle("matrix.web.observe", plan())
        }

        // 1. Formal runId evaluation succeeds with exit 0
        let formalReply = try router.handle("matrix.web.evaluate", .object(["runId": .string("run-formal-001")]))
        let formalResult = try formalReply.decode(WebMatrixEvaluationResult.self)
        #expect(formalResult.exitCode == 0)
        #expect(formalResult.counts == WebMatrixCounts(pass: 6, fail: 0, incomplete: 0))
        if case .object(let obj) = formalReply {
            #expect(obj["evaluationMode"] == .string("formal"))
            guard case .array(let evidence) = obj["evidence"], case .object(let sample) = evidence.first,
                  case .string(let digest) = sample["digest"] else {
                Issue.record("Missing immutable observation evidence")
                return
            }
            #expect(evidence.count == 12)
            try FileManager.default.removeItem(at: router.artifacts.url(for: digest))
            let recheck = try router.handle("matrix.web.evaluate", .object(["runId": .string("run-formal-001")]))
            #expect(try recheck.decode(WebMatrixEvaluationResult.self).counts.pass == 0)
        } else {
            Issue.record("Expected JSON object reply")
        }

        // 2. Self-reported pass counts MUST be rejected
        #expect(throws: JSONRPCError.self) {
            _ = try router.handle("matrix.web.evaluate", .object([
                "runId": .string("run-formal-001"),
                "counts": .object(["pass": .integer(6), "fail": .integer(0), "incomplete": .integer(0)]),
            ]))
        }

        // 3. Mixing runId with caller-supplied rows MUST be rejected
        #expect(throws: JSONRPCError.self) {
            _ = try router.handle("matrix.web.evaluate", .object([
                "runId": .string("run-formal-001"),
                "rows": try JSONValue(encoding: rows),
            ]))
        }

        #expect(throws: JSONRPCError.self) {
            _ = try router.handle("matrix.web.evaluate", .object([
                "runId": .string("run-formal-001"), "jobOutcome": .string("known")
            ]))
        }

        // 4. Offline evaluation omitting jobOutcome MUST NOT default to "known" (returns exit 5 / unknown)
        let omittedOutcomeReply = try router.handle("matrix.web.evaluate", .object([
            "required": try JSONValue(encoding: fixture.required),
            "rows": try JSONValue(encoding: rows),
        ]))
        let omittedResult = try omittedOutcomeReply.decode(WebMatrixEvaluationResult.self)
        #expect(omittedResult.exitCode == 5)
        #expect(omittedResult.jobOutcome == "unknown")
    }

    @Test("Blocker 2: freezeWebMatrixRun rejects 8-byte PNG stubs, JSON receipts, and duplicate product/driver specs")
    func blocker2RejectsStubsJsonAndAliasedSpecs() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("faber-matrix-b2-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
        let fixture = try loadFixture()
        let rows = try buildRows(required: fixture.required, caseDict: [:])

        // 1. 8-byte PNG signature + ASCII stub MUST be rejected
        var stubArtifacts: [String: String] = [:]
        for row in rows {
            if let cap = row.capture {
                let stub = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(cap.utf8)
                stubArtifacts[cap] = try router.artifacts.put(stub)
            }
        }
        #expect(throws: JSONRPCError.self) {
            _ = try router.freezeWebMatrixRun(DaemonRouter.FrozenWebMatrixRun(
                runId: "run-stub-001",
                required: fixture.required,
                rows: rows,
                captureArtifacts: stubArtifacts,
                jobOutcome: "known"
            ))
        }

        // 2. JSON receipt blob impersonating a PNG MUST be rejected
        var jsonArtifacts: [String: String] = [:]
        for row in rows {
            if let cap = row.capture {
                let jsonBlob = Data("{\"ok\":true,\"capture\":\"\(cap)\"}".utf8)
                jsonArtifacts[cap] = try router.artifacts.put(jsonBlob)
            }
        }
        #expect(throws: JSONRPCError.self) {
            _ = try router.freezeWebMatrixRun(DaemonRouter.FrozenWebMatrixRun(
                runId: "run-json-001",
                required: fixture.required,
                rows: rows,
                captureArtifacts: jsonArtifacts,
                jobOutcome: "known"
            ))
        }

        // 3. Aliased 3-target spec where all 3 keys bind to chrome/chromedriver MUST be rejected (exit 2)
        let aliasedSpec = WebMatrixRequiredSpec(
            targets: [
                "web-safari": ["chrome", "chromedriver"],
                "web-chrome": ["chrome", "chromedriver"],
                "web-firefox": ["chrome", "chromedriver"],
            ],
            scenes: fixture.required.scenes,
            viewportCSS: fixture.required.viewportCSS,
            fixture: fixture.required.fixture,
            checks: fixture.required.checks,
            bundles: fixture.required.bundles,
            versions: fixture.required.versions,
            run: fixture.required.run
        )
        let aliasedEval = WebMatrixEvaluator.evaluate(required: aliasedSpec, rows: rows)
        #expect(aliasedEval.exitCode == 2)
        #expect(aliasedEval.ok == false)
        #expect(aliasedEval.specErrors.contains { $0.contains("canonical") || $0.contains("duplicate") })

        // Freezing an aliased spec MUST also throw
        let validPNG = makeValidTestPNG()
        var validArtifacts: [String: String] = [:]
        for row in rows {
            if let cap = row.capture {
                validArtifacts[cap] = try router.artifacts.put(validPNG)
            }
        }
        #expect(throws: JSONRPCError.self) {
            _ = try router.freezeWebMatrixRun(DaemonRouter.FrozenWebMatrixRun(
                runId: "run-aliased-001",
                required: aliasedSpec,
                rows: rows,
                captureArtifacts: validArtifacts,
                jobOutcome: "known"
            ))
        }
    }

    private func router(_ root: URL, transport: PoolMockW3CTransport, safari: Bool = true) throws -> DaemonRouter {
        let paths = DaemonPaths(rootURL: root)
        let runtime = RuntimeSessions(paths: paths, windows: LocalVMManager(executor: MatrixGuest(), vmRootDirectory: root),
            w3cClient: W3CWebDriverClient(transport: transport), w3cEndpoints: [
                .safari: URL(string: "http://127.0.0.1:4444")!, .chrome: URL(string: "http://127.0.0.1:9515")!,
                .firefox: URL(string: "http://127.0.0.1:4445")!
            ], w3cGuestBundles: [
                .safari: .init(bundleIdentifier: "com.apple.Safari", safariWebDriverEnabled: safari),
                .chrome: .init(bundleIdentifier: "com.google.Chrome"), .firefox: .init(bundleIdentifier: "org.mozilla.firefox")
            ])
        return try DaemonRouter(paths: paths, runtime: runtime,
            governor: ResourceGovernor(physicalRAM: 64 << 30, capacity: { _ in 200 << 30 }))
    }

    private func plan() throws -> JSONValue {
        let base = try loadFixture().required
        let spec = WebMatrixRequiredSpec(targets: base.targets, scenes: base.scenes, viewportCSS: base.viewportCSS,
            fixture: base.fixture, checks: base.checks, bundles: base.bundles, versions: [
                "web-safari": ["s1", "sd1"], "web-chrome": ["134.0.6998.89", "134.0.6998.89"],
                "web-firefox": ["136.0", "0.36.0"]
            ], run: "run-formal-001")
        return try JSONValue(encoding: DaemonRouter.WebObservationRequest(required: spec, scenes: base.scenes.map {
            .init(id: $0, baseline: "http://127.0.0.1:4173/\($0)?build=A#ready",
                  candidate: "http://127.0.0.1:4173/\($0)?build=B#ready", actionID: "go")
        }))
    }

    @Test("Missing Safari leaves 4/6 with eight independent sessions and no leaked drivers")
    func threeBrowserPoolContinuesWhenSafariUnavailable() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = PoolMockW3CTransport()
        let router = try router(root, transport: transport, safari: false)
        let reply = try router.handle("matrix.web.observe", plan())
        let result = try reply.decode(WebMatrixEvaluationResult.self)
        #expect(result.exitCode == 3)
        #expect(result.counts == WebMatrixCounts(pass: 4, fail: 0, incomplete: 2))
        #expect(Set(await transport.deletedSessionIds).count == 8)
        #expect(try router.ledger.sessions().isEmpty)
        #expect(try router.guestScheduler().store.activeRecords().isEmpty)
    }

    @Test("Wrong query, build and undersized frames cannot qualify. Input delivery without change cannot pass.")
    func invalidEvidence() throws {
        for fault in ["url", "build", "tiny", "inert"] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let router = try router(root, transport: PoolMockW3CTransport(fault: fault))
            let result = try router.handle("matrix.web.observe", plan()).decode(WebMatrixEvaluationResult.self)
            #expect(result.exitCode == (fault == "inert" ? 1 : 3))
            #expect(result.counts.pass == 0)
            #expect(try router.ledger.sessions().isEmpty)
        }
    }

    @Test("Unconfigured product refuses before reservation and guest probe binds HTTP to the same Tart VM")
    func probeAndReservation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        for endpoints: [WebBrowserProduct: URL] in [[:], [.chrome: URL(string: "http://127.0.0.1:9515")!]] {
            let runtime = RuntimeSessions(paths: paths, w3cEndpoints: endpoints, w3cGuestBundles: [:])
            let router = try DaemonRouter(paths: paths, runtime: runtime)
            let initial = router.governor.usage.reservedBytes
            for _ in 0..<2 {
                #expect(throws: JSONRPCError.self) {
                    try router.handle("session.start", .object(["targetId": .string("web-chrome"), "platform": .string("web")]))
                }
            }
            #expect(try router.guestScheduler().store.activeRecords().isEmpty)
            #expect(router.governor.usage.reservedBytes == initial)
        }
        let transport = GuestWebDriverTransport(executor: MatrixGuest())
        let bundle = try transport.probe(.chrome, endpoint: URL(string: "http://127.0.0.1:9515")!)
        #expect(bundle.bundleIdentifier == "com.google.Chrome")
        #expect(bundle.bundleVersion == "134.0.6998.89")
        #expect(throws: WebBrowserIdentityError.self) {
            try transport.probe(.firefox, endpoint: URL(string: "http://127.0.0.1:9515")!)
        }
    }

    @Test("A failed viewport calibration releases only a confirmed closed W3C session", arguments: ["", "delete", "malformed", "missing", "errorPayload", "noSession"])
    func browserStartRollback(fault: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = PoolMockW3CTransport(fault: fault)
        let daemon = try router(root, transport: transport)
        func start(_ width: Int64) throws -> Session {
            try daemon.handle("session.start", .object(["targetId": .string("web-safari"),
                "platform": .string("web"), "baseURL": .string("http://127.0.0.1:4173"),
                "viewport": .array([.integer(width), .integer(720)])])).decode(Session.self)
        }
        #expect(throws: (any Error).self) { try start(120) }
        if fault.isEmpty || fault == "noSession" {
            #expect(try daemon.guestScheduler().store.activeRecords().isEmpty)
            #expect(await transport.deletedSessionIds.count == 1)
            let retry = try start(1024)
            _ = try daemon.handle("session.stop", .object(["session": .string(retry.session)]))
            #expect(await transport.deletedSessionIds.count == 2)
        } else {
            #expect(try !daemon.guestScheduler().store.activeRecords().isEmpty)
            #expect(throws: (any Error).self) { try start(1024) }
            #expect(await transport.deletedSessionIds.isEmpty)
        }
    }

    @Test("W3C binds applied settings to one bracketed shot and keeps drifting previews sampled")
    func measuredConsoleSettings() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = PoolMockW3CTransport()
        let daemon = try router(root, transport: transport)
        let runtime = try #require(daemon.runtime as? RuntimeSessions)
        let live = try daemon.handle("session.start", .object(["targetId": .string("web-chrome"),
            "platform": .string("web"), "baseURL": .string("http://127.0.0.1:4173"),
            "viewport": .array([.integer(1024), .integer(720)])])).decode(Session.self)
        defer { _ = try? daemon.handle("session.stop", .object(["session": .string(live.session)])) }
        let request = try InspectRequest(session: live.session, epoch: live.epoch, timeoutMs: 5000)
        let fields: [String: JSONValue] = ["contrast": .string("normal"), "textScale": .integer(1),
            "locale": .string("en-US"), "fixture": .string("demo-200"), "theme": .string("light")]
        let names = fields.keys.sorted()
        let first = try runtime.inspect(request, session: live)
        #expect(try runtime.consoleWebFrame(live).captureKind == .settledStill)
        #expect(runtime.unverifiedWebSettings(names, fields: fields, observation: first).isEmpty)
        let uninstrumented = try InspectObservation(session: first.session, epoch: first.epoch,
            snapshot: first.snapshot, revision: first.revision, platform: .web, frame: first.frame,
            nodes: first.nodes, consistency: .bracketed, settle: .stable, skewBoundMs: 1)
        #expect(runtime.unverifiedWebSettings(names, fields: fields, observation: uninstrumented) == names)
        var mismatch = fields
        mismatch["fixture"] = .string("typical")
        #expect(runtime.unverifiedWebSettings(names, fields: mismatch, observation: first) == ["fixture"])
        let second = try runtime.inspect(request, session: live)
        #expect(runtime.unverifiedWebSettings(names, fields: fields, observation: first) == names)
        let input = try PreviewInputRequest(session: live.session, epoch: live.epoch, width: 2048,
            height: 1440, action: .init(op: .tap, norm: [0.1, 0.1]))
        let (_, kind) = try runtime.sendPreviewInput(input, session: live)
        #expect(kind == .sampledPreview)
        #expect(runtime.unverifiedWebSettings(names, fields: fields, observation: second) == names)
        await transport.beginSettingsDrift()
        #expect(try runtime.consoleWebFrame(live).captureKind == .sampledPreview)
        let drifting = try runtime.inspect(request, session: live)
        #expect(!drifting.isGradable)
        #expect(runtime.unverifiedWebSettings(names, fields: fields, observation: drifting) == names)
    }

    @Test("WebDriver daemon start, route, inspect, stale ref, act, restart and stop")
    func coldStartThroughRouter() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = PoolMockW3CTransport()
        let first = try router(root, transport: transport)
        let live = try first.handle("session.start", .object(["targetId": .string("web-chrome"), "platform": .string("web"),
            "baseURL": .string("http://127.0.0.1:4173"), "viewport": .array([.integer(1024), .integer(720)])])).decode(Session.self)
        let id = JSONValue.string(live.session)
        #expect(await transport.openedURLs == ["http://127.0.0.1:4173"])
        _ = try first.handle("target.set", .object(["session": id, "routeId": .string("/list?build=A#ready")]))
        let inspect = try JSONValue(encoding: InspectRequest(session: live.session, epoch: live.epoch + 1, timeoutMs: 5000))
        let observed = try first.handle("inspect", inspect).decode(InspectObservation.self)
        #expect(observed.routeObserved == "http://127.0.0.1:4173/list?build=A#ready")
        #expect(observed.frame.clean.px == [2048, 1440])
        #expect(observed.nodes.first?.nativeId == "go")
        func tap(_ ref: String) throws -> ActReceipt {
            let action = try ActRequest(session: live.session, epoch: observed.epoch, snapshot: observed.snapshot,
                actionId: UUID().uuidString, action: .init(op: .tap, ref: ref), timeoutMs: 5000, thenInspect: true)
            return try first.handle("act", JSONValue(encoding: action)).decode(ActReceipt.self)
        }
        #expect(throws: AgentFailure.self) { try tap("@e99") }
        #expect(await transport.clicks == 0)
        let receipt = try tap("@e1")
        #expect(receipt.effect == .verified)
        #expect(receipt.observation?.isGradable == true)
        let second = try router(root, transport: transport)
        try second.recoverReservations()
        let reloaded = try second.handle("inspect", inspect).decode(InspectObservation.self)
        #expect(reloaded.routeObserved == observed.routeObserved)
        #expect(reloaded.snapshot != observed.snapshot)
        _ = try second.handle("session.stop", .object(["session": id]))
        #expect(await transport.deletedSessionIds.count == 1)
        #expect(try second.ledger.sessions().isEmpty)
    }

    @Test("Med 2: deleting Baseline (A) image marks card, detail, summary, and ledger history INCOMPARABLE in lockstep")
    func deletedBaselineAMarksAllFourSurfacesIncomparable() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-med2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let beforeURL = dir.appendingPathComponent("baseline-A.png")
        let afterURL = dir.appendingPathComponent("candidate-B.png")
        try makeValidTestPNG(r: 10, g: 20, b: 30).write(to: beforeURL)
        try makeValidTestPNG(r: 10, g: 20, b: 30).write(to: afterURL)

        // Before deletion: both A & B decode cleanly -> PASS across all 4 surfaces
        let initialState = ReviewEvidenceAvailability.evaluateCell(
            passed: true,
            evidenceStatus: "pass",
            incomparableReason: nil,
            beforeImagePath: beforeURL.path,
            afterImagePath: afterURL.path
        )
        #expect(initialState.hasReadableBefore == true)
        #expect(initialState.hasReadableAfter == true)
        #expect(initialState.isFormallyPassed == true)
        #expect(initialState.isIncomparable == false)
        #expect(initialState.badgeLabel == "Pass")
        #expect(initialState.incomparableReason == nil)

        let initialSummary = ReviewEvidenceAvailability.summarizeVerdict(
            states: [initialState],
            evidenceStatuses: ["pass"],
            captureOnly: false
        )
        #expect(initialSummary.verdict == "PASS")

        // Delete Baseline (A) image from disk
        try FileManager.default.removeItem(at: beforeURL)

        // After deletion: card, detail, summary, and history MUST ALL report INCOMPARABLE (never PASS)
        let afterDeleteState = ReviewEvidenceAvailability.evaluateCell(
            passed: true,
            evidenceStatus: "pass",
            incomparableReason: nil,
            beforeImagePath: beforeURL.path,
            afterImagePath: afterURL.path
        )
        #expect(afterDeleteState.hasReadableBefore == false)
        #expect(afterDeleteState.hasReadableAfter == true)
        #expect(afterDeleteState.isFormallyPassed == false)
        #expect(afterDeleteState.isIncomparable == true)
        #expect(afterDeleteState.badgeLabel == "Incomparable")
        #expect(afterDeleteState.incomparableReason?.contains("Baseline (A)") == true)

        let afterDeleteSummary = ReviewEvidenceAvailability.summarizeVerdict(
            states: [afterDeleteState],
            evidenceStatuses: ["pass"],
            captureOnly: false
        )
        #expect(afterDeleteSummary.verdict == "INCOMPARABLE")
    }
}

private struct MatrixGuest: RuntimeCommandExecutor {
    func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
        let guest = LocalVMManager.defaultVMName(for: .macos)
        guard spec.executable == "tart" else { throw POSIXError(.EINVAL) }
        if spec.arguments.starts(with: ["get", guest]) {
            return .init(exitCode: 0, stdoutString: #"{"Memory":8192,"State":"running"}"#)
        }
        guard spec.arguments.starts(with: ["exec", guest, "--"]) else { throw POSIXError(.EINVAL) }
        if spec.arguments.contains("/usr/bin/plutil") {
            return .init(exitCode: 0, stdoutString: spec.arguments.contains("CFBundleIdentifier") ? "com.google.Chrome" : "134.0.6998.89")
        }
        guard spec.arguments.contains("/usr/bin/curl"), spec.arguments.last == "http://127.0.0.1:9515/status"
        else { throw POSIXError(.EINVAL) }
        return .init(exitCode: 0, stdoutString: #"{"value":{"ready":true}}"# + "\n200")
    }
}

private actor PoolMockW3CTransport: WebDriverHTTPTransport {
    private var sessionCounter = 0
    private var drifting = false
    private var dark = false
    func beginSettingsDrift() { drifting = true }
    private let fault: String
    var clicks: Int { clickCountBySession.values.reduce(0, +) }
    private static let image = makeValidTestPNG(width: 2048, height: 1440).base64EncodedString()
    private(set) var openedURLs: [String] = []
    private var currentURLBySession: [String: String] = [:]
    private var keyCountBySession: [String: Int] = [:]
    private var clickCountBySession: [String: Int] = [:]
    private(set) var deletedSessionIds: [String] = []

    init(fault: String = "") {
        self.fault = fault
    }

    func send(_ request: WebDriverHTTPRequest) async throws -> WebDriverHTTPResponse {
        let path = request.url.path
        let port = request.url.port ?? 0
        let parts = path.split(separator: "/").map(String.init)
        let sessionId = (parts.count >= 2 && parts[0] == "session") ? parts[1] : ""

        if request.method == "POST" && path == "/session" {
            sessionCounter += 1
            let sid = "pool-wd-\(sessionCounter)"
            currentURLBySession[sid] = "about:blank"
            keyCountBySession[sid] = 0
            clickCountBySession[sid] = 0
            let caps: [String: Any]
            if port == 4444 {
                caps = ["browserName": "safari", "browserVersion": "s1", "safari:driverVersion": "sd1"]
            } else if port == 9515 {
                caps = [
                    "browserName": "chrome",
                    "browserVersion": "134.0.6998.89",
                    "chrome": ["chromedriverVersion": "134.0.6998.89 (abc)"],
                ]
            } else {
                caps = [
                    "browserName": "firefox",
                    "browserVersion": "136.0",
                    "moz:geckodriverVersion": "0.36.0",
                ]
            }
            return try jsonResponse(["value": ["sessionId": sid, "capabilities": caps]])
        }
        if request.method == "DELETE" && parts.count == 2 && parts[0] == "session" {
            if fault == "delete" { throw URLError(.timedOut) }
            if fault == "malformed" { return WebDriverHTTPResponse(statusCode: 200, body: Data("bad".utf8)) }
            if fault == "missing" { return try jsonResponse([:]) }
            if fault == "errorPayload" { return try jsonResponse(["value": ["error": "busy"]]) }
            deletedSessionIds.append(sessionId)
            if fault == "noSession" {
                return WebDriverHTTPResponse(statusCode: 404, body: try JSONSerialization.data(
                    withJSONObject: ["value": ["error": "invalid session id"]]))
            }
            return try jsonResponse(["value": NSNull()])
        }
        if request.method == "POST" && path.hasSuffix("/url") {
            if let body = request.body,
               let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               let url = obj["url"] as? String {
                openedURLs.append(url)
                currentURLBySession[sessionId] = fault == "url" ? url.replacingOccurrences(of: "?build=", with: "?wrong=") : url
            }
            return try jsonResponse(["value": NSNull()])
        }
        if request.method == "GET" && path.hasSuffix("/url") {
            return try jsonResponse(["value": currentURLBySession[sessionId] ?? "http://127.0.0.1:4173/list"])
        }
        if request.method == "POST" && path.hasSuffix("/actions") {
            if fault != "inert",
               let body = request.body,
               let text = String(data: body, encoding: .utf8) {
                if text.contains("\"type\":\"key\"") || text.contains("\"type\": \"key\"") {
                    keyCountBySession[sessionId, default: 0] += 1
                }
                if text.contains("\"type\":\"pointer\"") || text.contains("\"type\": \"pointer\"") {
                    clickCountBySession[sessionId, default: 0] += 1
                }
            }
            return try jsonResponse(["value": NSNull()])
        }
        if request.method == "POST" && path.hasSuffix("/execute/sync") {
            let bodyText = request.body.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            if bodyText.contains("__faberInteractionProbeInstalled") {
                let keys = keyCountBySession[sessionId, default: 0]
                let clicks = clickCountBySession[sessionId, default: 0]
                return try jsonResponse([
                    "value": [
                        "url": currentURLBySession[sessionId] ?? "http://127.0.0.1:4173/list",
                        "activeElement": clicks > 0 ? "button#go" : keys > 0 ? "button#focus-\(keys)" : "body",
                        "keyCount": keys,
                        "clickCount": clicks,
                        "lastClicked": clicks > 0 ? "button#clicked-\(clicks)" : "",
                    ],
                ])
            }
            return try jsonResponse([
                "value": [
                    "readyState": "complete",
                    "innerWidth": 1024,
                    "innerHeight": 720,
                    "outerWidth": 1040,
                    "outerHeight": 800,
                    "devicePixelRatio": 2.0,
                ],
            ])
        }
        if request.method == "POST" && path.hasSuffix("/execute/async") {
            if drifting { dark.toggle() }
            var selectors: [String] = []
            if let body = request.body,
               let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               let args = obj["args"] as? [Any],
               let first = args.first as? [String] {
                selectors = first
            }
            if selectors.isEmpty { selectors = ["#go"] }
            let url = currentURLBySession[sessionId] ?? ""
            let build = fault == "build" ? "unknown" : (url.contains("build=A") ? "bundle-A" : "bundle-B")
            let elements: [[String: Any]] = selectors.map { sel in
                [
                    "selector": sel, "elementID": "go", "role": "button", "enabled": true, "interactive": true,
                    "found": true,
                    "x": 16.0,
                    "y": 16.0,
                    "width": 200.0,
                    "height": 44.0,
                    "visible": true,
                ]
            }
            return try jsonResponse([
                "value": [
                    "url": currentURLBySession[sessionId] ?? "http://127.0.0.1:4173/list",
                    "readyState": "complete",
                    "fontsStatus": "loaded",
                    "stableAcrossTwoFrames": true,
                    "observedSettings": ["contrast": "normal", "textScale": "1", "locale": "en-US",
                                         "fixture": "demo-200", "theme": dark ? "dark" : "light"],
                    "viewport": [
                        "innerWidth": 1024,
                        "innerHeight": 720,
                        "outerWidth": 1040,
                        "outerHeight": 800,
                        "devicePixelRatio": 2.0,
                    ],
                    "elements": elements, "build": build, "fixture": "demo-200",
                    "scene": url.contains("filter-dialog") ? "filter-dialog" : "list",
                ],
            ])
        }
        if request.method == "GET" && path.hasSuffix("/screenshot") {
            return try jsonResponse(["value": fault == "tiny" ? makeValidTestPNG().base64EncodedString() : Self.image])
        }
        return try jsonResponse(["value": NSNull()])
    }

    private func jsonResponse(_ object: [String: Any]) throws -> WebDriverHTTPResponse {
        WebDriverHTTPResponse(statusCode: 200, body: try JSONSerialization.data(withJSONObject: object))
    }
}
