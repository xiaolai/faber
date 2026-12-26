import Foundation
import Testing
import FaberCore
import FaberProtocol
import FaberRuntime
@testable import FaberCLI
@testable import FaberPluginIconStudio

@Suite("Wave 1 CLI <-> MCP Parity & Icon Studio Engine")
struct Wave1ParityTests {
    // MARK: - 1. CLI catches up to MCP (inspect, act, audit)

    @Test("parseInspect supports all MCP inspect options and rejects invalid values")
    func parseInspectParity() throws {
        let cmd = try CLIParser.parse([
            "inspect", "--target", "mac", "--mode", "evidence",
            "--no-image", "--image-format", "webp", "--scale", "0.5",
            "--roi", "10,20,300,200", "--since-snapshot", "p7",
            "--cache-ttl-ms", "1500", "--json",
        ])
        guard case .inspect(let spec) = cmd else {
            Issue.record("Expected .inspect command")
            return
        }
        #expect(spec.target == "mac")
        #expect(spec.mode == "evidence")
        #expect(spec.includeImage == false)
        #expect(spec.imageFormat == "webp")
        #expect(spec.scale == 0.5)
        #expect(spec.roi == [10, 20, 300, 200])
        #expect(spec.sinceSnapshot == "p7")
        #expect(spec.cacheTtlMs == 1500)
        #expect(spec.json == true)

        let includeFlag = try CLIParser.parse(["inspect", "--target", "mac", "--include-image=false", "--mode=fast"])
        if case .inspect(let parsed) = includeFlag {
            #expect(parsed.includeImage == false)
            #expect(parsed.mode == "fast")
        } else {
            Issue.record("Expected .inspect command")
        }

        let includeBare = try CLIParser.parse(["inspect", "--target", "mac", "--include-image"])
        if case .inspect(let parsed) = includeBare {
            #expect(parsed.includeImage == true)
        } else {
            Issue.record("Expected .inspect command")
        }

        #expect(throws: CLIError.self) { try CLIParser.parse(["inspect", "--target", "mac", "--mode", "turbo"]) }
        #expect(throws: CLIError.self) { try CLIParser.parse(["inspect", "--target", "mac", "--image-format", "bmp"]) }
        #expect(throws: CLIError.self) { try CLIParser.parse(["inspect", "--target", "mac", "--scale", "2.5"]) }
        #expect(throws: CLIError.self) { try CLIParser.parse(["inspect", "--target", "mac", "--scale", "0.05"]) }
        #expect(throws: CLIError.self) { try CLIParser.parse(["inspect", "--target", "mac", "--roi", "1,2,0,10"]) }
        #expect(throws: CLIError.self) { try CLIParser.parse(["inspect", "--target", "mac", "--roi", "1,2,3"]) }
        #expect(throws: CLIError.self) { try CLIParser.parse(["inspect", "--target", "mac", "--roi", "0,,10,20,30"]) }
        #expect(throws: CLIError.self) { try CLIParser.parse(["inspect", "--target", "mac", "--cache-ttl-ms", "30001"]) }
    }

