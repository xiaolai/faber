import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

@Suite("P2c/P2d Onboard AI, Target Auto-Discovery, Repair Diff & Target.serve (#3002)")
struct OnboardAIAndProjectCLITests {
    private func makeTempDir(prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeText(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    private struct SubprocessResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private func runCLI(_ arguments: [String], root: URL, extraEnv: [String: String] = [:]) throws -> SubprocessResult {
        var overrides = ["FABER_CONTROL_MODE": "local"]
        for (k, v) in extraEnv { overrides[k] = v }
        let env = try TestFaberEnvironment.isolated(root: root, overrides: overrides)
        let process = Process()
        process.executableURL = try currentBuildCLI()
        process.arguments = arguments
        process.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice
        defer {
            try? outPipe.fileHandleForReading.close()
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForWriting.close()
        }
        try process.run()
        try? outPipe.fileHandleForWriting.close()
        try? errPipe.fileHandleForWriting.close()
        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outData = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errData = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
            group.leave()
        }
        group.wait()
        process.waitUntilExit()
        return SubprocessResult(
            exitCode: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self)
        )
    }

    @Test("Target.serve preserves backward compatibility and validates static/loopback invariants")
    func targetServeBackwardCompatibilityAndValidation() throws {
        let legacyYAML = """
        version: 1
        project: { id: legacy, name: Legacy }
        targets:
          web:
            platform: web
            app: "http://127.0.0.1:4173"
        """
        let legacy = try FaberManifest.parse(yaml: legacyYAML)
        #expect(legacy.targets["web"]?.serve == nil)

        let withServeYAML = """
        version: 1
        project: { id: staticapp, name: StaticApp }
        targets:
          web:
            platform: web
            app: "http://127.0.0.1:4173"
            serve:
              argv: ["__faber_static__", "web/dist"]
              readyUrl: "http://127.0.0.1:4173/"
              startupTimeoutMs: 5000
              stopOnClose: true
        """
        let parsed = try FaberManifest.parse(yaml: withServeYAML)
        #expect(parsed.targets["web"]?.serve?.argv == ["__faber_static__", "web/dist"])
        #expect(parsed.targets["web"]?.serve?.stopOnClose == true)

        let badTraversal = """
        version: 1
        project: { id: bad, name: Bad }
        targets:
          web:
            platform: web
            serve:
              argv: ["__faber_static__", "../escape"]
        """
        #expect(throws: Error.self) {
            _ = try FaberManifest.parse(yaml: badTraversal)
        }
    }

    @Test("Tonus-like fixture discovers 6 targets + static web/dist (no package.json) and never mutates on --dry-run")
    func tonusLikeAutoDiscoveryAndDryRun() throws {
        let faberRoot = try makeTempDir(prefix: "faber-home-tonus")
        let repo = try makeTempDir(prefix: "faber-tonus-fixture")
        defer {
            try? FileManager.default.removeItem(at: faberRoot)
            try? FileManager.default.removeItem(at: repo)
        }

        let originalYAML = """
        version: 1
        project:
          id: tonus
          name: Tonus
        platforms:
          macos: { minOS: "15.0", targetOS: "26.0" }
          ios: { minOS: "18.0", targetOS: "26.0" }
          android: { minSdk: 28, targetSdk: 35, compileSdk: 35, material: "3" }
          linux: { gtk: "4.16", libadwaita: "1.5" }
          windows: { minOS: "10.0.22621", targetOS: "10.0.26100", winAppSDK: "1.6" }
          web: { baseline: "2025", wcag: "2.2" }
        targets:
          web:
            platform: web
            app: "http://127.0.0.1:5173"
            posture: desktop
            viewport: [1440, 900]
        """
        let yamlURL = repo.appendingPathComponent("faber.yaml")
        try writeText(originalYAML, to: yamlURL)
        try writeText("""
        name: Tonus
        targets:
          TonusMac:
            platform: macOS
            settings:
              PRODUCT_BUNDLE_IDENTIFIER: com.example.tonus
          TonusIOS:
            platform: iOS
            settings:
              PRODUCT_BUNDLE_IDENTIFIER: com.example.tonus.ios
        """, to: repo.appendingPathComponent("apple/project.yml"))
        try writeText("""
        android {
          defaultConfig {
            applicationId = "com.example.tonus"
          }
        }
        """, to: repo.appendingPathComponent("android/app/build.gradle.kts"))
        try writeText("""
        [package]
        name = "tonus-linux"
        [dependencies]
        gtk4 = "0.9"
        libadwaita = "0.7"
        """, to: repo.appendingPathComponent("linux/Cargo.toml"))
        try writeText("""
        <Project><PropertyGroup><AssemblyName>Tonus.App</AssemblyName></PropertyGroup></Project>
        """, to: repo.appendingPathComponent("windows/Tonus.App.csproj"))
        try writeText("<!doctype html><h1>Tonus</h1>", to: repo.appendingPathComponent("web/index.html"))
        try writeText("<!doctype html><h1>Tonus Dist</h1>", to: repo.appendingPathComponent("web/dist/index.html"))

        let dryRes = try runCLI(["onboard", "project", "--dir", repo.path, "--dry-run", "--json"], root: faberRoot)
        #expect(dryRes.exitCode == 0, "stderr: \(dryRes.stderr)")
        let env = try JSONDecoder().decode(AgentEnvelope<RepoProjectReport>.self, from: Data(dryRes.stdout.utf8))
        let report = env.data
        #expect(report.wroteFile == false)
        #expect(report.hasChanges == true)
        #expect(report.discoveredTargets.map(\.platform).sorted() == ["android", "ios", "linux", "macos", "web", "windows"])
        let webTarget = try #require(report.discoveredTargets.first { $0.platform == "web" })
        #expect(webTarget.staticDir == "web/dist")
        #expect(webTarget.serve?.argv == ["__faber_static__", "web/dist"])
        #expect(report.findings.contains { $0.code == "UNDECLARED_REPO_TARGETS" && $0.platform == "macos" })
        #expect(report.findings.contains { $0.code == "UNDECLARED_REPO_TARGETS" && $0.platform == "ios" })
        #expect(report.findings.contains { $0.code == "UNDECLARED_REPO_TARGETS" && $0.platform == "android" })
        #expect(report.findings.contains { $0.code == "UNDECLARED_REPO_TARGETS" && $0.platform == "linux" })
        #expect(report.findings.contains { $0.code == "UNDECLARED_REPO_TARGETS" && $0.platform == "windows" })
        #expect(report.findings.contains { $0.code == "NO_DEV_SERVER_HOOK" })
        #expect(!report.findings.contains { $0.code == "PORT_MISMATCH" })
        #expect(report.diffPreview.contains("__faber_static__"))
        // File on disk MUST remain completely untouched on --dry-run.
        #expect(try String(contentsOf: yamlURL, encoding: .utf8) == originalYAML)

        // Applying --repair writes valid YAML with all 6 targets and static serve hook.
        let repairRes = try runCLI(["onboard", "project", "--dir", repo.path, "--repair", "--json"], root: faberRoot)
        #expect(repairRes.exitCode == 0, "stderr: \(repairRes.stderr)")
        let repaired = try FaberManifest.load(fromRepo: repo)
        #expect(repaired.targets.count == 6)
        #expect(repaired.targets["macos"]?.app == "com.example.tonus")
        #expect(repaired.targets["ios"]?.app == "com.example.tonus.ios")
        #expect(repaired.targets["android"]?.app == "com.example.tonus")
        #expect(repaired.targets["linux"]?.app == "tonus-linux")
        #expect(repaired.targets["windows"]?.app == "Tonus.App.exe")
        #expect(repaired.targets["web"]?.serve?.argv == ["__faber_static__", "web/dist"])
        #expect(repaired.targets["web"]?.serve?.readyUrl == "http://127.0.0.1:5173/")
    }

    @Test("Mochie-like fixture flags :4173 vs :5173 mismatch, proposes libadwaita 1.5, and preserves disk on --dry-run")
    func mochieLikeRepairDiffAndDryRun() throws {
        let faberRoot = try makeTempDir(prefix: "faber-home-mochie")
        let repo = try makeTempDir(prefix: "faber-mochie-fixture")
        defer {
            try? FileManager.default.removeItem(at: faberRoot)
            try? FileManager.default.removeItem(at: repo)
        }

        let originalYAML = """
        version: 1
        project:
          id: mochie
          name: Mochie
        platforms:
          macos: { minOS: "15.0", targetOS: "26.0" }
          ios: { minOS: "18.0", targetOS: "26.0" }
          android: { minSdk: 28, targetSdk: 35, compileSdk: 35, material: "3" }
          harmony: { compatible: "5.0.0(12)", target: "5.0.0(12)", compile: "5.0.0(12)" }
          linux: {gtk: "4.16"}
          web: { baseline: "2025", wcag: "2.2" }
        targets:
          macos: { platform: macos, posture: desktop }
          ios: { platform: ios, posture: phone }
          android: { platform: android, posture: phone }
          harmony: { platform: harmony, posture: phone }
          linux: { platform: linux, posture: desktop }
          web: { platform: web, app: "http://127.0.0.1:5173", posture: desktop }
        """
        let yamlURL = repo.appendingPathComponent("faber.yaml")
        try writeText(originalYAML, to: yamlURL)
        try writeText("""
        name: Mochie
        targets:
          MochieMac:
            platform: macOS
            settings:
              base:
                PRODUCT_BUNDLE_IDENTIFIER: im.example.app
          MochieIOS:
            platform: iOS
            settings:
              base:
                PRODUCT_BUNDLE_IDENTIFIER: im.example.app
        """, to: repo.appendingPathComponent("apple/project.yml"))
        try writeText("""
        android { defaultConfig { applicationId = "im.example.app" } }
        """, to: repo.appendingPathComponent("android/app/build.gradle.kts"))
        try writeText("""
        { "app": { "bundleName": "im.example.app" } }
        """, to: repo.appendingPathComponent("harmony/AppScope/app.json5"))
        try writeText("""
        {
          "name": "mochie-web",
          "scripts": { "dev": "vite --host 127.0.0.1 --port 4173" },
          "devDependencies": { "vite": "^6.0.0" }
        }
        """, to: repo.appendingPathComponent("web/package.json"))
        try writeText("all:\n\techo linux\n", to: repo.appendingPathComponent("linux/Makefile"))

        let dryRes = try runCLI(["onboard", "project", "--dir", repo.path, "--dry-run", "--json"], root: faberRoot)
        #expect(dryRes.exitCode == 3, "partial manifest should exit 3 on dry-run; stdout=\(dryRes.stdout)")
        let env = try JSONDecoder().decode(AgentEnvelope<RepoProjectReport>.self, from: Data(dryRes.stdout.utf8))
        let report = env.data
        #expect(report.loadStatus == "partial")
        #expect(report.quarantinedPlatforms == ["linux"])
        #expect(report.wroteFile == false)
        #expect(report.findings.contains { $0.code == "CONFIG_LINUX_MISSING_LIBADWAITA" && $0.suggestedFix?.contains("1.5") == true })
        #expect(report.findings.contains { $0.code == "PORT_MISMATCH" && $0.message.contains("5173") && $0.message.contains("4173") })
        #expect(report.findings.contains { $0.code == "MISSING_APP_ID" && $0.platform == "macos" })
        #expect(report.findings.contains { $0.code == "MISSING_APP_ID" && $0.platform == "android" })
        #expect(report.findings.contains { $0.code == "MISSING_APP_ID" && $0.platform == "harmony" })
        #expect(report.diffPreview.contains("libadwaita: \"1.5\""))
        #expect(report.diffPreview.contains("4173"))
        #expect(try String(contentsOf: yamlURL, encoding: .utf8) == originalYAML)

        // Applying --repair yields a strictly valid manifest.
        let repairRes = try runCLI(["onboard", "project", "--dir", repo.path, "--repair", "--json"], root: faberRoot)
        #expect(repairRes.exitCode == 0, "stderr: \(repairRes.stderr) stdout: \(repairRes.stdout)")
        let repaired = try FaberManifest.load(fromRepo: repo)
        #expect(repaired.platforms?.linux?.libadwaita == "1.5")
        #expect(repaired.targets["web"]?.app == "http://127.0.0.1:4173")
        #expect(repaired.targets["web"]?.serve?.argv == ["npm", "run", "dev"])
        #expect(repaired.targets["web"]?.serve?.cwd == "web")
        #expect(repaired.targets["macos"]?.app == "im.example.app")
        #expect(repaired.targets["harmony"]?.app == "im.example.app")
    }

    @Test("faber onboard ai CLI enforces cloud opt-in gate and Layer 4 doctor stays optional offline")
    func onboardAICLIAndDoctorLayer4() throws {
        let faberRoot = try makeTempDir(prefix: "faber-home-ai")
        defer { try? FileManager.default.removeItem(at: faberRoot) }
        let aiConfig = faberRoot.appendingPathComponent("ai-providers.json")

        let statusRes = try runCLI(["onboard", "ai", "status", "--json"], root: faberRoot, extraEnv: [
            "FABER_AI_PROVIDERS_CONFIG_PATH": aiConfig.path,
        ])
        #expect(statusRes.exitCode == 0)
        #expect(statusRes.stdout.contains("\"optional\" : true") || statusRes.stdout.contains("\"optional\":true"))

        let deniedRes = try runCLI(["onboard", "ai", "set", "--provider", "anth", "--kind", "anthropic", "--json"], root: faberRoot, extraEnv: [
            "FABER_AI_PROVIDERS_CONFIG_PATH": aiConfig.path,
        ])
        #expect(deniedRes.exitCode == 3)
        #expect(deniedRes.stdout.contains("AI_CLOUD_OPT_IN_REQUIRED"))

        let localSet = try runCLI(["onboard", "ai", "set", "--provider", "local-ol", "--kind", "ollama", "--base-url", "http://127.0.0.1:11434", "--model", "llava:latest", "--json"], root: faberRoot, extraEnv: [
            "FABER_AI_PROVIDERS_CONFIG_PATH": aiConfig.path,
        ])
        #expect(localSet.exitCode == 0, "stderr: \(localSet.stderr)")
        #expect(FileManager.default.fileExists(atPath: aiConfig.path))

        let removeRes = try runCLI(["onboard", "ai", "remove", "--provider", "local-ol", "--json"], root: faberRoot, extraEnv: [
            "FABER_AI_PROVIDERS_CONFIG_PATH": aiConfig.path,
        ])
        #expect(removeRes.exitCode == 0)

        let docAI = try runCLI(["doctor", "--layer", "ai", "--json"], root: faberRoot, extraEnv: [
            "FABER_AI_PROVIDERS_CONFIG_PATH": aiConfig.path,
        ])
        #expect(docAI.exitCode == 0)
        #expect(docAI.stdout.contains("\"optional\" : true") || docAI.stdout.contains("\"optional\":true"))
    }
}
