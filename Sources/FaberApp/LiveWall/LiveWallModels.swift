#if DirectStudio && !FABER_APP_STORE
#if canImport(AppKit)
import AppKit
#endif
import CoreGraphics
import FaberProtocol
import FaberRuntime
import Foundation

enum FaberSplitPane: Sendable {
    case sidebar
    case stage
    case inspector
}

// MARK: - Live Wall Control Enums

/// Canonical fixture presets exposed in the Live Wall sidebar.
enum LiveWallFixtureOption: String, CaseIterable, Identifiable, Hashable, Sendable {
    case empty = "Empty"
    case populated = "Populated"
    case streaming = "Streaming"
    case error = "Error"

    var id: String { rawValue }
    var displayName: String { rawValue }

    var symbolName: String {
        switch self {
        case .empty: "tray"
        case .populated: "square.stack.3d.up"
        case .streaming: "waveform"
        case .error: "exclamationmark.triangle"
        }
    }
}

/// Foldable / adaptive posture presets exposed in the Live Wall sidebar.
enum LiveWallPostureOption: String, CaseIterable, Identifiable, Hashable, Sendable {
    case phone
    case unfolded

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .phone: "Phone"
        case .unfolded: "Unfolded"
        }
    }

    var devicePosture: DevicePosture {
        switch self {
        case .phone: .phone
        case .unfolded: .unfolded
        }
    }
}

/// Export format for pinned visual issues.
typealias PinnedIssueExportFormat = LivePinnedIssueExportFormat

// MARK: - Pinned Issue Model & Exporter

/// Normalized `[0, 1]` point on a live surface frame.
typealias NormalizedSurfacePoint = LiveNormalizedPoint

/// Visual defect or review annotation pinned directly onto a Live Wall platform frame.
typealias PinnedIssue = LivePinnedIssue

/// Structured JSON payload exported by "Export Pinned Issues".
typealias PinnedIssuesExportBundle = LivePinnedIssuesExportBundle

/// Pure deterministic formatter for exporting Pinned Issues as JSON or Markdown fix briefs.
typealias PinnedIssueExporter = LivePinnedIssueExporter

// MARK: - LivePlatform UI Helpers

extension LivePlatform {
    var faberPlatform: FaberPlatform {
        switch self {
        case .web: .web
        case .ios: .ios
        case .android: .android
        case .linux: .linux
        case .macos: .macos
        case .harmony: .harmony
        case .windows: .windows
        }
    }

    var shortTitle: String {
        switch self {
        case .web: "Web"
        case .ios: "iOS"
        case .android: "Android"
        case .linux: "Linux"
        case .macos: "macOS"
        case .harmony: "HarmonyOS"
        case .windows: "Windows"
        }
    }

    var symbolName: String {
        switch self {
        case .web: "globe"
        case .ios: "iphone"
        case .android: "iphone.gen3"
        case .linux: "terminal"
        case .macos: "desktopcomputer"
        case .harmony: "apps.iphone"
        case .windows: "rectangle.grid.2x2"
        }
    }
}

// MARK: - Live Wall Layout & Interactive Surface Helpers

/// Presentation mode for the Live Wall center stage.
enum LiveWallLayoutMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case tab
    case grid

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .tab: "Tab"
        case .grid: "Grid"
        }
    }

    var symbolName: String {
        switch self {
        case .tab: "rectangle.on.rectangle"
        case .grid: "square.grid.2x2"
        }
    }
}

/// Column density allowed in Live Wall Grid mode (strictly 1 or 2 cards per row).
enum LiveWallGridColumns: Int, CaseIterable, Identifiable, Hashable, Sendable {
    case one = 1
    case two = 2

    var id: Int { rawValue }

    var displayName: String {
        switch self {
        case .one: "1 Col"
        case .two: "2 Col"
        }
    }
}

/// Result of mapping a pointer click inside a card to native captured PNG pixel coordinates.
struct LiveMappedTap: Equatable, Sendable {
    let pixelX: Int
    let pixelY: Int
    let normalizedImagePoint: NormalizedSurfacePoint
    let normalizedContainerPoint: NormalizedSurfacePoint
}

/// Ephemeral visual tap-ripple state rendered while forwarding a click to a VM/device.
struct LiveTapFeedback: Equatable, Identifiable, Sendable {
    let id: UUID
    let normalizedContainerPoint: NormalizedSurfacePoint
    let pixelX: Int
    let pixelY: Int
    let createdAt: Date

    init(
        id: UUID = UUID(),
        normalizedContainerPoint: NormalizedSurfacePoint,
        pixelX: Int,
        pixelY: Int,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.normalizedContainerPoint = normalizedContainerPoint
        self.pixelX = pixelX
        self.pixelY = pixelY
        self.createdAt = createdAt
    }
}

