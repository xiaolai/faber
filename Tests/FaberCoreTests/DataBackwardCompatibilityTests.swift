import Foundation
import Testing
@testable import FaberCore
@testable import FaberPluginIconStudio

@Suite("Data Backward-Compatibility Migration Tests (#2585)")
struct DataBackwardCompatibilityTests {
    // MARK: - 1. faber.json v1/v2 Icon Projects

    @Test("Legacy v1 faber.json (omitting trayIcon, platformBackgroundStyles, and gradient kind) decodes with safe defaults and zero data loss")
    func legacyV1FaberJSONDecodesCleanly() throws {
        let layerID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let legacyV1JSON = """
        {
          "schemaVersion": 1,
          "name": "Legacy Studio Icon",
          "bundleIdentifier": "com.example.legacy",
          "canvasSize": 1024,
          "background": {
            "gradient": {
              "_0": {
                "startColor": { "red": 0.1, "green": 0.2, "blue": 0.3, "alpha": 1.0 },
                "endColor": { "red": 0.4, "green": 0.5, "blue": 0.6, "alpha": 1.0 },
                "angleDegrees": 135.0
              }
            }
          },
          "foregroundLayers": [
            {
              "id": "\(layerID.uuidString)",
              "name": "Mark",
              "assetPath": "mark.png",
              "scale": 0.72,
              "offsetX": 0.02,
              "offsetY": -0.01,
              "rotationDegrees": 0.0,
              "opacity": 0.95,
              "glass": false,
              "specular": false,
              "translucency": { "enabled": false, "value": 0.5 },
              "contactShadow": { "kind": "neutral", "opacity": 0.35 }
            }
          ],
          "appearanceBackgrounds": [
            "dark",
            {
              "solid": {
                "_0": { "red": 0.08, "green": 0.09, "blue": 0.12, "alpha": 1.0 }
              }
            }
          ],
          "targets": ["apple", "android", "web"]
        }
        """

        let project = try JSONDecoder().decode(IconProject.self, from: Data(legacyV1JSON.utf8))
        #expect(project.schemaVersion == 1)
        #expect(project.name == "Legacy Studio Icon")
        #expect(project.bundleIdentifier == "com.example.legacy")
        #expect(project.canvasSize == 1024)
        if case .gradient(let grad) = project.background {
            #expect(grad.kind == .linear) // legacy v1 omitted `kind` -> defaults to .linear
            #expect(grad.angleDegrees == 135.0)
        } else {
            Issue.record("Expected gradient background")
        }
        #expect(project.foregroundLayers.count == 1)
        #expect(project.foregroundLayers[0].id == layerID)
        #expect(project.foregroundLayers[0].name == "Mark")
        #expect(project.foregroundLayers[0].assetPath == "mark.png")
        #expect(project.foregroundLayers[0].scale == 0.72)
        #expect(project.appearanceBackgrounds[.dark] != nil)
        #expect(project.targets == [.apple, .android, .web])
        // Forward-compatible defaults for fields introduced after v1
        #expect(project.trayIcon == .default)
        #expect(project.platformBackgroundStyles.isEmpty)
        #expect(project.validate().isEmpty)

        // Round-trip encode/decode preserves all legacy fields without data loss
        let reencoded = try JSONEncoder().encode(project)
        let roundTripped = try JSONDecoder().decode(IconProject.self, from: reencoded)
        #expect(roundTripped == project)
    }

