import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

@Suite("Dogfooding v0.3.3 Regression Tests (#2156)")
struct DogfoodingRegressionTests {
    @Test("AuditFinding preserves path, line, snippet, and legacyAlias across JSON round-trip")
    func auditFindingPreservesLocations() throws {
        let finding = try AuditFinding(
            ruleId: "TOK-002",
            tier: .static,
            severity: .error,
            confidence: .measured,
            message: "Raw hex color forbidden.",
            path: "src/BannerView.swift",
            line: 42,
            snippet: "Color(hex: \"#FF0000\")",
            legacyAlias: "RAW-COLOR"
        )
        let encoded = try JSONEncoder().encode(finding)
        let decoded = try JSONDecoder().decode(AuditFinding.self, from: encoded)
        #expect(decoded.path == "src/BannerView.swift")
        #expect(decoded.line == 42)
        #expect(decoded.snippet == "Color(hex: \"#FF0000\")")
        #expect(decoded.legacyAlias == "RAW-COLOR")
    }

    @Test("Daemon version drift helper detects mismatch and annotates JSON + stderr warning")
    func daemonVersionDriftDetection() throws {
        let clean = OrthogonalCommands.daemonVersionDrift(daemonVersion: CLIConstants.version, cliVersion: CLIConstants.version)
        #expect(!clean.mismatch)
        #expect(clean.warning == nil)

        let stale = OrthogonalCommands.daemonVersionDrift(daemonVersion: "0.3.1", cliVersion: "0.3.3")
        #expect(stale.mismatch)
        #expect(stale.warning?.contains("0.3.1") == true)
        #expect(stale.warning?.contains("0.3.3") == true)
        #expect(stale.warning?.contains("launchctl kickstart") == true)

        let base = CLIOutput(stdout: "{\"ok\":true,\"version\":\"0.3.1\"}\n", stderr: "", exitCode: 0)
        let annotated = OrthogonalCommands.annotateDaemonVersionDrift(base, daemonVersion: "0.3.1")
        #expect(annotated.stderr.contains("WARNING:"))
        let obj = try #require(JSONSerialization.jsonObject(with: Data(annotated.stdout.utf8)) as? [String: Any])
        #expect(obj["daemonVersionMismatch"] as? Bool == true)
        #expect(obj["daemonVersion"] as? String == "0.3.1")
        #expect(obj["cliVersion"] as? String == CLIConstants.version)
        #expect((obj["warning"] as? String)?.contains("launchctl kickstart") == true)
    }

    #if !FABER_APP_STORE
    @Test("Repo-wide static audit without --platform fans out across all declared platforms")
    func repoWideStaticAuditMultiPlatform() throws {
        let prevMode = getenv("FABER_CONTROL_MODE").map { String(cString: $0) }
        setenv("FABER_CONTROL_MODE", "local", 1)
        defer {
            if let prevMode { setenv("FABER_CONTROL_MODE", prevMode, 1) }
            else { unsetenv("FABER_CONTROL_MODE") }
        }

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("faber-multi-os-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let webDir = root.appendingPathComponent("web/src", isDirectory: true)
        let androidDir = root.appendingPathComponent("android/src", isDirectory: true)
        try fm.createDirectory(at: webDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: androidDir, withIntermediateDirectories: true)

        try "export const A = () => <div style={{ color: '#112233' }} />;\n"
            .write(to: webDir.appendingPathComponent("App.tsx"), atomically: true, encoding: .utf8)
        try "val c = Color(0xFF112233)\n"
            .write(to: androidDir.appendingPathComponent("Screen.kt"), atomically: true, encoding: .utf8)
        // Minimal multi-OS repo without pinned eras (auto-detected via RepoInitAnalyzer)
        try "{\"name\":\"multi-web\",\"dependencies\":{\"react\":\"19.0.0\"}}\n"
            .write(to: root.appendingPathComponent("web/package.json"), atomically: true, encoding: .utf8)
        let androidManifestDir = root.appendingPathComponent("android/app/src/main", isDirectory: true)
        try fm.createDirectory(at: androidManifestDir, withIntermediateDirectories: true)
        try "<manifest package=\"com.example.multi\"/>\n"
            .write(to: androidManifestDir.appendingPathComponent("AndroidManifest.xml"), atomically: true, encoding: .utf8)

        let output = CLIRunner.run(arguments: ["audit", root.path, "--static", "--json"])
        #expect(output.exitCode == 1)
        let obj = try #require(JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any])
        #expect(obj["mode"] as? String == "multi-platform")
        let platforms = try #require(obj["platforms"] as? [String])
        #expect(platforms == ["android", "web"])
        let results = try #require(obj["results"] as? [[String: Any]])
        #expect(results.count == 2)
        for res in results {
            let findings = try #require(res["findings"] as? [[String: Any]])
            #expect(!findings.isEmpty)
            #expect((findings[0]["path"] as? String)?.isEmpty == false)
            #expect((findings[0]["line"] as? Int ?? 0) > 0)
            #expect((findings[0]["snippet"] as? String)?.isEmpty == false)
        }
    }
    #endif
}
