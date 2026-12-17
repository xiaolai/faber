import Foundation
import Testing
@testable import FaberCLI

@Suite("faber spec status and lock")
struct EraCommandTests {
    private let base = """
    version: 1
    project: {id: demo, name: Demo}
    targets: {desktop: {platform: web}}
    """
    private let web = "\nplatforms: {web: {baseline: '2026', wcag: '2.2'}}"

    @Test func projectPinIsIdempotentAndPreservesProvenance() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let yaml = root.appending(path: "faber.yaml")
        try Data((base + web).utf8).write(to: yaml)
        let url = root.appending(path: "faber.lock.json")
        try Data(#"{"tokensSHA256":"preserve-me","generated":{"file":{"ecosystem":"css"}}}"#.utf8).write(to: url)
        let objects = root.appending(path: "objects")
        let command = ["spec", "status", "--project", root.path, "--json"]
        #expect(CLIRunner.run(arguments: command).exitCode == 3)
        #expect(try CLIParser.parse(["spec", "lock", "--json"]) == .spec(.lock(project: ".", json: true)))
        let result = try EraCommands.run(project: root.path, write: true, json: true, objects: objects)
        #expect(result.exitCode == 0)
        let raw = try Data(contentsOf: url)
        let fields = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        #expect(fields["tokensSHA256"] as? String == "preserve-me")
        #expect(fields["generated"] != nil)
        #expect(fields["guidelinesRelease"] as? String != nil)
        let hash = try #require(fields["guidelinesSHA256"] as? String)
        #expect(hash.count == 64)
        #expect(FileManager.default.fileExists(atPath: objects.appending(path: hash).path))
        let status = CLIRunner.run(arguments: command)
        #expect(status.exitCode == 0)
        #expect(status.stdout == result.stdout)
        _ = try EraCommands.run(project: root.path, write: true, json: true, objects: objects)
        #expect(try Data(contentsOf: url) == raw)
        let incompatible = Data(#"{"guidelinesSHA256":"wrong","guidelinesRelease":"old"}"#.utf8)
        try incompatible.write(to: url)
        #expect(CLIRunner.run(arguments: ["spec", "lock", "--project", root.path, "--json"]).exitCode == 3)
        #expect(try Data(contentsOf: url) == incompatible)
    }

    @Test func absentErasAreInfrastructureFailuresAndBadSchemaIsUsage() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let yaml = root.appending(path: "faber.yaml")
        let args = ["spec", "lock", "--project", root.path, "--json"]
        try Data(base.utf8).write(to: yaml)
        let missing = CLIRunner.run(arguments: args)
        #expect(missing.exitCode == 3)
        #expect(missing.stdout.contains("platforms"))
        try Data((base + web.replacingOccurrences(of: "2026", with: "latest")).utf8).write(to: yaml)
        #expect(CLIRunner.run(arguments: args).exitCode == 2)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "faber.lock.json").path))
        let shipped = CLIRunner.run(arguments: ["spec", "status", "--json"])
        #expect(shipped.exitCode == 0)
        #expect(shipped.stdout.contains("BUNDLED"))
        #expect(!shipped.stdout.contains("PARTIAL"))
        #expect(shipped.stdout.components(separatedBy: "PRESENT").count == 8)
    }
}
