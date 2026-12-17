import FaberConformance
import FaberSpecRegistry
import Foundation
import Testing

@Suite("FaberConformance Wave 1 Unified Audit & Guidelines Tests")
struct UnifiedAuditBridgeTests {

    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static var conformanceDirURL: URL {
        repoRootURL.appendingPathComponent("conformance")
    }

    private static var guidelinesDirURL: URL {
        repoRootURL.appendingPathComponent("guidelines")
    }

    @Test("GraderContrastReport decodes Double? nil when contrast is unmeasured (BUG-03)")
    func graderContrastReportDecodesNilWhenUnmeasured() throws {
        let json = """
        {
          "verdict": "PASS",
          "platform": "web",
          "contrast": {
            "contrastStatus": "UNMEASURED",
            "checkedColorPairs": 0,
            "minTextRatio": null,
            "minUIRatio": null
          },
          "findings": []
        }
        """
        let data = Data(json.utf8)
        let receipt = try JSONDecoder().decode(GraderReceipt.self, from: data)
        #expect(receipt.passed)
        #expect(receipt.contrast?.minTextRatio == nil)
        #expect(receipt.contrast?.minUIRatio == nil)
        #expect(receipt.contrast?.contrastStatus == "UNMEASURED")
        #expect(receipt.contrast?.checkedColorPairs == 0)
    }

    @Test("GuidelinesRegistry loads Web rules, citations, and 9-pattern crosswalk in pure Swift")
    func guidelinesRegistryLoadsWebAndCrosswalk() throws {
        let registry = GuidelinesRegistry(guidelinesDirectory: Self.guidelinesDirURL)
        let webRules = try registry.loadRules(platform: .web)
        #expect(webRules.count >= 12)
        #expect(webRules.contains { $0.id == "web.target.hit-area" })
        #expect(webRules.contains { $0.id == "a11y.name.missing" })
        #expect(webRules.contains { $0.id == "layout.clip" && $0.legacyAliases.contains("CLIP-001") })

        let hitArea = try registry.rule(idOrAlias: "web.target.hit-area")
        #expect(hitArea?.confidence == "measured")
        #expect(hitArea?.officialCitation == "wcag22-sc-2-5-8")

        let byAlias = try registry.rule(idOrAlias: "CLIP-001")
        #expect(byAlias?.id == "layout.clip")

        let citations = try registry.loadCitations(platform: .web)
        #expect(citations["wcag22-sc-2-5-8"] != nil)

        let crosswalk = try registry.loadCrosswalk()
        #expect(crosswalk.count == 9)
        for pattern in crosswalk {
            #expect(Set(pattern.platforms.keys) == Set(PlatformID.allCases.map(\.guidelinesKey)))
        }
        for platform in PlatformID.allCases {
            let rules = try registry.loadRules(platform: platform)
            let patterns = try registry.loadPatterns(platform: platform)
            let citations = try registry.loadCitations(platform: platform)
            #expect(!rules.isEmpty)
            #expect(rules.allSatisfy { $0.platform == platform.guidelinesKey && citations[$0.officialCitation] != nil })
            #expect(Set(patterns.map(\.id)) == Set(crosswalk.map(\.id)))
            for row in crosswalk {
                let native = try #require(row.platforms[platform.guidelinesKey])
                #expect(!native.nativeConstructs.isEmpty)
                #expect(!native.keyRules.isEmpty)
                #expect(Set(native.keyRules).isSubset(of: Set(rules.map(\.id))))
            }
        }

        let webPatterns = try registry.loadPatterns(platform: .web)
        #expect(webPatterns.count == 9)
        let searched = try registry.searchRules(query: "hit-area", platform: .web)
        #expect(searched.contains { $0.id == "web.target.hit-area" })
        let cwHit = try registry.crosswalk(patternID: "action-buttons-and-hit-targets")
        #expect(cwHit?.platforms["web"]?.keyRules.contains("web.target.hit-area") == true)
    }

    #if !FABER_APP_STORE
    @Test("GraderBridge decodes live inspect GeometryNode failures and nil unmeasured contrast")
    func graderBridgeLiveInspectAndUnmeasuredContrast() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-inspect-grader-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let unmeasuredJSON = tempDir.appendingPathComponent("unmeasured.json")
        try """
        {
          "platform": "web",
          "consistency": "instrumented",
          "settle": "stable",
          "viewport": {"x": 0, "y": 0, "width": 1280, "height": 800},
          "nodes": [
            {"ref": "@e1", "role": "section", "name": "Shell", "bounds": {"x": 0, "y": 0, "width": 400, "height": 100}, "visible": true}
          ]
        }
        """.write(to: unmeasuredJSON, atomically: true, encoding: .utf8)

