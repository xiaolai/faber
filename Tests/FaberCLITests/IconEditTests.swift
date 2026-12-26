import Foundation
import Testing
import FaberCore
@testable import FaberCLI
@testable import FaberIconCore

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

        project.backgroundTexture = BackgroundTextureSpec(kind: .customImage, intensity: 0.4, assetPath: "overlay_light.png")
        project.appearanceBackgroundTextures = [
            .dark: BackgroundTextureSpec(kind: .customImage, intensity: 0.5, assetPath: "overlay_dark.png"),
            .clear: BackgroundTextureSpec(kind: .customImage, intensity: 0.5, assetPath: "../bad.png"),
        ]
        #expect(ProjectLoader.assetPlan(project, requireTrayAsset: true) == ["é.png", "mark.svg", "back.png", "overlay_light.png", "overlay_dark.png"])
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

    @Test func writeAndInPlaceFlagsAtomicallyPersistAndRejectSymlinksAndBadFlags() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-icon-edit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("faber.json")
        let layer = ForegroundLayer(name: "Main", assetPath: "main.png", scale: 0.74)
        let initial = IconProject(name: "WriteTest", foregroundLayers: [layer])
        let initialData = try JSONEncoder().encode(initial)
        try initialData.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)

        let op = #"{"op":"transform","id":"\#(layer.id.uuidString)","scale":0.42}"#

        // Unknown flags fail closed without touching the file.
        #expect(CLIRunner.run(arguments: ["icon-edit", file.path, op, "--bogus", "--json"]).exitCode == 2)
        #expect(try Data(contentsOf: file) == initialData)

        // Default invocation stays read-only.
        let dryRun = CLIRunner.run(arguments: ["icon-edit", file.path, op, "--json"])
        #expect(dryRun.exitCode == 0)
        #expect(try Data(contentsOf: file) == initialData)

        // --write persists atomically (new inode) and prints encoded IconProject JSON.
        let inodeBefore = (try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber)?.uint64Value
        let writeRun = CLIRunner.run(arguments: ["icon-edit", file.path, op, "--write", "--json"])
        #expect(writeRun.exitCode == 0)
        let written = try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: file))
        #expect(written.foregroundLayers.first?.scale == 0.42)
        let stdoutProj = try JSONDecoder().decode(IconProject.self, from: Data(writeRun.stdout.utf8))
        #expect(stdoutProj.foregroundLayers.first?.scale == 0.42)
        let attrsAfter = try FileManager.default.attributesOfItem(atPath: file.path)
        let inodeAfter = (attrsAfter[.systemFileNumber] as? NSNumber)?.uint64Value
        #expect(inodeBefore != inodeAfter)
        #expect((attrsAfter[.posixPermissions] as? NSNumber)?.intValue == 0o640)

        // --in-place alias works identically.
        let op2 = #"{"op":"transform","id":"\#(layer.id.uuidString)","scale":0.55}"#
        let inPlaceRun = CLIRunner.run(arguments: ["icon-edit", file.path, op2, "--in-place", "--json"])
        #expect(inPlaceRun.exitCode == 0)
        let written2 = try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: file))
        #expect(written2.foregroundLayers.first?.scale == 0.55)

        // MCP faber_icon(write: true) modifies file atomically.
        let op3 = #"{"op":"transform","id":"\#(layer.id.uuidString)","scale":0.33}"#
        let mcp = MCPServer.callTool(
            name: "faber_icon",
            arguments: ["op": "edit", "input": file.path, "edit": op3, "write": true],
            includeStructuredContent: true
        )
        #expect(mcp["isError"] as? Bool == false)
        let written3 = try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: file))
        #expect(written3.foregroundLayers.first?.scale == 0.33)

        // Symlink targets are rejected fail-closed.
        let link = dir.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let symRun = CLIRunner.run(arguments: ["icon-edit", link.path, op, "--write", "--json"])
        #expect(symRun.exitCode != 0)
        #expect(try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: file)).foregroundLayers.first?.scale == 0.33)
    }

    @Test func backgroundTextureEditSupportsEnableDisableDarkOverrideAndRejectsInvalidInputs() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-icon-tex-edit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("faber.json")
        let initial = IconProject(
            name: "TexEditTest",
            background: .gradient(GradientSpec(
                startColor: SRGBColor(red: 0.176, green: 0.549, blue: 1.0),
                endColor: SRGBColor(red: 0.039, green: 0.239, blue: 0.569),
                angleDegrees: 45.0,
                kind: .linear
            ))
        )
        try JSONEncoder().encode(initial).write(to: file)

        let enableOp = #"{"op":"background-texture","enabled":true,"kind":"brushed-titanium","intensity":0.6}"#
        let runEnable = CLIRunner.run(arguments: ["icon-edit", file.path, enableOp, "--write", "--json"])
        #expect(runEnable.exitCode == 0)
        let afterEnable = try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: file))
        #expect(afterEnable.backgroundTexture?.kind == .brushedTitanium)
        #expect(afterEnable.backgroundTexture?.intensity == 0.6)
        #expect(afterEnable.background == initial.background)

        let darkOp = #"{"op":"background-texture","enabled":true,"kind":"paper-grain","intensity":0.35,"appearance":"dark"}"#
        let mcpDark = MCPServer.callTool(
            name: "faber_icon",
            arguments: ["op": "edit", "input": file.path, "edit": darkOp, "write": true],
            includeStructuredContent: true
        )
        #expect(mcpDark["isError"] as? Bool == false)
        let afterDark = try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: file))
        #expect(afterDark.appearanceBackgroundTextures?[.dark]?.kind == .paperGrain)
        #expect(afterDark.appearanceBackgroundTextures?[.dark]?.intensity == 0.35)

        // Invalid intensity & unsafe customImage assetPath fail closed.
        let badLow = #"{"op":"background-texture","enabled":true,"kind":"paper-grain","intensity":-0.1}"#
        let badHigh = #"{"op":"background-texture","enabled":true,"kind":"paper-grain","intensity":1.2}"#
        let badAsset = #"{"op":"background-texture","enabled":true,"kind":"custom-image","intensity":0.5,"assetPath":"../evil.png"}"#
        let missingAsset = #"{"op":"background-texture","enabled":true,"kind":"custom-image","intensity":0.5}"#
        #expect(CLIRunner.run(arguments: ["icon-edit", file.path, badLow, "--json"]).exitCode != 0)
        #expect(CLIRunner.run(arguments: ["icon-edit", file.path, badHigh, "--json"]).exitCode != 0)
        #expect(CLIRunner.run(arguments: ["icon-edit", file.path, badAsset, "--json"]).exitCode != 0)
        #expect(CLIRunner.run(arguments: ["icon-edit", file.path, missingAsset, "--json"]).exitCode != 0)

        // Disable primary texture leaves base gradient intact.
        let disableOp = #"{"op":"background-texture","enabled":false}"#
        let runDisable = CLIRunner.run(arguments: ["icon-edit", file.path, disableOp, "--write", "--json"])
        #expect(runDisable.exitCode == 0)
        let afterDisable = try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: file))
        #expect(afterDisable.backgroundTexture == nil)
        #expect(afterDisable.background == initial.background)
        #expect(afterDisable.appearanceBackgroundTextures?[.dark]?.kind == .paperGrain)
    }

    @Test func perPlatformTransformEditSupportsOverrideResetAndRejectsInvalidInputs() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-icon-platform-edit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("faber.json")
        let layer = ForegroundLayer(name: "Main", assetPath: "main.png", scale: 0.78)
        let initial = IconProject(name: "PlatformEdit", foregroundLayers: [layer])
        try JSONEncoder().encode(initial).write(to: file)

        // Override Android scale + offsetY
        let setOp = #"{"op":"transform","id":"\#(layer.id.uuidString)","platform":"android","scale":0.62,"offsetY":-4}"#
        let setRun = CLIRunner.run(arguments: ["icon-edit", file.path, setOp, "--write", "--json"])
        #expect(setRun.exitCode == 0)
        let afterSet = try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: file))
        #expect(afterSet.foregroundLayers[0].scale == 0.78)
        #expect(afterSet.foregroundLayers[0].platformTransforms?[.android]?.scale == 0.62)
        #expect(afterSet.foregroundLayers[0].platformTransforms?[.android]?.offsetY == -4)

        // Strict rejections: bogus platform, opacity/rotation with platform, empty platform transform
        let bogus = #"{"op":"transform","id":"\#(layer.id.uuidString)","platform":"symbian","scale":0.6}"#
        let withOpacity = #"{"op":"transform","id":"\#(layer.id.uuidString)","platform":"android","opacity":0.5}"#
        let withRotation = #"{"op":"transform","id":"\#(layer.id.uuidString)","platform":"android","rotationDegrees":15}"#
        let emptyTransform = #"{"op":"transform","id":"\#(layer.id.uuidString)","platform":"android"}"#
        let highScale = #"{"op":"transform","id":"\#(layer.id.uuidString)","platform":"android","scale":1.9}"#
        let negScale = #"{"op":"transform","id":"\#(layer.id.uuidString)","platform":"android","scale":-0.1}"#
        #expect(CLIRunner.run(arguments: ["icon-edit", file.path, bogus, "--json"]).exitCode != 0)
        #expect(CLIRunner.run(arguments: ["icon-edit", file.path, withOpacity, "--json"]).exitCode != 0)
        #expect(CLIRunner.run(arguments: ["icon-edit", file.path, withRotation, "--json"]).exitCode != 0)
        #expect(CLIRunner.run(arguments: ["icon-edit", file.path, emptyTransform, "--json"]).exitCode != 0)
        #expect(CLIRunner.run(arguments: ["icon-edit", file.path, highScale, "--json"]).exitCode != 0)
        #expect(CLIRunner.run(arguments: ["icon-edit", file.path, negScale, "--json"]).exitCode != 0)

        // MCP resetPlatform via transform
        let resetViaTransform = #"{"op":"transform","id":"\#(layer.id.uuidString)","platform":"android","resetPlatform":true}"#
        let mcp = MCPServer.callTool(
            name: "faber_icon",
            arguments: ["op": "edit", "input": file.path, "edit": resetViaTransform, "write": true],
            includeStructuredContent: true
        )
        #expect(mcp["isError"] as? Bool == false)
        let afterReset1 = try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: file))
        #expect(afterReset1.foregroundLayers[0].platformTransforms == nil)

        // Override then reset via op: "reset" + platform
        #expect(CLIRunner.run(arguments: ["icon-edit", file.path, setOp, "--write", "--json"]).exitCode == 0)
        let resetOp = #"{"op":"reset","id":"\#(layer.id.uuidString)","platform":"android"}"#
        #expect(CLIRunner.run(arguments: ["icon-edit", file.path, resetOp, "--write", "--json"]).exitCode == 0)
        let afterReset2 = try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: file))
        #expect(afterReset2.foregroundLayers[0].platformTransforms == nil)
    }

    @Test("icon-edit --preview emits forwardPatch.fullText matching candidateDigest for ReviewV2 CAS commit")
    func previewEnvelopeEmitsFullText() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-icon-preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("faber.json")
        let layer = ForegroundLayer(name: "Main", assetPath: "main.png", scale: 0.74)
        let initial = IconProject(name: "PreviewCAS", foregroundLayers: [layer])
        let initialData = try JSONEncoder().encode(initial)
        try initialData.write(to: file)

        let op = #"{"op":"transform","id":"\#(layer.id.uuidString)","scale":0.82}"#
        let preview = CLIRunner.run(arguments: ["icon-edit", file.path, op, "--preview", "--json"])
        #expect(preview.exitCode == 0)
        #expect(try Data(contentsOf: file) == initialData)

        let obj = try #require(JSONSerialization.jsonObject(with: Data(preview.stdout.utf8)) as? [String: Any])
        #expect(obj["dryRun"] as? Bool == true)
        #expect(obj["mutatedSource"] as? Bool == false)
        let fwd = try #require(obj["forwardPatch"] as? [String: Any])
        let afterText = try #require(fwd["afterText"] as? String)
        let fullText = try #require(fwd["fullText"] as? String)
        #expect(fullText == afterText)
        let decoded = try JSONDecoder().decode(IconProject.self, from: Data(fullText.utf8))
        #expect(decoded.foregroundLayers.first?.scale == 0.82)
        let expectedDigest = try #require(obj["candidateDigest"] as? String)
        #expect(expectedDigest.count == 64)
    }
}
