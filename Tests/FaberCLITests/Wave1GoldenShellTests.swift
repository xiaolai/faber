import FaberCore
import FaberDaemonCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

@Suite("Wave 1: Golden shell scaffolding, CLI/MCP parity, swift build & zero-finding faber check")
struct Wave1GoldenShellTests {
    private func makeTempDir(prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func decodeJSONObject(_ text: String) throws -> [String: Any] {
        let data = Data(text.utf8)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CLIError.runtime("Expected JSON object, got: \(text)")
        }
        return obj
    }

    private func assertCleanCheck(dir: URL, label: String) throws {
        let out = CLIRunner.run(arguments: ["check", dir.path, "--no-assets", "--json"])
        #expect(out.exitCode == 0, "\(label) faber check exited \(out.exitCode): stdout=\(out.stdout) stderr=\(out.stderr)")
        let receipt = try JSONDecoder().decode(FaberCheckReceipt.self, from: Data(out.stdout.utf8))
        #expect(receipt.overallVerdict == "PASS", "\(label) expected PASS, got \(receipt.overallVerdict): \(out.stdout)")
        #expect(receipt.exitCode == 0)
        #expect(receipt.suppressionSummary.totalSuppressed == 0, "\(label) expected 0 suppressions, got \(receipt.suppressionSummary)")
        #expect(!receipt.staticResults.isEmpty, "\(label) expected at least one static audit result")
        for result in receipt.staticResults {
            #expect(result.summary.totalFindings == 0, "\(label) [\(result.platform)] findings: \(result.findings)")
            #expect(result.summary.suppressedCount == 0, "\(label) [\(result.platform)] suppressed: \(result.suppressed)")
            #expect(result.summary.filesScanned > 0, "\(label) [\(result.platform)] scanned 0 files")
        }
    }

