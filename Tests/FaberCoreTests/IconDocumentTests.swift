import CoreGraphics
import Foundation
import Testing
@testable import FaberCore
@testable import FaberPluginIconStudio

@Suite("IconDocument Tests")
struct IconDocumentTests {
    @Test("Default document includes all six platforms and validates cleanly")
    func defaultDocumentValidates() throws {
        let doc = IconDocument(name: "Faber", bundleIdentifier: "review.faber.app")
        #expect(doc.schemaVersion == IconDocument.currentSchemaVersion)
        #expect(doc.targets.count == 6)
        #expect(doc.validate().isEmpty)

        let data = try JSONEncoder().encode(doc)
        let decoded = try JSONDecoder().decode(IconDocument.self, from: data)
        #expect(decoded == doc)
    }

    @Test("Validation flags empty name and empty targets")
    func validationDetectsInvalidDocument() {
        let doc = IconDocument(name: "   ", targets: [])
        let issues = doc.validate()
        #expect(issues.count == 2)
    }

    @Test("Legacy v1 ForegroundLayer decodes with nil platformTransforms and omits key on re-encode")
    func legacyForegroundLayerOmitsPlatformTransforms() throws {
        let id = UUID()
        let legacyJSON = """
        {
          "id": "\(id.uuidString)",
          "name": "Mark",
          "assetPath": "fg.png",
          "scale": 0.78,
          "offsetX": 0,
          "offsetY": 0,
          "rotationDegrees": 0,
          "opacity": 1,
          "glass": true,
          "specular": false,
          "translucency": { "enabled": false, "value": 0.5 },
          "contactShadow": { "kind": "neutral", "opacity": 0.3 }
        }
        """
        let decoded = try JSONDecoder().decode(ForegroundLayer.self, from: Data(legacyJSON.utf8))
        #expect(decoded.platformTransforms == nil)
        let reencoded = try JSONEncoder().encode(decoded)
        let dict = try #require(try JSONSerialization.jsonObject(with: reencoded) as? [String: Any])
        #expect(dict["platformTransforms"] == nil)
    }

    @Test("Empty platform override cleanup returns platformTransforms to nil and omits key")
    func emptyPlatformOverrideCleanup() throws {
        var layer = ForegroundLayer(name: "Mark", assetPath: "fg.png", scale: 0.80)
        layer.setPlatformTransform(LayerTransformOverride(scale: 0.62), for: .android)
        #expect(layer.platformTransforms?[.android]?.scale == 0.62)

        layer.setPlatformTransform(nil, for: .android)
        #expect(layer.platformTransforms == nil)

        layer.setPlatformTransform(LayerTransformOverride(), for: .windows)
        #expect(layer.platformTransforms == nil)

        let encoded = try JSONEncoder().encode(layer)
        let dict = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(dict["platformTransforms"] == nil)
    }

