import FaberConformance
import FaberSpecRegistry
import Foundation
import Testing
@testable import FaberApp

@Suite("Faber Studio Workbench Tests (Wave 3-C, #1653)")
struct WorkbenchTests {
    @Test("WorkbenchMode enforces #if FABER_APP_STORE distribution gating")
    func distributionGatingMatchesCompileFlag() {
        #if FABER_APP_STORE
        #expect(WorkbenchMode.isAppStoreBuild == true)
        #expect(WorkbenchMode.availableModes == [.iconStudio])
        #expect(WorkbenchMode.applicationDisplayTitle == "Faber - an icon smith")
        #else
        #expect(WorkbenchMode.isAppStoreBuild == false)
        #expect(WorkbenchMode.availableModes == [.iconStudio, .tokenSmith, .shellSmith, .auditMatrix, .liveWall])
        #expect(WorkbenchMode.applicationDisplayTitle == "Faber Studio")
        #endif
    }

    @Test("WorkbenchViewModel switches seamlessly across all available workbench modes")
    @MainActor
    func modeSwitchingAcrossWorkbenchModes() {
        let vm = WorkbenchViewModel()
        #expect(vm.activeMode == .iconStudio)

        for mode in WorkbenchMode.availableModes {
            vm.selectMode(mode)
            #expect(vm.activeMode == mode)
        }

        #if FABER_APP_STORE
        vm.selectMode(.tokenSmith)
        #expect(vm.activeMode == .iconStudio)
        #endif
    }

