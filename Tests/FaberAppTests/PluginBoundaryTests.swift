import FaberPluginHostUI
@testable import FaberPluginIconStudio
import FaberProtocol
import Foundation
import Testing

@Suite("Faber Plugin Wave 1 Architecture Boundary & IconStudio Plugin Tests")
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

    @Test("FaberApp shell holds zero direct Icon Studio imports or concrete UI symbols")
    func faberAppShellIsolatesIconStudio() throws {
        let appFiles = Self.swiftFiles(under: "Sources/FaberApp")
        #expect(!appFiles.isEmpty)

        let forbiddenPatterns: [(label: String, pattern: String)] = [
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
        ]

        var pluginImporters: [String] = []
        var violations: [String] = []

        for file in appFiles {
            let rel = file.path.replacingOccurrences(of: Self.repoRoot.path + "/", with: "")
            let source = try String(contentsOf: file, encoding: .utf8)
            let active = Self.codeLines(source).joined(separator: "\n")

            if active.range(of: #"\bimport\s+FaberPluginIconStudio\b"#, options: .regularExpression) != nil {
                pluginImporters.append(rel)
            }
            guard rel != "Sources/FaberApp/PluginBootstrap.swift" else {
                continue
            }
            for (label, pattern) in forbiddenPatterns where active.range(of: pattern, options: .regularExpression) != nil {
                violations.append("\(rel) contains forbidden Icon Studio symbol '\(label)'")
            }
        }

        #expect(pluginImporters == ["Sources/FaberApp/PluginBootstrap.swift"])
        #expect(violations.isEmpty, Comment(rawValue: violations.joined(separator: "\n")))
    }

    @Test("FaberPluginIconStudio stays isolated from daemon, SQLite ledger, runtime, and conformance")
    func iconStudioPluginIsIsolated() throws {
        let pluginFiles = Self.swiftFiles(under: "Sources/FaberPluginIconStudio")
        #expect(!pluginFiles.isEmpty)

        let forbidden = [
            "import FaberDaemonCore",
            "import FaberRuntime",
            "import FaberConformance",
            "import SQLite3",
            "SQLiteLedger",
            "sqlite3_",
        ]
        var violations: [String] = []
        for file in pluginFiles {
            let rel = file.path.replacingOccurrences(of: Self.repoRoot.path + "/", with: "")
            let active = Self.codeLines(try String(contentsOf: file, encoding: .utf8)).joined(separator: "\n")
            for token in forbidden where active.contains(token) {
                violations.append("\(rel) references forbidden host/sibling dependency '\(token)'")
            }
        }
        #expect(violations.isEmpty, Comment(rawValue: violations.joined(separator: "\n")))
    }

    @Test("FaberWorkbenchView no longer contains dead App Icon ContentUnavailableView stub")
    func workbenchRemovesDeadAppIconStub() throws {
        let url = Self.repoRoot.appendingPathComponent("Sources/FaberApp/Workbench/FaberWorkbenchView.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        #expect(!source.contains("ContentUnavailableView(\n                        \"App Icon\""))
        #expect(!source.contains("studioViewModel:"))
    }

    @Test("UniversalReviewView uses singular label for 1 artifact and 1 blade")
    func universalReviewSingularPluralCopy() throws {
        let url = Self.repoRoot.appendingPathComponent("Sources/FaberApp/Workbench/UniversalReviewView.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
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
        #expect((mounted.plugin.actions).count >= 5)
        #expect(!mounted.plugin.cliCommands.isEmpty)

        // Verify dry-run action routes through real IconStudioEditEngine with zero disk mutation.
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
        // Confirm zero silent mutation on disk!
        #expect(try String(contentsOf: iconJSON, encoding: .utf8) == original)

        // Confirm spoofed .png is rejected fail-closed.
        let spoofPNG = tmpDir.appendingPathComponent("evil.png")
        try Data("not a png at all".utf8).write(to: spoofPNG)
        #expect(!mounted.plugin.match(path: spoofPNG).matches)
        let insp = try await mounted.plugin.inspect(request: .init(sourceURL: spoofPNG))
        #expect(insp.status == .fail)
    }

    @Test("conformance/blades/icon_asset/blade.json matches IconStudioPlugin manifest metadata")
    func bladeManifestMatchesPluginManifest() throws {
        let url = Self.repoRoot.appendingPathComponent("conformance/blades/icon_asset/blade.json")
        let data = try Data(contentsOf: url)
        let decoded = try JSONDecoder().decode(BladeManifestV1.self, from: data)
        #expect(decoded.id == IconStudioPlugin.pluginID)
        #expect(decoded.uiTier == .tier2Native)
        #expect(decoded.inspectorSchema == IconStudioPlugin.canonicalManifest.inspectorSchema)
        #expect(decoded.actions == IconStudioPlugin.canonicalManifest.actions)
    }
}
