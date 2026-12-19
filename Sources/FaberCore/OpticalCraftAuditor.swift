import CoreGraphics
import Foundation
#if FABER_RUST_CORE
import FaberRust
#endif

/// Severity level for an automated `OpticalCraftAuditor` diagnostic.
public enum OpticalCraftSeverity: String, Codable, CaseIterable, Sendable, Hashable {
    case info
    case warning
}

/// Stable machine-readable identifier for each optical craft check.
public enum OpticalCraftCheckID: String, Codable, CaseIterable, Sendable, Hashable {
    case tinySizeTooSmall = "tiny-size-too-small"
    case thinStrokeCollapse = "thin-stroke-collapse"
    case androidSafeZoneClipping = "android-safe-zone-clipping"
    case pwaMaskableSafeZoneClipping = "pwa-maskable-safe-zone-clipping"
    case lowLightContrast = "low-light-contrast"
    case lowDarkContrast = "low-dark-contrast"
    case desktopPlateBakedOnFreeformOS = "desktop-plate-baked-on-freeform-os"
}

/// A single actionable optical craft warning surfaced by `faber validate` and the Inspector.
public struct OpticalCraftWarning: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { checkID.rawValue }
    public var checkID: OpticalCraftCheckID
    public var severity: OpticalCraftSeverity
    public var message: String
    /// Optional measured numeric value (coverage ratio, survival ratio, overflow ratio, or contrast ratio).
    public var metric: Double?

    public init(
        checkID: OpticalCraftCheckID,
        severity: OpticalCraftSeverity = .warning,
        message: String,
        metric: Double? = nil
    ) {
        self.checkID = checkID
        self.severity = severity
        self.message = message
        self.metric = metric
    }
}

/// Complete automated optical craft audit report for an `IconProject`.
public struct OpticalCraftReport: Codable, Equatable, Sendable {
    public var warnings: [OpticalCraftWarning]
    /// Fraction of the `16×16` canvas occupied by the foreground ink bounding box (`0.0...1.0`).
    public var inkCoverage16px: Double
    /// Fraction of high-res ink pixels that survive at `alpha >= 0.25` when downsampled to `18×18` (`0.0...1.0`).
    public var strokeSurvival18px: Double
    /// WCAG 2.1 luminance contrast ratio between foreground ink and Light background (`1.0...21.0`).
    public var lightContrastRatio: Double?
    /// WCAG 2.1 luminance contrast ratio between foreground ink and Dark background (`1.0...21.0`).
    public var darkContrastRatio: Double?
    /// Fraction of foreground ink extending outside Android's `66/108dp` adaptive safe circle (`0.0...1.0`).
    public var androidSafeZoneOverflowRatio: Double
    /// Fraction of foreground ink extending outside W3C's `80%` PWA maskable safe circle (`0.0...1.0`).
    public var pwaSafeZoneOverflowRatio: Double

    public var isClean: Bool { warnings.isEmpty }

    public init(
        warnings: [OpticalCraftWarning] = [],
        inkCoverage16px: Double = 0.0,
        strokeSurvival18px: Double = 1.0,
        lightContrastRatio: Double? = nil,
        darkContrastRatio: Double? = nil,
        androidSafeZoneOverflowRatio: Double = 0.0,
        pwaSafeZoneOverflowRatio: Double = 0.0
    ) {
        self.warnings = warnings
        self.inkCoverage16px = inkCoverage16px
        self.strokeSurvival18px = strokeSurvival18px
        self.lightContrastRatio = lightContrastRatio
        self.darkContrastRatio = darkContrastRatio
        self.androidSafeZoneOverflowRatio = androidSafeZoneOverflowRatio
        self.pwaSafeZoneOverflowRatio = pwaSafeZoneOverflowRatio
    }

    public static let emptyClean = OpticalCraftReport()
}