    @Test("Token Smith resolves starter DTCG tokens, audits WCAG 2.2 AA + APCA Lc, and emits deterministic DS artifacts")
    @MainActor
    func tokenSmithAuditAndEmission() throws {
        let vm = WorkbenchViewModel()

        #expect(!vm.resolvedTokenSet.tokens.isEmpty)
        #expect(!vm.tokenGroups.isEmpty)
        #expect(vm.contrastTotalCount >= 4)
        #expect(vm.contrastReport.passed)
        #expect(vm.typographyReport.passed)
        #expect(vm.typographyViolationCount == 0)
        #expect(vm.provenanceSHA.count == 64)
        #expect(vm.emittedDSArtifact.fileName == "DS.swift")

        vm.selectEcosystem(.css)
        #expect(vm.emittedDSArtifact.fileName == "tokens.css")
        #expect(vm.emittedDSArtifact.content.contains("--ds-color-"))

        // Export all 6 ecosystems into a temporary directory
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-token-smith-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        vm.exportDesignSystem(to: tempDir)
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("tokens.json").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("Generated/DS.swift").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("Generated/tokens.css").path))

        // Invalid JSON surfaces parse error without crashing
        vm.reloadTokens(from: "{ invalid json")
        #expect(vm.tokenParseError != nil)
    }

    @Test("Shell Smith compiles 4 archetypes, enforces macOS-only utility.menu-bar, and exports spike files")
    @MainActor
    func shellSmithCompilationAndUnsupportedGating() throws {
        let vm = WorkbenchViewModel()

        // Default studio.three-pane compiles cleanly on macOS
        #expect(vm.compiledResult?.emittedSpike != nil)
        #expect(vm.uiDocument.fixtures.count == 8)

        // Switching to list-detail on Web compiles cleanly
        vm.selectArchetype(.listDetail)
        vm.selectActiveTarget(.web)
        let webSpike = vm.compiledResult?.emittedSpike
        #expect(webSpike != nil)
        #expect(webSpike?.file(at: "faber.lock.json") != nil)
        #expect(webSpike?.file(at: "Generated/tokens.css") != nil)

        // Typed foldable posture updates without raw numeric fields
        vm.updateFoldablePolicy(cover: .singlePane, unfolded: .threePane)
        #expect(vm.uiDocument.foldablePolicy.unfolded == .threePane)

        // utility.menu-bar is supported on macOS and explicitly UNSUPPORTED on non-macOS
        vm.selectArchetype(.utilityMenuBar)
        #expect(vm.compiledResult?.emittedSpike != nil)

        vm.selectActiveTarget(.web)
        #expect(vm.compiledResult?.isUnsupported == true)
        #expect(vm.compiledResult?.emittedSpike == nil)

        // Switch back to macOS and export spike
        vm.selectActiveTarget(.macos)
        let exportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-shell-smith-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: exportDir) }

        vm.exportCurrentSpike(to: exportDir)
        #expect(FileManager.default.fileExists(atPath: exportDir.appendingPathComponent("macos/faber.lock.json").path))
        #expect(FileManager.default.fileExists(atPath: exportDir.appendingPathComponent("macos/faber.ui.json").path))
    }

    @Test("Audit Matrix starts with honest empty run history and decodes GateReceipt JSON into PASS/FAIL/SKIPPED scar-rule receipts")
    @MainActor
    func auditMatrixReceiptDecodingAndScarRuleMapping() throws {
        let vm = WorkbenchViewModel()
        #expect(vm.runHistory.isEmpty)
        #expect(vm.selectedRun == nil)

        let receiptJSON = """
        {
          "verdict": "FAIL",
          "strict": true,
          "target": "/tmp/mock-spike/macos",
          "files_scanned": 7,
          "tiers": {
            "tier0": "PASS",
            "tier1": "FAIL",
            "tier2": "SKIPPED"
          },
          "provenance": {
            "lockfile_found": true,
            "ui_ir_found": true,
            "verified_files": {
              "Generated/DS.swift": {
                "expected": "abc123def456",
                "actual": "abc123def456",
                "match": true
              }
            }
          },
          "rules_total": 25,
          "findings": [
            {
              "rule_id": "TOK-001",
              "tier": "tier1",
              "severity": "error",
              "message": "Magic number literal 14 found in .padding(14)",
              "path": "App/ContentView.swift",
              "line": 42,
              "snippet": ".padding(14)"
            }
          ]
        }
        """

        let record = try vm.decodeGateReceipt(
            from: Data(receiptJSON.utf8),
            provenanceSHA: nil,
            target: .macos
        )

        #expect(vm.runHistory.count == 1)
        #expect(vm.selectedRun?.id == record.id)
        #expect(record.passed == false)
        #expect(record.verdictLabel == "FAIL")
        #expect(record.provenanceSHA == "abc123def456")
        #expect(record.filesScanned == 7)

        let tok001 = record.scarRuleReceipts.first { $0.rule.id == "TOK-001" }
        #expect(tok001?.status == .fail)
        #expect(tok001?.line == 42)

        let sdk001 = record.scarRuleReceipts.first { $0.rule.id == "SDK-001" }
        #expect(sdk001?.status == .pass)

        let geo001 = record.scarRuleReceipts.first { $0.rule.id == "GEO-001" }
        #expect(geo001?.status == .skipped)
    }

    #if !FABER_APP_STORE
    @Test("WorkbenchViewModel runs GateBridge off MainActor and wires AuditRunnerBridge into AuditMatrixView state")
    @MainActor
    func workbenchOffMainActorGateAndAuditRunnerBridgeWiring() async throws {
        final class ThreadFlag: @unchecked Sendable {
            var ranOffMainThread = false
        }
        let gateThread = ThreadFlag()
        let auditThread = ThreadFlag()

        let tmpOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wb-audit-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpOut) }
        try FileManager.default.createDirectory(at: tmpOut, withIntermediateDirectories: true)
        let fakeCellPNG = tmpOut.appendingPathComponent("cell-01-light-resting.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]).write(to: fakeCellPNG)

        let vm = WorkbenchViewModel(
            gateExecutor: { targetURL, _ in
                gateThread.ranOffMainThread = !Thread.isMainThread
                return GateReceipt(
                    verdict: .pass,
                    strict: true,
                    target: targetURL.path,
                    filesScanned: 5,
                    tiers: ["tier0": "PASS", "tier1": "PASS", "tier2": "SKIPPED"]
                )
            },
            auditExecutor: { spikeDir, options in
                auditThread.ranOffMainThread = !Thread.isMainThread
                return AuditReceipt(
                    runID: "audit-run-001",
                    timestamp: "2026-12-16T00:00:00Z",
                    target: options.target.rawValue,
                    platform: options.target.rawValue,
                    remoteHost: options.remoteHost,
                    spikeDir: spikeDir.path,
                    bundleDir: options.outputDirectory.path,
                    verdict: .pass,
                    reason: nil,
                    lifecycle: [
                        AuditPhaseRecord(phase: "capture", status: "PASS", durationMS: 120, detail: "Captured 1 cell"),
                    ],
                    artifacts: [
                        "cell-01-light-resting": fakeCellPNG.path,
                    ],
                    bundleDigestSHA256: "deadbeef1234567890"
                )
            }
        )

        #expect(vm.runHistory.isEmpty)

        // 1. Run GateBridge off MainActor
        let gateRecord = await vm.runGateOnCurrentSpikeAsync()
        #expect(gateThread.ranOffMainThread == true)
        #expect(gateRecord?.passed == true)
        #expect(vm.isRunningGate == false)
        #expect(vm.runHistory.count == 1)

        // 2. Run Tier 2 visual audit via AuditRunnerBridge off MainActor
        vm.selectedAuditTarget = .macos
        let auditRecord = await vm.runVisualAuditOnCurrentSpikeAsync(outputDirectory: tmpOut)
        #expect(auditThread.ranOffMainThread == true)
        #expect(auditRecord?.passed == true)
        #expect(auditRecord?.tierSummary["tier2"] == "PASS")
        #expect(vm.isRunningVisualAudit == false)
        #expect(vm.runHistory.count == 2)
        #expect(vm.latestAuditReceipt?.runID == "audit-run-001")
        #expect(vm.artifactPath(forCellID: "cell-01-light-resting") == fakeCellPNG.path)

        let vis001 = auditRecord?.scarRuleReceipts.first { $0.rule.id == "VIS-001" }
        #expect(vis001?.status == .pass)

        // 3. Changing selectedAuditTarget away from activeTargetPlatform compiles the matching target spike cleanly
        vm.activeTargetPlatform = .macos
        vm.selectActiveTarget(.macos)
        vm.selectedAuditTarget = .web
        let webAuditRecord = await vm.runVisualAuditOnCurrentSpikeAsync(outputDirectory: tmpOut)
        #expect(webAuditRecord?.targetPlatform == .web)
        #expect(webAuditRecord?.passed == true)
    }
    #endif
}
