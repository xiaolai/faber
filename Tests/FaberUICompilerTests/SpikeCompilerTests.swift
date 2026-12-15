import FaberSpecRegistry
import FaberTokens
import Foundation
import Testing
@testable import FaberUICompiler

@Suite("FaberUICompiler Spike Emission, Determinism & Conformance Gate Tests")
struct SpikeCompilerTests {

    private static var repoRootURL: URL {
        // Tests/FaberUICompilerTests/SpikeCompilerTests.swift -> repo root
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private struct GateReceipt: Decodable {
        let verdict: String
        let strict: Bool
        let files_scanned: Int
        let tiers: [String: String]
        let findings: [GateFinding]
    }

    private struct GateFinding: Decodable {
        let rule_id: String
        let tier: String
        let severity: String
        let message: String
        let path: String
        let line: Int
    }

    private func runConformanceGate(on spikeDirectory: URL) throws -> (exitCode: Int32, receipt: GateReceipt, rawOutput: String) {
        let gateScript = Self.repoRootURL.appendingPathComponent("conformance/gate.py").path
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["python3", gateScript, spikeDirectory.path, "--strict", "--json"]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        try proc.run()
        proc.waitUntilExit()

        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let outStr = String(data: outData, encoding: .utf8) ?? ""
        let errStr = String(data: errData, encoding: .utf8) ?? ""

        let receipt = try JSONDecoder().decode(GateReceipt.self, from: outData)
        return (proc.terminationStatus, receipt, outStr + (errStr.isEmpty ? "" : "\nSTDERR:\n\(errStr)"))
    }

    @Test("Enforces utility.menu-bar returns explicit UNSUPPORTED on Web")
    func menuBarReturnsUnsupportedOnWeb() throws {
        let doc = try FaberUIDocument.starter(archetype: .utilityMenuBar, targets: [.macos])
        let tokens = try FaberStarterTokens.defaultResolvedTokens()
        let registry = SpikeCompilerRegistry.default

        let webResult = try registry.compile(
            document: doc,
            tokens: tokens,
            rawTokensJSON: FaberStarterTokens.defaultJSON,
            target: .web
        )
        guard case .unsupported(let platform, let archetype, let reason) = webResult else {
            Issue.record("Expected .unsupported for utility.menu-bar on Web")
            return
        }
        #expect(platform == .web)
        #expect(archetype == .utilityMenuBar)
        #expect(reason.contains("UNSUPPORTED"))

        // Direct WebBackend invocation also returns explicit UNSUPPORTED
        let directWebResult = try WebBackend().emit(
            document: doc,
            tokens: tokens,
            rawTokensJSON: FaberStarterTokens.defaultJSON
        )
        #expect(directWebResult.isUnsupported)

        // macOS emits cleanly
        let macResult = try registry.compile(
            document: doc,
            tokens: tokens,
            rawTokensJSON: FaberStarterTokens.defaultJSON,
            target: .macos
        )
        #expect(macResult.emittedSpike != nil)
    }

    @Test("20x Determinism Test: 20 consecutive macOS & Web exports are byte-identical with identical DS SHA-256")
    func twentyRunByteIdenticalDeterminism() throws {
        let doc = try FaberUIDocument.starter(archetype: .studioThreePane, targets: [.macos, .web])
        let tokens = try FaberStarterTokens.defaultResolvedTokens()
        let registry = SpikeCompilerRegistry.default

        var baselineMac: EmittedSpike?
        var baselineWeb: EmittedSpike?

        for run in 1...20 {
            let results = try registry.compileAll(
                document: doc,
                tokens: tokens,
                rawTokensJSON: FaberStarterTokens.defaultJSON
            )

            guard let macSpike = results[.macos]?.emittedSpike else {
                Issue.record("Run \(run): missing macOS spike")
                return
            }
            guard let webSpike = results[.web]?.emittedSpike else {
                Issue.record("Run \(run): missing Web spike")
                return
            }

            if let expectedMac = baselineMac {
                #expect(macSpike.generatedDSArtifact.sha256 == expectedMac.generatedDSArtifact.sha256)
                #expect(macSpike.files == expectedMac.files)
            } else {
                baselineMac = macSpike
            }

            if let expectedWeb = baselineWeb {
                #expect(webSpike.generatedDSArtifact.sha256 == expectedWeb.generatedDSArtifact.sha256)
                #expect(webSpike.files == expectedWeb.files)
            } else {
                baselineWeb = webSpike
            }
        }

        // Verify canonical spike layout paths exist
        let macPaths = Set(baselineMac!.files.map(\.relativePath))
        #expect(macPaths.contains("tokens.json"))
        #expect(macPaths.contains("faber.ui.json"))
        #expect(macPaths.contains("faber.lock.json"))
        #expect(macPaths.contains("Generated/DS.swift"))
        #expect(macPaths.contains("App/SpikeApp.swift"))
        #expect(macPaths.contains("App/SpikeRootView.swift"))
        #expect(macPaths.contains("Harness/SpikeHarness.swift"))
        #expect(macPaths.contains("verify.sh"))

        let webPaths = Set(baselineWeb!.files.map(\.relativePath))
        #expect(webPaths.contains("tokens.json"))
        #expect(webPaths.contains("faber.ui.json"))
        #expect(webPaths.contains("faber.lock.json"))
        #expect(webPaths.contains("Generated/tokens.css"))
        #expect(webPaths.contains("App/index.html"))
        #expect(webPaths.contains("App/styles.css"))
        #expect(webPaths.contains("App/app.ts"))
        #expect(webPaths.contains("Harness/harness.html"))
        #expect(webPaths.contains("verify.sh"))
    }

    @Test("End-to-end conformance/gate.py --strict PASS on emitted macOS spikes across all 4 archetypes")
    func endToEndGatePassMacOSAllArchetypes() throws {
        let tokens = try FaberStarterTokens.defaultResolvedTokens()
        let registry = SpikeCompilerRegistry.default
        let tempBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-gate-macos-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempBase) }

