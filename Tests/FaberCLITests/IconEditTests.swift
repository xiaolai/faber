import Foundation
import Testing
import FaberCore
@testable import FaberCLI

@Suite("Icon CLI editing")
struct IconEditTests {
    @Test("Loader plans canonical references once and gates tray access independently")
    func referencedAssets() {
        let names = ["é.png", "e\u{301}.png", "folder/name.png", "../bad.png", "mark.svg", "mark.svg", "a\0.png"]
        var project = IconProject(name: "Example", foregroundLayers: names.map { ForegroundLayer(name: $0, assetPath: $0) })
        project.background = .fullBleedImage(assetPath: "back.png")
        project.trayIcon.source = .customAsset(assetPath: "tray.png")
        #expect(ProjectLoader.assetPlan(project, requireTrayAsset: false) == ["é.png", "mark.svg", "back.png"])
        #expect(ProjectLoader.assetPlan(project, requireTrayAsset: true) == ["é.png", "mark.svg", "back.png", "tray.png"])
        project.trayIcon.source = .customAsset(assetPath: "mark.svg")
        #expect(ProjectLoader.assetPlan(project, requireTrayAsset: true) == ["é.png", "mark.svg", "back.png"])
    }

    @Test func editRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let a = ForegroundLayer(name: "A", assetPath: "a.png")
        let b = ForegroundLayer(name: "B", assetPath: "b.png")
        let original = IconProject(name: "Example", foregroundLayers: [a, b])
        let data = try JSONEncoder().encode(original)
        try data.write(to: url)
        func edit(_ op: String, extra: String = "") -> CLIOutput {
            let request = #"{"op":"\#(op)","id":"\#(a.id.uuidString)"\#(extra)}"#
            return CLIRunner.run(arguments: ["icon-edit", url.path, request, "--json"])
        }
        func decoded(_ result: CLIOutput) throws -> [ForegroundLayer] {
            #expect(result.exitCode == 0)
            return try JSONDecoder().decode(IconProject.self, from: Data(result.stdout.utf8)).foregroundLayers
        }
        #expect(try decoded(edit("transform", extra: #","opacity":0.7"#))[0].opacity == 0.7)
        #expect(try decoded(edit("reset"))[0].scale == 0.74)
        #expect(try decoded(edit("delete")) == [b])
        #expect(try decoded(edit("move", extra: #","destination":2"#)) == [b, a])
        #expect(edit("transform", extra: #","opacity":1.1"#).exitCode != 0)
        #expect(edit("move").exitCode != 0)
        #expect(edit("move", extra: #","destination":-1"#).exitCode != 0)
        #expect(edit("move", extra: #","destination":3"#).exitCode != 0)
        #expect(edit("transform").exitCode != 0)
        #expect(try decoded(edit("move", extra: #","destination":1"#)) == [a, b])
        let changed = try decoded(edit("transform", extra: #","offsetX":9,"rotationDegrees":42"#))
        #expect(changed[0].offsetX == 9 && changed[0].rotationDegrees == 42)
        #expect(changed[0].scale == a.scale && changed[1] == b)
        #expect(edit("bogus").exitCode != 0)
        let operation = #"{"op":"delete","id":"\#(a.id.uuidString)"}"#
        let mcp = MCPServer.callTool(name: "faber_icon",
            arguments: ["op": "edit", "input": url.path, "edit": operation], includeStructuredContent: true)
        #expect(mcp["isError"] as? Bool == false)
        let content = try #require(mcp["structuredContent"] as? [String: Any])
        let result = try JSONSerialization.data(withJSONObject: content)
        #expect(try JSONDecoder().decode(IconProject.self, from: result).foregroundLayers == [b])
        let invalid = MCPServer.callTool(name: "faber_icon", arguments: ["op": "edit", "input": url.path])
        #expect(invalid["isError"] as? Bool == true)
        #expect(try Data(contentsOf: url) == data)
    }
}
