#if !FABER_APP_STORE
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
#endif
