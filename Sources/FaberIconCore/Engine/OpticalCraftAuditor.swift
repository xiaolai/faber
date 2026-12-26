import CoreGraphics
import Foundation
import FaberRust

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

/// Native image sampling adapter for the Rust optical audit.
/// 1. `16px` tiny-size legibility (ink bounding-box coverage `< 35%`).
/// 2. `18pt` thin-stroke collapse (`> 40%` of high-res ink pixels dropping below `25%` alpha at `18×18`).
/// 3. Android `66/108dp` Adaptive and W3C `80%` PWA Maskable safe-zone clipping.
/// 4. Foreground-vs-background WCAG 2.1 relative luminance contrast (`< 2.5:1`) in Light & Dark modes.
public enum OpticalCraftAuditor {
    private static var sampling: FaberIconSampling { faber_icon_sampling_v1() }
    private static let opticalDefaults = faber_optical_eval_v2(
        FaberOpticalEvalInput(coverage: 1, survival: 1, android: 0, pwa: 0, light: 0, dark: 0)
    )
    public static let minInkCoverage16px = opticalDefaults.min_ink_coverage_16px
    public static let minStrokeSurvival18px = opticalDefaults.min_stroke_survival_18px
    public static let maxSafeZoneOverflowRatio = opticalDefaults.max_safe_zone_overflow_ratio
    public static let minContrastRatio = opticalDefaults.min_contrast_ratio

    static func checks(coverage: Double, survival: Double, android: Double, pwa: Double,
                       light: Double?, dark: Double?) -> Set<OpticalCraftCheckID> {
        let bits = faber_optical_eval_v2(
            FaberOpticalEvalInput(coverage: coverage, survival: survival, android: android, pwa: pwa, light: light ?? 0, dark: dark ?? 0)
        ).warnings
        let ids: [OpticalCraftCheckID] = [
            .tinySizeTooSmall, .thinStrokeCollapse, .androidSafeZoneClipping,
            .pwaMaskableSafeZoneClipping, .lowLightContrast, .lowDarkContrast
        ]
        return Set(ids.enumerated().compactMap { bits & (1 << $0.offset) == 0 ? nil : $0.element })
    }

