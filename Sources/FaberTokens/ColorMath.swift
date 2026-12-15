import Foundation

/// Normalized sRGB color in `[0, 1]` channels with WCAG 2.2 and APCA `Lc` contrast math.
public struct SRGBColor: Codable, Hashable, Sendable {
    public let r: Double
    public let g: Double
    public let b: Double
    public let a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.r = min(max(r, 0.0), 1.0)
        self.g = min(max(g, 0.0), 1.0)
        self.b = min(max(b, 0.0), 1.0)
        self.a = min(max(a, 0.0), 1.0)
    }

    /// Parses `#RGB`, `#RGBA`, `#RRGGBB`, or `#RRGGBBAA`.
    public init?(hex: String) {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        let chars = Array(cleaned)
        let rHex: String
        let gHex: String
        let bHex: String
        let aHex: String

        switch chars.count {
        case 3:
            rHex = String([chars[0], chars[0]])
            gHex = String([chars[1], chars[1]])
            bHex = String([chars[2], chars[2]])
            aHex = "FF"
        case 4:
            rHex = String([chars[0], chars[0]])
            gHex = String([chars[1], chars[1]])
            bHex = String([chars[2], chars[2]])
            aHex = String([chars[3], chars[3]])
        case 6:
            rHex = String(chars[0..<2])
            gHex = String(chars[2..<4])
            bHex = String(chars[4..<6])
            aHex = "FF"
        case 8:
            rHex = String(chars[0..<2])
            gHex = String(chars[2..<4])
            bHex = String(chars[4..<6])
            aHex = String(chars[6..<8])
        default:
            return nil
        }

        guard
            let rByte = UInt8(rHex, radix: 16),
            let gByte = UInt8(gHex, radix: 16),
            let bByte = UInt8(bHex, radix: 16),
            let aByte = UInt8(aHex, radix: 16)
        else {
            return nil
        }

        self.init(
            r: Double(rByte) / 255.0,
            g: Double(gByte) / 255.0,
            b: Double(bByte) / 255.0,
            a: Double(aByte) / 255.0
        )
    }

    public var rByte: UInt8 { UInt8((r * 255.0).rounded()) }
    public var gByte: UInt8 { UInt8((g * 255.0).rounded()) }
    public var bByte: UInt8 { UInt8((b * 255.0).rounded()) }
    public var aByte: UInt8 { UInt8((a * 255.0).rounded()) }

    /// Canonical `#RRGGBB` (when opaque) or `#RRGGBBAA` uppercase hex string.
    public var hexString: String {
        if aByte == 255 {
            return String(format: "#%02X%02X%02X", rByte, gByte, bByte)
        }
        return String(format: "#%02X%02X%02X%02X", rByte, gByte, bByte, aByte)
    }

    /// Canonical `0xAARRGGBB` hex literal string for Kotlin Compose / WinUI / ArkTS.
    public var argbHexLiteral: String {
        String(format: "0x%02X%02X%02X%02X", aByte, rByte, gByte, bByte)
    }

    /// Canonical `#AARRGGBB` hex string for WinUI 3 XAML `<Color>`.
    public var xamlHexString: String {
        String(format: "#%02X%02X%02X%02X", aByte, rByte, gByte, bByte)
    }

    /// Composites this foreground color over an opaque background color using standard alpha blending.
    public func composited(over background: SRGBColor) -> SRGBColor {
        if a >= 0.9999 { return self }
        let invA = 1.0 - a
        return SRGBColor(
            r: r * a + background.r * invA,
            g: g * a + background.g * invA,
            b: b * a + background.b * invA,
            a: 1.0
        )
    }

    // MARK: - WCAG 2.2 Relative Luminance & Contrast

    /// WCAG 2.2 relative luminance `Y` in `[0, 1]`.
    public var wcagRelativeLuminance: Double {
        let rLin = Self.wcagLinearize(r)
        let gLin = Self.wcagLinearize(g)
        let bLin = Self.wcagLinearize(b)
        return 0.2126 * rLin + 0.7152 * gLin + 0.0722 * bLin
    }

    /// WCAG 2.2 contrast ratio `(L1 + 0.05) / (L2 + 0.05)` in `[1.0, 21.0]`.
    public static func wcagContrastRatio(foreground: SRGBColor, background: SRGBColor) -> Double {
        let fg = foreground.composited(over: background)
        let l1 = max(fg.wcagRelativeLuminance, background.wcagRelativeLuminance)
        let l2 = min(fg.wcagRelativeLuminance, background.wcagRelativeLuminance)
        return (l1 + 0.05) / (l2 + 0.05)
    }

    private static func wcagLinearize(_ channel: Double) -> Double {
        if channel <= 0.04045 {
            return channel / 12.92
        }
        return pow((channel + 0.055) / 1.055, 2.4)
    }

    // MARK: - APCA W3 0.0.98G-4g Lc Contrast

    /// APCA W3 0.0.98G-4g signed lightness contrast (`Lc`).
    /// Positive `Lc` = dark text on light background; negative `Lc` = light text on dark background.
    public static func apcaContrastLc(text: SRGBColor, background: SRGBColor) -> Double {
        let fg = text.composited(over: background)

        // sRGB to Y (APCA-W3 0.0.98G-4g coefficients)
        let mainTRC = 2.4
        let sRco = 0.2126729
        let sGco = 0.7151522
        let sBco = 0.0721750

        var yTxt = pow(fg.r, mainTRC) * sRco + pow(fg.g, mainTRC) * sGco + pow(fg.b, mainTRC) * sBco
        var yBg = pow(background.r, mainTRC) * sRco + pow(background.g, mainTRC) * sGco + pow(background.b, mainTRC) * sBco

        // Soft clamp for very dark colors
        let blkThrs = 0.022
        let blkClmp = 1.414
        if yTxt < blkThrs {
            yTxt += pow(blkThrs - yTxt, blkClmp)
        }
        if yBg < blkThrs {
            yBg += pow(blkThrs - yBg, blkClmp)
        }

        // Minimum deltaY threshold
        let deltaYmin = 0.0005
        if abs(yBg - yTxt) < deltaYmin {
            return 0.0
        }

        // Polarity-aware SAPC exponent scaling
        let normBG = 0.56
        let normTXT = 0.57
        let revTXT = 0.62
        let revBG = 0.65
        let scaleBoW = 1.14
        let scaleWoB = 1.14
        let loClip = 0.1
        let loBoWoffset = 0.027
        let loWoBoffset = 0.027

        let outputContrast: Double
        if yBg > yTxt {
            // Normal polarity: dark text on light background (positive Lc)
            let sapc = (pow(yBg, normBG) - pow(yTxt, normTXT)) * scaleBoW
            outputContrast = sapc < loClip ? 0.0 : (sapc - loBoWoffset)
        } else {
            // Reverse polarity: light text on dark background (negative Lc)
            let sapc = (pow(yBg, revBG) - pow(yTxt, revTXT)) * scaleWoB
            outputContrast = sapc > -loClip ? 0.0 : (sapc + loWoBoffset)
        }

        return outputContrast * 100.0
    }
}
