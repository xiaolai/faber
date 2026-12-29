import Foundation

/// Deterministic launch/automation routes accepted via `--faber-route <route>` or `FABER_ROUTE`.
/// Mirrors the `routes:` keys declared in `faber.yaml`.
public enum FaberAppRoute: String, CaseIterable, Equatable, Sendable {
    case workspace
    case stageRenderer = "stage-renderer"
    case settingsPermissions = "settings-permissions"
    case settingsUpdates = "settings-updates"
    case patchPreviewSheet = "patch-preview-sheet"
    case scarPromotionSheet = "scar-promotion-sheet"
    case tracePopover = "trace-popover"
    case exportSheet = "export-sheet"
    case healthDoctorSheet = "health-doctor-sheet"
    case designAtlas = "design-atlas"
    case browserPinEditorSheet = "browser-pin-editor-sheet"
    case browserBoardsPopover = "browser-boards-popover"
    case pinConfirmPopover = "pin-confirm-popover"
    case consoleEvidenceSheet = "console-evidence-sheet"
    case consoleNotePopover = "console-note-popover"
    case screenSharingSheet = "screen-sharing-sheet"

    /// Settings tab identifier when the route opens the macOS Settings scene.
    public var settingsTab: String? {
        switch self {
        case .settingsPermissions: "permissions"
        case .settingsUpdates: "updates"
        default: nil
        }
    }

    /// Parses `--faber-route <value>` or `--faber-route=<value>` from CLI arguments,
    /// falling back to the `FABER_ROUTE` environment variable.
    /// Returns `(route, error)` so unknown route values fail loudly instead of silently landing on `workspace`.
    public static func parse(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> (route: FaberAppRoute?, error: String?) {
        var rawValue: String?
        var index = 1
        while index < arguments.count {
            let arg = arguments[index]
            if arg == "--faber-route" {
                guard index + 1 < arguments.count else {
                    return (nil, "Missing value for --faber-route.")
                }
                let value = arguments[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                if value.isEmpty || value.hasPrefix("-") {
                    return (nil, "Missing value for --faber-route.")
                }
                rawValue = value
                index += 2
                continue
            }
            if let range = arg.range(of: "--faber-route=") {
                let value = String(arg[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if value.isEmpty {
                    return (nil, "Missing value for --faber-route=.")
                }
                rawValue = value
            }
            index += 1
        }
        if rawValue == nil,
           let envValue = environment["FABER_ROUTE"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envValue.isEmpty {
            rawValue = envValue
        }
        guard let rawValue else {
            return (nil, nil)
        }
        guard let route = FaberAppRoute(rawValue: rawValue) else {
            let valid = Self.allCases.map(\.rawValue).joined(separator: ", ")
            return (nil, "Unknown --faber-route '\(rawValue)'. Valid routes: \(valid)")
        }
        return (route, nil)
    }

    /// Accessibility identifier exposed by the route's root surface when ready.
    public var readyAccessibilityIdentifier: String {
        switch self {
        case .workspace: "faber.workspace.root"
        case .stageRenderer: "faber.stage.root"
        case .settingsPermissions: "faber.settings.permissions.root"
        case .settingsUpdates: "faber.settings.updates.root"
        case .patchPreviewSheet: "faber.review.patch-preview-sheet"
        case .scarPromotionSheet: "faber.review.scar-promotion-sheet"
        case .tracePopover: "faber.review.trace-popover"
        case .exportSheet: "export.sheet"
        case .healthDoctorSheet: "faber.health-doctor.sheet"
        case .designAtlas: "faber.design-atlas.root"
        case .browserPinEditorSheet: "faber.browser.pin-editor-sheet"
        case .browserBoardsPopover: "faber.browser.boards-popover"
        case .pinConfirmPopover: "faber.workbench.pin-confirm-popover"
        case .consoleEvidenceSheet: "faber.console.evidence-sheet"
        case .consoleNotePopover: "faber.console.note-popover"
        case .screenSharingSheet: "faber.workbench.screen-sharing-sheet"
        }
    }
}
