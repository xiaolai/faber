import Foundation
import Testing

@Suite("faber target provision and import")
struct TargetProvisionCLITests {
    private struct CLIResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private func cliExecutableURL() throws -> URL {
        let fm = FileManager.default
        var candidates: [URL] = []
        for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
            candidates.append(bundle.bundleURL.deletingLastPathComponent().appendingPathComponent("faber"))
        }
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        for relative in [".build/debug/faber", ".build/arm64-apple-macosx/debug/faber", ".build/x86_64-apple-macosx/debug/faber"] {
            candidates.append(packageRoot.appendingPathComponent(relative))
        }
        for candidate in candidates where fm.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        throw CocoaError(.fileNoSuchFile)
    }

    private func runCLI(_ arguments: [String], environment: [String: String]) throws -> CLIResult {
        let process = Process()
        process.executableURL = try cliExecutableURL()
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        for (key, value) in environment { env[key] = value }
        process.environment = env
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        process.waitUntilExit()
        return CLIResult(
            exitCode: process.terminationStatus,
            stdout: String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "",
            stderr: String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        )
    }

    private func isolatedEnvironment() throws -> (root: URL, env: [String: String]) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("faber-cli-provision-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let env = [
            "FABER_SOURCE_ROOT": packageRoot.path,
            "FABER_VM_ROOT": root.appendingPathComponent("vms").path,
            "FABER_DOWNLOADS_DIR": root.appendingPathComponent("Downloads").path,
            "FABER_RUNNERS_CONFIG_PATH": root.appendingPathComponent("runners.json").path,
        ]
        return (root, env)
    }

    private func jsonObject(_ stdout: String) throws -> [String: Any] {
        let data = Data(stdout.utf8)
        let object = try JSONSerialization.jsonObject(with: data)
        return try #require(object as? [String: Any])
    }

    @Test("Dry-run web provision emits the pinned Playwright install plan")
    func provisionWebDryRun() throws {
        let isolated = try isolatedEnvironment()
        defer { try? FileManager.default.removeItem(at: isolated.root) }
        let result = try runCLI(["target", "provision", "web", "--dry-run", "--json"], environment: isolated.env)
        let json = try jsonObject(result.stdout)
        #expect(result.exitCode == 0)
        #expect(json["status"] as? String == "planned")
        #expect(json["platform"] as? String == "web")
        #expect(json["source"] as? String == "pins")
        let steps = try #require(json["steps"] as? [[String: Any]])
        let commands = steps.compactMap { $0["command"] as? String }.joined(separator: "\n")
        #expect(commands.contains("playwright@1.50"))
        #expect(commands.contains("chromium"))
        #expect(commands.contains("webkit"))
    }

    @Test("Unknown provision platforms are usage errors and Harmony import stays in Wave 3")
    func usageAndHarmony() throws {
        let isolated = try isolatedEnvironment()
        defer { try? FileManager.default.removeItem(at: isolated.root) }
        let usage = try runCLI(["target", "provision", "beos", "--json"], environment: isolated.env)
        #expect(usage.exitCode == 2)
        let harmony = try runCLI(["target", "import", "harmony", "/tmp/deveco.dmg", "--json"], environment: isolated.env)
        #expect(harmony.exitCode == 5)
        let json = try jsonObject(harmony.stdout)
        #expect(json["status"] as? String == "incompatible")
        #expect((json["remediation"] as? String)?.contains("Wave 3") == true)
        let help = try runCLI(["target", "--help"], environment: isolated.env)
        #expect(help.exitCode == 0)
        #expect(help.stdout.contains("target provision"))
        #expect(help.stdout.contains("target import"))
    }

    @Test("Windows dry-run without a golden image or VirtIO drivers fails closed")
    func windowsDryRunBlocksWithoutVirtio() throws {
        let isolated = try isolatedEnvironment()
        defer { try? FileManager.default.removeItem(at: isolated.root) }
        let result = try runCLI(
            ["target", "provision", "windows", "--name", "faber-windows", "--dry-run", "--json"],
            environment: isolated.env
        )
        let json = try jsonObject(result.stdout)
        #expect(result.exitCode == 3)
        #expect(json["status"] as? String == "blocked")
        #expect((json["remediation"] as? String)?.contains("VirtIO") == true)
        let steps = try #require(json["steps"] as? [[String: Any]])
        let commands = steps.compactMap { $0["command"] as? String }.joined(separator: "\n")
        #expect(!commands.contains("curl"))
    }
}
