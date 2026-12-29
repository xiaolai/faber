import FaberPluginHostUI
import Foundation
import Observation
import SwiftUI

/// Descriptor for an entry rendered dynamically inside the host shell `Tools` menu.
public struct FaberSecondaryToolMenuItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let lensID: String
    public let displayName: String
    public let symbolName: String
    public let shortcutDigit: Character?
    public let isActive: Bool
}

/// Outcome of inspecting `FABER_OPEN_LENS` / `FABER_UNIVERSAL_SCENE` against the plugin registry.
public enum FaberLaunchEnvironmentResult {
    case secondaryPlugin(any FaberPluginUI)
    case coreLens(String)
    case none
}

/// Shared production wiring connecting `FaberWorkbenchHostUI`, `FaberWorkspaceNavigationState`,
/// and `FaberPluginUIRegistry` (used by both `FaberApp` and integration tests).
public enum FaberAppShellWiring {
    @MainActor
    public static func bind(
        workbenchHost: any FaberWorkbenchHostUI,
        shellState: FaberWorkspaceNavigationState,
        registry: FaberPluginUIRegistry = .shared
    ) {
        workbenchHost.activeLensIDProvider = { [weak shellState] in
            shellState?.activeLensID ?? FaberWorkspaceNavigationState.defaultLensID
        }
        workbenchHost.onOpenSecondaryLensRequested = { [weak shellState] lensID in
            shellState?.selectWorkspace(FaberWorkspaceNavigationState.workbenchWorkspaceID)
            shellState?.selectLens(lensID)
        }
        workbenchHost.onExternalNavigationRequested = { [weak shellState] workspaceID, lensID in
            if let workspaceID {
                shellState?.selectWorkspace(workspaceID)
            }
            if let lensID {
                shellState?.selectLens(lensID)
            }
        }
        workbenchHost.onCoreLensChanged = { [weak shellState] lensID in
            // Do not let a delayed core-lens update dismiss an active secondary tool plugin.
            guard let shellState,
                  shellState.activeSecondaryPlugin(in: registry) == nil,
                  shellState.activeLensID != lensID else { return }
            shellState.selectLens(lensID)
        }
        workbenchHost.onHostProjectChanged = { name, bundleIdentifier, projectURL, forceReload in
            for plugin in registry.allPlugins() {
                (plugin as? any ProjectSyncPlugin)?.syncFromHostProject(
                    name: name,
                    bundleIdentifier: bundleIdentifier,
                    projectURL: projectURL,
                    forceReload: forceReload
                )
            }
        }
    }
}

/// Observable host-shell navigation state shared between menu bar commands,
/// `FaberApp`, and `FaberMainWindowView`. Holds zero dependency on `FaberPluginUICraft`.
@Observable
@MainActor
public final class FaberWorkspaceNavigationState {
    public static let activeWorkspaceKey = "faber.ui.activeWorkspace"
    public static let workbenchWorkspaceID = "workbench"
    public static let designAtlasWorkspaceID = "designAtlas"
    public static let defaultLensID = "focus"

    @ObservationIgnored private let defaults: UserDefaults

    public var activeWorkspaceID: String {
        didSet {
            guard activeWorkspaceID != oldValue else { return }
            defaults.set(activeWorkspaceID, forKey: Self.activeWorkspaceKey)
        }
    }

    public var activeLensID: String
    public var requestedSettingsTab: String?
    public var activeRoute: FaberAppRoute?

    public init(
        defaults: UserDefaults,
        isExportSheetFixture: Bool = false,
        fixtureTargetLensID: String? = nil,
        defaultLensID: String = FaberWorkspaceNavigationState.defaultLensID
    ) {
        self.defaults = defaults
        if isExportSheetFixture {
            self.activeWorkspaceID = Self.workbenchWorkspaceID
            self.activeLensID = fixtureTargetLensID ?? "icon"
            defaults.set(Self.workbenchWorkspaceID, forKey: Self.activeWorkspaceKey)
        } else if let persistedRaw = defaults.string(forKey: Self.activeWorkspaceKey) {
            let resolved = Self.resolvePersistedDirectMode(rawValue: persistedRaw)
            self.activeWorkspaceID = resolved.workspaceID
            self.activeLensID = resolved.initialLensID ?? defaultLensID
            if persistedRaw == "iconStudio" {
                defaults.set(resolved.workspaceID, forKey: Self.activeWorkspaceKey)
            }
        } else {
            self.activeWorkspaceID = Self.workbenchWorkspaceID
            self.activeLensID = defaultLensID
        }
    }

    /// Migrates persisted `faber.ui.activeWorkspace` values into the 2-mode shell:
    /// legacy `"iconStudio"` maps to `("workbench", "icon")`.
    public static func resolvePersistedDirectMode(
        rawValue: String
    ) -> (workspaceID: String, initialLensID: String?) {
        switch rawValue {
        case "iconStudio":
            return (workbenchWorkspaceID, "icon")
        case designAtlasWorkspaceID:
            return (designAtlasWorkspaceID, nil)
        default:
            return (workbenchWorkspaceID, nil)
        }
    }

