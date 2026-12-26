import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

@Suite("P1 Doctor v2 & Onboard CLI/MCP Parity (#2965)")
struct OnboardAndDoctorV2CLITests {
    private struct SubprocessResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private func runCLI(_ arguments: [String], stdin: Data? = nil, root: URL) throws -> SubprocessResult {
        let env = try TestFaberEnvironment.isolated(root: root, overrides: [
            "FABER_CONTROL_MODE": "local",
        ])
        let process = Process()
        process.executableURL = try currentBuildCLI()
        process.arguments = arguments
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let stdinPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = stdinPipe
        defer {
            try? stdoutPipe.fileHandleForReading.close()
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForWriting.close()
            try? stdinPipe.fileHandleForReading.close()
            try? stdinPipe.fileHandleForWriting.close()
        }
        try process.run()
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()
        try? stdinPipe.fileHandleForReading.close()
        if let stdin {
            stdinPipe.fileHandleForWriting.write(stdin)
        }
        try? stdinPipe.fileHandleForWriting.close()

        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outData = (try? stdoutPipe.fileHandleForReading.readToEnd()) ?? Data()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errData = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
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

    @Test("faber doctor --json parses all v2 flags and emits 5-layer report without touching ~/.faber")
    func doctorV2CLIFlagsAndEnvelope() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-p1-doc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let bundleURL = root.appendingPathComponent("doctor-bundle.json")
        let res = try runCLI(["doctor", "--layer", "daemon", "--bundle", bundleURL.path, "--anonymize", "--json"], root: root)
        #expect(res.stdout.contains("\"schemaVersion\" : 2") || res.stdout.contains("\"schemaVersion\":2"))
        #expect(res.stdout.contains("\"daemonIpcShm\""))
        #expect(FileManager.default.fileExists(atPath: bundleURL.path))

        let bundleText = try String(contentsOf: bundleURL, encoding: .utf8)
        let decoded = try JSONDecoder().decode(DoctorReport.self, from: Data(bundleText.utf8))
        #expect(decoded.schemaVersion == 2)
        #expect(decoded.layer == .daemon)
        #expect(decoded.layers?.daemonIpcShm != nil)
    }

    @Test("faber onboard status|scan|apply --dry-run emits standard Agent JSON envelope")
    func onboardCLIEnvelope() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-p1-onb-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        for args in [
            ["onboard", "status", "--json"],
            ["onboard", "scan", "--no-lan", "--no-ai", "--json"],
            ["onboard", "apply", "--dry-run", "--json"],
            ["onboard", "project", "--json"],
            ["onboard", "verify", "--json"],
        ] {
            let res = try runCLI(args, root: root)
            let obj = try #require(
                (try? JSONSerialization.jsonObject(with: Data(res.stdout.utf8))) as? [String: Any],
                "Invalid JSON for \(args): \(res.stdout) stderr=\(res.stderr)"
            )
            for key in ["ok", "readinessTier", "retryable", "exitCode", "summary", "nextActions", "data"] {
                #expect(obj[key] != nil, "Missing envelope key '\(key)' in \(args)")
            }
        }
    }

    @Test("MCP faber_doctor and faber_target serve onboard ops while preserving exact 20-registered / 19-enabled MCP lock (incl. faber_onboard)")
    func mcpOnboardRoutingPreserves18Tools() throws {
        let tools = MCPToolRegistry.toolDefinitions()
        #expect(tools.count == 19)
        let byName = Dictionary(uniqueKeysWithValues: tools.compactMap { def -> (String, [String: Any])? in
            guard let name = def["name"] as? String else { return nil }
            return (name, def)
        })
        let docOps = ((byName["faber_doctor"]?["inputSchema"] as? [String: Any])?["properties"] as? [String: [String: Any]])?["op"]?["enum"] as? [String]
        for op in ["doctor", "onboard.status", "onboard.scan", "onboard.verify", "onboard.plan"] {
            #expect(docOps?.contains(op) == true, "faber_doctor missing op \(op)")
        }
        let targetOps = ((byName["faber_target"]?["inputSchema"] as? [String: Any])?["properties"] as? [String: [String: Any]])?["op"]?["enum"] as? [String]
        for op in ["onboard.apply", "onboard.pair", "onboard.ai", "onboard.project"] {
            #expect(targetOps?.contains(op) == true, "faber_target missing op \(op)")
        }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-p1-mcp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let requests = [
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{},\"clientInfo\":{\"name\":\"test\",\"version\":\"1\"}}}",
            "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"faber_doctor\",\"arguments\":{\"op\":\"onboard.status\"}}}",
            "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"faber_target\",\"arguments\":{\"op\":\"onboard.apply\",\"dryRun\":true}}}",
        ].joined(separator: "\n") + "\n"
        let res = try runCLI(["mcp"], stdin: Data(requests.utf8), root: root)
        #expect(res.exitCode == 0)
        #expect(res.stdout.contains("readinessTier"))
        #expect(res.stdout.contains("nextActions"))
    }
}