/// Pure CoreGraphics automated optical craft auditor checking:
/// 1. `16px` tiny-size legibility (ink bounding-box coverage `< 35%`).
/// 2. `18pt` thin-stroke collapse (`> 40%` of high-res ink pixels dropping below `25%` alpha at `18×18`).
/// 3. Android `66/108dp` Adaptive and W3C `80%` PWA Maskable safe-zone clipping.
/// 4. Foreground-vs-background WCAG 2.1 relative luminance contrast (`< 2.5:1`) in Light & Dark modes.
public enum OpticalCraftAuditor {
    #if FABER_RUST_CORE
    public static let minInkCoverage16px = faber_optical_limit_v1(0)
    public static let minStrokeSurvival18px = faber_optical_limit_v1(1)
    public static let maxSafeZoneOverflowRatio = faber_optical_limit_v1(2)
    public static let minContrastRatio = faber_optical_limit_v1(3)
    #else
    public static let minInkCoverage16px: Double = 0.35
    public static let minStrokeSurvival18px: Double = 0.60
    public static let maxSafeZoneOverflowRatio: Double = 0.02
    public static let minContrastRatio: Double = 2.5

    #endif

    static func checks(coverage: Double, survival: Double, android: Double, pwa: Double,
                       light: Double?, dark: Double?) -> Set<OpticalCraftCheckID> {
        #if FABER_RUST_CORE
        let bits = faber_optical_warnings_v1(coverage, survival, android, pwa, light ?? 0, dark ?? 0)
        let ids: [OpticalCraftCheckID] = [
            .tinySizeTooSmall, .thinStrokeCollapse, .androidSafeZoneClipping,
            .pwaMaskableSafeZoneClipping, .lowLightContrast, .lowDarkContrast
        ]
        return Set(ids.enumerated().compactMap { bits & (1 << $0.offset) == 0 ? nil : $0.element })
        #else
        var flags = Set<OpticalCraftCheckID>()
        if coverage < minInkCoverage16px { flags.insert(.tinySizeTooSmall) }
        if survival < minStrokeSurvival18px { flags.insert(.thinStrokeCollapse) }
        if android > maxSafeZoneOverflowRatio { flags.insert(.androidSafeZoneClipping) }
        if pwa > maxSafeZoneOverflowRatio { flags.insert(.pwaMaskableSafeZoneClipping) }
        if let light, light < minContrastRatio { flags.insert(.lowLightContrast) }
        if let dark, dark < minContrastRatio { flags.insert(.lowDarkContrast) }
        return flags
        #endif
    }

