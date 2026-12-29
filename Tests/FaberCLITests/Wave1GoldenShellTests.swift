import FaberCore
import FaberDaemonCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

@Suite("Wave 1: Golden shell scaffolding, CLI/MCP parity, build-app.sh & full faber check TTFO < 300s")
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
        let out = CLIRunner.run(arguments: ["check", dir.path, "--json"])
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
        if let assetResult = receipt.assetResult {
            #expect(assetResult.failureCount == 0, "\(label) asset gate failures: \(assetResult.checks)")
        }
    }

    @Test("CLIParser routes shell flags cleanly and preserves legacy icon & repo-init modes")
    func parseInitModesAndValidation() throws {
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

        #expect(throws: CLIError.self) {
            _ = try CLIParser.parse(["init", "--with-shell", "--material", "glass"])
        }
        #expect(throws: CLIError.self) {
            _ = try CLIParser.parse(["init", "--archetype", "invalid-kind", "--with-shell"])
        }

        let iconCmd = try CLIParser.parse(["init", "/tmp/my-icon", "--name", "MyIcon", "--material", "obsidian", "--json"])
        guard case .initProject(let iconDir, let iconName, let material, _, _, let iconJSON) = iconCmd else {
            Issue.record("Expected legacy .initProject, got \(iconCmd)")
            return
        }
        #expect(iconDir == "/tmp/my-icon")
        #expect(iconName == "MyIcon")
        #expect(material == .obsidian)
        #expect(iconJSON == true)

        let repoCmd = try CLIParser.parse(["init", "--dir", "/tmp/repo", "--write", "--json"])
        guard case .initRepo(let repoDir, let repoWrite, _, let repoJSON) = repoCmd else {
            Issue.record("Expected legacy .initRepo, got \(repoCmd)")
            return
        }
        #expect(repoDir == "/tmp/repo")
        #expect(repoWrite == true)
        #expect(repoJSON == true)
    }

    @Test("onboard project and faber_onboard MCP mirror flags and honor dryRun=true default")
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

        // Omitting dryRun MUST default to dryRun=true even when write=true.
        let mcpDefaultDry = try MCPServer.buildOnboardCommand([
            "op": "project",
            "dir": "/tmp/proj",
            "archetype": "web-app",
            "platform": "web",
            "withShell": true,
            "write": true,
            "force": true,
        ])
        guard case .onboard(.project(_, let dWrite, _, let dDryRun, let dArch, let dPlats, let dShell, _, let dForce, _)) = mcpDefaultDry else {
            Issue.record("Expected .onboard(.project) from MCP, got \(mcpDefaultDry)")
            return
        }
        #expect(dWrite == true)
        #expect(dDryRun == true)
        #expect(dArch == .webApp)
        #expect(dPlats == [.web])
        #expect(dShell == true)
        #expect(dForce == true)

        // Explicit dryRun: false allows mutation.
        let mcpExplicitWrite = try MCPServer.buildOnboardCommand([
            "op": "project",
            "archetype": "split-workspace",
            "withShell": true,
            "write": true,
            "dryRun": false,
        ])
        guard case .onboard(.project(_, _, _, let wDryRun, _, _, _, _, _, _)) = mcpExplicitWrite else {
            Issue.record("Expected .onboard(.project) from MCP dryRun=false, got \(mcpExplicitWrite)")
            return
        }
        #expect(wDryRun == false)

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

        // Dry-run nextAction preserves spaces, repeated platforms, and --name with shell quoting.
        let spacedDir = try makeTempDir(prefix: "faber w1 spaced")
        defer { try? FileManager.default.removeItem(at: spacedDir) }
        let dryOut = CLIRunner.run(arguments: [
            "onboard", "project",
            "--dir", spacedDir.path,
            "--archetype", "split-workspace",
            "--platform", "macos",
            "--platform", "web",
            "--name", "Notes & Tasks",
            "--with-shell",
            "--json",
        ])
        #expect(dryOut.exitCode == 0, "onboard dry-run failed: stdout=\(dryOut.stdout) stderr=\(dryOut.stderr)")
        let env = try JSONDecoder().decode(AgentEnvelope<GoldenShellPlan>.self, from: Data(dryOut.stdout.utf8))
        #expect(env.data.wroteFiles == false)
        #expect(env.data.files.contains("faber.lock.json"))
        let cmd = env.nextActions.first?.command ?? ""
        #expect(cmd.contains("'\(spacedDir.path)'"), "Expected shell-quoted spaced dir in: \(cmd)")
        #expect(cmd.contains("--platform macos") && cmd.contains("--platform web"), "Expected all platforms in: \(cmd)")
        #expect(cmd.contains("--name 'Notes & Tasks'"), "Expected shell-quoted --name in: \(cmd)")
    }

    @Test("split-workspace macOS golden shell hits TTFO < 300s via init -> build-app.sh -> full faber check")
    func splitWorkspaceMacOSEndToEnd() throws {
        let dir = try makeTempDir(prefix: "faber-w1-split")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Dry-run lists faber.lock.json and leaves directory empty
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
        #expect(dryPlan.files.contains("faber.lock.json"))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("faber.yaml").path))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("faber.lock.json").path))

        // Measure end-to-end TTFO: init --write -> build-app.sh -> full faber check (with assets)
        let startedAt = Date()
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
        #expect(writePlan.files.contains("faber.lock.json"))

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
            "faber.lock.json",
            ".legion/verification.yaml",
        ]
        for rel in expectedFiles {
            #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(rel).path), "Missing \(rel)")
        }

        let refuseOut = CLIRunner.run(arguments: [
            "init", "--dir", dir.path,
            "--archetype", "split-workspace",
            "--with-shell",
            "--name", "DeskFlow",
            "--write",
            "--json",
        ])
        #expect(refuseOut.exitCode != 0)

        let forceOut = CLIRunner.run(arguments: [
            "init", "--dir", dir.path,
            "--archetype", "split-workspace",
            "--with-shell",
            "--name", "DeskFlow",
            "--write",
            "--force",
            "--json",
        ])
        #expect(forceOut.exitCode == 0, "Force overwrite failed: stdout=\(forceOut.stdout) stderr=\(forceOut.stderr)")

        let yaml = try String(contentsOf: dir.appendingPathComponent("faber.yaml"), encoding: .utf8)
        let manifest = try FaberManifest.parse(yaml: yaml)
        _ = try manifest.requirePlatformEras()
        #expect(manifest.audit?.maxSuppressions == 5)
        #expect(manifest.tokenPrefixes == ["DS."])
        #expect(manifest.targets["macos"]?.platform == .macos)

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
        let contentView = try String(contentsOf: dir.appendingPathComponent("Sources/DeskFlow/ContentView.swift"), encoding: .utf8)
        #expect(contentView.contains("bundle: .module"))
        #expect(contentView.contains("case .settings:"))
        let harness = try String(contentsOf: dir.appendingPathComponent("Sources/DeskFlow/FaberTestHarness.swift"), encoding: .utf8)
        for flag in ["--faber-route", "--faber-fixture", "--faber-appearance", "--faber-locale", "--faber-toolbar"] {
            #expect(harness.contains(flag))
        }
        let uiTest = try String(contentsOf: dir.appendingPathComponent("Tests/DeskFlowUITests/FaberAuditUITests.swift"), encoding: .utf8)
        #expect(uiTest.contains("Xcode UI-test bundle template"))
        #expect(uiTest.contains("performAccessibilityAudit(for: .all)"))

        let buildResult = try SafeSubprocess.run(
            executableURL: URL(fileURLWithPath: "/bin/bash"),
            arguments: ["scripts/build-app.sh"],
            workingDirectory: dir,
            timeout: 180
        )
        #expect(buildResult.exitCode == 0, "build-app.sh failed:\nstdout:\(buildResult.stdoutString)\nstderr:\(buildResult.stderrString)")
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(".build/app/DeskFlow.app/Contents/Info.plist").path))

        try FaberDaemonClient.$controlModeOverride.withValue("local") {
            try assertCleanCheck(dir: dir, label: "split-workspace/macos")
        }
        let elapsed = Date().timeIntervalSince(startedAt)
        #expect(elapsed < 300.0, "Expected greenfield TTFO < 300s, got \(elapsed)s")
    }

    @Test("media-player macOS golden shell builds .app cleanly and passes full faber check with 0 findings")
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
            executableURL: URL(fileURLWithPath: "/bin/bash"),
            arguments: ["scripts/build-app.sh"],
            workingDirectory: dir,
            timeout: 180
        )
        #expect(buildResult.exitCode == 0, "media-player build-app.sh failed:\nstdout:\(buildResult.stdoutString)\nstderr:\(buildResult.stderrString)")

        try FaberDaemonClient.$controlModeOverride.withValue("local") {
            try assertCleanCheck(dir: dir, label: "media-player/macos")
        }
    }

    @Test("web-app golden shell emits runnable ES modules, AxeBuilder spec, responsive CSS, and passes full faber check")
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
        #expect(plan.files.contains("faber.lock.json"))

        for rel in [
            "web/tokens.css",
            "web/styles.css",
            "web/index.html",
            "web/faber-harness.js",
            "web/app.js",
            "web/playwright.config.ts",
            "web/tests/faber-audit.spec.ts",
            "web/package.json",
            "DESIGN.md",
            "faber.yaml",
            "faber.lock.json",
            ".legion/verification.yaml",
        ] {
            #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(rel).path), "Missing \(rel)")
        }

        let html = try String(contentsOf: dir.appendingPathComponent("web/index.html"), encoding: .utf8)
        #expect(html.contains("src=\"app.js\""))
        #expect(!html.contains("role=\"banner\"") && !html.contains("role=\"main\"") && !html.contains("role=\"contentinfo\""))
        let tokens = try String(contentsOf: dir.appendingPathComponent("web/tokens.css"), encoding: .utf8)
        #expect(tokens.contains("color-scheme: light dark;"))
        let styles = try String(contentsOf: dir.appendingPathComponent("web/styles.css"), encoding: .utf8)
        #expect(styles.contains("@media (max-width: 768px)"))
        #expect(styles.contains("min-width: 0;"))
        let spec = try String(contentsOf: dir.appendingPathComponent("web/tests/faber-audit.spec.ts"), encoding: .utf8)
        #expect(spec.contains("AxeBuilder") && spec.contains("toMatchAriaSnapshot(`"))
        let pkg = try decodeJSONObject(String(contentsOf: dir.appendingPathComponent("web/package.json"), encoding: .utf8))
        let devDeps = pkg["devDependencies"] as? [String: Any] ?? [:]
        #expect(devDeps["@axe-core/playwright"] != nil && devDeps["@playwright/test"] != nil)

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

    @Test("Special appName resists shell injection and XML breakage; dangling symlinks and lockfile refuse overwrite")
    func specialAppNameAndSymlinkSafety() throws {
        let injectedDir = try makeTempDir(prefix: "faber-w1-escape")
        defer { try? FileManager.default.removeItem(at: injectedDir) }

        let trickyName = "Notes & Tasks $(id)"
        let out = CLIRunner.run(arguments: [
            "init", "--dir", injectedDir.path,
            "--archetype", "split-workspace",
            "--platform", "macos",
            "--with-shell",
            "--name", trickyName,
            "--write",
            "--json",
        ])
        #expect(out.exitCode == 0, "Tricky name init failed: stdout=\(out.stdout) stderr=\(out.stderr)")
        let plan = try JSONDecoder().decode(GoldenShellPlan.self, from: Data(out.stdout.utf8))
        #expect(plan.moduleName == "NotesTasksId")

        let buildResult = try SafeSubprocess.run(
            executableURL: URL(fileURLWithPath: "/bin/bash"),
            arguments: ["scripts/build-app.sh"],
            workingDirectory: injectedDir,
            timeout: 180
        )
        #expect(buildResult.exitCode == 0, "Tricky name build-app.sh failed:\nstdout:\(buildResult.stdoutString)\nstderr:\(buildResult.stderrString)")

        let plistPath = injectedDir.appendingPathComponent(".build/app/NotesTasksId.app/Contents/Info.plist").path
        let lint = try SafeSubprocess.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/plutil"),
            arguments: ["-lint", plistPath],
            timeout: 30
        )
        #expect(lint.exitCode == 0, "Info.plist failed plutil -lint: \(lint.stdoutString) \(lint.stderrString)")

        let bundleName = try SafeSubprocess.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/plutil"),
            arguments: ["-extract", "CFBundleName", "raw", plistPath],
            timeout: 30
        )
        #expect(bundleName.exitCode == 0)
        #expect(bundleName.stdoutString.trimmingCharacters(in: .newlines) == trickyName)

        // Dangling symlink preflight refusal on DESIGN.md
        let symlinkDir = try makeTempDir(prefix: "faber-w1-symlink")
        defer { try? FileManager.default.removeItem(at: symlinkDir) }
        try FileManager.default.createSymbolicLink(
            atPath: symlinkDir.appendingPathComponent("DESIGN.md").path,
            withDestinationPath: "/nonexistent/faber-dangling-target"
        )
        let symOut = CLIRunner.run(arguments: [
            "init", "--dir", symlinkDir.path,
            "--archetype", "web-app",
            "--with-shell",
            "--write",
            "--json",
        ])
        #expect(symOut.exitCode != 0, "Expected refusal on dangling symlink DESIGN.md")
        #expect(!FileManager.default.fileExists(atPath: symlinkDir.appendingPathComponent("faber.yaml").path))

        // Existing faber.lock.json preflight refusal without --force
        let lockDir = try makeTempDir(prefix: "faber-w1-lockrefuse")
        defer { try? FileManager.default.removeItem(at: lockDir) }
        let sentinel = "{\"keep\":true}\n"
        try Data(sentinel.utf8).write(to: lockDir.appendingPathComponent("faber.lock.json"))
        let lockRefuse = CLIRunner.run(arguments: [
            "init", "--dir", lockDir.path,
            "--archetype", "web-app",
            "--with-shell",
            "--write",
            "--json",
        ])
        #expect(lockRefuse.exitCode != 0, "Expected refusal on existing faber.lock.json")
        #expect(!FileManager.default.fileExists(atPath: lockDir.appendingPathComponent("faber.yaml").path))
        let after = try String(contentsOf: lockDir.appendingPathComponent("faber.lock.json"), encoding: .utf8)
        #expect(after == sentinel)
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