    @Test("CLIParser routes shell flags cleanly and preserves legacy icon & repo-init modes")
    func parseInitModesAndValidation() throws {
        // 1. Shell init with explicit flags
        let shellCmd = try CLIParser.parse([
            "init", "--dir", "/tmp/desk",
            "--archetype", "split-workspace",
            "--platform", "macos",
            "--platform", "web",
            "--with-shell",
            "--name", "DeskApp",
            "--write",
            "--force",
            "--json",
        ])
        guard case .initShell(let dir, let archetype, let platforms, let name, _, let write, let force, let json) = shellCmd else {
            Issue.record("Expected .initShell, got \(shellCmd)")
            return
        }
        #expect(dir == "/tmp/desk")
        #expect(archetype == .splitWorkspace)
        #expect(platforms == [.macos, .web])
        #expect(name == "DeskApp")
        #expect(write == true)
        #expect(force == true)
        #expect(json == true)

        // 2. Reject icon-only --material with --with-shell
        #expect(throws: CLIError.self) {
            _ = try CLIParser.parse(["init", "--with-shell", "--material", "glass"])
        }
        #expect(throws: CLIError.self) {
            _ = try CLIParser.parse(["init", "--archetype", "invalid-kind", "--with-shell"])
        }

        // 3. Preserve legacy icon-project init when neither --archetype nor --with-shell is supplied
        let iconCmd = try CLIParser.parse(["init", "/tmp/my-icon", "--name", "MyIcon", "--material", "obsidian", "--json"])
        guard case .initProject(let iconDir, let iconName, let material, _, _, let iconJSON) = iconCmd else {
            Issue.record("Expected legacy .initProject, got \(iconCmd)")
            return
        }
        #expect(iconDir == "/tmp/my-icon")
        #expect(iconName == "MyIcon")
        #expect(material == .obsidian)
        #expect(iconJSON == true)

        // 4. Preserve legacy repo-init mode
        let repoCmd = try CLIParser.parse(["init", "--dir", "/tmp/repo", "--write", "--json"])
        guard case .initRepo(let repoDir, let repoWrite, _, let repoJSON) = repoCmd else {
            Issue.record("Expected legacy .initRepo, got \(repoCmd)")
            return
        }
        #expect(repoDir == "/tmp/repo")
        #expect(repoWrite == true)
        #expect(repoJSON == true)
    }

    @Test("onboard project and faber_onboard MCP mirror shell scaffolding flags cleanly")
    func onboardProjectAndMCPParity() throws {
        let parsed = try CLIParser.parse([
            "onboard", "project",
            "--dir", "/tmp/proj",
            "--archetype", "media-player",
            "--platform", "macos",
            "--with-shell",
            "--name", "WavePlayer",
            "--write",
            "--force",
            "--json",
        ])
        guard case .onboard(.project(let dir, let write, let repair, let dryRun, let archetype, let platforms, let withShell, let name, let force, _)) = parsed else {
            Issue.record("Expected .onboard(.project), got \(parsed)")
            return
        }
        #expect(dir == "/tmp/proj")
        #expect(write == true)
        #expect(repair == false)
        #expect(dryRun == false)
        #expect(archetype == .mediaPlayer)
        #expect(platforms == [.macos])
        #expect(withShell == true)
        #expect(name == "WavePlayer")
        #expect(force == true)

        #expect(throws: CLIError.self) {
            _ = try CLIParser.parse(["onboard", "status", "--with-shell"])
        }

        let mcpCmd = try MCPServer.buildOnboardCommand([
            "op": "project",
            "dir": "/tmp/proj",
            "archetype": "web-app",
            "platform": "web",
            "withShell": true,
            "write": true,
            "force": true,
        ])
        guard case .onboard(.project(_, let mWrite, _, let mDryRun, let mArch, let mPlats, let mShell, _, let mForce, _)) = mcpCmd else {
            Issue.record("Expected .onboard(.project) from MCP, got \(mcpCmd)")
            return
        }
        #expect(mWrite == true)
        #expect(mDryRun == false)
        #expect(mArch == .webApp)
        #expect(mPlats == [.web])
        #expect(mShell == true)
        #expect(mForce == true)

        let mcpExplicitDry = try MCPServer.buildOnboardCommand([
            "op": "project",
            "archetype": "split-workspace",
            "withShell": true,
            "write": true,
            "dryRun": true,
        ])
        guard case .onboard(.project(_, _, _, let forcedDry, _, _, _, _, _, _)) = mcpExplicitDry else {
            Issue.record("Expected .onboard(.project) from MCP dryRun, got \(mcpExplicitDry)")
            return
        }
        #expect(forcedDry == true)

        #expect(throws: Error.self) {
            _ = try MCPServer.buildOnboardCommand([
                "op": "project",
                "archetype": "split-workspace",
                "platform": "all",
                "withShell": true,
            ])
        }

        let onboardSchema = MCPToolRegistry.toolDefinitions().first { ($0["name"] as? String) == "faber_onboard" }
        let inputSchema = onboardSchema?["inputSchema"] as? [String: Any]
        let properties = inputSchema?["properties"] as? [String: Any] ?? [:]
        for key in ["archetype", "platform", "withShell", "write", "force"] {
            #expect(properties.keys.contains(key), "faber_onboard schema missing '\(key)'")
        }
    }

    @Test("split-workspace macOS golden shell: dry-run, write, overwrite guard, manifest, swift build, and 0-finding faber check")
    func splitWorkspaceMacOSEndToEnd() throws {
        let dir = try makeTempDir(prefix: "faber-w1-split")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Dry-run leaves directory empty
        let dryOut = CLIRunner.run(arguments: [
            "init", "--dir", dir.path,
            "--archetype", "split-workspace",
            "--platform", "macos",
            "--with-shell",
            "--name", "DeskFlow",
            "--json",
        ])
        #expect(dryOut.exitCode == 0, "Dry-run failed: stdout=\(dryOut.stdout) stderr=\(dryOut.stderr)")
        let dryPlan = try JSONDecoder().decode(GoldenShellPlan.self, from: Data(dryOut.stdout.utf8))
        #expect(dryPlan.wroteFiles == false)
        #expect(dryPlan.archetype == "split-workspace")
        #expect(dryPlan.platforms == ["macos"])
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("faber.yaml").path))

        // Write creates complete shell
        let writeOut = CLIRunner.run(arguments: [
            "init", "--dir", dir.path,
            "--archetype", "split-workspace",
            "--platform", "macos",
            "--with-shell",
            "--name", "DeskFlow",
            "--write",
            "--json",
        ])
        #expect(writeOut.exitCode == 0, "Write failed: stdout=\(writeOut.stdout) stderr=\(writeOut.stderr)")
        let writePlan = try JSONDecoder().decode(GoldenShellPlan.self, from: Data(writeOut.stdout.utf8))
        #expect(writePlan.wroteFiles == true)

        let expectedFiles = [
            "Package.swift",
            "scripts/build-app.sh",
            "Sources/DeskFlow/DesignTokens.swift",
            "Sources/DeskFlow/Localizable.xcstrings",
            "Sources/DeskFlow/FaberTestHarness.swift",
            "Sources/DeskFlow/DeskFlowApp.swift",
            "Sources/DeskFlow/ContentView.swift",
            "Tests/DeskFlowUITests/FaberAuditUITests.swift",
            "DESIGN.md",
            "faber.yaml",
            ".legion/verification.yaml",
        ]
        for rel in expectedFiles {
            #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(rel).path), "Missing \(rel)")
        }

        // Refuse overwrite without --force
        let refuseOut = CLIRunner.run(arguments: [
            "init", "--dir", dir.path,
            "--archetype", "split-workspace",
            "--with-shell",
            "--name", "DeskFlow",
            "--write",
            "--json",
        ])
        #expect(refuseOut.exitCode != 0)

        // Allow overwrite with --force
        let forceOut = CLIRunner.run(arguments: [
            "init", "--dir", dir.path,
            "--archetype", "split-workspace",
            "--with-shell",
            "--name", "DeskFlow",
            "--write",
            "--force",
            "--json",
        ])
        #expect(forceOut.exitCode == 0, "Force overwrite failed: \(forceOut.stderr)")

        // Validate faber.yaml & platform eras
        let yaml = try String(contentsOf: dir.appendingPathComponent("faber.yaml"), encoding: .utf8)
        let manifest = try FaberManifest.parse(yaml: yaml)
        _ = try manifest.requirePlatformEras()
        #expect(manifest.audit?.maxSuppressions == 5)
        #expect(manifest.tokenPrefixes == ["DS."])
        #expect(manifest.targets["macos"]?.platform == .macos)

        // Validate DESIGN.md, Localizable.xcstrings, harness, UI test, verification.yaml contracts
        let design = try String(contentsOf: dir.appendingPathComponent("DESIGN.md"), encoding: .utf8)
        #expect(design.contains("Do-Not-Generate Denylist"))
        #expect(design.contains(".labelStyle(.titleAndIcon)"))
        let catalog = try decodeJSONObject(String(contentsOf: dir.appendingPathComponent("Sources/DeskFlow/Localizable.xcstrings"), encoding: .utf8))
        let strings = catalog["strings"] as? [String: Any] ?? [:]
        #expect(!strings.isEmpty)
        for (key, value) in strings {
            let locs = (value as? [String: Any])?["localizations"] as? [String: Any] ?? [:]
            #expect(locs["en"] != nil && locs["zh-Hans"] != nil, "Missing en/zh-Hans for \(key)")
        }
        let harness = try String(contentsOf: dir.appendingPathComponent("Sources/DeskFlow/FaberTestHarness.swift"), encoding: .utf8)
        for flag in ["--faber-route", "--faber-fixture", "--faber-appearance", "--faber-locale", "--faber-toolbar"] {
            #expect(harness.contains(flag))
        }
        let uiTest = try String(contentsOf: dir.appendingPathComponent("Tests/DeskFlowUITests/FaberAuditUITests.swift"), encoding: .utf8)
        #expect(uiTest.contains("performAccessibilityAudit(for: .all)"))
        let verification = try String(contentsOf: dir.appendingPathComponent(".legion/verification.yaml"), encoding: .utf8)
        #expect(verification.contains("faber") && verification.contains("--native"))

        // Compile the scaffolded SwiftPM package end-to-end
        let buildResult = try SafeSubprocess.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/swift"),
            arguments: ["build"],
            workingDirectory: dir,
            timeout: 180
        )
        #expect(buildResult.exitCode == 0, "swift build failed:\nstdout:\(buildResult.stdoutString)\nstderr:\(buildResult.stderrString)")

        // Run unified faber check and assert 0 findings and 0 suppressions
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("faber.lock.json").path))
        try FaberDaemonClient.$controlModeOverride.withValue("local") {
            try assertCleanCheck(dir: dir, label: "split-workspace/macos")
        }
    }

    @Test("media-player macOS golden shell compiles cleanly and passes faber check with 0 findings")
    func mediaPlayerMacOSEndToEnd() throws {
        let dir = try makeTempDir(prefix: "faber-w1-media")
        defer { try? FileManager.default.removeItem(at: dir) }

        let out = CLIRunner.run(arguments: [
            "init", "--dir", dir.path,
            "--archetype", "media-player",
            "--with-shell",
            "--name", "SonusDeck",
            "--write",
            "--json",
        ])
        #expect(out.exitCode == 0, "media-player init failed: stdout=\(out.stdout) stderr=\(out.stderr)")

        let yaml = try String(contentsOf: dir.appendingPathComponent("faber.yaml"), encoding: .utf8)
        let manifest = try FaberManifest.parse(yaml: yaml)
        _ = try manifest.requirePlatformEras()
        #expect(manifest.audit?.maxSuppressions == 5)
        #expect(manifest.routes["player"] != nil)

        let buildResult = try SafeSubprocess.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/swift"),
            arguments: ["build"],
            workingDirectory: dir,
            timeout: 180
        )
        #expect(buildResult.exitCode == 0, "media-player swift build failed:\nstdout:\(buildResult.stdoutString)\nstderr:\(buildResult.stderrString)")

        try FaberDaemonClient.$controlModeOverride.withValue("local") {
            try assertCleanCheck(dir: dir, label: "media-player/macos")
        }
    }

    @Test("web-app golden shell passes manifest round-trip and faber check with 0 findings")
    func webAppEndToEnd() throws {
        let dir = try makeTempDir(prefix: "faber-w1-web")
        defer { try? FileManager.default.removeItem(at: dir) }

        let out = CLIRunner.run(arguments: [
            "init", "--dir", dir.path,
            "--archetype", "web-app",
            "--platform", "web",
            "--with-shell",
            "--name", "BeaconWeb",
            "--write",
            "--json",
        ])
        #expect(out.exitCode == 0, "web-app init failed: stdout=\(out.stdout) stderr=\(out.stderr)")
        let plan = try JSONDecoder().decode(GoldenShellPlan.self, from: Data(out.stdout.utf8))
        #expect(plan.platforms == ["web"])
        #expect(plan.wroteFiles == true)

        for rel in [
            "web/tokens.css",
            "web/styles.css",
            "web/index.html",
            "web/faber-harness.ts",
            "web/app.ts",
            "web/tests/faber-audit.spec.ts",
            "web/package.json",
            "DESIGN.md",
            "faber.yaml",
            ".legion/verification.yaml",
        ] {
            #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(rel).path), "Missing \(rel)")
        }

        let yaml = try String(contentsOf: dir.appendingPathComponent("faber.yaml"), encoding: .utf8)
        let manifest = try FaberManifest.parse(yaml: yaml)
        _ = try manifest.requirePlatformEras()
        #expect(manifest.audit?.maxSuppressions == 5)
        #expect(manifest.tokenPrefixes == ["--ds-"])
        #expect(manifest.targets["web"]?.serve?.argv == ["__faber_static__", "web"])

        try FaberDaemonClient.$controlModeOverride.withValue("local") {
            try assertCleanCheck(dir: dir, label: "web-app/web")
        }
    }

    @Test("onboard project --with-shell --write scaffolds cleanly via the mirrored command")
    func onboardProjectExecutesShellScaffold() throws {
        let dir = try makeTempDir(prefix: "faber-w1-onboard-web")
        defer { try? FileManager.default.removeItem(at: dir) }

        let out = CLIRunner.run(arguments: [
            "onboard", "project",
            "--dir", dir.path,
            "--archetype", "web-app",
            "--platform", "web",
            "--with-shell",
            "--name", "MirrorWeb",
            "--write",
            "--json",
        ])
        #expect(out.exitCode == 0, "onboard project failed: stdout=\(out.stdout) stderr=\(out.stderr)")
        let env = try JSONDecoder().decode(AgentEnvelope<GoldenShellPlan>.self, from: Data(out.stdout.utf8))
        #expect(env.ok == true)
        #expect(env.data.wroteFiles == true)
        #expect(env.data.platforms == ["web"])
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("DESIGN.md").path))
        try FaberDaemonClient.$controlModeOverride.withValue("local") {
            try assertCleanCheck(dir: dir, label: "onboard-project/web")
        }
    }

    @Test("Legacy icon-only faber init still writes faber.json without shell files")
    func legacyIconInitUnchanged() throws {
        let dir = try makeTempDir(prefix: "faber-w1-icon")
        defer { try? FileManager.default.removeItem(at: dir) }

        let out = CLIRunner.run(arguments: ["init", dir.path, "--name", "SampleIcon", "--json"])
        #expect(out.exitCode == 0, "Legacy icon init failed: \(out.stderr)")
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("faber.json").path))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("faber.yaml").path))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("DESIGN.md").path))
    }
}