    private static var sRGBColorSpace: CGColorSpace {
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    /// Audits an `IconProject` and its in-memory asset map (`[filename: Data]`).
    public static func audit(
        project: IconProject,
        assets: [String: Data] = [:]
    ) -> OpticalCraftReport {
        guard !project.foregroundLayers.isEmpty else {
            return .emptyClean
        }

        guard let foreground = try? TrayIconRenderer.renderForegroundStackFromMemory(
            layers: project.foregroundLayers,
            assets: assets,
            canvasSize: 256
        ) else {
            return .emptyClean
        }

        var backgroundOnlyProject = project
        backgroundOnlyProject.foregroundLayers = []

        let lightBG = try? IconCompositor.renderFullBleed(
            project: backgroundOnlyProject,
            assets: assets,
            appearance: .defaultLight,
            canvasSize: 128
        )
        let darkBG = try? IconCompositor.renderFullBleed(
            project: backgroundOnlyProject,
            assets: assets,
            appearance: .dark,
            canvasSize: 128
        )

        var report = audit(
            foreground: foreground,
            lightBackground: lightBG,
            darkBackground: darkBG,
            traySpec: project.trayIcon
        )

        // 5. Windows 11 Fluent 2 & Linux GNOME/Freedesktop freeform transparency check:
        //    Warn if an opaque background plate is explicitly forced on Windows or Linux when the
        //    foreground subject already carries transparent corners.
        let platedFreeformTargets: [PlatformTarget] = [.windows, .linux].filter {
            project.targets.contains($0) && project.usesBackgroundPlate(for: $0)
        }
        if !platedFreeformTargets.isEmpty && hasTransparentCorners(foreground) {
            let names = platedFreeformTargets.map { $0 == .windows ? "Windows" : "Linux" }.joined(separator: " & ")
            report.warnings.append(
                OpticalCraftWarning(
                    checkID: .desktopPlateBakedOnFreeformOS,
                    severity: .warning,
                    message: "Opaque background plate enabled for \(names) — official Fluent 2 & GNOME/Freedesktop guidelines recommend a freeform transparent subject."
                )
            )
        }

        return report
    }

    /// Audits resolved foreground and optional Light/Dark background `CGImage`s directly.
    public static func audit(
        foreground: CGImage,
        lightBackground: CGImage? = nil,
        darkBackground: CGImage? = nil,
        traySpec: TrayIconSpec = .default
    ) -> OpticalCraftReport {
        let baseMeasurement = OpticalInkMetrics.measure(foreground)
        guard !baseMeasurement.isEmpty else {
            return .emptyClean
        }

        var warnings: [OpticalCraftWarning] = []

        let coverage16 = measure16pxInkBoxCoverage(foreground: foreground)
        let survival18 = measure18pxStrokeSurvival(foreground: foreground, traySpec: traySpec)
        let (androidOverflow, pwaOverflow) = measureSafeZoneOverflow(foreground: foreground)
        let lightContrast = lightBackground.flatMap { measureContrastRatio(foreground: foreground, background: $0) }
        let darkContrast = darkBackground.flatMap { measureContrastRatio(foreground: foreground, background: $0) }
        let flags = checks(coverage: coverage16, survival: survival18,
                           android: androidOverflow, pwa: pwaOverflow, light: lightContrast, dark: darkContrast)

        // 1. 16px Tiny-Size Legibility
        if flags.contains(.tinySizeTooSmall) {
            let pct = Int((coverage16 * 100.0).rounded())
            warnings.append(
                OpticalCraftWarning(
                    checkID: .tinySizeTooSmall,
                    severity: .warning,
                    message: "Foreground mark too small at 16px favicon/list size (\(pct)% canvas area; recommended ≥ 35%).",
                    metric: coverage16
                )
            )
        }

        // 2. 18pt Thin-Stroke Collapse
        if flags.contains(.thinStrokeCollapse) {
            let lossPct = Int(((1.0 - survival18) * 100.0).rounded())
            warnings.append(
                OpticalCraftWarning(
                    checkID: .thinStrokeCollapse,
                    severity: .warning,
                    message: "Thin strokes (<1px at 18pt) will blur or vanish in Menu Bar / System Tray (\(lossPct)% ink loss at 18pt).",
                    metric: survival18
                )
            )
        }

        // 3. Adaptive (66/108dp) & PWA Maskable (80%) Safe-Zone Clipping
        if flags.contains(.androidSafeZoneClipping) {
            let pct = Int((androidOverflow * 100.0).rounded())
            warnings.append(
                OpticalCraftWarning(
                    checkID: .androidSafeZoneClipping,
                    severity: .warning,
                    message: "Foreground ink extends outside the Android 66/108dp adaptive safe circle (\(pct)% clipped).",
                    metric: androidOverflow
                )
            )
        }
        if flags.contains(.pwaMaskableSafeZoneClipping) {
            let pct = Int((pwaOverflow * 100.0).rounded())
            warnings.append(
                OpticalCraftWarning(
                    checkID: .pwaMaskableSafeZoneClipping,
                    severity: .warning,
                    message: "Foreground ink extends outside the W3C 80% PWA maskable safe circle (\(pct)% clipped).",
                    metric: pwaOverflow
                )
            )
        }

        // 4. Light & Dark Foreground-vs-Background WCAG Luminance Contrast
        if let ratio = lightContrast, flags.contains(.lowLightContrast) {
            let formatted = String(format: "%.2f:1", locale: Locale(identifier: "en_US_POSIX"), ratio)
            warnings.append(
                OpticalCraftWarning(
                    checkID: .lowLightContrast,
                    severity: .warning,
                    message: "Low foreground/background contrast in Light mode (\(formatted); recommended ≥ 2.5:1).",
                    metric: ratio
                )
            )
        }

        if let ratio = darkContrast, flags.contains(.lowDarkContrast) {
            let formatted = String(format: "%.2f:1", locale: Locale(identifier: "en_US_POSIX"), ratio)
            warnings.append(
                OpticalCraftWarning(
                    checkID: .lowDarkContrast,
                    severity: .warning,
                    message: "Low foreground/background contrast in Dark mode (\(formatted)) — consider an explicit dark background override.",
                    metric: ratio
                )
            )
        }

        return OpticalCraftReport(
            warnings: warnings,
            inkCoverage16px: coverage16,
            strokeSurvival18px: survival18,
            lightContrastRatio: lightContrast,
            darkContrastRatio: darkContrast,
            androidSafeZoneOverflowRatio: androidOverflow,
            pwaSafeZoneOverflowRatio: pwaOverflow
        )
    }

    // MARK: - Measurement Internals

    private static func measure16pxInkBoxCoverage(foreground: CGImage) -> Double {
        guard let down16 = rasterizeRGBA(foreground, width: 16, height: 16) else {
            return 0.0
        }
        let m16 = OpticalInkMetrics.measure(down16.image, trimAlphaThreshold: OpticalInkMetrics.defaultTrimAlphaThreshold)
        guard !m16.isEmpty else { return 0.0 }
        let area = Double(m16.inkBounds.width) * Double(m16.inkBounds.height)
        return min(max(area / 256.0, 0.0), 1.0)
    }

    private static func measure18pxStrokeSurvival(
        foreground: CGImage,
        traySpec: TrayIconSpec
    ) -> Double {
        // Render the exact same tray framing at 128×128 (reference) and 18×18 (target).
        let framedSource: CGImage
        let placement128: OpticalTrayPlacement
        let placement18: OpticalTrayPlacement

        if traySpec.opticalFit == .trimmedInk,
           let (trimmed, measurement) = OpticalInkMetrics.trimmedImage(foreground) {
            framedSource = trimmed
            placement128 = OpticalInkMetrics.computePlacement(for: measurement, spec: traySpec, targetSize: 128)
            placement18 = OpticalInkMetrics.computePlacement(for: measurement, spec: traySpec, targetSize: 18)
        } else {
            framedSource = foreground
            let measurement = OpticalInkMetrics.measure(foreground)
            placement128 = OpticalInkMetrics.computePlacement(for: measurement, spec: traySpec, targetSize: 128)
            placement18 = OpticalInkMetrics.computePlacement(for: measurement, spec: traySpec, targetSize: 18)
        }

        guard let hiRes = rasterizePlaced(framedSource, canvasSize: 128, drawRect: placement128.drawRect),
              let lowRes = rasterizePlaced(framedSource, canvasSize: 18, drawRect: placement18.drawRect)
        else {
            return 1.0
        }

        var totalHighResInk = 0
        var survivingInk = 0

        for y in 0..<128 {
            let lowY = min(17, (y * 18) / 128)
            for x in 0..<128 {
                let hiAlpha = hiRes.pixels[(y * 128 + x) * 4 + 3]
                if hiAlpha >= 128 {
                    totalHighResInk += 1
                    let lowX = min(17, (x * 18) / 128)
                    let lowAlpha = lowRes.pixels[(lowY * 18 + lowX) * 4 + 3]
                    if lowAlpha >= 64 {
                        survivingInk += 1
                    }
                }
            }
        }

        guard totalHighResInk > 0 else { return 1.0 }
        return Double(survivingInk) / Double(totalHighResInk)
    }

    private static func measureSafeZoneOverflow(foreground: CGImage) -> (android: Double, pwa: Double) {
        let size = 128
        guard let sampled = rasterizeRGBA(foreground, width: size, height: size) else {
            return (0.0, 0.0)
        }
        let center = Double(size) * 0.5
        let androidRadius = (66.0 / 108.0) * 0.5 * Double(size)
        let pwaRadius = 0.80 * 0.5 * Double(size)
        let androidRadiusSq = androidRadius * androidRadius
        let pwaRadiusSq = pwaRadius * pwaRadius

        var totalInk = 0
        var outsideAndroid = 0
        var outsidePWA = 0

        for y in 0..<size {
            let dy = (Double(y) + 0.5) - center
            for x in 0..<size {
                let alpha = sampled.pixels[(y * size + x) * 4 + 3]
                if alpha > OpticalInkMetrics.defaultTrimAlphaThreshold {
                    totalInk += 1
                    let dx = (Double(x) + 0.5) - center
                    let distSq = dx * dx + dy * dy
                    if distSq > androidRadiusSq {
                        outsideAndroid += 1
                    }
                    if distSq > pwaRadiusSq {
                        outsidePWA += 1
                    }
                }
            }
        }

        guard totalInk > 0 else { return (0.0, 0.0) }
        return (Double(outsideAndroid) / Double(totalInk), Double(outsidePWA) / Double(totalInk))
    }

    private static func measureContrastRatio(
        foreground: CGImage,
        background: CGImage
    ) -> Double? {
        let size = 128
        guard let fg = rasterizeRGBA(foreground, width: size, height: size),
              let bg = rasterizeRGBA(background, width: size, height: size)
        else {
            return nil
        }

        var fgLumSum = 0.0
        var bgLumSum = 0.0
        var weightSum = 0.0

        for idx in stride(from: 0, to: size * size * 4, by: 4) {
            let fgA = fg.pixels[idx + 3]
            guard fgA > 32 else { continue }
            let alpha = Double(fgA) / 255.0
            // Un-premultiply foreground sRGB channels.
            let fgR = min(1.0, (Double(fg.pixels[idx]) / 255.0) / alpha)
            let fgG = min(1.0, (Double(fg.pixels[idx + 1]) / 255.0) / alpha)
            let fgB = min(1.0, (Double(fg.pixels[idx + 2]) / 255.0) / alpha)

            let bgR = Double(bg.pixels[idx]) / 255.0
            let bgG = Double(bg.pixels[idx + 1]) / 255.0
            let bgB = Double(bg.pixels[idx + 2]) / 255.0

            fgLumSum += relativeLuminance(r: fgR, g: fgG, b: fgB) * alpha
            bgLumSum += relativeLuminance(r: bgR, g: bgG, b: bgB) * alpha
            weightSum += alpha
        }

        guard weightSum > 0 else { return nil }
        let meanFgLum = fgLumSum / weightSum
        let meanBgLum = bgLumSum / weightSum
        let lighter = max(meanFgLum, meanBgLum)
        let darker = min(meanFgLum, meanBgLum)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        func linearize(_ c: Double) -> Double {
            c <= 0.03928 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    private static func hasTransparentCorners(_ image: CGImage) -> Bool {
        let size = 64
        guard let sampled = rasterizeRGBA(image, width: size, height: size) else {
            return false
        }
        let corners = [
            (0, 0),
            (size - 1, 0),
            (0, size - 1),
            (size - 1, size - 1),
        ]
        var transparentCount = 0
        for (x, y) in corners {
            let alpha = sampled.pixels[(y * size + x) * 4 + 3]
            if alpha < 32 {
                transparentCount += 1
            }
        }
        return transparentCount >= 3
    }

    private static func rasterizeRGBA(
        _ image: CGImage,
        width: Int,
        height: Int
    ) -> (image: CGImage, pixels: [UInt8])? {
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        let madeImage: CGImage? = pixels.withUnsafeMutableBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: sRGBColorSpace,
                      bitmapInfo: bitmapInfo
                  )
            else {
                return nil
            }
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            ctx.clear(rect)
            ctx.interpolationQuality = .high
            ctx.draw(image, in: rect)
            return ctx.makeImage()
        }

        guard let img = madeImage else { return nil }
        return (img, pixels)
    }

    private static func rasterizePlaced(
        _ image: CGImage,
        canvasSize: Int,
        drawRect: CGRect
    ) -> (image: CGImage, pixels: [UInt8])? {
        let bytesPerRow = canvasSize * 4
        var pixels = [UInt8](repeating: 0, count: canvasSize * bytesPerRow)
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        let madeImage: CGImage? = pixels.withUnsafeMutableBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: canvasSize,
                      height: canvasSize,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: sRGBColorSpace,
                      bitmapInfo: bitmapInfo
                  )
            else {
                return nil
            }
            ctx.clear(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))
            ctx.interpolationQuality = .high
            if drawRect.width > 0 && drawRect.height > 0 {
                ctx.draw(image, in: drawRect)
            }
            return ctx.makeImage()
        }

        guard let img = madeImage else { return nil }
        return (img, pixels)
    }
}
