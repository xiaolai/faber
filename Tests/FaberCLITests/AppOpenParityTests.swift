import FaberCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

@Suite("CLI/MCP app open & profile isolation")
struct AppOpenParityTests {
    private func makeFixtureRepo(name: String, id: String) throws -> (repo: URL, manifest: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-app-open-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let manifest = dir.appendingPathComponent("faber.yaml")
        let yaml = """
        version: 1
        project:
          id: \(id)
          name: \(name)
        targets:
          web:
            platform: web
            app: http://127.0.0.1:4173
        """
        try Data(yaml.utf8).write(to: manifest)
        return (dir, manifest)
    }

    @Test("faber app open and faber_app(op: open) publish monotonic profile-isolated state")
    func cliAndMCPOpenRespectProfileIsolation() throws {
        let devHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-dev-home-\(UUID().uuidString)", isDirectory: true)
        let stableHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-stable-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: devHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stableHome, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: devHome)
            try? FileManager.default.removeItem(at: stableHome)
        }

        let (repoA, manifestA) = try makeFixtureRepo(name: "Repo Alpha", id: "alpha")
        let (repoB, _) = try makeFixtureRepo(name: "Repo Beta", id: "beta")
        defer {
            try? FileManager.default.removeItem(at: repoA)
            try? FileManager.default.removeItem(at: repoB)
        }

        let devState = devHome.appendingPathComponent("workbench-state.json")
        let stableState = stableHome.appendingPathComponent("workbench-state.json")

        let cliResult = WorkbenchStateStore.withProfileStateOverride(devState) {
            CLIRunner.run(arguments: [
                "app", "open",
                "--manifest", manifestA.path,
                "--workspace", "workbench",
                "--lens", "icon",
                "--json",
            ])
        }
        #expect(cliResult.exitCode == 0)
        let first = try #require(try WorkbenchStateStore.readIfPresent(from: devState))
        #expect(first.seq == 1)
        #expect(first.projectId == "alpha")
        #expect(first.workspace == "workbench")
        #expect(first.lens == "icon")
        #expect(!FileManager.default.fileExists(atPath: stableState.path))

        // Invalid lens fails closed without advancing seq.
        let badLens = WorkbenchStateStore.withProfileStateOverride(devState) {
            CLIRunner.run(arguments: [
                "app", "open",
                "--manifest", manifestA.path,
                "--lens", "not-a-lens",
                "--json",
            ])
        }
        #expect(badLens.exitCode != 0)
        #expect(try WorkbenchStateStore.readIfPresent(from: devState)?.seq == 1)

        // MCP faber_app(op: "open") advances seq monotonically.
        let mcpResult = WorkbenchStateStore.withProfileStateOverride(devState) {
            MCPServer.callTool(
                name: "faber_app",
                arguments: [
                    "op": "open",
                    "manifest": repoB.path,
                    "workspace": "designAtlas",
                    "lens": "compare",
                ],
                includeStructuredContent: true
            )
        }
        #expect(mcpResult["isError"] as? Bool == false)
        let second = try #require(try WorkbenchStateStore.readIfPresent(from: devState))
        #expect(second.seq == 2)
        #expect(second.projectId == "beta")
        #expect(second.workspace == "designAtlas")
        #expect(second.lens == "compare")
        #expect(!FileManager.default.fileExists(atPath: stableState.path))
    }

    @Test("Default WorkbenchStateStore URL follows active FaberRuntimeProfile")
    func profileIsolationDefaultURL() {
        let devURL = FaberRuntimeProfile.$currentOverride.withValue(.dev) {
            WorkbenchStateStore.defaultURL
        }
        let stableURL = FaberRuntimeProfile.$currentOverride.withValue(.stable) {
            WorkbenchStateStore.defaultURL
        }
        #expect(devURL.lastPathComponent == "workbench-state.json")
        #expect(stableURL.lastPathComponent == "workbench-state.json")
        if ProcessInfo.processInfo.environment["FABER_HOME"]?.isEmpty != false {
            #expect(devURL.path.contains("/.faber-dev/"))
            #expect(stableURL.path.contains("/.faber/"))
            #expect(devURL != stableURL)
        }
    }
}