    @Test("parseAct supports batch steps, extract, return-only-final, stop-on-error, and mode")
    func parseActParity() throws {
        let cmd = try CLIParser.parse([
            "act", "--target", "web",
            "--steps", #"[{"op":"inspect"}]"#,
            "--no-return-only-final",
            "--extract", "route,snapshot,node:@e1",
            "--no-stop-on-error",
            "--mode", "evidence",
            "--json",
        ])
        guard case .act(let act) = cmd else {
            Issue.record("Expected .act command")
            return
        }
        #expect(act.target == "web")
        #expect(act.op == nil)
        #expect(act.steps == #"[{"op":"inspect"}]"#)
        #expect(act.returnOnlyFinal == false)
        #expect(act.extract == ["route", "snapshot", "node:@e1"])
        #expect(act.stopOnError == false)
        #expect(act.mode == "evidence")

        let jsonExtract = try CLIParser.parse([
            "act", "--target", "web", "--steps", #"[{"op":"wait"}]"#,
            "--extract", #"["route","refs"]"#,
            "--return-only-final=true", "--stop-on-error=false",
        ])
        if case .act(let parsed) = jsonExtract {
            #expect(parsed.extract == ["route", "refs"])
            #expect(parsed.returnOnlyFinal == true)
            #expect(parsed.stopOnError == false)
        } else {
            Issue.record("Expected .act command")
        }

        let singleMode = try CLIParser.parse(["act", "--target", "web", "tap", "--ref", "@e1", "--mode", "fast"])
        if case .act(let parsed) = singleMode {
            #expect(parsed.op == "tap")
            #expect(parsed.mode == "fast")
        } else {
            Issue.record("Expected .act command")
        }

        #expect(throws: CLIError.self) { try CLIParser.parse(["act", "--target", "web", "--steps", "[]", "tap"]) }
        #expect(throws: CLIError.self) { try CLIParser.parse(["act", "--target", "web", "--steps", "[]", "--ref", "@e1"]) }
        #expect(throws: CLIError.self) { try CLIParser.parse(["act", "--target", "web", "--steps", "[]", "--then-inspect"]) }
        #expect(throws: CLIError.self) { try CLIParser.parse(["act", "--target", "web", "--steps", "[]", "--timeout-ms", "1000"]) }
        #expect(throws: CLIError.self) { try CLIParser.parse(["act", "--target", "web", "tap", "--extract", "route"]) }
        #expect(throws: CLIError.self) { try CLIParser.parse(["act", "--target", "web", "tap", "--mode", "slow"]) }

        let spacedExtract = try CLIParser.parse([
            "act", "--target", "web", "--steps", #"[{"op":"wait"}]"#, "--extract", #"  ["route","snapshot"]"#,
        ])
        if case .act(let parsed) = spacedExtract {
            #expect(parsed.extract == ["route", "snapshot"])
        } else {
            Issue.record("Expected .act command")
        }

        let badJSON = CLIRunner.run(arguments: ["act", "--target", "web", "--steps", "{not-an-array}", "--json"])
        #expect(badJSON.exitCode == 2)
    }

