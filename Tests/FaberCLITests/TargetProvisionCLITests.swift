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
        try currentBuildCLI()
    }

    private func runCLI(_ arguments: [String], environment: [String: String]) throws -> CLIResult {
        let process = Process()
        process.executableURL = try cliExecutableURL()
        process.arguments = arguments
        // Exercise the fixture's own planner even if the developer has a live
        // daemon or another test changes FABER_HOME while children are starting.
        process.environment = environment
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        defer {
            try? stdout.fileHandleForReading.close()
            try? stdout.fileHandleForWriting.close()
            try? stderr.fileHandleForReading.close()
            try? stderr.fileHandleForWriting.close()
        }
        try process.run()
        try? stdout.fileHandleForWriting.close()
        try? stderr.fileHandleForWriting.close()
        final class DataBox: @unchecked Sendable { var data = Data() }
        let outBox = DataBox()
        let errBox = DataBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.data = stdout.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.data = stderr.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.wait()
        process.waitUntilExit()
        return CLIResult(
            exitCode: process.terminationStatus,
            stdout: String(data: outBox.data, encoding: .utf8) ?? "",
            stderr: String(data: errBox.data, encoding: .utf8) ?? ""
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
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": root.path,
            "TMPDIR": root.path,
            "FABER_HOME": root.appendingPathComponent("data").path,
            "FABER_CONTROL_MODE": "local",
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

    @Test("Missing Harmony imports fail without opening a portal and invalid platforms return usage")
    func usageAndHarmony() throws {
        let isolated = try isolatedEnvironment()
        defer { try? FileManager.default.removeItem(at: isolated.root) }
        let usage = try runCLI(["target", "provision", "beos", "--json"], environment: isolated.env)
        #expect(usage.exitCode == 2)
        let harmony = try runCLI(["target", "import", "harmony", isolated.root.appending(path: "missing.dmg").path, "--json"], environment: isolated.env)
        #expect(harmony.exitCode == 3)
        let json = try jsonObject(harmony.stdout)
        #expect(json["status"] as? String == "infra")
        #expect((json["remediation"] as? String)?.contains("not found") == true)
        let help = try runCLI(["target", "--help"], environment: isolated.env)
        #expect(help.exitCode == 0)
        #expect(help.stdout.contains("target provision"))
        #expect(help.stdout.contains("target import"))
    }

    @Test("All mobile platforms expose pinned CLI plans and accept the VM setup alias", arguments: ["ios", "android", "harmony"])
    func mobilePlans(_ platform: String) throws {
        let isolated = try isolatedEnvironment()
        defer { try? FileManager.default.removeItem(at: isolated.root) }
        for prefix in [["target", "provision"], ["vm", "setup"]] {
            let result = try runCLI(prefix + [platform, "--name", "guest", "--dry-run", "--json"], environment: isolated.env)
            let json = try jsonObject(result.stdout)
            #expect(result.exitCode == 0)
            #expect(json["status"] as? String == "planned")
            #expect(json["name"] as? String == "guest")
            #expect(json["platform"] as? String == platform)
            let steps = try #require(json["steps"] as? [[String: Any]])
            #expect(steps.last?["id"] as? String == "canary")
            #expect(steps.allSatisfy { $0["state"] as? String == "planned" })
        }
        #expect(!FileManager.default.fileExists(atPath: isolated.root.appending(path: "vms").path))
    }

    @Test("Image import plans validate arguments and never register a runtime")
    func importPlans() throws {
        let isolated = try isolatedEnvironment()
        defer { try? FileManager.default.removeItem(at: isolated.root) }
        for (platform, filename) in [("ios", "simruntime.dmg"), ("android", "arm64.zip"), ("harmony", "devecostudio-mac-arm.dmg")] {
            let archive = isolated.root.appending(path: filename)
            try Data([1]).write(to: archive)
            let result = try runCLI(["target", "import", platform, archive.path, "--dry-run", "--json"], environment: isolated.env)
            let json = try jsonObject(result.stdout)
            #expect(result.exitCode == 0)
            #expect(json["source"] as? String == "import")
            #expect(json["status"] as? String == "planned")
        }
        let result = try runCLI(["target", "import", "harmony", "--dry-run", "--json"], environment: isolated.env)
        let json = try jsonObject(result.stdout)
        #expect(json["platform"] as? String == "harmony")
        #expect(!FileManager.default.fileExists(atPath: isolated.root.appending(path: "vms").path))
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