        let grader = GraderBridge(conformanceDirectory: Self.conformanceDirURL)
        let unmeasuredReceipt = try grader.gradeInspectObservation(inspectJSONURL: unmeasuredJSON)
        #expect(unmeasuredReceipt.passed)
        #expect(unmeasuredReceipt.contrast?.minTextRatio == nil)
        #expect(unmeasuredReceipt.contrast?.minUIRatio == nil)
        #expect(unmeasuredReceipt.contrast?.contrastStatus == "UNMEASURED")

        let badJSON = tempDir.appendingPathComponent("bad-inspect.json")
        try """
        {
          "platform": "web",
          "consistency": "instrumented",
          "settle": "stable",
          "viewport": {"x": 0, "y": 0, "width": 1280, "height": 800},
          "nodes": [
            {
              "ref": "@e1",
              "role": "button",
              "name": "",
              "interactive": true,
              "bounds": {"x": 10, "y": 10, "width": 18, "height": 18},
              "hit": {"x": 10, "y": 10, "width": 18, "height": 18},
              "visible": true
            },
            {
              "ref": "@e2",
              "role": "p",
              "name": "Copy",
              "text": "Low contrast",
              "bounds": {"x": 10, "y": 40, "width": 200, "height": 20},
              "fgColor": "#777777",
              "bgColor": "#999999",
              "visible": true
            },
            {
              "ref": "@e3",
              "role": "section",
              "name": "Overflow",
              "bounds": {"x": 10, "y": 80, "width": 200, "height": 40},
              "scrollWidth": 280,
              "clientWidth": 200,
              "visible": true
            }
          ]
        }
        """.write(to: badJSON, atomically: true, encoding: .utf8)