    @Test("parseHIGAudit supports --mode fast|evidence and rejects invalid mode")
    func parseHIGAuditMode() throws {
        let fast = try CLIParser.parse(["audit", "--static", "--mode", "fast", "--path", ".", "--json"])
        if case .higAudit(let cmd) = fast {
            #expect(cmd.mode == "fast")
        } else {
            Issue.record("Expected .higAudit")
        }

        let evidence = try CLIParser.parse(["audit", "--static", "--mode=evidence", "--path", ".", "--json"])
        if case .higAudit(let cmd) = evidence {
            #expect(cmd.mode == "evidence")
        } else {
            Issue.record("Expected .higAudit")
        }

        #expect(throws: CLIError.self) {
            try CLIParser.parse(["audit", "--static", "--mode", "invalid", "--path", "."])
        }
    }

    // MARK: - 2. MCP catches up to CLI

    @Test("MCP builders forward fromLan, manifest, phone viewport, preview/expectedDigest, eras, observe, machines.path, and scan lan/ai")
    func mcpBuildersParity() throws {
        // target provision fromLan
        let prov = try MCPServer.buildTargetCommand([
            "op": "provision", "platform": "windows", "fromLan": "builder-mac", "dryRun": true,
        ])
        if case .target(.provision(_, _, _, let fromLan, let dryRun, _)) = prov {
            #expect(fromLan == "builder-mac")
            #expect(dryRun == true)
        } else {
            Issue.record("Expected target provision command")
        }

        // target set manifest
        let setCmd = try MCPServer.buildTargetCommand([
            "op": "set", "id": "web", "route": "inbox", "manifest": "/tmp/demo/faber.yaml",
        ])
        if case .target(.set(let id, _, let route, _, _, let manifest, _)) = setCmd {
            #expect(id == "web")
            #expect(route == "inbox")
            #expect(manifest == "/tmp/demo/faber.yaml")
        } else {
            Issue.record("Expected target set command")
        }

        // pins add phone viewport vs desktop viewport
        let phonePin = try MCPServer.buildPinsCommand([
            "op": "add", "device": "phone", "project": "p", "target": "ios", "platform": "ios", "screen": "home",
        ])
        if case .pins(.add(let add, _)) = phonePin {
            #expect(add.viewport == [390, 844])
        } else {
            Issue.record("Expected pins add command")
        }
        let desktopPin = try MCPServer.buildPinsCommand([
            "op": "add", "device": "desktop", "project": "p", "target": "mac", "platform": "macos", "screen": "home",
        ])
        if case .pins(.add(let add, _)) = desktopPin {
            #expect(add.viewport == [DevicePosture.desktop.defaultViewport.width, DevicePosture.desktop.defaultViewport.height])
        } else {
            Issue.record("Expected pins add command")
        }

        // icon edit preview & expectedDigest
        let iconEdit = try MCPServer.buildIconCommand([
            "op": "edit", "input": "/tmp/faber.json", "edit": "{}", "preview": true, "expectedDigest": "abc123",
        ])
        if case .iconEdit(let path, _, let write, let preview, let expected) = iconEdit {
            #expect(path == "/tmp/faber.json")
            #expect(write == false)
            #expect(preview == true)
            #expect(expected == "abc123")
        } else {
            Issue.record("Expected iconEdit command")
        }

        // hig eras
        let eras = try MCPServer.buildHIGCommand(["op": "eras", "manifest": "/tmp/faber.yaml"])
        if case .hig(.eras(let path, let json)) = eras {
            #expect(path == "/tmp/faber.yaml")
            #expect(json == true)
        } else {
            Issue.record("Expected hig eras command")
        }
        let erasCall = MCPServer.callTool(name: "faber_hig", arguments: ["op": "eras"])
        #expect(erasCall["isError"] as? Bool == false)

        // spec refresh observe
        let refresh = try MCPServer.buildSpecCommand([
            "op": "refresh", "observe": ["apple-hig=deadbeef", "m3=cafebabe"],
        ])
        if case .specRefresh(let cmd) = refresh {
            #expect(cmd.observe == ["apple-hig=deadbeef", "m3=cafebabe"])
        } else {
            Issue.record("Expected specRefresh command")
        }

        // onboard machines.path & scan lan/ai
        let mpath = try MCPServer.buildOnboardCommand(["op": "machines.path"])
        if case .machines(.path(let json)) = mpath {
            #expect(json == true)
        } else {
            Issue.record("Expected machines.path command")
        }
        let mpathCall = MCPServer.callTool(name: "faber_onboard", arguments: ["op": "machines.path"])
        #expect(mpathCall["isError"] as? Bool == false)

        let scan = try MCPServer.buildOnboardCommand(["op": "scan", "lan": false, "ai": false])
        if case .onboard(.scan(_, let lan, let ai, _)) = scan {
            #expect(lan == false)
            #expect(ai == false)
        } else {
            Issue.record("Expected onboard scan command")
        }

        // faber_audit no longer advertises dead timeoutMs field
        let defs = MCPToolRegistry.toolDefinitions()
        let auditDef = try #require(defs.first { ($0["name"] as? String) == "faber_audit" })
        let auditProps = try #require((auditDef["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])
        #expect(auditProps["timeoutMs"] == nil)

        // faber_onboard schema includes machines.path, lan, ai
        let onboardDef = try #require(defs.first { ($0["name"] as? String) == "faber_onboard" })
        let onboardProps = try #require((onboardDef["inputSchema"] as? [String: Any])?["properties"] as? [String: [String: Any]])
        let onboardOps = try #require(onboardProps["op"]?["enum"] as? [String])
        #expect(onboardOps.contains("machines.path"))
        #expect(onboardProps["lan"] != nil)
        #expect(onboardProps["ai"] != nil)

        // faber_hig schema includes eras and manifest
        let higDef = try #require(defs.first { ($0["name"] as? String) == "faber_hig" })
        let higProps = try #require((higDef["inputSchema"] as? [String: Any])?["properties"] as? [String: [String: Any]])
        let higOps = try #require(higProps["op"]?["enum"] as? [String])
        #expect(higOps.contains("eras"))
        #expect(higProps["manifest"] != nil)
    }

    @Test("faber_icon edit preview envelope and expectedDigest conflict check")
    func iconEditPreviewAndDigestViaMCP() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-w1-preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("faber.json")
        let layer = ForegroundLayer(name: "Mark", assetPath: "mark.png")
        let data = try JSONEncoder().encode(IconProject(name: "PreviewApp", foregroundLayers: [layer]))
        try data.write(to: file)

        let previewRes = MCPServer.callTool(name: "faber_icon", arguments: [
            "op": "edit",
            "input": file.path,
            "edit": #"{"op":"background","fillType":"preset","preset":"obsidian"}"#,
            "preview": true,
        ], includeStructuredContent: true)
        #expect(previewRes["isError"] as? Bool == false)
        let body = try #require(previewRes["structuredContent"] as? [String: Any])
        #expect(body["dryRun"] as? Bool == true)
        #expect(body["mutatedSource"] as? Bool == false)
        let baseDigest = try #require(body["baseDigest"] as? String)
        #expect(baseDigest.count == 64)

        let stale = MCPServer.callTool(name: "faber_icon", arguments: [
            "op": "edit",
            "input": file.path,
            "edit": #"{"op":"background","fillType":"preset","preset":"obsidian"}"#,
            "expectedDigest": String(repeating: "0", count: 64),
            "write": true,
        ])
        #expect(stale["isError"] as? Bool == true)

        let valid = MCPServer.callTool(name: "faber_icon", arguments: [
            "op": "edit",
            "input": file.path,
            "edit": #"{"op":"background","fillType":"preset","preset":"obsidian"}"#,
            "expectedDigest": baseDigest,
            "write": true,
        ])
        #expect(valid["isError"] as? Bool == false)
        let reloaded = try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: file))
        #expect(reloaded.background == .proceduralMaterial(.obsidian))

        // preview + write must fail closed without mutating source
        let conflict = MCPServer.callTool(name: "faber_icon", arguments: [
            "op": "edit",
            "input": file.path,
            "edit": #"{"op":"background","fillType":"preset","preset":"crisp-white"}"#,
            "preview": true,
            "write": true,
        ])
        #expect(conflict["isError"] as? Bool == true)
        #expect(try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: file)).background == .proceduralMaterial(.obsidian))
        #expect(CLIRunner.run(arguments: ["icon-edit", file.path, #"{"op":"background","fillType":"preset","preset":"crisp-white"}"#, "--preview", "--write", "--json"]).exitCode == 2)

        // explicitly empty expectedDigest must fail closed
        let emptyDigest = MCPServer.callTool(name: "faber_icon", arguments: [
            "op": "edit",
            "input": file.path,
            "edit": #"{"op":"background","fillType":"preset","preset":"crisp-white"}"#,
            "expectedDigest": "",
            "write": true,
        ])
        #expect(emptyDigest["isError"] as? Bool == true)
        #expect(try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: file)).background == .proceduralMaterial(.obsidian))

        // Apple .icon manifests reject UUID-based selection
        let iconJSON = dir.appendingPathComponent("icon.json")
        try #"{"fill":{"solid":"srgb:1,1,1,1"},"groups":[{"layers":[{"image-name":"a.png","name":"A"}]}]}"#.write(to: iconJSON, atomically: true, encoding: .utf8)
        let uuidOnIcon = CLIRunner.run(arguments: ["icon-edit", iconJSON.path, #"{"op":"delete","id":"\#(UUID().uuidString)"}"#, "--write", "--json"])
        #expect(uuidOnIcon.exitCode != 0)
        #expect(try String(contentsOf: iconJSON, encoding: .utf8).contains("a.png"))
    }

    // MARK: - 3. Icon Studio Edit Engine Parity & Shared Workspace Wiring

    @Test("icon-edit covers background fills, layer-state, platform-background, and tray-icon with validation")
    func iconEditExtendedOperations() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-w1-edit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("faber.json")
        let layer = ForegroundLayer(name: "Hero", assetPath: "hero.png", glass: true, specular: false)
        try JSONEncoder().encode(IconProject(name: "StudioApp", foregroundLayers: [layer])).write(to: file)

        func runEdit(_ json: String, write: Bool = true) -> CLIOutput {
            var args = ["icon-edit", file.path, json]
            if write { args.append("--write") }
            args.append("--json")
            return CLIRunner.run(arguments: args)
        }
        func load() throws -> IconProject {
            try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: file))
        }

        // Solid background
        #expect(runEdit(#"{"op":"background","fillType":"solid","color":{"red":0.2,"green":0.4,"blue":0.6}}"#).exitCode == 0)
        #expect(try load().background == .solid(SRGBColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1.0)))

        // Gradient background
        #expect(runEdit(#"{"op":"background","fillType":"gradient","startColor":{"red":0.1,"green":0.2,"blue":0.3},"endColor":{"red":0.7,"green":0.8,"blue":0.9},"angleDegrees":45,"gradientKind":"radial"}"#).exitCode == 0)
        if case .gradient(let grad) = try load().background {
            #expect(grad.angleDegrees == 45)
            #expect(grad.kind == .radial)
        } else {
            Issue.record("Expected gradient background")
        }

        // Material & dark appearance override + removal
        #expect(runEdit(#"{"op":"background","fillType":"material","preset":"emerald-glow","appearance":"dark"}"#).exitCode == 0)
        #expect(try load().appearanceBackgrounds[.dark] == .proceduralMaterial(.emeraldGlow))
        #expect(runEdit(#"{"op":"background","enabled":false,"appearance":"dark"}"#).exitCode == 0)
        #expect(try load().appearanceBackgrounds[.dark] == nil)

        // Invalid background inputs fail closed
        #expect(runEdit(#"{"op":"background","fillType":"solid","color":{"red":1.5,"green":0,"blue":0}}"#, write: false).exitCode != 0)
        #expect(runEdit(#"{"op":"background","fillType":"image","assetPath":"../escape.png"}"#, write: false).exitCode != 0)
        #expect(runEdit(#"{"op":"background","fillType":"rainbow"}"#, write: false).exitCode != 0)

        // Layer state: visibility, glass, specular, contactShadow
        let layerOp = #"{"op":"layer-state","id":"\#(layer.id.uuidString)","visible":false,"glass":false,"specular":true,"contactShadow":{"kind":"chromatic","opacity":0.45}}"#
        #expect(runEdit(layerOp).exitCode == 0)
        let editedLayer = try #require(try load().foregroundLayers.first)
        #expect(editedLayer.visible == false)
        #expect(editedLayer.glass == false)
        #expect(editedLayer.specular == true)
        #expect(editedLayer.contactShadow == ShadowSpec(kind: .chromatic, opacity: 0.45))

        // Platform-scoped layer-state is rejected instead of modifying all platforms
        #expect(runEdit(#"{"op":"layer-state","id":"\#(layer.id.uuidString)","platform":"windows","visible":false}"#, write: false).exitCode != 0)

        // IconSession.visible hides layers marked visible == false in faber.json
        let visibleProj = IconSession.visible(try load(), hiding: [])
        #expect(visibleProj.foregroundLayers.isEmpty)

        // Live autosave preserves layers with persisted visible == false (never drops them from faber.json)
        let autosaveDir = dir.appendingPathComponent("autosave-hidden", isDirectory: true)
        let hiddenPNGData = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        let loadedHidden = try load()
        let expectedDigest = try IconSession.prepareLiveDigest(project: loadedHidden, assets: ["hero.png": hiddenPNGData], hidden: [layer.id])
        try IconSession.save(project: loadedHidden, assets: ["hero.png": hiddenPNGData], hidden: [layer.id], recovery: false, exporting: false, to: autosaveDir)
        let diskDigest = try IconSession.bundleContentDigest(directory: autosaveDir, manifestName: "faber.json")
        #expect(expectedDigest == diskDigest)
        let savedAfterAutosave = try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: autosaveDir.appendingPathComponent("faber.json")))
        #expect(savedAfterAutosave.foregroundLayers.count == 1)
        #expect(savedAfterAutosave.foregroundLayers[0].visible == false)

        // IconExportWorkflow.export also excludes layers marked visible == false
        let hiddenPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        let outDir = dir.appendingPathComponent("export-hidden", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        _ = try IconExportWorkflow.export(
            project: try load(),
            assets: ["hero.png": hiddenPNG],
            targets: [.apple],
            to: outDir,
            requireCar: false
        )
        let exportedManifest = try String(contentsOf: outDir.appendingPathComponent("apple/AppIcon.icon/icon.json"), encoding: .utf8)
        #expect(!exportedManifest.contains("hero.png"))
        #expect(!FileManager.default.fileExists(atPath: outDir.appendingPathComponent("apple/AppIcon.icon/Assets/hero.png").path))

        // Hidden foreground named bg_editorial_paper.png must never collide with or leak into procedural background
        let collisionLayer = ForegroundLayer(name: "HiddenBG", assetPath: "bg_editorial_paper.png", visible: false)
        let collisionProject = IconProject(
            name: "CollisionTest",
            background: .proceduralMaterial(.editorialPaper),
            foregroundLayers: [collisionLayer]
        )
        let collisionDir = dir.appendingPathComponent("export-collision", isDirectory: true)
        try FileManager.default.createDirectory(at: collisionDir, withIntermediateDirectories: true)
        _ = try IconExportWorkflow.export(
            project: collisionProject,
            assets: ["bg_editorial_paper.png": hiddenPNG],
            targets: [.apple],
            to: collisionDir,
            requireCar: false
        )
        let exportedBG = try Data(contentsOf: collisionDir.appendingPathComponent("apple/AppIcon.icon/Assets/bg_editorial_paper.png"))
        #expect(exportedBG != hiddenPNG)

        // Restoring visible: true omits key from JSON
        #expect(runEdit(#"{"op":"layer-state","id":"\#(layer.id.uuidString)","visible":true}"#).exitCode == 0)
        let rawText = try String(contentsOf: file, encoding: .utf8)
        #expect(!rawText.contains("\"visible\""))

        // Platform background style override & reset
        #expect(runEdit(#"{"op":"platform-background","platform":"windows","backgroundStyle":"plated-background"}"#).exitCode == 0)
        #expect(try load().platformBackgroundStyles[.windows] == .platedBackground)
        #expect(runEdit(#"{"op":"platform-background","platform":"windows","backgroundStyle":"os-default"}"#).exitCode == 0)
        #expect(try load().platformBackgroundStyles[.windows] == nil)

        // Tray icon spec & reset
        #expect(runEdit(#"{"op":"tray-icon","scale":0.86,"alphaThreshold":0.22,"renderingMode":"full-color","opticalFit":"canvas-bounds","opticalWeightCompensation":false,"opticalCentering":false,"templateStyle":"contour","traySource":"custom","assetPath":"tray.png"}"#).exitCode == 0)
        let tray = try load().trayIcon
        #expect(tray.scale == 0.86)
        #expect(tray.alphaThreshold == 0.22)
        #expect(tray.renderingMode == .fullColor)
        #expect(tray.opticalFit == .canvasBounds)
        #expect(tray.opticalWeightCompensation == false)
        #expect(tray.opticalCentering == false)
        #expect(tray.templateStyle == .contour)
        #expect(tray.source == .customAsset(assetPath: "tray.png"))

        #expect(runEdit(#"{"op":"tray-icon","scale":1.5}"#, write: false).exitCode != 0)
        #expect(runEdit(#"{"op":"tray-icon","alphaThreshold":0.95}"#, write: false).exitCode != 0)
        #expect(runEdit(#"{"op":"tray-icon","traySource":"custom","assetPath":"../bad.png"}"#, write: false).exitCode != 0)

        #expect(runEdit(#"{"op":"tray-icon","resetTray":true}"#).exitCode == 0)
        #expect(try load().trayIcon.source == .autoFromForeground)
    }

    @Test("IconWorkspace routes Studio mutations through IconStudioEditEngine")
    @MainActor
    func workspaceUsesSharedEditEngine() throws {
        let layer = ForegroundLayer(name: "Emblem", assetPath: "emblem.png", glass: true, specular: false)
        let project = IconProject(name: "Shared", background: .solid(.crispWhiteBase), foregroundLayers: [layer])
        let ws = IconWorkspace(project: project, assets: ["emblem.png": Data([1, 2, 3])], neutral: .crispWhiteBase)

        ws.toggleLayerVisibility(layer.id)
        #expect(ws.project.foregroundLayers[0].visible == false)
        #expect(ws.hiddenLayerIDs.contains(layer.id))
        ws.toggleLayerVisibility(layer.id)
        #expect(ws.project.foregroundLayers[0].visible == nil)
        #expect(!ws.hiddenLayerIDs.contains(layer.id))

        ws.updateSelectedLayer {
            $0.glass = false
            $0.specular = true
            $0.contactShadow = ShadowSpec(kind: .neutral, opacity: 0.4)
        }
        #expect(ws.project.foregroundLayers[0].glass == false)
        #expect(ws.project.foregroundLayers[0].specular == true)
        #expect(ws.project.foregroundLayers[0].contactShadow.opacity == 0.4)

        ws.setBackgroundStyle(.platedBackground, for: .linux)
        #expect(ws.project.platformBackgroundStyles[.linux] == .platedBackground)
        ws.setBackgroundStyle(.osDefault, for: .linux)
        #expect(ws.project.platformBackgroundStyles[.linux] == nil)

        ws.updateTray { $0.renderingMode = .fullColor; $0.scale = 0.85 }
        #expect(ws.project.trayIcon.renderingMode == .fullColor)
        #expect(ws.project.trayIcon.scale == 0.85)
        ws.resetTray()
        #expect(ws.project.trayIcon.source == .autoFromForeground)
    }

    // MARK: - 4. Icon Discovery CLI & MCP Parity

    @Test("faber icon-discover and faber_icon(op='discover') share ProjectIconDiscovery")
    func iconDiscoverParity() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-w1-discover-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("assets"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100"><circle cx="50" cy="50" r="40"/></svg>"#.utf8)
        try svg.write(to: dir.appendingPathComponent("assets/app-icon.svg"))

        let cli = CLIRunner.run(arguments: ["icon-discover", dir.path, "--json"])
        #expect(cli.exitCode == 0)
        let cliReceipt = try JSONDecoder().decode(IconStudioCLI.IconDiscoveryReceipt.self, from: Data(cli.stdout.utf8))
        #expect(cliReceipt.ok == true)
        #expect(cliReceipt.count >= 1)
        #expect(cliReceipt.discoveredIcons.contains { $0.relativePath.contains("app-icon.svg") })

        let mcp = MCPServer.callTool(name: "faber_icon", arguments: ["op": "discover", "dir": dir.path], includeStructuredContent: true)
        #expect(mcp["isError"] as? Bool == false)
        let structured = try #require(mcp["structuredContent"] as? [String: Any])
        #expect((structured["count"] as? Int) == cliReceipt.count)

        let missing = CLIRunner.run(arguments: ["icon-discover", dir.appendingPathComponent("missing").path, "--json"])
        #expect(missing.exitCode != 0)
    }

    // MARK: - 5. Read-Only Permissions & Update Status Commands

    @Test("faber permissions status reports read-only TCC and bookmark state without prompting")
    func permissionsStatusReadOnly() throws {
        let suite = "com.lixiaolai.faber.tests.perms.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("faber-w1-perm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        struct StoredEntry: Encodable {
            let id: String
            let path: String
            let displayName: String
            let bookmarkData: Data
            let addedAt: Date
        }
        let bm = try folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let payload = try JSONEncoder().encode([
            StoredEntry(id: folder.path, path: folder.path, displayName: folder.lastPathComponent, bookmarkData: bm, addedAt: Date()),
        ])
        defaults.set(payload, forKey: HostStatusCommands.folderBookmarksStorageKey)

        let out = try HostStatusCommands.runPermissions(
            .status(json: true),
            userDefaults: defaults,
            accessibilityGranted: { true },
            screenRecordingGranted: { false }
        )
        #expect(out.exitCode == 0)
        let receipt = try JSONDecoder().decode(PermissionsStatusReceipt.self, from: Data(out.stdout.utf8))
        #expect(receipt.readOnly == true)
        #expect(receipt.prompted == false)
        #expect(receipt.accessibility == "granted")
        #expect(receipt.screenRecording == "notGranted")
        #expect(receipt.bookmarks.count == 1)
        #expect(receipt.bookmarks[0].isReadable == true)

        let parsed = try CLIParser.parse(["permissions", "status", "--json"])
        #expect(parsed == .permissions(.status(json: true)))
        #expect(throws: CLIError.self) { try CLIParser.parse(["permissions", "request"]) }

        // Exposed through faber_status MCP tool (not allowlisted CLI-only)
        #expect(!MCPToolRegistry.cliOnlyAllowlist.contains("permissions"))
        let mcpPerms = MCPServer.callTool(name: "faber_status", arguments: ["op": "permissions"])
        #expect(mcpPerms["isError"] as? Bool == false)
    }

    @Test("faber update status reports version, profile, appcast, and preserves error log read-only")
    func updateStatusReadOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-w1-upd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let errFile = dir.appendingPathComponent(FaberUpdateVerifier.lastUpdateErrorFilename)
        try "Checksum mismatch during last update\n".write(to: errFile, atomically: true, encoding: .utf8)

        let out = try HostStatusCommands.runUpdate(
            .status(json: true),
            profile: .stable,
            versionIdentity: FaberVersionIdentity(version: "9.9.9", build: 42),
            bundleInfo: ["SUFeedURL": "https://example.invalid/appcast.xml"],
            failureLogURL: errFile
        )
        #expect(out.exitCode == 0)
        let receipt = try JSONDecoder().decode(UpdateStatusReceipt.self, from: Data(out.stdout.utf8))
        #expect(receipt.readOnly == true)
        #expect(receipt.version == "9.9.9")
        #expect(receipt.build == 42)
        #expect(receipt.channel == "stable")
        #expect(receipt.selfUpdateEnabled == true)
        #expect(receipt.appcastURL == "https://example.invalid/appcast.xml")
        #expect(receipt.appcastSource == "bundle")
        #expect(receipt.lastUpdateError == "Checksum mismatch during last update")
        // Read-only guarantee: error file must still exist.
        #expect(FileManager.default.fileExists(atPath: errFile.path))

        // Reads enclosing app bundle Info.plist when bundle ID matches
        let appDir = dir.appendingPathComponent("Fake.app/Contents/Helpers", isDirectory: true)
        try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": FaberRuntimeProfile.stable.bundleIdentifier,
            "CFBundleShortVersionString": "1.2.3",
            "CFBundleVersion": "20",
            "SUFeedURL": "https://example.invalid/feed.xml",
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: dir.appendingPathComponent("Fake.app/Contents/Info.plist"))
        let resolved = HostStatusCommands.resolveInstalledAppBundleInfo(
            profile: .stable,
            executableURL: appDir.appendingPathComponent("faber"),
            applicationsDirectory: dir.appendingPathComponent("NoApps")
        )
        #expect(resolved.source == "app-bundle")
        let fromBundle = HostStatusCommands.buildUpdateReceipt(
            profile: .stable,
            bundleInfo: resolved.info,
            metadataSource: resolved.source,
            failureLogURL: errFile
        )
        #expect(fromBundle.version == "1.2.3")
        #expect(fromBundle.build == 20)
        #expect(fromBundle.appcastSource == "bundle")
        #expect(fromBundle.metadataSource == "app-bundle")

        let parsed = try CLIParser.parse(["update", "status", "--json"])
        #expect(parsed == .update(.status(json: true)))
        #expect(throws: CLIError.self) { try CLIParser.parse(["update", "install"]) }

        // Exposed through faber_status MCP tool (not allowlisted CLI-only)
        #expect(!MCPToolRegistry.cliOnlyAllowlist.contains("update"))
        let mcpUpdate = MCPServer.callTool(name: "faber_status", arguments: ["op": "update"])
        #expect(mcpUpdate["isError"] as? Bool == false)
    }
}
