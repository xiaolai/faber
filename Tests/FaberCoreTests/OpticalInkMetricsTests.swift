import CoreGraphics
import Foundation
import Testing
@testable import FaberCore
@testable import FaberPluginIconStudio

@Suite("Optical Ink Metrics & Craft Auditor Tests")
struct OpticalInkMetricsTests {
    @Test func opticalThresholdsPreserveExactBoundaries() {
        let none = OpticalCraftAuditor.checks(coverage: 0.35, survival: 0.60, android: 0.02,
                                               pwa: 0.02, light: nil, dark: 2.5)
        #expect(none.isEmpty)
        let android = OpticalCraftAuditor.checks(coverage: 0.35.nextDown, survival: 0.60,
                                                  android: 0.02.nextUp, pwa: 0, light: 2.5.nextDown, dark: nil)
        #expect(android == [.tinySizeTooSmall, .androidSafeZoneClipping, .lowLightContrast])
        let pwa = OpticalCraftAuditor.checks(coverage: 1, survival: 0.60.nextDown,
                                              android: 0, pwa: 0.02.nextUp, light: 3, dark: 1)
        #expect(pwa == [.thinStrokeCollapse, .pwaMaskableSafeZoneClipping, .lowDarkContrast])
    }

    @Test("Tight alpha bounding box trims generous transparent padding")
    func tightAlphaBoundingBoxTrimsPadding() throws {
        // 256x256 canvas with a solid 80x80 square at (88, 88) => 69% transparent padding.
        let padded = try makeCanvas(size: 256) { ctx in
            ctx.setFillColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1.0)
            ctx.fill(CGRect(x: 88, y: 88, width: 80, height: 80))
        }

        let m = OpticalInkMetrics.measure(padded)
        #expect(!m.isEmpty)
        #expect(Int(m.inkBounds.width) == 80)
        #expect(Int(m.inkBounds.height) == 80)
        #expect(abs(m.inkFillRatio - 1.0) < 0.01)
        #expect(abs(m.opticalOvershoot - 1.0) < 0.001)

