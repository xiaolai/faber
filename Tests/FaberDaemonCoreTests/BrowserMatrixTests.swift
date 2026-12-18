import FaberDaemonCore
import FaberProtocol
import Foundation
import Testing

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
}
