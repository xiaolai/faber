import Foundation

/// Versioned OS/HIG icon specification for a target platform.
public struct IconSpecRecord: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let platform: PlatformID
    public let specVersion: String
    public let canvasSizePx: Int
    public let requiredSizesPx: [Int]
    public let primaryMask: MaskGeometrySpec
    public let alternateMasks: [MaskGeometrySpec]
    public let supportsLayeredIcon: Bool
    public let supportsLiquidGlass: Bool
    public let appearanceVariants: [String]
    public let packagingFormats: [String]
    public let safeZonePercentage: Double
    public let opticalKeylineNotes: String

    public init(
        id: String,
        platform: PlatformID,
        specVersion: String,
        canvasSizePx: Int,
        requiredSizesPx: [Int],
        primaryMask: MaskGeometrySpec,
        alternateMasks: [MaskGeometrySpec],
        supportsLayeredIcon: Bool,
        supportsLiquidGlass: Bool,
        appearanceVariants: [String],
        packagingFormats: [String],
        safeZonePercentage: Double,
        opticalKeylineNotes: String
    ) {
        self.id = id
        self.platform = platform
        self.specVersion = specVersion
        self.canvasSizePx = canvasSizePx
        self.requiredSizesPx = requiredSizesPx
        self.primaryMask = primaryMask
        self.alternateMasks = alternateMasks
        self.supportsLayeredIcon = supportsLayeredIcon
        self.supportsLiquidGlass = supportsLiquidGlass
        self.appearanceVariants = appearanceVariants
        self.packagingFormats = packagingFormats
        self.safeZonePercentage = safeZonePercentage
        self.opticalKeylineNotes = opticalKeylineNotes
    }

    /// All masks applicable to this platform (primary first, followed by alternates).
    public var allMasks: [MaskGeometrySpec] {
        [primaryMask] + alternateMasks
    }
}

/// Versioned OS/HIG UI design system specification for a target platform.
public struct UISpecRecord: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let platform: PlatformID
    public let designSystemName: String
    public let minOSVersion: String
    public let minTouchTargetPt: Double
    public let defaultBodySizePt: Double
    public let minCJKLineHeight: Double
    public let maxCJKLineHeight: Double
    public let supportedArchetypes: [String]
    public let tokenEcosystem: TokenEcosystem
    public let tokenFileName: String

    public init(
        id: String,
        platform: PlatformID,
        designSystemName: String,
        minOSVersion: String,
        minTouchTargetPt: Double,
        defaultBodySizePt: Double,
        minCJKLineHeight: Double = 1.5,
        maxCJKLineHeight: Double = 1.7,
        supportedArchetypes: [String],
        tokenEcosystem: TokenEcosystem,
        tokenFileName: String
    ) {
        self.id = id
        self.platform = platform
        self.designSystemName = designSystemName
        self.minOSVersion = minOSVersion
        self.minTouchTargetPt = minTouchTargetPt
        self.defaultBodySizePt = defaultBodySizePt
        self.minCJKLineHeight = minCJKLineHeight
        self.maxCJKLineHeight = maxCJKLineHeight
        self.supportedArchetypes = supportedArchetypes
        self.tokenEcosystem = tokenEcosystem
        self.tokenFileName = tokenFileName
    }
}