        let badReceipt = try grader.gradeInspectObservation(inspectJSONURL: badJSON)
        #expect(badReceipt.failed)
        let codes = Set(badReceipt.findings.map(\.code))
        #expect(codes.contains("web.target.hit-area"))
        #expect(codes.contains("a11y.name.missing"))
        #expect(codes.contains("layout.clip"))
        #expect(codes.contains("contrast.wcag-aa.text"))
        #expect(!codes.contains("GEO-002"))
        #expect(!codes.contains("GEO-003"))
    }

    @Test("UnifiedAuditBridge matches conformance/audit.py JSON schema 1:1 across fail and pass")
    func unifiedAuditBridgeMatchesPythonSchema1To1() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-unified-audit-\(UUID().uuidString)", isDirectory: true)
        let badWeb = tempDir.appendingPathComponent("web-bad", isDirectory: true)
        let goodWeb = tempDir.appendingPathComponent("web-good", isDirectory: true)
        try FileManager.default.createDirectory(at: badWeb, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: goodWeb, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try """
        <!doctype html>
        <html lang="en">
        <head><style>:root { color-scheme: light dark; } button:focus { outline: none; }</style></head>
        <body><main><div onClick="go()">Open</div></main></body>
        </html>
        """.write(to: badWeb.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)

        let badInspect = tempDir.appendingPathComponent("bad-inspect.json")
        try """
        {
          "platform": "web",
          "consistency": "instrumented",
          "settle": "stable",
          "viewport": {"x": 0, "y": 0, "width": 1280, "height": 800},
          "nodes": [
            {"ref": "@e1", "role": "button", "name": "", "interactive": true, "bounds": {"x": 16, "y": 16, "width": 18, "height": 18}, "hit": {"x": 16, "y": 16, "width": 18, "height": 18}, "visible": true},
            {"ref": "@e2", "role": "p", "name": "Copy", "text": "Low contrast", "bounds": {"x": 16, "y": 60, "width": 200, "height": 24}, "fgColor": "#777777", "bgColor": "#999999", "visible": true},
            {"ref": "@e3", "role": "section", "name": "Box", "bounds": {"x": 16, "y": 100, "width": 240, "height": 40}, "scrollWidth": 320, "clientWidth": 240, "visible": true}
          ]
        }
        """.write(to: badInspect, atomically: true, encoding: .utf8)

        let bridge = UnifiedAuditBridge(conformanceDirectory: Self.conformanceDirURL)
        let badReceipt = try bridge.run(
            options: UnifiedAuditOptions(
                targetPath: badWeb,
                inspectJSONURL: badInspect,
                platform: .web,
                staticAudit: true,
                liveAudit: true,
                strict: true
            )
        )
        #expect(badReceipt.schemaVersion == "1.0")
        #expect(badReceipt.verdict == .fail)
        #expect(badReceipt.exitCode == 1)
        #expect(badReceipt.platform == "web")
        #expect(badReceipt.modes.staticEnabled)
        #expect(badReceipt.modes.liveEnabled)
        #expect(badReceipt.contrast?.contrastStatus == "FAIL")
        #expect(badReceipt.contrast?.minTextRatio != nil)

        let ruleIDs = Set(badReceipt.findings.map(\.ruleId))
        #expect(ruleIDs.contains("web.a11y.div-click"))
        #expect(ruleIDs.contains("web.focus.outline-none"))
        #expect(ruleIDs.contains("web.target.hit-area"))
        #expect(ruleIDs.contains("a11y.name.missing"))
        #expect(ruleIDs.contains("contrast.wcag-aa.text"))
        #expect(ruleIDs.contains("layout.clip"))

        // Verify 1:1 raw JSON parity against direct conformance/audit.py execution
        let runner = ConformanceProcessRunner(conformanceDirectory: Self.conformanceDirURL)
        let raw = try runner.run(
            scriptName: "audit.py",
            arguments: [
                "--static", "--live",
                "--platform", "web",
                "--target", badWeb.path,
                "--geometry-json", badInspect.path,
                "--strict", "--json",
            ]
        )
        let decodedDirect = try JSONDecoder().decode(UnifiedAuditReceipt.self, from: raw.stdout)
        #expect(decodedDirect == badReceipt)

        // Repaired Web fixture passes with exitCode == 0
        try """
        <!doctype html>
        <html lang="en">
        <head><style>:root { color-scheme: light dark; --accent: #1d4ed8; } button:focus-visible { outline: 2px solid var(--accent); }</style></head>
        <body><main><button type="button">Open</button></main></body>
        </html>
        """.write(to: goodWeb.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)

        let goodInspect = tempDir.appendingPathComponent("good-inspect.json")
        try """
        {
          "platform": "web",
          "consistency": "instrumented",
          "settle": "stable",
          "viewport": {"x": 0, "y": 0, "width": 1280, "height": 800},
          "nodes": [
            {"ref": "@e1", "role": "button", "name": "Open", "interactive": true, "bounds": {"x": 16, "y": 16, "width": 44, "height": 36}, "hit": {"x": 16, "y": 16, "width": 44, "height": 36}, "fgColor": "#111111", "bgColor": "#FFFFFF", "isUIComponent": true, "visible": true}
          ]
        }
        """.write(to: goodInspect, atomically: true, encoding: .utf8)

        let goodReceipt = try bridge.run(
            options: UnifiedAuditOptions(
                targetPath: goodWeb,
                inspectJSONURL: goodInspect,
                platform: .web,
                staticAudit: true,
                liveAudit: true,
                strict: true
            )
        )
        #expect(goodReceipt.verdict == .pass)
        #expect(goodReceipt.exitCode == 0)
        #expect(goodReceipt.findings.isEmpty)

        // Baseline ratchet suppresses badReceipt findings cleanly
        let baselineURL = tempDir.appendingPathComponent("audit-baseline.json")
        try JSONEncoder().encode(badReceipt).write(to: baselineURL, options: .atomic)
        let ratcheted = try bridge.run(
            options: UnifiedAuditOptions(
                targetPath: badWeb,
                inspectJSONURL: badInspect,
                platform: .web,
                staticAudit: true,
                liveAudit: true,
                strict: true,
                baselineURL: baselineURL
            )
        )
        #expect(ratcheted.verdict == .pass)
        #expect(ratcheted.exitCode == 0)
        #expect(ratcheted.baseline?.suppressedCount == badReceipt.findings.count)

        // Unsettled frame skips cleanly with exitCode 3 (EXIT_INFRA)
        let unsettledInspect = tempDir.appendingPathComponent("unsettled.json")
        try """
        {"platform": "web", "consistency": "unstable", "settle": "timeout", "nodes": []}
        """.write(to: unsettledInspect, atomically: true, encoding: .utf8)
        let unsettledReceipt = try bridge.run(
            options: UnifiedAuditOptions(
                inspectJSONURL: unsettledInspect,
                platform: .web,
                staticAudit: false,
                liveAudit: true
            )
        )
        #expect(unsettledReceipt.verdict == .skipped)
        #expect(unsettledReceipt.exitCode == 3)
        #expect(unsettledReceipt.reason == "UNSETTLED_FRAME")
    }
    #endif
}
