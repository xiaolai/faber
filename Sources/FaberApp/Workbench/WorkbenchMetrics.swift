import CoreGraphics
import Foundation
import SwiftUI

/// Centralized layout, sizing, corner-radius, opacity, and typography metrics for Faber Studio Workbench views.
/// Keeping all numeric literals inside `*Metrics.swift` enforces zero hand-rolled magic numbers
/// (`audit_apple.py --strict-tokens` / `TOK-001`).
enum WorkbenchMetrics {
    // MARK: - Pane & Column Sizing
    static let sidebarWidth: CGFloat = 248
    static let inspectorWidth: CGFloat = 296
    static let columnSeparatorOpacity: Double = 0.08
    static let topClearance: CGFloat = 52
    static let inspectorTopPadding: CGFloat = 52

    // MARK: - Spacing & Padding (4pt micro-grid)
    static let spaceXXS: CGFloat = 2
    static let spaceXS: CGFloat = 4
    static let spaceSM: CGFloat = 8
    static let spaceMD: CGFloat = 12
    static let spaceLG: CGFloat = 16
    static let spaceXL: CGFloat = 20
    static let spaceXXL: CGFloat = 24
    static let sectionSpacing: CGFloat = 18

    // MARK: - Corner Radii
    static let radiusXS: CGFloat = 4
    static let radiusSM: CGFloat = 6
    static let radiusMD: CGFloat = 10
    static let radiusLG: CGFloat = 14
    static let radiusPill: CGFloat = 999

    // MARK: - Surface & Card Styling
    static let cardFillOpacity: Double = 0.04
    static let cardBorderOpacity: Double = 0.10
    static let selectionFillOpacity: Double = 0.12
    static let badgeFillOpacity: Double = 0.14
    static let warningFillOpacity: Double = 0.12
    static let codeBlockFillOpacity: Double = 0.05
    static let hairlineWidth: CGFloat = 0.5
    static let borderWidth: CGFloat = 1

    // MARK: - Swatches, Icons & Badges
    static let swatchSize: CGFloat = 20
    static let specimenSwatchHeight: CGFloat = 44
    static let statusDotSize: CGFloat = 8
    static let badgeHorizontalPadding: CGFloat = 8
    static let badgeVerticalPadding: CGFloat = 3
    static let iconColumnWidth: CGFloat = 18

    // MARK: - Token Specimen & Preview Dimensions
    static let specimenMaxWidth: CGFloat = 680
    static let codeEditorMinHeight: CGFloat = 180
    static let codeViewerMinHeight: CGFloat = 260
    static let previewFrameMinHeight: CGFloat = 260
    static let previewSidebarWidth: CGFloat = 148
    static let previewInspectorWidth: CGFloat = 164
    static let contactCellMinWidth: CGFloat = 160
    static let contactCellPreviewHeight: CGFloat = 76
    static let gridColumnsMinimum: CGFloat = 176
    static let shaPrefixLength: Int = 16
    static let compactLineLimit: Int = 2
    static let codeLineLimit: Int = 40
    static let previewBannerOpacity: Double = 0.16

    // MARK: - Contrast & Typography Display
    static let sampleDisplaySize: CGFloat = 22
    static let sampleBodySize: CGFloat = 14
    static let sampleCaptionSize: CGFloat = 11
    static let sampleConcentricOuterRadius: CGFloat = 16
    static let sampleConcentricInset: CGFloat = 6
    static let sampleConcentricInnerRadius: CGFloat = 10

    // MARK: - Explicit Light/Dark Contact Sheet Cell Preview Surfaces
    static let cellLightSurface = Color(red: 0.969, green: 0.976, blue: 0.988)
    static let cellLightPrimaryText = Color(red: 0.090, green: 0.106, blue: 0.145)
    static let cellLightSecondaryText = Color(red: 0.345, green: 0.388, blue: 0.463)
    static let cellDarkSurface = Color(red: 0.118, green: 0.125, blue: 0.145)
    static let cellDarkPrimaryText = Color(red: 0.945, green: 0.957, blue: 0.976)
    static let cellDarkSecondaryText = Color(red: 0.620, green: 0.655, blue: 0.722)
}
