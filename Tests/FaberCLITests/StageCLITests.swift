import FaberStage
import Foundation
import Testing
@testable import FaberCLI

@Suite("Faber Stage Native UX/UI Mocking Studio (#2973)")
struct StageCLITests {
    @Test("Built-in 3-variant demo validates cleanly through Rust stage_mock kernel")
    func demoDocumentValidatesAndResolvesVariants() throws {
        let doc = FaberStageDemoCatalog.healthStudioDocument()
        #expect(doc.variants.map(\.id) == ["A", "B", "C"])

        let reportA = StageDocumentLoader.validate(doc, requestedVariantID: "A", overrideTheme: .light, overrideLocale: .en)
        #expect(reportA.ok)
        #expect(reportA.schemaCode == 0)
        #expect(reportA.themeLocaleCode == 0)
        #expect(reportA.activeVariantID == "A")
        #expect(reportA.activeVariantIndex == 0)
        #expect(reportA.errors.isEmpty)

        let reportC = StageDocumentLoader.validate(doc, requestedVariantID: "C", overrideTheme: .dark, overrideLocale: .zh)
        #expect(reportC.ok)
        #expect(reportC.activeVariantID == "C")
        #expect(reportC.activeVariantIndex == 2)
    }

    @Test("Schema and node kernel guards reject invalid mocks fail-closed")
    func invalidMocksRejectedFailClosed() {
        // Unknown node kind
        var badKind = FaberStageDemoCatalog.healthStudioDocument()
        badKind.variants[0].root = StageNode(id: "bad", kind: .vstack)
        badKind.variants[0].root.rawKind = "htmlDiv"
        let r1 = StageDocumentLoader.validate(badKind)
        #expect(!r1.ok)
        #expect(r1.schemaCode == 3)
        #expect(r1.activeVariantIndex == nil)

        // Leaf node with children
        var leafChild = FaberStageDemoCatalog.healthStudioDocument()
        leafChild.variants[0].root = StageNode(
            id: "metric-bad",
            kind: .metric,
            title: "Broken",
            value: "0",
            children: [StageNode(id: "nested", kind: .text, title: "Illegal")]
        )
        let r2 = StageDocumentLoader.validate(leafChild)
        #expect(!r2.ok)
        #expect(r2.variantStats[0].nodeErrors.count == 1)

        // Depth > 12
        var deepNode = StageNode(id: "leaf", kind: .text, title: "Bottom")
        for i in stride(from: 13, through: 1, by: -1) {
            deepNode = StageNode(id: "d\(i)", kind: .vstack, children: [deepNode])
        }
        var tooDeep = FaberStageDemoCatalog.healthStudioDocument()
        tooDeep.variants = [StageVariant(id: "A", label: "Deep", summary: "Too deep", root: deepNode)]
        let r3 = StageDocumentLoader.validate(tooDeep)
        #expect(!r3.ok)
        #expect(r3.schemaCode == 4)

        // Duplicate variant IDs
        var dup = FaberStageDemoCatalog.healthStudioDocument()
        dup.variants.append(dup.variants[0])
        let r4 = StageDocumentLoader.validate(dup)
        #expect(!r4.ok)
        #expect(r4.schemaCode == 6)

        // Invalid scale (1.5x not in {1, 2, 3}) / invalid viewport
        var badViewport = FaberStageDemoCatalog.healthStudioDocument()
        badViewport.window = StageWindowSpec(width: 200, height: 720, scale: 2)
        let r5 = StageDocumentLoader.validate(badViewport)
        #expect(!r5.ok)
        #expect(r5.themeLocaleCode == 4)
    }

    @Test("Monotonic generation fencing drops stale and duplicate hot-reload frames")
    func generationFenceDropsStaleFrames() {
        var tracker = StageGenerationTracker(screenID: "faber-health-studio", initialGeneration: 5)
        #expect(tracker.evaluate(incomingScreenID: "faber-health-studio", incomingGeneration: 4, sourceEpochOK: true) == .staleFrame)
        #expect(tracker.currentGeneration == 5)
        #expect(tracker.evaluate(incomingScreenID: "faber-health-studio", incomingGeneration: 5, sourceEpochOK: true) == .duplicateFrame)
        #expect(tracker.currentGeneration == 5)
        #expect(tracker.evaluate(incomingScreenID: "other-screen", incomingGeneration: 9, sourceEpochOK: true) == .wrongScreen)
        #expect(tracker.evaluate(incomingScreenID: "faber-health-studio", incomingGeneration: 9, sourceEpochOK: false) == .badEpoch)
        #expect(tracker.evaluate(incomingScreenID: "faber-health-studio", incomingGeneration: 6, sourceEpochOK: true) == .acceptAdvance)
        #expect(tracker.currentGeneration == 6)
    }

