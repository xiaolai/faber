#if !FABER_APP_STORE
import FaberDaemonCore
import Foundation
import Testing
@testable import FaberCLI

@Suite("Seven-platform audit parity")
struct Wave4AuditParityTests {
    private struct Corpus: Decodable {
        struct Sample: Decodable {
            let platform, path, excerpt, prefix, suffix, original, expected: String
            let replace: [String]
        }
        let cases: [Sample]
    }

    private func audit(_ args: [String], mcp: [String: Any], expected: Int32) throws -> [String: Any] {
        try FaberDaemonClient.$controlModeOverride.withValue("local") {
            let cli = CLIRunner.run(arguments: ["audit", "--json", "--strict"] + args)
            #expect(cli.exitCode == expected, "stderr: \(cli.stderr) stdout: \(cli.stdout)")
            let request: [String: Any] = [
                "jsonrpc": "2.0", "id": 19, "method": "tools/call",
                "params": ["name": "faber_audit", "arguments": mcp.merging(["strict": true]) { a, _ in a }]
            ]
            let response = try #require(MCPServer.handleMessageData(try JSONSerialization.data(withJSONObject: request)))
            let document = try #require(JSONSerialization.jsonObject(with: response) as? [String: Any])
            let result = try #require(document["result"] as? [String: Any])
            #expect(result["isError"] as? Bool == (expected != 0))
            let text = try #require((result["content"] as? [[String: Any]])?.first?["text"] as? String)
            let viaMCP = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary)
            let receipt = try #require(JSONSerialization.jsonObject(with: Data(cli.stdout.utf8)) as? [String: Any])
            #expect(viaMCP.isEqual(to: receipt))
            return receipt
        }
    }

    @Test func pinnedPairs() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let corpus = try JSONDecoder().decode(Corpus.self, from: Data(contentsOf:
            repo.appending(path: "conformance/testdata/wave4/corpus.json")))
        #expect(corpus.cases.count == 7)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        for sample in corpus.cases {
            let file = root.appending(path: URL(fileURLWithPath: sample.path).lastPathComponent)
            for version in ["bad", "repaired"] {
                var source = sample.excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
                if version != sample.original {
                    source = source.replacingOccurrences(of: sample.replace[0], with: sample.replace[1])
                }
                try Data((sample.prefix + source + sample.suffix + "\n").utf8).write(to: file)
                let receipt = try audit(["--static", "--platform", sample.platform, "--path", file.path],
                                        mcp: ["static": true, "platform": sample.platform, "path": file.path],
                                        expected: version == "bad" ? 1 : 0)
                let findings = try #require(receipt["findings"] as? [[String: Any]])
                #expect(findings.compactMap { $0["ruleId"] as? String } == (version == "bad" ? [sample.expected] : []))
            }
        }
    }

    @Test func implicitEvidenceModeMatchesAcrossSevenPlatforms() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        for platform in ["macos", "ios", "windows", "android", "harmony", "linux", "web"] {
            for size in [16, 52] {
                let bounds = ["x": 8, "y": 8, "width": size, "height": size]
                let node: [String: Any] = ["ref": "@e1", "name": "Save", "role": "button",
                                           "interactive": true, "bounds": bounds, "hit": bounds,
                                           "fgColor": "#141414", "bgColor": "#FFFFFF"]
                try JSONSerialization.data(withJSONObject: [
                    "platform": platform, "nodes": [node], "snapshot": "settings", "settle": "stable",
                    "consistency": "instrumented", "viewport": ["x": 0, "y": 0, "width": 300, "height": 180]
                ]).write(to: file)
                let report = try audit(["--platform", platform, "--inspect-json", file.path],
                                       mcp: ["platform": platform, "inspectJson": file.path], expected: size == 16 ? 1 : 0)
                let findings = try #require(report["findings"] as? [[String: Any]])
                #expect(findings.compactMap { $0["ruleId"] as? String } == (size == 16 ? ["\(platform).target.hit-area"] : []))
            }
        }
    }

    @Test func measuredAndAdvisoryEvidence() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let json = root.appending(path: "observation.json")
        try Data(#"{"platform":"linux","nodes":[{"ref":"@e1","name":"Send","role":"button","bounds":{"x":1,"y":2,"width":18,"height":18}}]}"#.utf8).write(to: json)
        let report = try audit(["--rubric", "--platform", "linux", "--inspect-json", json.path],
                               mcp: ["platform": "linux", "rubric": true, "inspectJson": json.path], expected: 0)
        let shelf = try #require(report["rubric"] as? [String: Any])
        #expect((shelf["screens"] as? [[String: Any]])?.count == 1)
        let plain = CLIRunner.run(arguments: ["audit", "--strict", "--rubric", "--platform", "linux", "--inspect-json", json.path])
        #expect(plain.exitCode == 0 && plain.stdout.contains("(advisory)") && plain.stdout.contains("[1,2,18,18]"))
        let cells = (1...13).map { ["id": "screen-\($0)", "geometry": "observation.json"] }
        try JSONSerialization.data(withJSONObject: ["platform": "linux", "cells": cells])
            .write(to: root.appending(path: "capture-manifest.json"))
        let mixed = try audit(["--rubric", "--live", "--platform", "linux", "--bundle", root.path],
                              mcp: ["platform": "linux", "rubric": true, "live": true, "bundle": root.path], expected: 1)
        let review = try #require(mixed["rubric"] as? [String: Any])
        #expect((review["screens"] as? [[String: Any]])?.count == 12)
        let summary = try #require(mixed["summary"] as? [String: Any])
        #expect(summary["measuredCount"] as? Int == 13)
    }
    @Test func explicitManifestBindsLiveAndAdvisoryAudits() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = root.appending(path: "faber.yaml")
        try Data("""
        version: 1
        project: {id: demo, name: Demo}
        targets: {web: {platform: web}}
        platforms: {web: {baseline: '2026', wcag: '2.2'}}
        """.utf8).write(to: manifest)
        let observation = root.appending(path: "inspect.json")
        try Data(#"{"platform":"web","nodes":[{"role":"button","bounds":{"x":1,"y":1,"width":16,"height":16}}]}"#.utf8)
            .write(to: observation)
        let args = ["audit", "--json", "--manifest", manifest.path, "--platform", "web", "--inspect-json", observation.path]
        let live = CLIRunner.run(arguments: args + ["--live"])
        #expect(live.exitCode == 3 && live.stdout.contains("faber.lock.json"))
        let advisory = CLIRunner.run(arguments: args + ["--rubric"])
        #expect(advisory.exitCode == 0 && advisory.stdout.contains("PROJECT_RULES_UNAVAILABLE"))
    }
}
#endif
