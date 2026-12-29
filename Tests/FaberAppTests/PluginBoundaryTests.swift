import CoreGraphics
import FaberPluginConformance
import FaberPluginHostUI
@testable import FaberIconCore
@testable import FaberPluginIconStudio
@testable import FaberPluginUICraft
import FaberProtocol
@testable import FaberStageCore
@testable import FaberStageUI
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite("Faber Plugin Wave 1 & 2 Architecture Boundary Tests")
struct PluginBoundaryTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static func swiftFiles(under relativeDir: String) -> [URL] {
        let dir = repoRoot.appendingPathComponent(relativeDir)
        guard let enumerator = FileManager.default.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var results: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            results.append(url)
        }
        return results.sorted { $0.path < $1.path }
    }

    private static func codeLines(_ source: String) -> [String] {
        source.components(separatedBy: .newlines).filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return !trimmed.hasPrefix("//") && !trimmed.hasPrefix("/*") && !trimmed.hasPrefix("*")
        }
    }

    @Test("FaberApp shell holds zero direct plugin imports or concrete Icon Studio / LiveWall / UICraft symbols")
    func faberAppShellIsolatesAllPlugins() throws {
        let appFiles = Self.swiftFiles(under: "Sources/FaberApp")
        #expect(!appFiles.isEmpty)

        let forbiddenPatterns: [(label: String, pattern: String)] = [
            // Icon Studio (#1)
            ("import FaberPluginIconStudio", #"\bimport\s+FaberPluginIconStudio\b"#),
            ("StudioViewModel", #"\bStudioViewModel\b"#),
            ("SidebarView(", #"\bSidebarView\s*\("#),
            ("InspectorView(", #"\bInspectorView\s*\("#),
            ("CenterStageView(", #"\bCenterStageView\s*\("#),
            ("ContextNavigatorBar", #"\bContextNavigatorBar\b"#),
            ("ExportSheetView", #"\bExportSheetView\b"#),
            ("StudioDialogsModifier", #"\bStudioDialogsModifier\b"#),
            ("StarterArtwork", #"\bStarterArtwork\b"#),
            ("IconFixturePolicy", #"\bIconFixturePolicy\b"#),
            ("IconProject", #"\bIconProject\b"#),
            ("IconWorkspace", #"\bIconWorkspace\b"#),
            ("OpticalCraftAuditor", #"\bOpticalCraftAuditor\b"#),
            // Conformance (#2a)
            ("import FaberPluginConformance", #"\bimport\s+FaberPluginConformance\b"#),
            ("ConformancePlugin", #"\bConformancePlugin\b"#),
            ("ScarPromoterService", #"\bScarPromoterService\b"#),
            // UI-Craft / LiveWall / Workbench (#2b)
            ("import FaberPluginUICraft", #"\bimport\s+FaberPluginUICraft\b"#),
            ("LiveWallView", #"\bLiveWallView\b"#),
            ("LiveWallViewModel", #"\bLiveWallViewModel\b"#),
            ("MediaSocketFrameView", #"\bMediaSocketFrameView\b"#),
            ("AppDaemonBridge", #"\bAppDaemonBridge\b"#),
            ("BrowserParityViewModel", #"\bBrowserParityViewModel\b"#),
            ("ScreenSharingSheet", #"\bScreenSharingSheet\b"#),
            ("FocusStageView", #"\bFocusStageView\b"#),
            ("CompareStageView", #"\bCompareStageView\b"#),
            ("ReviewStageView", #"\bReviewStageView\b"#),
            ("FaberWorkbenchSidebarView", #"\bFaberWorkbenchSidebarView\b"#),
            ("FaberWorkbenchStageView", #"\bFaberWorkbenchStageView\b"#),
            ("WorkbenchViewModel", #"\bWorkbenchViewModel\b"#),
            // Stage Mocks (#2973)
            ("import FaberStage", #"\bimport\s+FaberStage(?:Core|Renderer|UI)?\b"#),
            ("StageStudioPluginUI", #"\bStageStudioPluginUI\b"#),
            ("StageStudioPlugin", #"\bStageStudioPlugin\b"#),
            ("StageStudioViewModel", #"\bStageStudioViewModel\b"#),
        ]

        var iconImporters: [String] = []
        var conformanceImporters: [String] = []
        var uiCraftImporters: [String] = []
        var stageImporters: [String] = []
        var violations: [String] = []

        for file in appFiles {
            let rel = file.path.replacingOccurrences(of: Self.repoRoot.path + "/", with: "")
            let source = try String(contentsOf: file, encoding: .utf8)
            let active = Self.codeLines(source).joined(separator: "\n")

            if active.range(of: #"\bimport\s+FaberPluginIconStudio\b"#, options: .regularExpression) != nil {
                iconImporters.append(rel)
            }
            if active.range(of: #"\bimport\s+FaberPluginConformance\b"#, options: .regularExpression) != nil {
                conformanceImporters.append(rel)
            }
            if active.range(of: #"\bimport\s+FaberPluginUICraft\b"#, options: .regularExpression) != nil {
                uiCraftImporters.append(rel)
            }
            if active.range(of: #"\bimport\s+FaberStage(?:Core|Renderer|UI)?\b"#, options: .regularExpression) != nil {
                stageImporters.append(rel)
            }
            guard rel != "Sources/FaberApp/PluginBootstrap.swift" else {
                continue
            }
            for (label, pattern) in forbiddenPatterns where active.range(of: pattern, options: .regularExpression) != nil {
                violations.append("\(rel) contains forbidden plugin symbol '\(label)'")
            }
        }

        #expect(iconImporters == ["Sources/FaberApp/PluginBootstrap.swift"])
        #expect(conformanceImporters == ["Sources/FaberApp/PluginBootstrap.swift"])
        #expect(uiCraftImporters == ["Sources/FaberApp/PluginBootstrap.swift"])
        #expect(stageImporters == ["Sources/FaberApp/PluginBootstrap.swift"])
        #expect(violations.isEmpty, Comment(rawValue: violations.joined(separator: "\n")))
    }

    @Test("FaberPluginIconStudio stays isolated from daemon, SQLite ledger, runtime, conformance, and UI-Craft")
    func iconStudioPluginIsIsolated() throws {
        let pluginFiles = Self.swiftFiles(under: "Sources/FaberPluginIconStudio")
        #expect(!pluginFiles.isEmpty)

        let forbidden = [
            "import FaberDaemonCore",
            "import FaberRuntime",
            "import FaberConformance",
            "import FaberPluginConformance",
            "import FaberPluginUICraft",
            "import SQLite3",
            "SQLiteLedger",
            "sqlite3_",
        ]
        var violations: [String] = []
        for file in pluginFiles {
            let rel = file.path.replacingOccurrences(of: Self.repoRoot.path + "/", with: "")
            let active = Self.codeLines(try String(contentsOf: file, encoding: .utf8)).joined(separator: "\n")
            for token in forbidden where active.contains(token) {
                violations.append("\(rel) references forbidden dependency '\(token)'")
            }
        }
        #expect(violations.isEmpty, Comment(rawValue: violations.joined(separator: "\n")))
    }

    @Test("FaberPluginConformance (#2a) is strictly VM-free with zero LiveWall, QEMU, RFB, VM, or SQLite imports")
    func conformancePluginIsVMFree() throws {
        let pluginFiles = Self.swiftFiles(under: "Sources/FaberPluginConformance")
        #expect(!pluginFiles.isEmpty)

        let forbiddenTokens = [
            "import FaberRuntime",
            "import FaberDaemonCore",
            "import FaberPluginIconStudio",
            "import FaberPluginUICraft",
            "import FaberShm",
            "import Virtualization",
            "import SQLite3",
            "SQLiteLedger",
            "sqlite3_",
            "LiveWall",
            "MediaSocketFrameView",
            "AppDaemonBridge",
            "QEMU",
            "QMPCheckpoint",
            "RealMachineRFB",
            "RFB",
            "TartBackend",
            "LimaBackend",
        ]
        var violations: [String] = []
        for file in pluginFiles {
            let rel = file.path.replacingOccurrences(of: Self.repoRoot.path + "/", with: "")
            let active = Self.codeLines(try String(contentsOf: file, encoding: .utf8)).joined(separator: "\n")
            for token in forbiddenTokens where active.contains(token) {
                violations.append("\(rel) violates VM-free boundary with '\(token)'")
            }
        }
        #expect(violations.isEmpty, Comment(rawValue: violations.joined(separator: "\n")))
    }

    @Test("FaberPluginUICraft (#2b) stays isolated from Icon Studio and SQLiteLedger")
    func uiCraftPluginIsIsolated() throws {
        let pluginFiles = Self.swiftFiles(under: "Sources/FaberPluginUICraft")
        #expect(!pluginFiles.isEmpty)

        let forbidden = [
            "import FaberPluginIconStudio",
            "import FaberPluginConformance",
            "import FaberStage",
            "import SQLite3",
            "SQLiteLedger",
            "sqlite3_",
        ]
        var violations: [String] = []
        for file in pluginFiles {
            let rel = file.path.replacingOccurrences(of: Self.repoRoot.path + "/", with: "")
            let active = Self.codeLines(try String(contentsOf: file, encoding: .utf8)).joined(separator: "\n")
            for token in forbidden where active.contains(token) {
                violations.append("\(rel) references forbidden dependency '\(token)'")
            }
        }
        #expect(violations.isEmpty, Comment(rawValue: violations.joined(separator: "\n")))
    }

    @Test("FaberWorkbenchView no longer contains dead App Icon ContentUnavailableView stub")
    func workbenchRemovesDeadAppIconStub() throws {
        let url = Self.repoRoot.appendingPathComponent("Sources/FaberPluginUICraft/Workbench/FaberWorkbenchView.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        #expect(!source.contains("ContentUnavailableView(\n                        \"App Icon\""))
        #expect(!source.contains("studioViewModel:"))
    }

    @Test("UniversalReviewView uses singular label for 1 artifact and 1 blade")
    func universalReviewSingularPluralCopy() throws {
        let dir = Self.repoRoot.appendingPathComponent("Sources/FaberApp/Workbench")
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("UniversalReview") && $0.pathExtension == "swift" }
        let source = try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        #expect(source.contains(#"model.packets.count == 1 ? "artifact" : "artifacts""#))
        #expect(source.contains(#"model.blades.count == 1 ? "blade" : "blades""#))
    }

    @Test("IconStudioPluginUI mounts cleanly through FaberPluginUIRegistry and supports dry-run edits")
    @MainActor
    func pluginMountsAndExecutesDryRunEdit() async throws {
        let uiRegistry = FaberPluginUIRegistry()
        let iconUI = IconStudioPluginUI(fixtureMode: true)
        uiRegistry.register(iconUI)

        let mounted = try #require(uiRegistry.plugin(forLensID: "icon"))
        #expect(mounted.plugin.id == "faber.icon-asset")
        #expect(mounted.plugin.manifest.uiTier == .tier2Native)
        #expect(mounted.plugin.anchorSchemes == [.asset])
        #expect(mounted.plugin.inspectorSchema?.sections.count == 2)
        #expect(mounted.plugin.actions.count >= 5)
        #expect(!mounted.plugin.cliCommands.isEmpty)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-plugin-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let iconJSON = tmpDir.appendingPathComponent("icon.json")
        let original = """
        {
          "fill": { "solid": "srgb:1.00000,1.00000,1.00000,1.00000" },
          "groups": [
            {
              "name": "foreground",
              "layers": [
                {
                  "name": "fg",
                  "image-name": "fg.png",
                  "glass": false,
                  "position": { "scale": 0.72, "translation-in-points": [0, 0] }
                }
              ],
              "specular": false,
              "shadow": { "kind": "none", "opacity": 0.0 },
              "translucency": { "enabled": false, "value": 0.0 }
            }
          ],
          "supported-platforms": { "circles": ["watchOS"], "squares": "shared" }
        }
        """
        try Data(original.utf8).write(to: iconJSON)

        let match = mounted.plugin.match(path: iconJSON)
        #expect(match.matches)
        #expect(match.mediaType == "application/vnd.apple.icon")

        let receipt = try await mounted.plugin.executeAction(
            "icon.set-scale",
            params: ["layerName": .string("fg"), "value": .number(0.84)],
            context: FaberPluginActionContext(sourceURL: iconJSON, dryRun: true, writeInPlace: false)
        )
        #expect(receipt.ok)
        #expect(receipt.patch?.dryRun == true)
        #expect(receipt.patch?.baseDigest != receipt.patch?.candidateDigest)
        #expect(try String(contentsOf: iconJSON, encoding: .utf8) == original)

        let spoofPNG = tmpDir.appendingPathComponent("evil.png")
        try Data("not a png at all".utf8).write(to: spoofPNG)
        #expect(!mounted.plugin.match(path: spoofPNG).matches)
        let insp = try await mounted.plugin.inspect(request: .init(sourceURL: spoofPNG))
        #expect(insp.status == .fail)
    }

    @Test("ConformancePlugin (#2a) and UICraftPlugin (#2b) mount cleanly and reject invalid inputs")
    @MainActor
    func conformanceAndUICraftPluginsMountCleanly() async throws {
        let conformance = ConformancePlugin()
        #expect(conformance.id == "faber.conformance")
        #expect(conformance.manifest.uiTier == .tier0IR)
        #expect(!conformance.cliCommands.isEmpty)

        let uiRegistry = FaberPluginUIRegistry()
        let uiCraft = UICraftPluginUI()
        uiRegistry.register(uiCraft)
        let mounted = try #require(uiRegistry.plugin(forLensID: "focus"))
        #expect(mounted.plugin.id == "faber.ui-visual")
        #expect(mounted.plugin.manifest.uiTier == .tier2Native)
        #expect(mounted.plugin.anchorSchemes == [.ui])

        // Reject polyglot PNG+PDF fail-closed.
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-uicraft-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let poly = tmpDir.appendingPathComponent("poly.png")
        let polyBytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D]
            + Array("IHDR".utf8)
            + [0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x10]
            + Array("%PDF-1.7".utf8)
        try Data(polyBytes).write(to: poly)
        #expect(!mounted.plugin.match(path: poly).matches)
    }

    @Test("conformance/blades/icon_asset/blade.json matches IconStudioPlugin manifest metadata")
    func bladeManifestMatchesIconPluginManifest() throws {
        let url = Self.repoRoot.appendingPathComponent("conformance/blades/icon_asset/blade.json")
        let data = try Data(contentsOf: url)
        let decoded = try JSONDecoder().decode(BladeManifestV1.self, from: data)
        #expect(decoded.id == IconStudioPlugin.pluginID)
        #expect(decoded.uiTier == .tier2Native)
        #expect(decoded.inspectorSchema == IconStudioPlugin.canonicalManifest.inspectorSchema)
        #expect(decoded.actions == IconStudioPlugin.canonicalManifest.actions)
    }

    @Test("conformance/blades/ui_visual/blade.json matches UICraftPlugin manifest metadata")
    func bladeManifestMatchesUICraftPluginManifest() throws {
        let url = Self.repoRoot.appendingPathComponent("conformance/blades/ui_visual/blade.json")
        let data = try Data(contentsOf: url)
        let decoded = try JSONDecoder().decode(BladeManifestV1.self, from: data)
        #expect(decoded.id == UICraftPlugin.pluginID)
        #expect(decoded.uiTier == .tier0IR)
        #expect(decoded.inspectorSchema == UICraftPlugin.canonicalManifest.inspectorSchema)
        #expect(decoded.actions == UICraftPlugin.canonicalManifest.actions)
    }

    @Test("P0-6: ConformancePlugin transport kind is schema-valid and IconStudioPlugin rejects polyglot PNG via magic gate")
    func conformanceTransportAndIconMagicGate() throws {
        #expect(["builtin", "stdio-jsonrpc"].contains(ConformancePlugin.canonicalManifest.transport.kind))

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-p0-6-icon-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let poly = tmpDir.appendingPathComponent("poly.png")
        let polyBytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D]
            + Array("IHDR".utf8)
            + [0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x10]
            + Array("%PDF-1.7".utf8)
        try Data(polyBytes).write(to: poly)
        #expect(!IconStudioPlugin().match(path: poly).matches)

        let elf = tmpDir.appendingPathComponent("elf.png")
        try Data([0x7F, 0x45, 0x4C, 0x46, 0x02, 0x01, 0x01, 0x00]).write(to: elf)
        #expect(!IconStudioPlugin().match(path: elf).matches)
    }

    @Test("P0-7: ui.diff computes real pixel/SSIM diff instead of delegating to ui.inspect")
    func uiDiffComputesRealPixelAndSSIMDiff() async throws {
        func writeSolidPNG(_ url: URL, r: UInt8, g: UInt8, b: UInt8) throws {
            let width = 32
            let height = 32
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            for i in stride(from: 0, to: pixels.count, by: 4) {
                pixels[i] = r; pixels[i + 1] = g; pixels[i + 2] = b; pixels[i + 3] = 255
            }
            let cs = CGColorSpaceCreateDeviceRGB()
            let ctx = try #require(CGContext(
                data: &pixels, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            let img = try #require(ctx.makeImage())
            let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(dest, img, nil)
            #expect(CGImageDestinationFinalize(dest))
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-p0-7-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let before = tmpDir.appendingPathComponent("before.png")
        let same = tmpDir.appendingPathComponent("same.png")
        let diff = tmpDir.appendingPathComponent("diff.png")
        try writeSolidPNG(before, r: 20, g: 40, b: 200)
        try writeSolidPNG(same, r: 20, g: 40, b: 200)
        try writeSolidPNG(diff, r: 240, g: 30, b: 30)

        let plugin = UICraftPlugin()
        let missingBase = try await plugin.executeAction(
            "ui.diff", params: [:], context: .init(sourceURL: same)
        )
        #expect(!missingBase.ok)
        #expect(missingBase.code == "invalidRequest")

        let sameRes = try await plugin.executeAction(
            "ui.diff", params: ["baselinePath": .string(before.path)], context: .init(sourceURL: same)
        )
        #expect(sameRes.ok)
        #expect(sameRes.message.contains("pixelDiff=0.0000%"))
        #expect(sameRes.message.contains("ssim=1.0000"))

        let diffRes = try await plugin.executeAction(
            "ui.diff", params: ["baselinePath": .string(before.path)], context: .init(sourceURL: diff)
        )
        #expect(!diffRes.ok)
        #expect(diffRes.code == "uiDiffFailed")
        #expect(diffRes.message.contains("ssim="))
    }

    @Test("FaberStageCore, FaberStageRenderer, and FaberStageUI stay isolated from WorkbenchViewModel, sibling plugins, daemon, and SQLiteLedger")
    func stagePluginIsIsolated() throws {
        let coreFiles = Self.swiftFiles(under: "Sources/FaberStageCore")
        let rendererFiles = Self.swiftFiles(under: "Sources/FaberStageRenderer")
        let uiFiles = Self.swiftFiles(under: "Sources/FaberStageUI")
        #expect(!coreFiles.isEmpty)
        #expect(!rendererFiles.isEmpty)
        #expect(!uiFiles.isEmpty)
        let pluginFiles = coreFiles + rendererFiles + uiFiles

        let forbidden = [
            "import FaberDaemonCore",
            "import FaberRuntime",
            "import FaberPluginIconStudio",
            "import FaberPluginConformance",
            "import FaberPluginUICraft",
            "import SQLite3",
            "WorkbenchViewModel",
            "SQLiteLedger",
            "sqlite3_",
        ]
        var violations: [String] = []
        for file in pluginFiles {
            let rel = file.path.replacingOccurrences(of: Self.repoRoot.path + "/", with: "")
            let active = Self.codeLines(try String(contentsOf: file, encoding: .utf8)).joined(separator: "\n")
            for token in forbidden where active.contains(token) {
                violations.append("\(rel) references forbidden dependency '\(token)'")
            }
        }
        #expect(violations.isEmpty, Comment(rawValue: violations.joined(separator: "\n")))
    }

    @Test("StageStudioPluginUI mounts via FaberPluginUIRegistry, matches blade.json, and runs dry-run export")
    @MainActor
    func stageStudioPluginMountsAndMatchesBladeManifest() async throws {
        let bladeURL = Self.repoRoot.appendingPathComponent("conformance/blades/stage_mock/blade.json")
        let decoded = try JSONDecoder().decode(BladeManifestV1.self, from: Data(contentsOf: bladeURL))
        #expect(decoded.id == StageStudioPlugin.pluginID)
        #expect(decoded.uiTier == .tier2Native)
        #expect(decoded.inspectorSchema == StageStudioPlugin.canonicalManifest.inspectorSchema)
        #expect(decoded.actions == StageStudioPlugin.canonicalManifest.actions)

        let uiRegistry = FaberPluginUIRegistry()
        let stageUI = StageStudioPluginUI()
        uiRegistry.register(stageUI)
        let mounted = try #require(uiRegistry.plugin(forLensID: "stage"))
        #expect(mounted.plugin.id == "faber.stage-mock")
        #expect(mounted.plugin.anchorSchemes == [.ui])

        let demoPath = Self.repoRoot.appendingPathComponent("examples/stage-demos/faber-health-studio.mock.json")
        let original = try String(contentsOf: demoPath, encoding: .utf8)
        #expect(mounted.plugin.match(path: demoPath).matches)
        let inspect = try await mounted.plugin.inspect(request: .init(sourceURL: demoPath))
        #expect(inspect.status == .pass)

        let exportReceipt = try await mounted.plugin.executeAction(
            "stage.export",
            params: ["variant": .string("B"), "locale": .string("zh")],
            context: FaberPluginActionContext(sourceURL: demoPath, dryRun: true, writeInPlace: false)
        )
        #expect(exportReceipt.ok)
        #expect(exportReceipt.patch?.dryRun == true)
        #expect(try String(contentsOf: demoPath, encoding: .utf8) == original)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-stage-blade-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let spoofHTML = tmpDir.appendingPathComponent("evil.json")
        try Data("<html>stage.mock.v1</html>".utf8).write(to: spoofHTML)
        #expect(!mounted.plugin.match(path: spoofHTML).matches)
    }
}