        for archetype in UIArchetype.allCases {
            let doc = try FaberUIDocument.starter(archetype: archetype, targets: [.macos])
            let result = try registry.compile(
                document: doc,
                tokens: tokens,
                rawTokensJSON: FaberStarterTokens.defaultJSON,
                target: .macos
            )
            guard let spike = result.emittedSpike else {
                Issue.record("Expected emitted macOS spike for \(archetype.rawValue)")
                return
            }

            let outDir = tempBase.appendingPathComponent(archetype.rawValue)
            try spike.write(to: outDir)

            let (exitCode, receipt, raw) = try runConformanceGate(on: outDir)
            #expect(exitCode == 0, "gate.py failed for macOS \(archetype.rawValue):\n\(raw)")
            #expect(receipt.verdict == "PASS", "Expected PASS for macOS \(archetype.rawValue), findings: \(receipt.findings)")
            #expect(receipt.tiers["tier0"] == "PASS")
            #expect(receipt.tiers["tier1"] == "PASS")
            #expect(receipt.findings.isEmpty)
        }
    }

    @Test("End-to-end conformance/gate.py --strict PASS on emitted Web spikes across all 3 supported archetypes")
    func endToEndGatePassWebAllSupportedArchetypes() throws {
        let tokens = try FaberStarterTokens.defaultResolvedTokens()
        let registry = SpikeCompilerRegistry.default
        let tempBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-gate-web-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let supportedWebArchetypes: [UIArchetype] = [.studioThreePane, .listDetail, .settingsGrouped]
        for archetype in supportedWebArchetypes {
            let doc = try FaberUIDocument.starter(archetype: archetype, targets: [.web])
            let result = try registry.compile(
                document: doc,
                tokens: tokens,
                rawTokensJSON: FaberStarterTokens.defaultJSON,
                target: .web
            )
            guard let spike = result.emittedSpike else {
                Issue.record("Expected emitted Web spike for \(archetype.rawValue)")
                return
            }

            let outDir = tempBase.appendingPathComponent(archetype.rawValue)
            try spike.write(to: outDir)

            let (exitCode, receipt, raw) = try runConformanceGate(on: outDir)
            #expect(exitCode == 0, "gate.py failed for Web \(archetype.rawValue):\n\(raw)")
            #expect(receipt.verdict == "PASS", "Expected PASS for Web \(archetype.rawValue), findings: \(receipt.findings)")
            #expect(receipt.tiers["tier0"] == "PASS")
            #expect(receipt.tiers["tier1"] == "PASS")
            #expect(receipt.findings.isEmpty)
        }
    }

    @Test("Tampering with Generated/DS.swift causes conformance/gate.py --strict to FAIL with PROV-001")
    func tamperedGeneratedDSFailsProvenance() throws {
        let doc = try FaberUIDocument.starter(archetype: .studioThreePane, targets: [.macos])
        let tokens = try FaberStarterTokens.defaultResolvedTokens()
        let result = try SpikeCompilerRegistry.default.compile(
            document: doc,
            tokens: tokens,
            rawTokensJSON: FaberStarterTokens.defaultJSON,
            target: .macos
        )
        let spike = try #require(result.emittedSpike)

        let outDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-tamper-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: outDir) }
        try spike.write(to: outDir)

        let dsURL = outDir.appendingPathComponent("Generated/DS.swift")
        let original = try String(contentsOf: dsURL, encoding: .utf8)
        try (original + "\n// manual tamper\n").write(to: dsURL, atomically: true, encoding: .utf8)

        let (exitCode, receipt, _) = try runConformanceGate(on: outDir)
        #expect(exitCode != 0)
        #expect(receipt.verdict == "FAIL")
        #expect(receipt.tiers["tier0"] == "FAIL")
        #expect(receipt.findings.contains { $0.rule_id == "PROV-001" })
    }
}