    @Test("SwiftUI codegen is deterministic, pure, token-clean, and guards macOS 26 glass APIs")
    func swiftuiExportPurityAndDeterminism() {
        let doc = FaberStageDemoCatalog.healthStudioDocument()
        let first = FaberStageSwiftUICodegen.export(document: doc, variantID: "B", locale: .zh)
        let second = FaberStageSwiftUICodegen.export(document: doc, variantID: "B", locale: .zh)
        #expect(first.ok)
        #expect(first.purityCode == 0)
        #expect(first.source == second.source)
        #expect(first.source.contains("import SwiftUI"))
        #expect(first.source.contains("#available(macOS 26, *)"))
        #expect(first.source.contains("Tokens {"))
        #expect(first.source.contains("原生就绪看板"))
        #expect(!first.source.contains("<div"))

        let mutated = FaberStageSwiftUICodegen.export(document: doc, variantID: "A", locale: .en, sourceMutated: true)
        #expect(!mutated.ok)
        #expect(mutated.purityCode == 2)
    }

    @Test("Hot-swap safety gate rejects non-Swift, missing SwiftUI, and forbidden tokens")
    func hotSwapGateFailClosed() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-hotswap-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let txt = dir.appendingPathComponent("Bad.txt")
        try "import SwiftUI\nstruct V: View { var body: some View { Text(\"x\") } }".write(to: txt, atomically: true, encoding: .utf8)
        let r1 = FaberStageHotSwap.validateAndCompile(sourceURL: txt, compileOnly: true)
        #expect(!r1.ok)
        #expect(r1.gateCode == 1)

        let noUI = dir.appendingPathComponent("NoUI.swift")
        try "import Foundation\nlet x = 1".write(to: noUI, atomically: true, encoding: .utf8)
        let r2 = FaberStageHotSwap.validateAndCompile(sourceURL: noUI, compileOnly: true)
        #expect(!r2.ok)
        #expect(r2.gateCode == 2)

        let forbidden = dir.appendingPathComponent("Hijack.swift")
        try "import SwiftUI\nstruct Hijack: View { var body: some View { Text(\"x\").onAppear { let _ = Process() } } }".write(to: forbidden, atomically: true, encoding: .utf8)
        let r3 = FaberStageHotSwap.validateAndCompile(sourceURL: forbidden, compileOnly: true)
        #expect(!r3.ok)
        #expect(r3.gateCode == 3)
    }

    @Test("CLI stage demo/validate/variants/export preserve 18-tool MCP lock")
    func cliStageRoundtripAndMCPLock() throws {
        #expect(MCPToolRegistry.cliOnlyAllowlist.contains("stage"))
        #expect(MCPToolRegistry.orthogonalToolNames.count == 18)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-stage-cli-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let demoOut = CLIRunner.run(arguments: ["stage", "demo", "--out", dir.path, "--json"])
        #expect(demoOut.exitCode == 0)
        let mockPath = dir.appendingPathComponent("faber-health-studio.mock.json").path

        let validateOut = CLIRunner.run(arguments: ["stage", "validate", mockPath, "--locale", "zh", "--json"])
        #expect(validateOut.exitCode == 0)
        let valJSON = try #require(JSONSerialization.jsonObject(with: Data(validateOut.stdout.utf8)) as? [String: Any])
        #expect(valJSON["ok"] as? Bool == true)

        let variantsOut = CLIRunner.run(arguments: ["stage", "variants", mockPath, "--locale", "zh", "--json"])
        #expect(variantsOut.exitCode == 0)
        let varJSON = try #require(JSONSerialization.jsonObject(with: Data(variantsOut.stdout.utf8)) as? [String: Any])
        let variants = try #require(varJSON["variants"] as? [[String: Any]])
        #expect(variants.count == 3)
        #expect(variants[0]["label"] as? String == "三栏工作室布局")

        let exportOut = CLIRunner.run(arguments: ["stage", "export", mockPath, "--variant", "C", "--locale", "en", "--json"])
        #expect(exportOut.exitCode == 0)
        let expJSON = try #require(JSONSerialization.jsonObject(with: Data(exportOut.stdout.utf8)) as? [String: Any])
        #expect(expJSON["ok"] as? Bool == true)
        #expect((expJSON["source"] as? String)?.contains("FaberHealthStudioCView") == true)
    }
}