    @Test("Extended faber.json with trayIcon, platformBackgroundStyles, and IconSession.liveDocument preserves all fields")
    func extendedFaberJSONLoadsViaIconSessionWithoutDataLoss() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-compat-v2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent(AppleIconBundleCodec.assetsDirectoryName, isDirectory: true),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: dir) }

        let layerID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        // Minimal valid 1x1 RGBA PNG
        let assetBytes = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        try assetBytes.write(
            to: dir.appendingPathComponent(AppleIconBundleCodec.assetsDirectoryName, isDirectory: true)
                .appendingPathComponent("glyph.png")
        )

        let project = IconProject(
            schemaVersion: IconProject.currentSchemaVersion,
            name: "Modern Faber App",
            bundleIdentifier: "review.faber.compat",
            canvasSize: 1024,
            background: .solid(SRGBColor(red: 0.12, green: 0.18, blue: 0.28, alpha: 1.0)),
            foregroundLayers: [
                ForegroundLayer(
                    id: layerID,
                    name: "Glyph",
                    assetPath: "glyph.png",
                    scale: 0.65,
                    offsetX: 0.0,
                    offsetY: 0.03,
                    opacity: 1.0,
                    glass: true
                )
            ],
            appearanceBackgrounds: [
                .dark: .solid(SRGBColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1.0)),
                .tinted: .solid(SRGBColor(red: 0.20, green: 0.35, blue: 0.55, alpha: 1.0))
            ],
            targets: [.apple, .windows, .linux, .android],
            trayIcon: .default,
            platformBackgroundStyles: [
                .windows: .platedBackground,
                .linux: .freeformTransparent
            ]
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(project).write(to: dir.appendingPathComponent("faber.json"), options: .atomic)

        let loaded = try #require(try IconSession.liveDocument(from: dir))
        #expect(loaded.project == project)
        #expect(loaded.project.usesBackgroundPlate(for: .windows) == true)
        #expect(loaded.project.usesBackgroundPlate(for: .linux) == false)
        #expect(loaded.assets["glyph.png"] == assetBytes)
    }

    // MARK: - 2. comparison-board.json / icon-compare-state.json

    @Test("Pre-existing comparison-board.json opens, decodes, preserves pinned order, and updates cleanly without data loss")
    func preExistingComparisonBoardJSONOpensAndMigratesCleanly() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-compat-board-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let boardURL = dir.appendingPathComponent("comparison-board.json")
        let liveID = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
        let pinnedID = UUID(uuidString: "10000000-0000-0000-0000-000000000002")!
        let snapshotID = UUID(uuidString: "10000000-0000-0000-0000-000000000003")!

        let legacyBoardJSON = """
        {
          "backdrop": "dark",
          "density": "compact",
          "items": [
            {
              "id": "\(liveID.uuidString)",
              "isPinned": false,
              "kind": "liveStudio",
              "pixelHeight": 1024,
              "pixelWidth": 1024,
              "subtitle": "Live Canvas",
              "title": "Current"
            },
            {
              "id": "\(snapshotID.uuidString)",
              "isPinned": false,
              "kind": "snapshot",
              "pixelHeight": 512,
              "pixelWidth": 512,
              "sourcePath": "/tmp/v1-snap.png",
              "subtitle": "Snapshot",
              "title": "v1 Candidate"
            },
            {
              "id": "\(pinnedID.uuidString)",
              "isPinned": true,
              "kind": "importedFile",
              "pixelHeight": 1024,
              "pixelWidth": 1024,
              "sourcePath": "/tmp/reference.png",
              "subtitle": "Reference",
              "title": "Production Baseline"
            }
          ],
          "schemaVersion": 1,
          "selectedItemID": "\(pinnedID.uuidString)"
        }
        """
        try Data(legacyBoardJSON.utf8).write(to: boardURL, options: .atomic)

        let loaded = try IconComparisonBoard.loadState(from: boardURL)
        #expect(loaded.schemaVersion == 1)
        #expect(loaded.density == "compact")
        #expect(loaded.backdrop == "dark")
        #expect(loaded.selectedItemID == pinnedID)
        #expect(loaded.items.count == 3)

        // Pinned items anchor at front without losing unpinned entries
        let ordered = loaded.orderedItems
        #expect(ordered.count == 3)
        #expect(ordered.first?.id == pinnedID)
        #expect(Set(ordered.map(\.id)) == Set([liveID, pinnedID, snapshotID]))

        // Transactional update preserves all existing entries and metadata
        let updated = try IconComparisonBoard.update(at: boardURL) { state in
            _ = IconComparisonBoard.select(id: snapshotID, in: &state)
        }
        #expect(updated.selectedItemID == snapshotID)
        #expect(updated.items.count == 3)
        #expect(updated.density == "compact")
        #expect(updated.backdrop == "dark")

        let reloaded = try IconComparisonBoard.loadState(from: boardURL)
        #expect(reloaded == updated)
    }

    @Test("Unsupported future comparison-board.json schema version fails closed instead of silently overwriting")
    func unsupportedComparisonBoardSchemaFailsClosed() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-compat-board-bad-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let boardURL = dir.appendingPathComponent("comparison-board.json")
        let futureJSON = """
        {
          "schemaVersion": 99,
          "items": [],
          "density": "comfortable",
          "backdrop": "checkerboard"
        }
        """
        try Data(futureJSON.utf8).write(to: boardURL, options: .atomic)

        #expect(throws: Error.self) {
            _ = try IconComparisonBoard.loadState(from: boardURL)
        }
    }
}