    private static var sRGBColorSpace: CGColorSpace {
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    /// Audits an `IconProject` and its in-memory asset map (`[filename: Data]`).
    public static func audit(
        project: IconProject,
        assets: [String: Data] = [:]
    ) -> OpticalCraftReport {
        guard faber_icon_audit_input_v1(!project.foregroundLayers.isEmpty, true, true) else {
            return .emptyClean
        }

        var fgCache: [String: CGImage] = [:]
        func renderForeground(for target: PlatformTarget?) -> CGImage? {
            let layers = target.map { t in project.foregroundLayers.map { $0.resolved(for: t) } }
                ?? project.foregroundLayers
            let key = layers.map {
                "\($0.id.uuidString):\($0.scale):\($0.offsetX):\($0.offsetY):\($0.rotationDegrees):\($0.opacity)"
            }.joined(separator: "|")
            if let cached = fgCache[key] { return cached }
            guard let rendered = try? TrayIconRenderer.renderForegroundStackFromMemory(
                layers: layers,
                assets: assets,
                canvasSize: sampling.foreground
            ) else {
                return nil
            }
            fgCache[key] = rendered
            return rendered
        }

        guard let baseFG = renderForeground(for: nil) else {
            return .emptyClean
        }
        let appleFG = renderForeground(for: .apple) ?? baseFG
        let androidFG = renderForeground(for: .android) ?? baseFG
        let webFG = renderForeground(for: .web) ?? baseFG

        var backgroundOnlyProject = project
        backgroundOnlyProject.foregroundLayers = []

        let lightBG = try? IconCompositor.renderFullBleed(
            project: backgroundOnlyProject,
            assets: assets,
            appearance: .defaultLight,
            canvasSize: sampling.reference
        )
        let darkBG = try? IconCompositor.renderFullBleed(
            project: backgroundOnlyProject,
            assets: assets,
            appearance: .dark,
            canvasSize: sampling.reference
        )

        let baseMeasurement = OpticalInkMetrics.measure(appleFG)
        guard faber_icon_audit_input_v1(true, true, !baseMeasurement.isEmpty) else {
            return .emptyClean
        }

        let baseAudit = measure(appleFG, lightBG, darkBG, project.trayIcon)
        let androidAudit = (androidFG === appleFG) ? baseAudit : measure(androidFG, lightBG, darkBG, project.trayIcon)
        let webAudit = (webFG === appleFG) ? baseAudit : (webFG === androidFG ? androidAudit : measure(webFG, lightBG, darkBG, project.trayIcon))

        var report = buildReport(
            coverage16: webAudit.coverage,
            survival18: baseAudit.survival,
            androidOverflow: androidAudit.android,
            pwaOverflow: webAudit.pwa,
            lightContrast: baseAudit.light.isFinite ? baseAudit.light : nil,
            darkContrast: baseAudit.dark.isFinite ? baseAudit.dark : nil
        )

        // 5. Windows 11 Fluent 2 & Linux GNOME/Freedesktop freeform transparency check:
        //    Warn if an opaque background plate is explicitly forced on Windows or Linux when the
        //    foreground subject already carries transparent corners.
        let platedFreeformTargets = PlatformTarget.allCases.filter { target in
            let targetFG = renderForeground(for: target) ?? baseFG
            return faber_icon_desktop_warning_v1(project.targets.contains(target), project.usesBackgroundPlate(for: target),
                                                 IconPolicy.platformID(target), cornerAlpha(targetFG))
        }
        if !platedFreeformTargets.isEmpty {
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
        guard faber_icon_audit_input_v1(true, true, !baseMeasurement.isEmpty) else {
            return .emptyClean
        }
        let audit = measure(foreground, lightBackground, darkBackground, traySpec)
        return buildReport(
            coverage16: audit.coverage,
            survival18: audit.survival,
            androidOverflow: audit.android,
            pwaOverflow: audit.pwa,
            lightContrast: audit.light.isFinite ? audit.light : nil,
            darkContrast: audit.dark.isFinite ? audit.dark : nil
        )
    }

    private static func buildReport(
        coverage16: Double,
        survival18: Double,
        androidOverflow: Double,
        pwaOverflow: Double,
        lightContrast: Double?,
        darkContrast: Double?
    ) -> OpticalCraftReport {
        var warnings: [OpticalCraftWarning] = []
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

    private static func measure(_ foreground: CGImage, _ light: CGImage?, _ dark: CGImage?,
                                _ spec: TrayIconSpec) -> FaberIconAudit {
        let trim = spec.opticalFit == .trimmedInk
        let trimmed = trim ? OpticalInkMetrics.trimmedImage(foreground) : nil
        let useTrim = faber_icon_trim_frame_v1(trim, trimmed != nil)
        let framed = useTrim ? (trimmed?.0 ?? foreground) : foreground
        let measurement = trimmed?.1 ?? OpticalInkMetrics.measure(foreground)

        func placed(_ side: Int) -> [UInt8] {
            let plan = OpticalInkMetrics.computePlacement(for: measurement, spec: spec, targetSize: side)
            return rasterizePlaced(framed, canvasSize: side, drawRect: plan.drawRect)?.pixels ?? []
        }
        func canvas(_ image: CGImage?, _ side: Int) -> [UInt8] {
            guard let image else { return [] }
            return rasterizeRGBA(image, width: side, height: side)?.pixels ?? []
        }

        let images = [
            canvas(foreground, sampling.tiny), placed(sampling.reference), placed(sampling.tray),
            canvas(foreground, sampling.reference), canvas(light, sampling.reference), canvas(dark, sampling.reference)
        ]
        // Keep each borrowed pointer within its own buffer's lexical lifetime.
        func borrow(_ samples: [FaberIconSample]) -> FaberIconAudit {
            if samples.count == images.count {
                return faber_icon_audit_v1(samples[0], samples[1], samples[2], samples[3], samples[4], samples[5],
                                           OpticalInkMetrics.defaultTrimAlphaThreshold)
            }
            return images[samples.count].withUnsafeBufferPointer {
                borrow(samples + [FaberIconSample(pixels: $0.baseAddress, count: $0.count)])
            }
        }
        return borrow([])
    }

    private static func cornerAlpha(_ image: CGImage) -> UInt32 {
        let size = sampling.corner
        let pixels = rasterizeRGBA(image, width: size, height: size)?.pixels ?? []
        return faber_icon_corner_alpha_v1(pixels, pixels.count)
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