        let trimmed = try #require(OpticalInkMetrics.trimmedImage(padded))
        #expect(trimmed.image.width == 80)
        #expect(trimmed.image.height == 80)
    }

    @Test("Optical overshoot curve gives 0% for solid square, +2-4% for circle, +8% for thin/sparse glyph")
    func opticalOvershootCurveMonotonicity() throws {
        let solidSquare = try makeCanvas(size: 200) { ctx in
            ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            ctx.fill(CGRect(x: 40, y: 40, width: 120, height: 120))
        }
        let circle = try makeCanvas(size: 200) { ctx in
            ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            ctx.fillEllipse(in: CGRect(x: 40, y: 40, width: 120, height: 120))
        }
        let thinCross = try makeCanvas(size: 200) { ctx in
            ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            ctx.fill(CGRect(x: 92, y: 40, width: 16, height: 120))
            ctx.fill(CGRect(x: 40, y: 92, width: 120, height: 16))
        }

        let mSquare = OpticalInkMetrics.measure(solidSquare)
        let mCircle = OpticalInkMetrics.measure(circle)
        let mCross = OpticalInkMetrics.measure(thinCross)

        #expect(mSquare.inkFillRatio > 0.95)
        #expect(abs(mSquare.opticalOvershoot - 1.0) < 0.005)

        #expect(mCircle.inkFillRatio > 0.75 && mCircle.inkFillRatio < 0.82)
        #expect(mCircle.opticalOvershoot > 1.02 && mCircle.opticalOvershoot < 1.04)

        #expect(mCross.inkFillRatio < 0.45)
        #expect(abs(mCross.opticalOvershoot - 1.08) < 0.005)

        // At 18pt default spec (scale = 0.80): square ~14pt, circle ~15pt, sparse cross ~15-16pt.
        let pSquare = OpticalInkMetrics.computePlacement(for: mSquare, spec: .default, targetSize: 18)
        let pCircle = OpticalInkMetrics.computePlacement(for: mCircle, spec: .default, targetSize: 18)
        let pCross = OpticalInkMetrics.computePlacement(for: mCross, spec: .default, targetSize: 18)

        #expect(pSquare.measuredInkDimension >= 14.0 && pSquare.measuredInkDimension <= 15.0)
        #expect(pCircle.measuredInkDimension >= pSquare.measuredInkDimension)
        #expect(pCross.measuredInkDimension >= pCircle.measuredInkDimension)
        #expect(pCross.measuredInkDimension <= 16.0)
    }

    @Test("Trimmed-ink fitting eliminates compounding shrinkage regardless of source padding or layer.scale")
    func trimmedInkEliminatesCompoundingShrinkage() throws {
        // Source PNG itself has 50% transparent padding, AND ForegroundLayer uses scale = 0.65.
        let paddedCircle = try makeCanvas(size: 256) { ctx in
            ctx.setFillColor(red: 0.1, green: 0.2, blue: 0.8, alpha: 1.0)
            ctx.fillEllipse(in: CGRect(x: 64, y: 64, width: 128, height: 128))
        }
        let pngData = try LayerNormalizer.pngData(from: paddedCircle)

        let trimmedProject = IconProject(
            name: "Trimmed Tray",
            foregroundLayers: [ForegroundLayer(name: "Mark", assetPath: "fg.png", scale: 0.65)],
            trayIcon: TrayIconSpec(scale: 0.80, opticalFit: .trimmedInk)
        )
        let legacyProject = IconProject(
            name: "Legacy Tray",
            foregroundLayers: [ForegroundLayer(name: "Mark", assetPath: "fg.png", scale: 0.65)],
            trayIcon: TrayIconSpec(scale: 0.80, opticalFit: .canvasBounds)
        )

        let trimmed18 = try TrayIconRenderer.renderTrayImage(project: trimmedProject, assets: ["fg.png": pngData], size: 18)
        let legacy18 = try TrayIconRenderer.renderTrayImage(project: legacyProject, assets: ["fg.png": pngData], size: 18)

        let trimmedMeasure = OpticalInkMetrics.measure(trimmed18)
        let legacyMeasure = OpticalInkMetrics.measure(legacy18)

        // Legacy shrinks massively (~5-6px ink inside 18px); Trimmed Ink fills native Apple 14–16px!
        #expect(legacyMeasure.inkBounds.width <= 8)
        #expect(trimmedMeasure.inkBounds.width >= 14 && trimmedMeasure.inkBounds.width <= 16)
        #expect(trimmedMeasure.inkBounds.height >= 14 && trimmedMeasure.inkBounds.height <= 16)
    }

    @Test("Damped optical centroid shifts asymmetric glyphs right/up without clipping and respects opt-out")
    func opticalCentroidAlignmentAndClamping() throws {
        // Right-pointing play triangle (visual mass is left of geometric bbox center => shift right, dx > 0).
        let playTriangle = try makeCanvas(size: 200) { ctx in
            ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            ctx.move(to: CGPoint(x: 50, y: 40))
            ctx.addLine(to: CGPoint(x: 50, y: 160))
            ctx.addLine(to: CGPoint(x: 160, y: 100))
            ctx.closePath()
            ctx.fillPath()
        }
        let mPlay = OpticalInkMetrics.measure(playTriangle)
        #expect(mPlay.normalizedCentroidOffset.dx < -0.10)

        let pPlayCentered = OpticalInkMetrics.computePlacement(
            for: mPlay,
            spec: TrayIconSpec(scale: 0.80, opticalCentering: true),
            targetSize: 64
        )
        let pPlayUncentered = OpticalInkMetrics.computePlacement(
            for: mPlay,
            spec: TrayIconSpec(scale: 0.80, opticalCentering: false),
            targetSize: 64
        )
        #expect(pPlayCentered.appliedCentroidShift.dx > 0.5)
        #expect(abs(pPlayCentered.appliedCentroidShift.dx) <= 64.0 * OpticalInkMetrics.maxCentroidShiftFraction + 0.001)
        #expect(pPlayUncentered.appliedCentroidShift == .zero)
        #expect(pPlayCentered.drawRect.minX >= 0 && pPlayCentered.drawRect.maxX <= 64)

        // Bottom-heavy L-like base (CG y=40..70 is near bottom => top-left centroid dy > 0 => shift UP in CG, dy > 0).
        let bottomHeavy = try makeCanvas(size: 200) { ctx in
            ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            // Thin vertical stem up to y=160, wide heavy base at y=40..70 (bottom in CG).
            ctx.fill(CGRect(x: 92, y: 40, width: 16, height: 120))
            ctx.fill(CGRect(x: 40, y: 40, width: 120, height: 32))
        }
        let mBottom = OpticalInkMetrics.measure(bottomHeavy)
        #expect(mBottom.normalizedCentroidOffset.dy > 0.10)

        let pBottom = OpticalInkMetrics.computePlacement(
            for: mBottom,
            spec: TrayIconSpec(scale: 0.80, opticalCentering: true),
            targetSize: 64
        )
        #expect(pBottom.appliedCentroidShift.dy > 0.5)
        #expect(pBottom.drawRect.minY >= 0 && pBottom.drawRect.maxY <= 64)
    }

    @Test("Small sizes <= 32px snap drawRect to exact integer pixel coordinates")
    func smallSizesSnapToIntegerPixelGrid() throws {
        let rectGlyph = try makeCanvas(size: 200) { ctx in
            ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            ctx.fill(CGRect(x: 30, y: 55, width: 140, height: 90))
        }
        let m = OpticalInkMetrics.measure(rectGlyph)

        for size in [16, 18, 22, 24, 32] {
            let placement = OpticalInkMetrics.computePlacement(for: m, spec: .default, targetSize: size)
            #expect(placement.drawRect.origin.x == placement.drawRect.origin.x.rounded())
            #expect(placement.drawRect.origin.y == placement.drawRect.origin.y.rounded())
            #expect(placement.drawRect.width == placement.drawRect.width.rounded())
            #expect(placement.drawRect.height == placement.drawRect.height.rounded())
            #expect(placement.drawRect.minX >= 0 && placement.drawRect.maxX <= CGFloat(size))
            #expect(placement.drawRect.minY >= 0 && placement.drawRect.maxY <= CGFloat(size))
        }
    }

    @Test("Smoothstep alpha ramp eliminates fringe below threshold and smoothly ramps edge pixels")
    func smoothstepAlphaRampBehavior() {
        let threshold: UInt8 = 38 // ~0.15
        #expect(OpticalInkMetrics.smoothstepAlpha(0, thresholdByte: threshold) == 0)
        #expect(OpticalInkMetrics.smoothstepAlpha(20, thresholdByte: threshold) == 0)
        #expect(OpticalInkMetrics.smoothstepAlpha(37, thresholdByte: threshold) == 0)

        let mid = OpticalInkMetrics.smoothstepAlpha(52, thresholdByte: threshold)
        #expect(mid > 100 && mid < 160)
        #expect(OpticalInkMetrics.smoothstepAlpha(66, thresholdByte: threshold) == 255)
        #expect(OpticalInkMetrics.smoothstepAlpha(255, thresholdByte: threshold) == 255)

        // Threshold 0 passes alpha through unchanged.
        #expect(OpticalInkMetrics.smoothstepAlpha(42, thresholdByte: 0) == 42)
    }

    @Test("OpticalCraftAuditor passes clean high-contrast well-sized icon with zero warnings")
    func craftAuditorCleanIcon() throws {
        // Bold dark circle fitting comfortably inside Android 66/108dp (~0.61) and 16px (>= 35% box).
        // Diameter = 0.60 * 256 = 154px => radius 77px <= Android safe radius 78.2px, box area at 16px ~ 10x10/256 = 0.39.
        let fg = try makeCanvas(size: 256) { ctx in
            ctx.setFillColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0)
            ctx.fillEllipse(in: CGRect(x: 51, y: 51, width: 154, height: 154))
        }
        let lightBG = try MaterialPresets.generateSolidImage(color: .crispWhiteBase, canvasSize: 128)
        let darkBG = try MaterialPresets.generateSolidImage(
            color: SRGBColor(red: 0.90, green: 0.92, blue: 0.96, alpha: 1.0),
            canvasSize: 128
        )

        let report = OpticalCraftAuditor.audit(
            foreground: fg,
            lightBackground: lightBG,
            darkBackground: darkBG
        )
        #expect(report.isClean, "Expected clean craft report, got warnings: \(report.warnings)")
        #expect(report.inkCoverage16px >= OpticalCraftAuditor.minInkCoverage16px)
        #expect(report.strokeSurvival18px >= OpticalCraftAuditor.minStrokeSurvival18px)
        #expect((report.lightContrastRatio ?? 0) > 10.0)
        #expect((report.darkContrastRatio ?? 0) > 10.0)
    }

    @Test("OpticalCraftAuditor flags tiny 16px mark, thin-stroke collapse, safe-zone clipping, and low contrast")
    func craftAuditorDetectsAllDefects() throws {
        // 1. Tiny mark (only ~28% of canvas width -> ~8% area at 16px)
        let tinyFG = try makeCanvas(size: 256) { ctx in
            ctx.setFillColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
            ctx.fillEllipse(in: CGRect(x: 96, y: 96, width: 64, height: 64))
        }
        let tinyReport = OpticalCraftAuditor.audit(foreground: tinyFG)
        #expect(tinyReport.warnings.contains { $0.checkID == .tinySizeTooSmall })

        // 2. Hairline 1px wireframe stroke across 256px canvas -> collapses at 18pt
        let hairlineFG = try makeCanvas(size: 256) { ctx in
            ctx.setStrokeColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
            ctx.setLineWidth(1.0)
            ctx.stroke(CGRect(x: 24, y: 24, width: 208, height: 208))
            ctx.strokeEllipse(in: CGRect(x: 64, y: 64, width: 128, height: 128))
        }
        let hairlineReport = OpticalCraftAuditor.audit(foreground: hairlineFG)
        #expect(hairlineReport.warnings.contains { $0.checkID == .thinStrokeCollapse })

        // 3. Oversized edge-to-edge foreground square -> clips Android 66/108dp & PWA 80% safe circles
        let oversizedFG = try makeCanvas(size: 256) { ctx in
            ctx.setFillColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1.0)
            ctx.fill(CGRect(x: 8, y: 8, width: 240, height: 240))
        }
        let clipReport = OpticalCraftAuditor.audit(foreground: oversizedFG)
        #expect(clipReport.warnings.contains { $0.checkID == .androidSafeZoneClipping })
        #expect(clipReport.warnings.contains { $0.checkID == .pwaMaskableSafeZoneClipping })

        // 4. Low contrast: dark-gray glyph on obsidian dark background & off-white glyph on crisp white background
        let darkGlyph = try makeCanvas(size: 256) { ctx in
            ctx.setFillColor(red: 0.10, green: 0.11, blue: 0.13, alpha: 1.0)
            ctx.fillEllipse(in: CGRect(x: 56, y: 56, width: 144, height: 144))
        }
        let obsidianBG = try MaterialPresets.generateSolidImage(color: .obsidianBase, canvasSize: 128)
        let darkContrastReport = OpticalCraftAuditor.audit(
            foreground: darkGlyph,
            lightBackground: nil,
            darkBackground: obsidianBG
        )
        #expect(darkContrastReport.warnings.contains { $0.checkID == .lowDarkContrast })

        let paleGlyph = try makeCanvas(size: 256) { ctx in
            ctx.setFillColor(red: 0.92, green: 0.92, blue: 0.92, alpha: 1.0)
            ctx.fillEllipse(in: CGRect(x: 56, y: 56, width: 144, height: 144))
        }
        let whiteBG = try MaterialPresets.generateSolidImage(color: .crispWhiteBase, canvasSize: 128)
        let lightContrastReport = OpticalCraftAuditor.audit(
            foreground: paleGlyph,
            lightBackground: whiteBG,
            darkBackground: nil
        )
        #expect(lightContrastReport.warnings.contains { $0.checkID == .lowLightContrast })
    }

    // MARK: - Helpers

    private func makeCanvas(size: Int, draw: (CGContext) -> Void) throws -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ctx = try #require(
            CGContext(
                data: nil,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: size * 4,
                space: cs,
                bitmapInfo: bitmapInfo
            )
        )
        ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))
        draw(ctx)
        return try #require(ctx.makeImage())
    }
}