    public var workspaceBinding: Binding<String> {
        Binding(
            get: { self.activeWorkspaceID },
            set: { self.activeWorkspaceID = $0 }
        )
    }

    public var lensBinding: Binding<String> {
        Binding(
            get: { self.activeLensID },
            set: { self.activeLensID = $0 }
        )
    }

    public func selectWorkspace(_ workspaceID: String) {
        activeWorkspaceID = workspaceID
    }

    public func selectLens(_ lensID: String) {
        activeLensID = lensID
    }

    public func applyRoute(_ route: FaberAppRoute) {
        activeRoute = route
        switch route {
        case .workspace:
            activeWorkspaceID = Self.workbenchWorkspaceID
            activeLensID = Self.defaultLensID
        case .stageRenderer:
            activeWorkspaceID = Self.workbenchWorkspaceID
            activeLensID = "stage"
        case .settingsPermissions, .settingsUpdates:
            requestedSettingsTab = route.settingsTab
        case .patchPreviewSheet, .scarPromotionSheet, .tracePopover:
            activeWorkspaceID = Self.workbenchWorkspaceID
            activeLensID = "artifacts"
        case .exportSheet:
            activeWorkspaceID = Self.workbenchWorkspaceID
            activeLensID = "icon"
        case .healthDoctorSheet, .pinConfirmPopover, .consoleEvidenceSheet, .consoleNotePopover, .screenSharingSheet:
            activeWorkspaceID = Self.workbenchWorkspaceID
        case .designAtlas:
            activeWorkspaceID = Self.designAtlasWorkspaceID
        case .browserPinEditorSheet, .browserBoardsPopover:
            activeWorkspaceID = Self.workbenchWorkspaceID
            activeLensID = "compare"
        }
    }

    /// Resolves the active `.secondaryTool` plugin from the registry when in Workbench mode.
    public func activeSecondaryPlugin(in registry: FaberPluginUIRegistry) -> (any FaberPluginUI)? {
        guard activeWorkspaceID == Self.workbenchWorkspaceID else { return nil }
        return registry.secondaryToolPlugin(forLensID: activeLensID)
    }

    /// Label and SF Symbol shown on the leading `Tools` menu button in the host toolbar.
    public func activeToolsMenuLabel(in registry: FaberPluginUIRegistry) -> (title: String, symbol: String) {
        if activeWorkspaceID == Self.designAtlasWorkspaceID {
            return ("Design Atlas", "book.closed")
        }
        if let activeTool = activeSecondaryPlugin(in: registry) {
            return (activeTool.displayName, activeTool.symbolName)
        }
        return ("Tools", "square.grid.2x2")
    }

    /// Builds the dynamic `Tools` menu entries directly from `FaberPluginUIRegistry`
    /// with deterministic `⌘4`–`⌘9` shortcut assignments.
    public func secondaryToolMenuItems(in registry: FaberPluginUIRegistry) -> [FaberSecondaryToolMenuItem] {
        registry.resolvedSecondaryToolShortcuts().map { entry in
            let plugin = entry.plugin
            return FaberSecondaryToolMenuItem(
                id: plugin.plugin.id,
                lensID: plugin.lensID,
                displayName: plugin.displayName,
                symbolName: plugin.symbolName,
                shortcutDigit: entry.digit,
                isActive: activeWorkspaceID == Self.workbenchWorkspaceID && activeLensID == plugin.lensID
            )
        }
    }

    /// Resolves `FABER_OPEN_LENS` and `FABER_UNIVERSAL_SCENE` strictly through
    /// `FaberPluginUIRegistry.shared.plugin(forLensID:)` (zero hardcoded lens switches).
    @discardableResult
    public func applyLaunchEnvironment(
        _ environment: [String: String],
        registry: FaberPluginUIRegistry,
        coreLensIDs: Set<String> = ["focus", "compare", "review"]
    ) -> FaberLaunchEnvironmentResult {
        if let requested = environment["FABER_OPEN_LENS"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !requested.isEmpty {
            if let plugin = registry.plugin(forLensID: requested), plugin.placement == .secondaryTool {
                activeWorkspaceID = Self.workbenchWorkspaceID
                activeLensID = plugin.lensID
                return .secondaryPlugin(plugin)
            }
            if coreLensIDs.contains(requested) {
                activeWorkspaceID = Self.workbenchWorkspaceID
                activeLensID = requested
                return .coreLens(requested)
            }
        }
        if environment["FABER_UNIVERSAL_SCENE"] != nil,
           let artifactsPlugin = registry.plugin(forLensID: "artifacts") {
            activeWorkspaceID = Self.workbenchWorkspaceID
            activeLensID = artifactsPlugin.lensID
            return .secondaryPlugin(artifactsPlugin)
        }
        return .none
    }
}
