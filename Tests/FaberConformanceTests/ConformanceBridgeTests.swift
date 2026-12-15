import FaberConformance
import FaberSpecRegistry
import FaberTokens
import FaberUICompiler
import Foundation
import Testing

@Suite("FaberConformance Swift Bridge Tests")
struct ConformanceBridgeTests {

    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static var conformanceDirURL: URL {
        repoRootURL.appendingPathComponent("conformance")
    }

    @Test("GateBridge executes conformance/gate.py --strict and decodes PASS receipt")
    func gateBridgeDecodesPassReceipt() throws {
        let doc = try FaberUIDocument.starter(archetype: .studioThreePane, targets: [.macos])
        let tokens = try FaberStarterTokens.defaultResolvedTokens()
        let result = try SpikeCompilerRegistry.default.compile(
            document: doc,
            tokens: tokens,
            rawTokensJSON: FaberStarterTokens.defaultJSON,
            target: .macos
        )
        let spike = try #require(result.emittedSpike)

        let spikeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-bridge-pass-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: spikeDir) }
        try spike.write(to: spikeDir)

        let bridge = GateBridge(conformanceDirectory: Self.conformanceDirURL)
        let receipt = try bridge.run(targetURL: spikeDir, options: GateOptions(strict: true))

        #expect(receipt.verdict == .pass)
        #expect(receipt.passed)
        #expect(receipt.strict)
        #expect(receipt.filesScanned > 0)
        #expect(receipt.tiers["tier0"] == "PASS")
        #expect(receipt.tiers["tier1"] == "PASS")
        #expect(receipt.provenance.lockfileFound)
        #expect(receipt.provenance.uiIRFound)
        #expect(receipt.provenance.verifiedFiles["Generated/DS.swift"]?.match == true)
        #expect(receipt.findings.isEmpty)
    }

    @Test("GateBridge decodes FAIL receipt when Generated/DS.swift is tampered")
    func gateBridgeDecodesFailReceiptOnTamper() throws {
        let doc = try FaberUIDocument.starter(archetype: .listDetail, targets: [.ios])
        let tokens = try FaberStarterTokens.defaultResolvedTokens()
        let result = try SpikeCompilerRegistry.default.compile(
            document: doc,
            tokens: tokens,
            rawTokensJSON: FaberStarterTokens.defaultJSON,
            target: .ios
        )
        let spike = try #require(result.emittedSpike)

        let spikeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-bridge-fail-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: spikeDir) }
        try spike.write(to: spikeDir)

        let dsURL = spikeDir.appendingPathComponent("Generated/DS.swift")
        let original = try String(contentsOf: dsURL, encoding: .utf8)
        try (original + "\n// tampered\n").write(to: dsURL, atomically: true, encoding: .utf8)

        let bridge = GateBridge(conformanceDirectory: Self.conformanceDirURL)
        let receipt = try bridge.run(targetURL: spikeDir)

        #expect(receipt.verdict == .fail)
        #expect(!receipt.passed)
        #expect(receipt.tiers["tier0"] == "FAIL")
        #expect(receipt.findings.contains { $0.ruleID == "PROV-001" })
    }

    @Test("SpecHarvesterBridge executes conformance/harvest.py and decodes HarvestReport without mutating lockfiles")
    func specHarvesterBridgeDecodesReport() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-harvest-bridge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let swiftInterfaceURL = tempDir.appendingPathComponent("SwiftUI.swiftinterface")
        let fixtureContent = """
        @available(macOS 26.4, iOS 26.4, *)
        public struct NavigationSplitView {}

        @available(macOS, deprecated: 26.0)
        public struct LegacyNavigationView {}
        """
        try fixtureContent.write(to: swiftInterfaceURL, atomically: true, encoding: .utf8)

        let bridge = SpecHarvesterBridge(conformanceDirectory: Self.conformanceDirURL)
        let report = try bridge.run(
            options: HarvestOptions(
                stacksDirectory: Self.repoRootURL.appendingPathComponent("stacks"),
                swiftinterfaceURLs: [swiftInterfaceURL]
            )
        )

        #expect(report.schemaVersion == "1.0")
        #expect(report.mode == "PROPOSED_DIFF_ONLY")
        #expect(report.mutatedLockfiles.isEmpty)
        #expect(!report.pinsChecked.isEmpty)
        #expect(report.proposalCount == report.proposals.count)
        #expect(report.proposals.contains { $0.kind == "deprecation-notice" && $0.field == "deprecatedSymbols" })
    }

    @Test("AuditRunnerBridge executes conformance/runner.py and returns honest SKIPPED for macOS without --remote")
    func auditRunnerBridgeDecodesSkippedReceiptWithoutRemote() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-audit-bridge-\(UUID().uuidString)")
        let spikeDir = tempDir.appendingPathComponent("spike")
        let outDir = tempDir.appendingPathComponent("evidence")
        try FileManager.default.createDirectory(at: spikeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bridge = AuditRunnerBridge(conformanceDirectory: Self.conformanceDirURL)
        let receipt = try bridge.run(
            spikeDirectory: spikeDir,
            options: AuditOptions(
                target: .macos,
                outputDirectory: outDir,
                remoteHost: nil
            )
        )

        #expect(receipt.verdict == .skipped)
        #expect(receipt.reason == "REMOTE_HOST_REQUIRED")
        #expect(receipt.target == "macos")
        #expect(receipt.lifecycle.count == 10)
        #expect(receipt.lifecycle.first?.phase == "LEASE")
        #expect(receipt.lifecycle.last?.phase == "RESET")
        #expect(!receipt.bundleDigestSHA256.isEmpty)
    }
}