    @Test("Populated platformTransforms encodes as deterministic sorted JSON object and decodes hand-written object")
    func platformTransformsEncodesAsDeterministicJSONObject() throws {
        var layer = ForegroundLayer(name: "Mark", assetPath: "fg.png", scale: 0.80)
        layer.setPlatformTransform(LayerTransformOverride(scale: 0.94), for: .windows)
        layer.setPlatformTransform(LayerTransformOverride(scale: 0.62, offsetY: -4), for: .android)
        layer.setPlatformTransform(LayerTransformOverride(scale: 0.75), for: .harmony)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let first = try encoder.encode(layer)
        let second = try encoder.encode(layer)
        #expect(first == second)

        let root = try #require(try JSONSerialization.jsonObject(with: first) as? [String: Any])
        let overrides = try #require(root["platformTransforms"] as? [String: Any])
        #expect((overrides["android"] as? [String: Any])?["scale"] as? Double == 0.62)
        #expect((overrides["android"] as? [String: Any])?["offsetY"] as? Double == -4)
        #expect((overrides["harmony"] as? [String: Any])?["scale"] as? Double == 0.75)
        #expect((overrides["windows"] as? [String: Any])?["scale"] as? Double == 0.94)

        let text = try #require(String(data: first, encoding: .utf8))
        let androidIdx = try #require(text.range(of: "\"android\"")?.lowerBound)
        let harmonyIdx = try #require(text.range(of: "\"harmony\"")?.lowerBound)
        let windowsIdx = try #require(text.range(of: "\"windows\"")?.lowerBound)
        #expect(androidIdx < harmonyIdx && harmonyIdx < windowsIdx)

        let handWritten = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "name": "Mark",
          "assetPath": "fg.png",
          "scale": 0.80,
          "offsetX": 0,
          "offsetY": 0,
          "rotationDegrees": 0,
          "opacity": 1.0,
          "glass": true,
          "specular": true,
          "translucency": { "enabled": false, "value": 0.5 },
          "contactShadow": { "kind": "neutral", "opacity": 0.5 },
          "platformTransforms": {
            "android": { "scale": 0.55 },
            "web": { "scale": 0.70, "offsetX": 3 }
          }
        }
        """
        let decoded = try JSONDecoder().decode(ForegroundLayer.self, from: Data(handWritten.utf8))
        #expect(decoded.platformTransforms?[.android]?.scale == 0.55)
        #expect(decoded.platformTransforms?[.web]?.scale == 0.70)
        #expect(decoded.platformTransforms?[.web]?.offsetX == 3)
    }

    @Test("resolved(for:) inherits unset fields from base layer transform")
    func platformTransformInheritanceFallback() {
        var layer = ForegroundLayer(name: "Mark", assetPath: "fg.png", scale: 0.80, offsetX: 2, offsetY: 6)
        layer.setPlatformTransform(LayerTransformOverride(scale: 0.62, offsetY: nil), for: .android)

        let android = layer.resolved(for: .android)
        #expect(android.scale == 0.62)
        #expect(android.offsetX == 2)
        #expect(android.offsetY == 6)
        #expect(android.platformTransforms == nil)

        let apple = layer.resolved(for: .apple)
        #expect(apple.scale == 0.80)
        #expect(apple.offsetY == 6)
    }

    @Test("IconProject validation fails closed for out-of-range or non-finite platformTransforms")
    func platformTransformValidationFailsClosed() {
        for badScale in [1.9, -0.1, Double.nan] {
            var layer = ForegroundLayer(name: "Mark", assetPath: "fg.png", scale: 0.80)
            layer.platformTransforms = [.android: LayerTransformOverride(scale: badScale)]
            let project = IconProject(name: "BadOverride", foregroundLayers: [layer])
            let issues = project.validate()
            #expect(issues.contains { $0.contains("foregroundLayers[0].platformTransforms.android.scale") })
        }

        var infLayer = ForegroundLayer(name: "Mark", assetPath: "fg.png", scale: 0.80)
        infLayer.platformTransforms = [.windows: LayerTransformOverride(offsetX: .infinity)]
        let infProject = IconProject(name: "BadOffset", foregroundLayers: [infLayer])
        #expect(infProject.validate().contains { $0.contains("foregroundLayers[0].platformTransforms.windows") })
    }

    @Test("OpticalCraftAuditor evaluates per-platform foreground transforms independently")
    func opticalCraftAuditorUsesPerPlatformForeground() throws {
        let squarePNG = try makeShapePNG(size: 256, circle: false)
        var layer = ForegroundLayer(name: "BigMark", assetPath: "fg_big.png", scale: 0.85)
        var project = IconProject(
            name: "AuditPerPlatform",
            canvasSize: 256,
            background: .solid(.crispWhiteBase),
            foregroundLayers: [layer]
        )

        let before = OpticalCraftAuditor.audit(project: project, assets: ["fg_big.png": squarePNG])
        #expect(before.warnings.contains { $0.checkID == .androidSafeZoneClipping })
        #expect(before.warnings.contains { $0.checkID == .pwaMaskableSafeZoneClipping })

        layer.setPlatformTransform(LayerTransformOverride(scale: 0.42), for: .android)
        project.foregroundLayers = [layer]
        let after = OpticalCraftAuditor.audit(project: project, assets: ["fg_big.png": squarePNG])
        #expect(!after.warnings.contains { $0.checkID == .androidSafeZoneClipping })
        #expect(after.warnings.contains { $0.checkID == .pwaMaskableSafeZoneClipping })
        #expect(layer.resolved(for: .apple).scale == 0.85)
    }

    @Test("suggestedSafeZoneScale computes tighter fit for square than circular artwork and clears Android clipping")
    func suggestedSafeZoneScaleHandlesSquareAndCircle() throws {
        let squarePNG = try makeShapePNG(size: 256, circle: false)
        let circlePNG = try makeShapePNG(size: 256, circle: true)
        var layer = ForegroundLayer(name: "Mark", assetPath: "fg.png", scale: 0.90)

        let squareScale = try #require(OpticalInkMetrics.suggestedSafeZoneScale(layer: layer, assetData: squarePNG, for: .android))
        let circleScale = try #require(OpticalInkMetrics.suggestedSafeZoneScale(layer: layer, assetData: circlePNG, for: .android))
        #expect(squareScale < circleScale)

        layer.setPlatformTransform(LayerTransformOverride(scale: squareScale), for: .android)
        let project = IconProject(
            name: "AutoFitSquare",
            canvasSize: 256,
            background: .solid(.crispWhiteBase),
            foregroundLayers: [layer]
        )
        let report = OpticalCraftAuditor.audit(project: project, assets: ["fg.png": squarePNG])
        #expect(!report.warnings.contains { $0.checkID == .androidSafeZoneClipping })
    }

    private func makeShapePNG(size: Int, circle: Bool) throws -> Data {
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))
        ctx.setFillColor(red: 0.08, green: 0.16, blue: 0.36, alpha: 1.0)
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        if circle {
            ctx.fillEllipse(in: rect)
        } else {
            ctx.fill(rect)
        }
        return try LayerNormalizer.pngData(from: try #require(ctx.makeImage()))
    }
}
