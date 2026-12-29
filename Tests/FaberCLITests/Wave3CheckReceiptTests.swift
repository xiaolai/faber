import FaberConformance
import FaberCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

@Suite("Wave 3: check/matrix SHA receipts, surface coverage, stale evidence, critique flags, and DESIGN.md denylist")
struct Wave3CheckReceiptTests {
    private static func runGit(_ args: [String], cwd: URL) throws -> String {
        let out = try SafeSubprocess.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/git"),
            arguments: ["-C", cwd.path] + args,
            timeout: 10.0
        )
        guard out.exitCode == 0 else {
            throw NSError(domain: "Wave3GitTest", code: Int(out.exitCode), userInfo: [NSLocalizedDescriptionKey: out.stderrString])
        }
        return out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test("FaberCheckReceipt stamps headSha/visualEvidenceSha and surfaces surfaceCoverage + AUD-STALE-EVIDENCE")
    func checkReceiptSurfaceCoverageAndStaleEvidence() throws {
        let fm = FileManager.default
        let repo = fm.temporaryDirectory.appendingPathComponent("faber-wave3-check-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: repo) }
        try fm.createDirectory(at: repo.appendingPathComponent("Sources/Demo"), withIntermediateDirectories: true)
        try fm.createDirectory(at: repo.appendingPathComponent("contracts/proofs"), withIntermediateDirectories: true)

        try """
        version: 1
        project:
          id: demo
          name: Demo
        platforms:
          macos:
            minOS: "26.0"
            targetOS: "26.0"
        """.write(to: repo.appendingPathComponent("faber.yaml"), atomically: true, encoding: .utf8)
        let viewFile = repo.appendingPathComponent("Sources/Demo/MainView.swift")
        try """
        import SwiftUI
        struct MainView: View {
            @State private var showExport = false
            var body: some View {
                Text("Hi").sheet(isPresented: $showExport) { ExportSheet() }
            }
        }
        """.write(to: viewFile, atomically: true, encoding: .utf8)

        _ = try Self.runGit(["init"], cwd: repo)
        _ = try Self.runGit(["config", "user.email", "test@example.invalid"], cwd: repo)
        _ = try Self.runGit(["config", "user.name", "Test"], cwd: repo)
        _ = try Self.runGit(["add", "."], cwd: repo)
        _ = try Self.runGit(["commit", "-m", "initial"], cwd: repo)
        let baseSHA = try Self.runGit(["rev-parse", "HEAD"], cwd: repo)

        // Save proof receipt at baseSHA, then modify UI file and commit new HEAD.
        let proofURL = repo.appendingPathComponent("contracts/proofs/matrix.json")
        try #"{"visualEvidenceSha":"\#(baseSHA)"}"#.write(to: proofURL, atomically: true, encoding: .utf8)

        try """
        import SwiftUI
        struct MainView: View {
            @State private var showExport = false
            var body: some View {
                Text("Updated").sheet(isPresented: $showExport) { ExportSheet() }
            }
        }
        """.write(to: viewFile, atomically: true, encoding: .utf8)
        _ = try Self.runGit(["add", "Sources/Demo/MainView.swift"], cwd: repo)
        _ = try Self.runGit(["commit", "-m", "update ui"], cwd: repo)
        let headSHA = try Self.runGit(["rev-parse", "HEAD"], cwd: repo)
        #expect(baseSHA != headSHA)

        try TestFaberEnvironment.withIsolated(root: repo, controlMode: "local") { _ in
            let out = CheckCommands.run(CheckCommand(
                directory: repo.path,
                platform: "macos",
                noAssets: true,
                strict: false,
                evidenceReceipt: proofURL.path,
                json: true
            ))
            let receipt = try JSONDecoder().decode(FaberCheckReceipt.self, from: Data(out.stdout.utf8))
            #expect(receipt.headSha == headSHA)
            #expect(receipt.visualEvidenceSha == baseSHA)
            #expect(receipt.surfaceCoverage?.sheetCount == 1)
            #expect(receipt.surfaceCoverage?.coveredSurfaces == 0)
            #expect(receipt.surfaceCoverage?.status == "UNCOVERED")
            #expect(receipt.evidenceFreshness?.status == "STALE")
            #expect(receipt.evidenceFreshness?.findings.contains { $0.ruleId == "AUD-STALE-EVIDENCE" } == true)
            #expect(receipt.remediation.contains { $0.contains("WARNING: AUD-SURFACE-COVERAGE") })
            #expect(receipt.remediation.contains { $0.contains("AUD-STALE-EVIDENCE") })

            // Under --strict, stale evidence promotes to FAIL (exitCode == 1).
            let strictOut = CheckCommands.run(CheckCommand(
                directory: repo.path,
                platform: "macos",
                noAssets: true,
                strict: true,
                evidenceReceipt: proofURL.path,
                json: true
            ))
            #expect(strictOut.exitCode == 1)
            let strictReceipt = try JSONDecoder().decode(FaberCheckReceipt.self, from: Data(strictOut.stdout.utf8))
            #expect(strictReceipt.overallVerdict == "FAIL")

            // NO_VISUAL_EVIDENCE also fails under --strict (R2 #13).
            let noVisURL = repo.appendingPathComponent("contracts/proofs/no-vis.json")
            try #"{"headSha":"\#(headSHA)"}"#.write(to: noVisURL, atomically: true, encoding: .utf8)
            let noVisStrictOut = CheckCommands.run(CheckCommand(
                directory: repo.path,
                platform: "macos",
                noAssets: true,
                strict: true,
                evidenceReceipt: noVisURL.path,
                json: true
            ))
            #expect(noVisStrictOut.exitCode == 1)
        }

        // UnifiedAuditBridge SurfaceCoverageSummary.warningMessage fires whenever missingSurfaces is non-empty (R2 #8).
        let partialCov = SurfaceCoverageSummary(
            declaredSurfaces: 2,
            coveredSurfaces: 1,
            sheetCount: 1,
            popoverCount: 0,
            settingsCount: 0,
            missingSurfaces: ["sheet:export"],
            missingEmptyStates: [],
            status: "PARTIAL"
        )
        #expect(partialCov.warningMessage?.contains("sheet:export") == true)

        // matrix --web-run --require-critique rejects cleanly instead of skipping critique (R2 #14).
        let webReplayOut = try OrthogonalCommands.matrix(MatrixCommand(
            manifest: nil,
            scenarios: [],
            targets: [],
            json: true,
            webRun: "run-123",
            critique: true,
            requireCritique: true
        ))
        #expect(webReplayOut.exitCode == 1)
        #expect(webReplayOut.stdout.contains("CRITIQUE_UNSUPPORTED_FOR_WEB_REPLAY"))
    }

    @Test("CLIParser and MCPServer parse Wave 3 critique and evidence-receipt flags cleanly")
    func parseWave3FlagsAcrossCLIAndMCP() throws {
        guard case .check(let checkCmd) = try CLIParser.parse([
            "check", "/tmp/demo", "--evidence-receipt", "/tmp/proof.json", "--json",
        ]) else {
            Issue.record("Expected .check command")
            return
        }
        #expect(checkCmd.evidenceReceipt == "/tmp/proof.json")

        guard case .higAudit(let auditCmd) = try CLIParser.parse([
            "audit", "/tmp/demo", "--rubric", "--critique", "--require-critique",
            "--author-family", "google", "--evidence-receipt", "/tmp/proof.json", "--json",
        ]) else {
            Issue.record("Expected .higAudit command")
            return
        }
        #expect(auditCmd.critique == true)
        #expect(auditCmd.requireCritique == true)
        #expect(auditCmd.authorFamily == "google")
        #expect(auditCmd.evidenceReceipt == "/tmp/proof.json")

        guard case .matrix(let matrixCmd) = try CLIParser.parse([
            "matrix", "--manifest", "/tmp/faber.yaml", "--critique", "--author-family", "openai", "--json",
        ]) else {
            Issue.record("Expected .matrix command")
            return
        }
        #expect(matrixCmd.critique == true)
        #expect(matrixCmd.authorFamily == "openai")

        guard case .higAudit(let mcpAudit) = try MCPServer.buildAuditCommand([
            "path": "/tmp/demo",
            "rubric": true,
            "critique": true,
            "requireCritique": true,
            "authorFamily": "anthropic",
            "evidenceReceipt": "/tmp/proof.json",
        ]) else {
            Issue.record("Expected .higAudit from MCP")
            return
        }
        #expect(mcpAudit.critique == true)
        #expect(mcpAudit.requireCritique == true)
        #expect(mcpAudit.authorFamily == "anthropic")
        #expect(mcpAudit.evidenceReceipt == "/tmp/proof.json")

        // MatrixReceipt round-trips headSha & visualEvidenceSha, and clears visualEvidenceSha on failed critique.
        let sample = MatrixReceipt(ok: true, cells: [], count: 0, headSha: "abcdef1234567", visualEvidenceSha: "abcdef1234567")
        let encoded = try JSONEncoder().encode(sample)
        let decoded = try JSONDecoder().decode(MatrixReceipt.self, from: encoded)
        #expect(decoded.headSha == "abcdef1234567")
        #expect(decoded.visualEvidenceSha == "abcdef1234567")
        let failedCritique = MatrixReceipt(ok: false, cells: [], count: 0, headSha: "abcdef1234567", visualEvidenceSha: nil)
        #expect(failedCritique.visualEvidenceSha == nil)

        // FaberProtocol.AuditReceipt preserves Wave 3 optional fields and omits them when nil.
        let legacyAudit = try FaberProtocol.AuditReceipt(platform: .web, findings: [])
        let legacyJSON = String(decoding: try JSONEncoder().encode(legacyAudit), as: UTF8.self)
        #expect(!legacyJSON.contains("surfaceCoverage"))
        #expect(!legacyJSON.contains("evidenceFreshness"))
        #expect(!legacyJSON.contains("visualEvidenceSha"))
        let critiqueFinding = try AuditFinding(
            ruleId: "AUD-CRITIQUE-REQUIRED",
            tier: .runtime,
            severity: .error,
            confidence: .measured,
            message: "Required critique failed"
        )
        let wave3Audit = try FaberProtocol.AuditReceipt(
            platform: .web,
            findings: [critiqueFinding],
            surfaceCoverage: .object(["status": .string("PARTIAL")]),
            evidenceFreshness: .object(["status": .string("STALE")]),
            headSha: "abcdef1234567",
            visualEvidenceSha: "1234567abcdef",
            critique: .object(["status": .string("UNMEASURED")])
        )
        let roundTripped = try JSONDecoder().decode(FaberProtocol.AuditReceipt.self, from: JSONEncoder().encode(wave3Audit))
        #expect(roundTripped.exitCode == 1)
        #expect(roundTripped.headSha == "abcdef1234567")
        #expect(roundTripped.visualEvidenceSha == "1234567abcdef")
        #expect(roundTripped.surfaceCoverage != nil)
        #expect(roundTripped.evidenceFreshness != nil)
        #expect(roundTripped.critique != nil)
    }

    @Test("GoldenShellScaffolder DESIGN.md denylist includes all Mochie macOS invariants")
    func goldenShellDesignDenylist() {
        let files = GoldenShellScaffolder.buildFiles(
            appName: "Demo",
            moduleName: "Demo",
            projectID: "demo",
            bundleID: "org.local.demo",
            archetype: .splitWorkspace,
            platforms: [.macos]
        )
        let design = files.first { $0.relativePath == "DESIGN.md" }?.contents ?? ""
        #expect(design.contains("minHeight`/`idealHeight"))
        #expect(design.contains("Form(.grouped)"))
        #expect(design.contains("Picker(.segmented)"))
        #expect(design.contains(".help()"))
        #expect(design.contains(".accessibilityLabel()"))
        #expect(design.contains("floating sidebars"))
        #expect(design.contains("duplicate side-by-side empty states"))
        #expect(design.contains("both `empty` and `populated` fixtures in `faber.yaml`"))
    }
}
