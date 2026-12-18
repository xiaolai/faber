#if !FABER_APP_STORE
import FaberDaemonCore
#endif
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
        try FaberDaemonClient.$controlModeOverride.withValue("local") {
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
    }

    @Test("Repo-wide static audit deduplicates shared Apple findings across macOS and iOS (#2159)")
    func repoWideMultiPlatformDeduplicatesSharedAppleFindings() throws {
        try FaberDaemonClient.$controlModeOverride.withValue("local") {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("faber-apple-dedup-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let sharedDir = root.appendingPathComponent("apple/Sources/SharedKit", isDirectory: true)
        let macDir = root.appendingPathComponent("apple/Apps/SampleMac", isDirectory: true)
        try fm.createDirectory(at: sharedDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: macDir, withIntermediateDirectories: true)

        // Shared file with 1 Divider() finding (would otherwise be double-counted under macos + ios)
        try "import SwiftUI\nstruct SharedCard: View { var body: some View { Divider() } }\n"
            .write(to: sharedDir.appendingPathComponent("SharedCard.swift"), atomically: true, encoding: .utf8)
        // macOS-only file with 1 Divider() finding
        try "import SwiftUI\nstruct SampleMacApp: View { var body: some View { Divider() } }\n"
            .write(to: macDir.appendingPathComponent("SampleMacApp.swift"), atomically: true, encoding: .utf8)
        // iOS-only file with 1 Divider() finding
        try "import SwiftUI\nstruct SampleIOSDeckView: View { var body: some View { Divider() } }\n"
            .write(to: sharedDir.appendingPathComponent("SampleIOSDeckView.swift"), atomically: true, encoding: .utf8)
        // Auto-detect both macOS and iOS targets via Package.swift platforms declaration
        try """
        // swift-tools-version: 6.0
        import PackageDescription
        let package = Package(
            name: "SampleApple",
            platforms: [.macOS(.v15), .iOS(.v18)],
            targets: [.target(name: "SharedKit")]
        )
        """.write(to: root.appendingPathComponent("apple/Package.swift"), atomically: true, encoding: .utf8)

        let output = CLIRunner.run(arguments: ["audit", root.path, "--static", "--json"])
        #expect(output.exitCode == 1)
        let obj = try #require(JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any])
        #expect(obj["mode"] as? String == "multi-platform")
        // 3 unique findings total: SharedCard (in macos) + SampleMacApp (in macos) + SampleIOSDeckView (in ios)
        #expect(obj["totalFindings"] as? Int == 3)
        #expect(obj["deduplicatedSharedFindings"] as? Int == 1)

        let results = try #require(obj["results"] as? [[String: Any]])
        let byPlat = Dictionary(uniqueKeysWithValues: results.compactMap { res -> (String, [String: Any])? in
            guard let p = res["platform"] as? String else { return nil }
            return (p, res)
        })
        let macFindings = try #require(byPlat["macos"]?["findings"] as? [[String: Any]])
        let iosFindings = try #require(byPlat["ios"]?["findings"] as? [[String: Any]])
        #expect(macFindings.count == 2)
        #expect(iosFindings.count == 1)
        #expect(byPlat["ios"]?["deduplicatedSharedCount"] as? Int == 1)
        let firstIOS = try #require(iosFindings.first)
        #expect((firstIOS["path"] as? String)?.hasSuffix("SampleIOSDeckView.swift") == true)

        // Verify --baseline round-trip on unchanged repo passes cleanly for BOTH macOS and iOS (Codex P0)
        let baselineURL = root.appendingPathComponent("baseline.json")
        try Data(output.stdout.utf8).write(to: baselineURL)
        let rerun = CLIRunner.run(arguments: ["audit", root.path, "--static", "--baseline", baselineURL.path, "--json"])
        #expect(rerun.exitCode == 0)
        let rerunObj = try #require(JSONSerialization.jsonObject(with: Data(rerun.stdout.utf8)) as? [String: Any])
        #expect(rerunObj["totalFindings"] as? Int == 0)
        }
    }

    @Test("faber gate --platform filters cross-package findings and emits consistent ruleId + relative path (#2166)")
    func gatePlatformFilteringAndSchemaParity() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("faber-gate-plat-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let cssDir = root.appendingPathComponent("packages/tokens/src", isDirectory: true)
        let macDir = root.appendingPathComponent("apple/App", isDirectory: true)
        try fm.createDirectory(at: cssDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: macDir, withIntermediateDirectories: true)

        try ".card { color: #112233; }\n"
            .write(to: cssDir.appendingPathComponent("fields.css"), atomically: true, encoding: .utf8)
        try "import AppKit\nfunc f(w: NSWindow) { w.titlebarAppearsTransparent = true }\n"
            .write(to: macDir.appendingPathComponent("MacApp.swift"), atomically: true, encoding: .utf8)

        let webOut = CLIRunner.run(arguments: ["gate", root.path, "--platform", "web", "--strict", "--json"])
        #expect(webOut.exitCode == 1)
        let webObj = try #require(JSONSerialization.jsonObject(with: Data(webOut.stdout.utf8)) as? [String: Any])
        #expect(webObj["platform"] as? String == "web")
        let webFindings = try #require(webObj["findings"] as? [[String: Any]])
        #expect(webFindings.count == 1)
        #expect(webFindings[0]["ruleId"] as? String == "TOK-002")
        #expect(webFindings[0]["rule_id"] as? String == "TOK-002")
        #expect(webFindings[0]["path"] as? String == "packages/tokens/src/fields.css")

        let iosOut = CLIRunner.run(arguments: ["gate", root.path, "--platform", "ios", "--strict", "--json"])
        #expect(iosOut.exitCode == 0)
        let iosObj = try #require(JSONSerialization.jsonObject(with: Data(iosOut.stdout.utf8)) as? [String: Any])
        #expect(iosObj["platform"] as? String == "ios")
        let iosFindings = try #require(iosObj["findings"] as? [[String: Any]])
        #expect(iosFindings.isEmpty)
    }
    #endif
}
