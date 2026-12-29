import Darwin
import FaberDaemonCore
@testable import FaberStageCore
import FaberStageRenderer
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

    @Test("CLI stage demo/validate/variants/export preserve 19 enabled MCP tools")
    func cliStageRoundtripAndMCPLock() throws {
        #expect(MCPToolRegistry.cliOnlyAllowlist.contains("stage"))
        #expect(MCPToolRegistry.orthogonalToolNames.count == 20)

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

    @Test("P1 regression: newline comment injection and control chars are sanitized in SwiftUI codegen")
    func codegenSanitizesCommentInjectionAndControlChars() {
        var rejectedDoc = FaberStageDemoCatalog.healthStudioDocument()
        rejectedDoc.id = "safe\nimport Foundation // injected"
        #expect(!FaberStageSwiftUICodegen.export(document: rejectedDoc, variantID: "A", locale: .en).ok)

        var doc = FaberStageDemoCatalog.healthStudioDocument()
        doc.id = "safe-screen"
        doc.variants = [
            StageVariant(
                id: "A",
                label: "Good\nimport Foundation // injected\r\n// escaped",
                summary: "Test",
                root: StageNode(id: "t1", kind: .text, title: "Hello\r\n\t\0World")
            ),
        ]
        doc.activeVariant = doc.variants[0].id
        let exported = FaberStageSwiftUICodegen.export(document: doc, variantID: doc.activeVariant, locale: .en)
        #expect(exported.ok)
        let headerLines = exported.source.split(separator: "\n", omittingEmptySubsequences: false).prefix(6)
        for line in headerLines where line.contains("Screen:") {
            #expect(line.hasPrefix("// Screen:"))
        }
        #expect(!exported.source.contains("\nimport Foundation // injected"))
        #expect(!exported.source.contains("\n// escaped"))
        #expect(exported.source.contains(#""Hello\r\n\t\0World""#))
    }

    @Test("P1 regression: id containing 'tokens' produces valid CardSurface identifier")
    func codegenHandlesTokensInDocumentID() {
        var doc = FaberStageDemoCatalog.healthStudioDocument()
        doc.id = "design-tokens"
        doc.activeVariant = "A"
        doc.variants = [
            StageVariant(
                id: "A",
                label: "Tokens Card",
                summary: "Card with Tokens in doc id",
                root: StageNode(
                    id: "root-card",
                    kind: .card,
                    title: "Card",
                    children: [StageNode(id: "inner", kind: .text, title: "Ok")]
                )
            ),
        ]
        let exported = FaberStageSwiftUICodegen.export(document: doc, variantID: "A", locale: .en)
        #expect(exported.ok)
        #expect(exported.source.contains("private struct DesignTokensAViewCardSurface: ViewModifier"))
        #expect(exported.source.contains(".modifier(DesignTokensAViewCardSurface())"))
        #expect(!exported.source.contains(".modifier(DesignAViewCardSurface())"))
    }

    @Test("P1 regression: Int.max and negative window scale never trap")
    func scaleOverflowRejectedCleanly() {
        var maxDoc = FaberStageDemoCatalog.healthStudioDocument()
        maxDoc.window = StageWindowSpec(width: 1120, height: 720, scale: Int.max)
        let rMax = StageDocumentLoader.validate(maxDoc)
        #expect(!rMax.ok)
        #expect(rMax.themeLocaleCode == 3)

        var minDoc = FaberStageDemoCatalog.healthStudioDocument()
        minDoc.window = StageWindowSpec(width: 1120, height: 720, scale: Int.min)
        let rMin = StageDocumentLoader.validate(minDoc)
        #expect(!rMin.ok)
        #expect(rMin.themeLocaleCode == 3)
    }

    @Test("P1 regression: hot-swap enforces --trust-local-swift opt-in, size cap, and sandboxed exec")
    func hotSwapOptInSizeCapAndSandbox() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-hotswap-sec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let viewFile = dir.appendingPathComponent("SimpleView.swift")
        let simpleSource = """
        import SwiftUI
        struct SimpleView: View {
            var body: some View {
                Text("Sandboxed").padding()
            }
        }
        """
        try simpleSource.write(to: viewFile, atomically: true, encoding: .utf8)

        // Default must refuse without --trust-local-swift
        let denied = FaberStageHotSwap.validateAndCompile(sourceURL: viewFile, compileOnly: true)
        #expect(!denied.ok)
        #expect(denied.gateCode == 3)
        #expect(denied.error?.contains("--trust-local-swift") == true)

        // Oversized file (> 262_144 bytes) rejected before execution
        let giant = dir.appendingPathComponent("Giant.swift")
        let payload = "import SwiftUI\n// " + String(repeating: "x", count: 270_000)
        try payload.write(to: giant, atomically: true, encoding: .utf8)
        let giantRes = FaberStageHotSwap.validateAndCompile(sourceURL: giant, compileOnly: true, trustLocalSwift: true)
        #expect(!giantRes.ok)
        #expect(giantRes.gateCode == 4)

        // Opted-in valid SwiftUI view compiles and renders inside sandbox-exec
        let outPNG = dir.appendingPathComponent("sandboxed.png")
        let allowed = FaberStageHotSwap.validateAndCompile(
            sourceURL: viewFile,
            outputPNG: outPNG,
            width: 320,
            height: 240,
            scale: 1,
            trustLocalSwift: true
        )
        #expect(allowed.ok, Comment(rawValue: "\(allowed.error ?? "") \(allowed.compilerStderr ?? "")"))
        #expect(FileManager.default.fileExists(atPath: outPNG.path))
    }

    @Test("P1 regression: >64 KB YAML document decodes cleanly without pipe deadlock")
    func largeYAMLDecodesWithoutDeadlock() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-stage-yaml-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var doc = FaberStageDemoCatalog.healthStudioDocument()
        // Pad subtitles to push serialized YAML past the 64 KB pipe buffer.
        let pad = String(repeating: "A", count: 16_000)
        doc.variants[0].root = StageNode(
            id: "yaml-root",
            kind: .vstack,
            children: (0..<6).map { idx in
                StageNode(id: "y-\(idx)", kind: .text, title: "Row \(idx)", subtitle: pad)
            }
        )
        let jsonData = try StageDocumentLoader.encode(doc)
        #expect(jsonData.count > 90_000)
        let yamlURL = dir.appendingPathComponent("large.mock.yaml")
        // JSON is valid YAML 1.2, so Ruby YAML.safe_load emits >90 KB JSON over stdout pipe.
        try jsonData.write(to: yamlURL)

        let loaded = try StageDocumentLoader.load(from: yamlURL)
        #expect(loaded.id == doc.id)
        let report = StageDocumentLoader.validate(loaded)
        #expect(report.ok)
    }

    @Test("P2 regression: empty variant.id and duplicate node.id are rejected; multiline CLI JSON errors remain valid JSON")
    func emptyVariantDupNodeAndJSONErrorEncoding() throws {
        var emptyVar = FaberStageDemoCatalog.healthStudioDocument()
        emptyVar.variants = [StageVariant(id: "  ", label: "Empty", summary: "Bad", root: StageNode(id: "r1", kind: .text, title: "x"))]
        let rEmpty = StageDocumentLoader.validate(emptyVar)
        #expect(!rEmpty.ok)
        #expect(rEmpty.schemaCode == 6)

        var dupNode = FaberStageDemoCatalog.healthStudioDocument()
        dupNode.variants = [
            StageVariant(
                id: "A",
                label: "Dup",
                summary: "Dup node",
                root: StageNode(
                    id: "same",
                    kind: .vstack,
                    children: [StageNode(id: "same", kind: .text, title: "x")]
                )
            ),
        ]
        let rDup = StageDocumentLoader.validate(dupNode)
        #expect(!rDup.ok)
        #expect(rDup.variantStats[0].nodeErrors.contains { $0.contains("Duplicate node id") })

        // Multiline error message passed through CLI `--json` must still parse as valid JSON.
        let badPath = "/tmp/nonexistent-\nline2-\(UUID().uuidString).mock.json"
        let out = CLIRunner.run(arguments: ["stage", "validate", badPath, "--json"])
        #expect(out.exitCode != 0)
        let parsed = try #require(JSONSerialization.jsonObject(with: Data(out.stdout.utf8)) as? [String: Any])
        #expect(parsed["ok"] as? Bool == false)
    }

    @Test("P1 regression: StageDocumentLoader and batch PNG renderer block path traversal and symlink escapes")
    func pathTraversalAndSymlinkEscapeBlocked() throws {
        let payloads = ["../../escape", "sub/dir", "win\\slash", "bad\0id", ".hidden", "has space"]
        for bad in payloads {
            var badDoc = FaberStageDemoCatalog.healthStudioDocument()
            badDoc.id = bad
            let docReport = StageDocumentLoader.validate(badDoc)
            #expect(!docReport.ok)
            #expect(docReport.errors.contains { $0.contains("Document id") })

            var badVar = FaberStageDemoCatalog.healthStudioDocument()
            badVar.variants[0].id = bad
            badVar.activeVariant = bad
            let varReport = StageDocumentLoader.validate(badVar)
            #expect(!varReport.ok)
            #expect(varReport.errors.contains { $0.contains("Variant id") })
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-stage-traversal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(throws: Error.self) {
            _ = try FaberStageRendererHost.safeBatchOutputURL(
                directory: dir,
                documentID: "../../escape",
                variantID: "A",
                theme: .light,
                locale: .en
            )
        }
        #expect(throws: Error.self) {
            _ = try FaberStageRendererHost.safeBatchOutputURL(
                directory: dir,
                documentID: "safe-doc",
                variantID: "../B",
                theme: .dark,
                locale: .en
            )
        }

        let validURL = try FaberStageRendererHost.safeBatchOutputURL(
            directory: dir,
            documentID: "safe-doc",
            variantID: "A",
            theme: .light,
            locale: .en
        )
        #expect(validURL.lastPathComponent == "safe-doc-a-light-en.png")

        // Pre-existing symlink at target PNG filename must be rejected.
        let outside = dir.appendingPathComponent("outside.png")
        try Data("orig".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: validURL, withDestinationURL: outside)
        #expect(throws: Error.self) {
            _ = try FaberStageRendererHost.safeBatchOutputURL(
                directory: dir,
                documentID: "safe-doc",
                variantID: "A",
                theme: .light,
                locale: .en
            )
        }

        // End-to-end CLI render refuses traversal document.id without writing outside outDir.
        var evilDoc = FaberStageDemoCatalog.healthStudioDocument()
        evilDoc.id = "../../evil-render"
        let evilMock = dir.appendingPathComponent("evil.mock.json")
        try StageDocumentLoader.encode(evilDoc).write(to: evilMock)
        let outDir = dir.appendingPathComponent("renders", isDirectory: true)
        let renderOut = CLIRunner.run(arguments: ["stage", "render", evilMock.path, "--out", outDir.path, "--variant", "all", "--json"])
        #expect(renderOut.exitCode != 0)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("evil-render-a-light-en.png").path))
    }

    @Test("P2 regression: StageStudioPlugin checks size/match before read and exposes --trust-local-swift help")
    func pluginOrderingAndHelpUsage() async throws {
        let plugin = StageStudioPlugin()
        let hotSwapHelp = try #require(plugin.cliCommands.first { $0.name == "stage hot-swap" })
        #expect(hotSwapHelp.usage.contains("--trust-local-swift"))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-stage-plugin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Oversized file (> 1 MiB) fails closed via stat guard without loading contents.
        let huge = dir.appendingPathComponent("huge.mock.json")
        let hugeBytes = Data(repeating: 0x20, count: 1_048_600)
        try hugeBytes.write(to: huge)
        let receipt = try await plugin.inspect(request: .init(sourceURL: huge))
        #expect(receipt.status == .fail)
        #expect(receipt.summary?.contains("1048576") == true)

        let exportReceipt = try await plugin.executeAction(
            "stage.export",
            params: [:],
            context: .init(sourceURL: huge)
        )
        #expect(!exportReceipt.ok)
        #expect(exportReceipt.code == "stageExportDenied")
    }

    @Test("P2 regression: hot-swap canonicalizes leading-dash Swift filename before passing to swiftc")
    func hotSwapCanonicalizesLeadingDashFilename() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-hotswap-dash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dashFile = dir.appendingPathComponent("-LeadingDashView.swift")
        let source = """
        import SwiftUI
        struct LeadingDashView: View {
            var body: some View {
                Text("Dash OK")
            }
        }
        """
        try source.write(to: dashFile, atomically: true, encoding: .utf8)

        let result = FaberStageHotSwap.validateAndCompile(
            sourceURL: dashFile,
            compileOnly: true,
            trustLocalSwift: true
        )
        #expect(result.ok, Comment(rawValue: "\(result.error ?? "") \(result.compilerStderr ?? "")"))
        #expect(result.viewType == "LeadingDashView")
    }

    @Test("Wave A security: hot-swap enforces (deny default) Seatbelt, O_NOFOLLOW, 0o600 log, and -pgid timeout kill")
    func hotSwapSecurityHardening() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-hotswap-wavea-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Symlink source rejected via O_NOFOLLOW.
        let realView = dir.appendingPathComponent("Real.swift")
        try "import SwiftUI\nstruct RealView: View { var body: some View { Text(\"ok\") } }\n".write(to: realView, atomically: true, encoding: .utf8)
        let symView = dir.appendingPathComponent("Link.swift")
        try FileManager.default.createSymbolicLink(at: symView, withDestinationURL: realView)
        let symRes = FaberStageHotSwap.validateAndCompile(sourceURL: symView, compileOnly: true, trustLocalSwift: true)
        #expect(!symRes.ok)
        #expect(symRes.error?.lowercased().contains("symlink") == true)

        // 2. Sandbox profile uses (deny default), never (allow default), and denies sensitive paths/network/fork.
        let profile = FaberStageHotSwap.makeSandboxProfile(workDir: dir, outputDir: dir, binaryPath: dir.appendingPathComponent("bin").path)
        #expect(profile.contains("(deny default)"))
        #expect(!profile.contains("(allow default)"))
        #expect(profile.contains("(deny network*)"))
        #expect(profile.contains("(deny process-fork)"))
        #expect(profile.contains("(deny process-exec)"))
        #expect(profile.contains("/.ssh"))
        #expect(profile.contains("/.env"))
        #expect(profile.contains("/.faber"))
        #expect(profile.contains("/etc/passwd"))

        // 3. runWithTimeout creates 0o600 log file and kills a SIGTERM-ignoring grandchild even after leader exits on SIGTERM.
        let logURL = dir.appendingPathComponent("timeout.log")
        let pidFile = dir.appendingPathComponent("grandchild.pid")
        let outcome = FaberStageHotSwap.runWithTimeout(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "trap 'exit 0' TERM; (trap '' TERM; sleep 30) & echo $! > '\(pidFile.path)'; wait"],
            logURL: logURL,
            timeoutSeconds: 0.4
        )
        #expect(outcome.timedOut)
        let logMode = ((try FileManager.default.attributesOfItem(atPath: logURL.path)[.posixPermissions]) as? NSNumber)?.intValue
        #expect(logMode == 0o600)
        let rawPID = try #require(try String(contentsOf: pidFile, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)
        let childPID = try #require(pid_t(rawPID))
        usleep(100_000)
        #expect(kill(childPID, 0) != 0)

        // 4. Real compileOnly: false ImageRenderer render with fonts + CoreGraphics inside hardened (deny default) sandbox.
        let richView = dir.appendingPathComponent("RichView.swift")
        let richSource = """
        import SwiftUI
        struct RichView: View {
            var body: some View {
                ZStack {
                    RoundedRectangle(cornerRadius: 16)
                        .fill(LinearGradient(colors: [.blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
                    VStack(spacing: 8) {
                        Text("Faber Sandbox Proof")
                            .font(.title2.bold())
                            .foregroundStyle(.white)
                        Text("CoreGraphics + CoreText")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .padding(16)
                }
                .padding(12)
            }
        }
        """
        try richSource.write(to: richView, atomically: true, encoding: .utf8)
        let richOut = dir.appendingPathComponent("rich.png")
        let richRes = FaberStageHotSwap.validateAndCompile(
            sourceURL: richView,
            outputPNG: richOut,
            theme: .dark,
            width: 320,
            height: 240,
            scale: 2,
            compileOnly: false,
            trustLocalSwift: true
        )
        #expect(richRes.ok, Comment(rawValue: "\(richRes.error ?? "") \(richRes.compilerStderr ?? "")"))
        let pngData = try Data(contentsOf: richOut)
        #expect(pngData.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        #expect(pngData.count > 1_000)
    }

    @Test("Wave A security: PluginCommands rejects symlinks and sanitizes Python env")
    func pluginCommandsSecurityHardening() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-plugin-wavea-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let src = dir.appendingPathComponent("src")
        let dst = dir.appendingPathComponent("dst")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try "x".write(to: src.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: src.appendingPathComponent("internal-link.txt").path,
            withDestinationPath: "a.txt"
        )
        #expect(throws: BladeTrustError.self) {
            try PluginCommands.copyCleanBladeDirectory(from: src, to: dst)
        }

        let env = PluginCommands.sanitizedPythonEnvironment(from: [
            "PATH": "/usr/bin:/bin",
            "HOME": "/tmp/h",
            "FABER_HOME": "/tmp/f",
            "FABER_CORE_ARCHIVE": "/tmp/libfaber_ffi.a",
            "OPENAI_API_KEY": "sk-secret",
            "ANTHROPIC_API_KEY": "sk-ant",
            "DEEPSEEK_API_KEY": "sk-ds",
            "HTTPS_PROXY": "http://127.0.0.1:8888",
            "PYTHONPATH": "/evil",
        ])
        #expect(env["PATH"] == "/usr/bin:/bin")
        #expect(env["HOME"] == "/tmp/h")
        #expect(env["FABER_HOME"] == "/tmp/f")
        #expect(env["FABER_CORE_ARCHIVE"] == "/tmp/libfaber_ffi.a")
        #expect(env["PYTHONDONTWRITEBYTECODE"] == "1")
        #expect(env["OPENAI_API_KEY"] == nil)
        #expect(env["ANTHROPIC_API_KEY"] == nil)
        #expect(env["DEEPSEEK_API_KEY"] == nil)
        #expect(env["HTTPS_PROXY"] == nil)
        #expect(env["PYTHONPATH"] == nil)
    }
}