/// Deterministic coordinate mapping from SwiftUI card container space -> aspect-fit image rect -> native PNG pixels.
enum LiveSurfaceCoordinateMapper {
    /// Computes the exact aspect-fit rectangle of `imageSize` inside `containerSize`.
    static func aspectFitRect(containerSize: CGSize, imageSize: CGSize) -> CGRect {
        guard containerSize.width > 0,
              containerSize.height > 0,
              imageSize.width > 0,
              imageSize.height > 0 else {
            return .zero
        }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let fittedWidth = imageSize.width * scale
        let fittedHeight = imageSize.height * scale
        let originX = (containerSize.width - fittedWidth) / 2.0
        let originY = (containerSize.height - fittedHeight) / 2.0
        return CGRect(x: originX, y: originY, width: fittedWidth, height: fittedHeight)
    }

    /// Maps `point` inside `containerSize` into native pixel coordinates of `imagePixelSize`.
    /// Returns `nil` when `point` lands in letterbox margins outside the aspect-fit image rect.
    static func mapTap(
        point: CGPoint,
        containerSize: CGSize,
        imagePixelSize: CGSize,
        displayAspectSize: CGSize? = nil
    ) -> LiveMappedTap? {
        guard imagePixelSize.width > 0, imagePixelSize.height > 0 else { return nil }
        let aspectSize = (displayAspectSize.map { $0.width > 0 && $0.height > 0 } == true)
            ? displayAspectSize!
            : imagePixelSize
        let fitted = aspectFitRect(containerSize: containerSize, imageSize: aspectSize)
        guard fitted.width > 0, fitted.height > 0, fitted.contains(point) else {
            return nil
        }

        let normX = min(max(Double((point.x - fitted.minX) / fitted.width), 0), 1)
        let normY = min(max(Double((point.y - fitted.minY) / fitted.height), 0), 1)

        let maxPixelX = max(Int(imagePixelSize.width.rounded()) - 1, 0)
        let maxPixelY = max(Int(imagePixelSize.height.rounded()) - 1, 0)
        let pixelX = min(max(Int((normX * Double(imagePixelSize.width)).rounded()), 0), maxPixelX)
        let pixelY = min(max(Int((normY * Double(imagePixelSize.height)).rounded()), 0), maxPixelY)

        let containerNormX = min(max(Double(point.x / containerSize.width), 0), 1)
        let containerNormY = min(max(Double(point.y / containerSize.height), 0), 1)

        return LiveMappedTap(
            pixelX: pixelX,
            pixelY: pixelY,
            normalizedImagePoint: NormalizedSurfacePoint(x: normX, y: normY),
            normalizedContainerPoint: NormalizedSurfacePoint(x: containerNormX, y: containerNormY)
        )
    }

    #if canImport(AppKit)
    /// Extracts exact native pixel dimensions from an `NSImage` (unaffected by PNG DPI metadata).
    static func nativePixelSize(of image: NSImage) -> CGSize? {
        if let rep = image.representations.compactMap({ $0 as? NSBitmapImageRep }).first,
           rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        }
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
           cgImage.width > 0, cgImage.height > 0 {
            return CGSize(width: cgImage.width, height: cgImage.height)
        }
        if image.size.width > 0, image.size.height > 0 {
            return image.size
        }
        return nil
    }
    #endif
}

/// Quick navigation/control keys surfaced in the per-card input popover.
enum LiveQuickKey: String, CaseIterable, Identifiable, Sendable {
    case enter
    case backspace
    case tab
    case escape

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .enter: "Return"
        case .backspace: "Delete"
        case .tab: "Tab"
        case .escape: "Esc"
        }
    }

    func platformKeyName(for platform: LivePlatform) -> String {
        switch platform {
        case .android, .harmony:
            switch self {
            case .enter: "KEYCODE_ENTER"
            case .backspace: "KEYCODE_DEL"
            case .tab: "KEYCODE_TAB"
            case .escape: "KEYCODE_BACK"
            }
        case .ios:
            switch self {
            case .enter: "40"
            case .backspace: "42"
            case .tab: "43"
            case .escape: "41"
            }
        case .macos:
            switch self {
            case .enter: "return"
            case .backspace: "delete"
            case .tab: "tab"
            case .escape: "esc"
            }
        case .linux:
            switch self {
            case .enter: "Return"
            case .backspace: "BackSpace"
            case .tab: "Tab"
            case .escape: "Escape"
            }
        case .windows, .web:
            switch self {
            case .enter: "enter"
            case .backspace: "backspace"
            case .tab: "tab"
            case .escape: "esc"
            }
        }
    }
}
#endif
