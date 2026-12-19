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

    @Test func linuxDesktopAuditKeepsSourceEvidenceSeparate() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        func write(_ text: String, to path: String) throws {
            let file = root.appending(path: path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        try write("""
        version: 1
        project: {id: client, name: Client}
        targets:
          linux-gnome: {platform: linux, desktop: gnome, sourcePaths: [linux/gnome, core]}
          linux-kde: {platform: linux, desktop: kde, sourcePaths: [linux/kde, core]}
        """, to: "faber.yaml")
        try write("package client", to: "core/client.go")
        try write("window := adw.NewApplicationWindow(app)", to: "linux/gnome/ui.go")
        try write("gtk.NewApplicationWindow(app)", to: "linux/gnome/build/fake.go")
        try write("gtk.NewApplicationWindow(app)", to: "linux/kde/other.go")
        try fm.createSymbolicLink(at: root.appending(path: "linux/gnome/link.go"),
                                  withDestinationURL: root.appending(path: "linux/kde/other.go"))
        try write("Kirigami.ApplicationWindow {\n  color: \"#ffeedd\"\n}", to: "linux/kde/Main.qml")
        try write("QQmlApplicationEngine engine;", to: "linux/kde/bridge.cpp")
        try write("color: \"#abcdef\"", to: "linux/kde/bridge/build/fake.qml")
        let manifest = root.appending(path: "faber.yaml").path
        func check(_ target: String, expected: Int32) throws -> [String: Any] {
            try audit(["--static", "--target", target, "--manifest", manifest],
                      mcp: ["static": true, "target": target, "manifest": manifest], expected: expected)
        }
        let gnome = try check("linux-gnome", expected: 0)
        #expect(gnome["targetId"] as? String == "linux-gnome")
        #expect(gnome["desktop"] as? String == "gnome")
        #expect(gnome["toolkit"] as? String == "gtk4")
        #expect(gnome["visualVerified"] as? Bool == false)
        let evidence = try #require(gnome["sourceEvidence"] as? [[String: Any]])
        #expect(evidence.compactMap { $0["path"] as? String } == ["linux/gnome/ui.go"])
        #expect((gnome["summary"] as? [String: Any])?["filesScanned"] as? Int == 2)

        let kde = try check("linux-kde", expected: 1)
        #expect(kde["desktop"] as? String == "kde")
        #expect(kde["toolkit"] as? String == "kirigami")
        #expect(kde["visualVerified"] as? Bool == false)
        let qt = try #require(kde["sourceEvidence"] as? [[String: Any]])
        #expect(qt.compactMap { $0["path"] as? String } == ["linux/kde/Main.qml", "linux/kde/bridge.cpp"])
        let findings = try #require(kde["findings"] as? [[String: Any]])
        #expect(findings.compactMap { $0["ruleId"] as? String } == ["linux.kde.semantic-color"])
        #expect(findings.first?["line"] as? Int == 2)

        try write("window := gtk.NewApplicationWindow(app)", to: "linux/gnome/ui.go")
        let raw = try check("linux-gnome", expected: 1)
        #expect((raw["findings"] as? [[String: Any]])?.first?["ruleId"] as? String == "linux.gnome.adw-window")
        try write("// adw.NewApplicationWindow(app)", to: "linux/gnome/ui.go")
        let unverified = try check("linux-gnome", expected: 0)
        #expect(unverified["verdict"] as? String == "REVIEW_REQUIRED")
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
