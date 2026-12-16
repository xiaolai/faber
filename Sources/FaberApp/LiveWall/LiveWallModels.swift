#if !FABER_APP_STORE
#if canImport(AppKit)
import AppKit
#endif
import CoreGraphics
import FaberRuntime
import Foundation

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
enum PinnedIssueExportFormat: String, CaseIterable, Identifiable, Hashable, Sendable {
    case json
    case markdown

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .json: "JSON"
        case .markdown: "Markdown"
        }
    }
}

// MARK: - Pinned Issue Model & Exporter

/// Normalized `[0, 1]` point on a live surface frame.
struct NormalizedSurfacePoint: Codable, Equatable, Hashable, Sendable {
    let x: Double
    let y: Double

    init(x: Double, y: Double) {
        self.x = min(max(x, 0), 1)
        self.y = min(max(y, 0), 1)
    }

    var formattedLabel: String {
        String(format: "(%.2f, %.2f)", x, y)
    }
}

/// Visual defect or review annotation pinned directly onto a Live Wall platform frame.
struct PinnedIssue: Codable, Equatable, Hashable, Identifiable, Sendable {
    let id: UUID
    let routeId: String
    let platform: LivePlatform
    let fixture: String
    let theme: LiveTheme
    let posture: DevicePosture
    let normalizedPoint: NormalizedSurfacePoint
    var note: String
    let createdAt: String

    init(
        id: UUID = UUID(),
        routeId: String,
        platform: LivePlatform,
        fixture: String,
        theme: LiveTheme,
        posture: DevicePosture,
        normalizedPoint: NormalizedSurfacePoint,
        note: String,
        createdAt: String = ISO8601DateFormatter().string(from: Date())
    ) {
        self.id = id
        self.routeId = routeId
        self.platform = platform
        self.fixture = fixture
        self.theme = theme
        self.posture = posture
        self.normalizedPoint = normalizedPoint
        self.note = note
        self.createdAt = createdAt
    }
}

/// Structured JSON payload exported by "Export Pinned Issues".
struct PinnedIssuesExportBundle: Codable, Equatable, Sendable {
    let app: String
    let exportedAt: String
    let issueCount: Int
    let issues: [PinnedIssue]
}

/// Pure deterministic formatter for exporting Pinned Issues as JSON or Markdown fix briefs.
enum PinnedIssueExporter {
    static func exportJSON(app: String, issues: [PinnedIssue]) -> String {
        let bundle = PinnedIssuesExportBundle(
            app: app,
            exportedAt: ISO8601DateFormatter().string(from: Date()),
            issueCount: issues.count,
            issues: issues
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(bundle),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    static func exportMarkdown(app: String, issues: [PinnedIssue]) -> String {
        var lines: [String] = [
            "# Faber Live Wall Fix Brief — \(app)",
            "",
            "- Pinned issues: \(issues.count)",
            "",
        ]
        if issues.isEmpty {
            lines.append("_No pinned issues recorded._")
            return lines.joined(separator: "\n")
        }

        for (index, issue) in issues.enumerated() {
            let num = index + 1
            let noteText = issue.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "(no note)"
                : issue.note.trimmingCharacters(in: .whitespacesAndNewlines)
            lines.append("## #\(num) `\(issue.routeId)` on `\(issue.platform.rawValue)`")
            lines.append("- **Fixture:** \(issue.fixture)")
            lines.append("- **Theme:** \(issue.theme.rawValue)")
            lines.append("- **Posture:** \(issue.posture.rawValue)")
            lines.append("- **Normalized Point:** \(issue.normalizedPoint.formattedLabel)")
            lines.append("- **Note:** \(noteText)")
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - LivePlatform UI Helpers

extension LivePlatform {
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
