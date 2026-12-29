import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

@Suite("P2b Onboard Pair CLI & Isolation Tests (#3001)")
struct OnboardPairP2bCLITests {
    private func runCLI(_ arguments: [String], root: URL) throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let env = try TestFaberEnvironment.isolated(root: root, overrides: [
            "FABER_CONTROL_MODE": "local",
        ])
        let process = Process()
        process.executableURL = try currentBuildCLI()
        process.arguments = arguments
        process.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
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
        return (process.terminationStatus, String(decoding: outData, as: UTF8.self), String(decoding: errData, as: UTF8.self))
    }

    @Test("faber onboard pair --discover --dry-run --json leaves isolated workbench-state.json untouched")
    func onboardPairDiscoverDryRunIsolated() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-p2b-cli-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        try TestFaberEnvironment.withIsolated(root: root, controlMode: "local") { env in
            let isolatedState = env.dataDir.appendingPathComponent("workbench-state.json")
            let before = try? Data(contentsOf: isolatedState)

            let res = try runCLI(["onboard", "pair", "--discover", "--dry-run", "--json"], root: root)
            #expect(res.exitCode == 0, "stderr=\(res.stderr) stdout=\(res.stdout)")
            let obj = try #require(
                (try? JSONSerialization.jsonObject(with: Data(res.stdout.utf8))) as? [String: Any],
                "Invalid JSON: \(res.stdout)"
            )
            #expect(obj["ok"] as? Bool == true)
            let data = try #require(obj["data"] as? [String: Any])
            #expect(data["discoveredPeers"] is [[String: Any]])

            let after = try? Data(contentsOf: isolatedState)
            #expect(before == after)
            #expect(!FileManager.default.fileExists(atPath: isolatedState.path))
        }
    }

    @Test("faber onboard pair --host --dry-run --json previews pairing without touching runners.json")
    func onboardPairHostDryRun() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-p2b-cli-host-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let res = try runCLI(["onboard", "pair", "--host", "peer.example.test", "--platforms", "macos", "--dry-run", "--json"], root: root)
        #expect(res.exitCode == 0, "stderr=\(res.stderr) stdout=\(res.stdout)")
        let obj = try #require(try JSONSerialization.jsonObject(with: Data(res.stdout.utf8)) as? [String: Any])
        let data = try #require(obj["data"] as? [String: Any])
        let pairing = try #require(data["pairing"] as? [String: Any])
        #expect(pairing["status"] as? String == "planned")
        #expect(pairing["dryRun"] as? Bool == true)
        #expect(pairing["verifiedLocalTeardown"] as? Bool == false)
        #expect(pairing["attestationScope"] as? String == "remoteRunner")
        let isolatedRunners = root.appendingPathComponent("faber-home/runners.json")
        #expect(!FileManager.default.fileExists(atPath: isolatedRunners.path))
    }

    @Test("MCP faber_target keeps 20 enabled MCP tools and exposes discover flag on onboard.pair")
    func mcpToolLockIncludesDiscover() throws {
        let tools = MCPToolRegistry.toolDefinitions()
        #expect(tools.count == 20)
        let targetTool = try #require(tools.first { ($0["name"] as? String) == "faber_target" })
        let props = ((targetTool["inputSchema"] as? [String: Any])?["properties"] as? [String: [String: Any]])
        let reqProps = props?["onboardRequest"]?["properties"] as? [String: [String: Any]]
        #expect(reqProps?["discover"] != nil)
    }
}
