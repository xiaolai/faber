import CoreGraphics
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

    @Test("add-layer previews without mutating disk and writes Apple .icon bundle with collision handling")
    func addLayerAppleIconBundle() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-icon-addlayer-apple-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let bundleDir = dir.appendingPathComponent("AppIcon.icon", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleDir, withIntermediateDirectories: true)
        let manifestURL = bundleDir.appendingPathComponent("icon.json")
        let assetsDir = bundleDir.appendingPathComponent("Assets", isDirectory: true)

        let existingSVG = Data(##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100"><rect width="100" height="100" fill="#111"/></svg>"##.utf8)
        let badgeSVG1 = Data(##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100"><circle cx="50" cy="50" r="30" fill="#ff3b30"/></svg>"##.utf8)
        let badgeSVG2 = Data(##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100"><circle cx="50" cy="50" r="20" fill="#34c759"/></svg>"##.utf8)

        let initialManifest = AppleIconManifest(
            groups: [
                AppleIconGroup(
                    name: "Existing",
                    layers: [AppleIconLayer(name: "Existing", imageName: "existing.svg", glass: true)]
                ),
                AppleIconGroup(
                    name: "Background",
                    layers: [AppleIconLayer(name: "Background", imageName: "bg.svg", glass: false)]
                ),
            ]
        )
        let initialManifestData = try AppleIconBundleCodec.encodeManifest(initialManifest)
        try initialManifestData.write(to: manifestURL)

        let sourceDir = dir.appendingPathComponent("inputs", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        let badgeFile1 = sourceDir.appendingPathComponent("badge.svg")
        try badgeSVG1.write(to: badgeFile1)

        // 1. Preview mode must not create Assets/ or mutate icon.json.
        let op1 = #"{"op":"add-layer","assetPath":"\#(badgeFile1.path)","layerName":"Badge","scale":0.85,"offsetX":12,"offsetY":-8}"#
        let preview = CLIRunner.run(arguments: ["icon-edit", bundleDir.path, op1, "--preview", "--json"])
        #expect(preview.exitCode == 0)
        #expect(!FileManager.default.fileExists(atPath: assetsDir.path))
        #expect(try Data(contentsOf: manifestURL) == initialManifestData)
        let previewObj = try #require(JSONSerialization.jsonObject(with: Data(preview.stdout.utf8)) as? [String: Any])
        #expect(previewObj["dryRun"] as? Bool == true)
        #expect(previewObj["mutatedSource"] as? Bool == false)

        // Seed existing Assets/ for full bundle validation on --write.
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        try existingSVG.write(to: assetsDir.appendingPathComponent("existing.svg"))
        try existingSVG.write(to: assetsDir.appendingPathComponent("bg.svg"))

        // 2. --write copies SVG into Assets/ and inserts frontmost foreground group before Background.
        let write1 = CLIRunner.run(arguments: ["icon-edit", bundleDir.path, op1, "--write", "--json"])
        #expect(write1.exitCode == 0)
        #expect(try Data(contentsOf: assetsDir.appendingPathComponent("badge.svg")) == badgeSVG1)
        let bundleAfter1 = try AppleIconBundleCodec.read(from: bundleDir)
        #expect(bundleAfter1.manifest.groups.map(\.name) == ["Badge", "Existing", "Background"])
        #expect(bundleAfter1.manifest.groups[0].layers.first?.imageName == "badge.svg")
        #expect(bundleAfter1.manifest.groups[0].layers.first?.position?.scale == 0.85)
        #expect(bundleAfter1.manifest.groups[0].layers.first?.position?.translationInPoints == [12.0, -8.0])
        #expect(bundleAfter1.manifest.groups[0].shadow == AppleIconShadow(kind: .neutral, opacity: 0.32))

        // 3. Collision with different bytes gets -2 suffix and clamps destination before Background.
        let collidingDir = dir.appendingPathComponent("inputs2", isDirectory: true)
        try FileManager.default.createDirectory(at: collidingDir, withIntermediateDirectories: true)
        let badgeFile2 = collidingDir.appendingPathComponent("badge.svg")
        try badgeSVG2.write(to: badgeFile2)
        let op2 = #"{"op":"add-layer","assetPath":"\#(badgeFile2.path)","destination":99,"visible":false,"opacity":0.6}"#
        let write2 = CLIRunner.run(arguments: ["icon-edit", bundleDir.path, op2, "--write", "--json"])
        #expect(write2.exitCode == 0)
        #expect(try Data(contentsOf: assetsDir.appendingPathComponent("badge.svg")) == badgeSVG1)
        #expect(try Data(contentsOf: assetsDir.appendingPathComponent("badge-2.svg")) == badgeSVG2)
        let bundleAfter2 = try AppleIconBundleCodec.read(from: bundleDir)
        #expect(bundleAfter2.manifest.groups.map(\.name) == ["Badge", "Existing", "badge", "Background"])
        #expect(bundleAfter2.manifest.groups[2].layers.first?.imageName == "badge-2.svg")
        #expect(bundleAfter2.manifest.groups[2].layers.first?.opacity == 0.6)
        #expect(bundleAfter2.manifest.groups[2].hidden == true)

        // 4. Identical bytes reuse existing asset filename without overwriting or creating -3.
        let op3 = #"{"op":"add-layer","assetPath":"\#(badgeFile1.path)","layerName":"BadgeCopy"}"#
        let write3 = CLIRunner.run(arguments: ["icon-edit", bundleDir.path, op3, "--write", "--json"])
        #expect(write3.exitCode == 0)
        #expect(!FileManager.default.fileExists(atPath: assetsDir.appendingPathComponent("badge-3.svg").path))
        let bundleAfter3 = try AppleIconBundleCodec.read(from: bundleDir)
        #expect(bundleAfter3.manifest.groups[0].name == "BadgeCopy")
        #expect(bundleAfter3.manifest.groups[0].layers.first?.imageName == "badge.svg")
    }

    @Test("add-layer supports faber.json projects and rejects invalid inputs")
    func addLayerFaberProjectAndRejections() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-icon-addlayer-proj-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let projDir = dir.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: projDir, withIntermediateDirectories: true)
        let faberURL = projDir.appendingPathComponent("faber.json")
        let existingLayer = ForegroundLayer(name: "Base", assetPath: "base.svg")
        let initial = IconProject(name: "AddLayerProj", foregroundLayers: [existingLayer])
        try JSONEncoder().encode(initial).write(to: faberURL)

        let svgBytes = Data(#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100"><circle cx="50" cy="50" r="25"/></svg>"#.utf8)
        let srcSVG = dir.appendingPathComponent("spark.svg")
        try svgBytes.write(to: srcSVG)

        // Valid write on faber.json copies into Assets/ and inserts at index 0.
        let op = #"{"op":"add-layer","assetPath":"\#(srcSVG.path)","layerName":"Spark","scale":0.75,"rotationDegrees":15,"opacity":0.9}"#
        let writeRun = CLIRunner.run(arguments: ["icon-edit", faberURL.path, op, "--write", "--json"])
        #expect(writeRun.exitCode == 0)
        #expect(try Data(contentsOf: projDir.appendingPathComponent("Assets/spark.svg")) == svgBytes)
        let updated = try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: faberURL))
        #expect(updated.foregroundLayers.count == 2)
        #expect(updated.foregroundLayers[0].name == "Spark")
        #expect(updated.foregroundLayers[0].assetPath == "spark.svg")
        #expect(updated.foregroundLayers[0].scale == 0.75)
        #expect(updated.foregroundLayers[0].rotationDegrees == 15)
        #expect(updated.foregroundLayers[0].opacity == 0.9)
        #expect(updated.foregroundLayers[1] == existingLayer)
        #expect(updated.validate().isEmpty)

        // Error rejections: missing assetPath, non-existent file, symlink, unsupported ext, bad scale/opacity.
        let badText = dir.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: badText)
        let symlinkSVG = dir.appendingPathComponent("link.svg")
        try FileManager.default.createSymbolicLink(at: symlinkSVG, withDestinationURL: srcSVG)

        let invalidOps = [
            #"{"op":"add-layer"}"#,
            #"{"op":"add-layer","assetPath":"\#(dir.appendingPathComponent("missing.svg").path)"}"#,
            #"{"op":"add-layer","assetPath":"\#(symlinkSVG.path)"}"#,
            #"{"op":"add-layer","assetPath":"\#(badText.path)"}"#,
            #"{"op":"add-layer","assetPath":"\#(srcSVG.path)","scale":2.0}"#,
            #"{"op":"add-layer","assetPath":"\#(srcSVG.path)","scale":-0.1}"#,
            #"{"op":"add-layer","assetPath":"\#(srcSVG.path)","opacity":1.2}"#,
            #"{"op":"add-layer","assetPath":"\#(srcSVG.path)","opacity":-0.1}"#,
        ]
        for badOp in invalidOps {
            #expect(CLIRunner.run(arguments: ["icon-edit", faberURL.path, badOp, "--json"]).exitCode != 0)
        }
    }

    @Test("add-layer rejects non-square raster and non-zero rotationDegrees on Apple .icon")
    func addLayerAppleRejectsNonSquareRasterAndNonZeroRotation() throws {
        func makePNG(width: Int, height: Int) throws -> Data {
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let ctx = try #require(CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            ctx.setFillColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let image = try #require(ctx.makeImage())
            return try LayerNormalizer.pngData(from: image)
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-icon-addlayer-apple-checks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let bundleDir = dir.appendingPathComponent("AppIcon.icon", isDirectory: true)
        let assetsDir = bundleDir.appendingPathComponent("Assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        let manifestURL = bundleDir.appendingPathComponent("icon.json")
        let bgSVG = Data(#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100"><rect width="100" height="100"/></svg>"#.utf8)
        try bgSVG.write(to: assetsDir.appendingPathComponent("bg.svg"))
        let initialManifest = AppleIconManifest(
            groups: [AppleIconGroup(name: "Background", layers: [AppleIconLayer(name: "Background", imageName: "bg.svg", glass: false)])]
        )
        let initialBytes = try AppleIconBundleCodec.encodeManifest(initialManifest)
        try initialBytes.write(to: manifestURL)

        // Non-square PNG (256x128) is rejected upfront on both preview and write without mutating Assets/ or icon.json.
        let rectPNG = dir.appendingPathComponent("rect.png")
        try makePNG(width: 256, height: 128).write(to: rectPNG)
        let rectOp = #"{"op":"add-layer","assetPath":"\#(rectPNG.path)"}"#
        #expect(CLIRunner.run(arguments: ["icon-edit", bundleDir.path, rectOp, "--preview", "--json"]).exitCode != 0)
        #expect(CLIRunner.run(arguments: ["icon-edit", bundleDir.path, rectOp, "--write", "--json"]).exitCode != 0)
        #expect(!FileManager.default.fileExists(atPath: assetsDir.appendingPathComponent("rect.png").path))
        #expect(try Data(contentsOf: manifestURL) == initialBytes)

        // Non-zero rotationDegrees is rejected on Apple .icon without mutating Assets/ or icon.json.
        let squarePNG = dir.appendingPathComponent("square.png")
        try makePNG(width: 64, height: 64).write(to: squarePNG)
        let rotOp = #"{"op":"add-layer","assetPath":"\#(squarePNG.path)","rotationDegrees":15}"#
        #expect(CLIRunner.run(arguments: ["icon-edit", bundleDir.path, rotOp, "--write", "--json"]).exitCode != 0)
        #expect(!FileManager.default.fileExists(atPath: assetsDir.appendingPathComponent("square.png").path))
        #expect(try Data(contentsOf: manifestURL) == initialBytes)

        // Square PNG with rotationDegrees=0 succeeds and bundle validates cleanly.
        let okOp = #"{"op":"add-layer","assetPath":"\#(squarePNG.path)","rotationDegrees":0}"#
        let okRun = CLIRunner.run(arguments: ["icon-edit", bundleDir.path, okOp, "--write", "--json"])
        #expect(okRun.exitCode == 0)
        let bundle = try AppleIconBundleCodec.read(from: bundleDir)
        #expect(bundle.manifest.groups.map(\.name) == ["square", "Background"])
    }
}
