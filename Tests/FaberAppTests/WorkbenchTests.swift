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

    @Test("Audit Matrix decodes GateReceipt JSON into immutable run history with PASS/FAIL/SKIPPED scar-rule receipts")
    @MainActor
    func auditMatrixReceiptDecodingAndScarRuleMapping() throws {
        let vm = WorkbenchViewModel()
        let initialCount = vm.runHistory.count
        #expect(initialCount >= 1)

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

        #expect(vm.runHistory.count == initialCount + 1)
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
}
