import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberDaemonCore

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
    func serverSideRunIdFormalEvaluation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("faber-matrix-formal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
        let fixture = try loadFixture()
        let rows = try buildRows(required: fixture.required, caseDict: [:])

        // Store 12 immutable capture blobs in ArtifactStore
        var captureArtifacts: [String: String] = [:]
        for row in rows {
            if let cap = row.capture {
                let blob = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(cap.utf8)
                captureArtifacts[cap] = try router.artifacts.put(blob)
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
        _ = try router.freezeWebMatrixRun(frozen)

        // 1. Formal runId evaluation succeeds with exit 0
        let formalReply = try router.handle("matrix.web.evaluate", .object(["runId": .string("run-formal-001")]))
        let formalResult = try formalReply.decode(WebMatrixEvaluationResult.self)
        #expect(formalResult.exitCode == 0)
        #expect(formalResult.counts == WebMatrixCounts(pass: 6, fail: 0, incomplete: 0))
        if case .object(let obj) = formalReply {
            #expect(obj["evaluationMode"] == .string("formal"))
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

        // 4. Offline evaluation omitting jobOutcome MUST NOT default to "known" (returns exit 5 / unknown)
        let omittedOutcomeReply = try router.handle("matrix.web.evaluate", .object([
            "required": try JSONValue(encoding: fixture.required),
            "rows": try JSONValue(encoding: rows),
        ]))
        let omittedResult = try omittedOutcomeReply.decode(WebMatrixEvaluationResult.self)
        #expect(omittedResult.exitCode == 5)
        #expect(omittedResult.jobOutcome == "unknown")
    }

    // MARK: - High 2: Real 3-Browser W3C Pool Wiring & Unavailable Product Isolation

    @Test("RuntimeSessions 3-browser W3C pool preserves Safari gap and continues real Chrome & Firefox verification")
    func threeBrowserPoolContinuesWhenSafariUnavailable() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("faber-3browser-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let transport = PoolMockW3CTransport()
        let client = W3CWebDriverClient(transport: transport)
        let bundles: [WebBrowserProduct: WebGuestBundleInfo] = [
            .safari: WebGuestBundleInfo(bundleIdentifier: "com.apple.Safari", driverAvailable: true, safariWebDriverEnabled: false),
            .chrome: WebGuestBundleInfo(bundleIdentifier: "com.google.Chrome", driverAvailable: true),
            .firefox: WebGuestBundleInfo(bundleIdentifier: "org.mozilla.firefox", driverAvailable: true),
        ]
        let runtime = RuntimeSessions(
            paths: paths,
            w3cClient: client,
            w3cEndpoints: [
                .safari: URL(string: "http://127.0.0.1:4444")!,
                .chrome: URL(string: "http://127.0.0.1:9515")!,
                .firefox: URL(string: "http://127.0.0.1:4445")!,
            ],
            w3cGuestBundles: bundles
        )

        let outcomes = await runtime.verifyThreeBrowserMatrix(
            scenes: [
                (id: "list", url: "http://127.0.0.1:4173/list", selectors: ["#list-root"]),
                (id: "filter-dialog", url: "http://127.0.0.1:4173/filter", selectors: ["#filter-dialog"]),
            ],
            viewportCSS: [1024, 720]
        )
        #expect(outcomes.count == 3)

        let safari = try #require(outcomes.first { $0.targetId == "web-safari" })
        #expect(safari.available == false)
        #expect(safari.errorCode == "PERMISSION_REQUIRED")
        #expect(safari.missingReason?.contains("Safari WebDriver") == true)

        let chrome = try #require(outcomes.first { $0.targetId == "web-chrome" })
        #expect(chrome.available == true)
        #expect(chrome.browserVersion == "134.0.6998.89")
        #expect(chrome.driverVersion == "134.0.6998.89")
        #expect(chrome.captureIds.count == 2)
        #expect(chrome.keyboardVerified == true)
        #expect(chrome.pointerVerified == true)
        #expect(chrome.sessionClosed == true)

        let firefox = try #require(outcomes.first { $0.targetId == "web-firefox" })
        #expect(firefox.available == true)
        #expect(firefox.browserVersion == "136.0")
        #expect(firefox.driverVersion == "0.36.0")
        #expect(firefox.captureIds.count == 2)
        #expect(firefox.keyboardVerified == true)
        #expect(firefox.pointerVerified == true)
        #expect(firefox.sessionClosed == true)

        // Zero leaked sessions after pool finishes
        #expect(await client.activeSessionIds().isEmpty)
    }
}

private actor PoolMockW3CTransport: WebDriverHTTPTransport {
    private var sessionCounter = 0

    func send(_ request: WebDriverHTTPRequest) async throws -> WebDriverHTTPResponse {
        let path = request.url.path
        let port = request.url.port ?? 0
        if request.method == "POST" && path == "/session" {
            sessionCounter += 1
            let caps: [String: Any]
            if port == 9515 {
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
            return try jsonResponse(["value": ["sessionId": "pool-wd-\(sessionCounter)", "capabilities": caps]])
        }
        if request.method == "GET" && path.hasSuffix("/url") {
            return try jsonResponse(["value": "http://127.0.0.1:4173/list"])
        }
        if request.method == "POST" && path.hasSuffix("/execute/sync") {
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
            return try jsonResponse([
                "value": [
                    "url": "http://127.0.0.1:4173/list",
                    "readyState": "complete",
                    "fontsStatus": "loaded",
                    "stableAcrossTwoFrames": true,
                    "viewport": [
                        "innerWidth": 1024,
                        "innerHeight": 720,
                        "outerWidth": 1040,
                        "outerHeight": 800,
                        "devicePixelRatio": 2.0,
                    ],
                    "elements": [],
                ],
            ])
        }
        if request.method == "GET" && path.hasSuffix("/screenshot") {
            let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
            return try jsonResponse(["value": png.base64EncodedString()])
        }
        return try jsonResponse(["value": NSNull()])
    }

    private func jsonResponse(_ object: [String: Any]) throws -> WebDriverHTTPResponse {
        WebDriverHTTPResponse(statusCode: 200, body: try JSONSerialization.data(withJSONObject: object))
    }
}
