import AppKit
import CoreGraphics
import FaberProtocol
import Foundation
import SwiftUI

/// Outcome of inspecting process launch arguments for a plugin-owned design fixture scene.
public struct FaberPluginFixtureOutcome: Equatable, Sendable {
    public var active: Bool
    public var sceneID: String?
    public var validationError: String?
    public var targetLensID: String?

    public init(
        active: Bool = false,
        sceneID: String? = nil,
        validationError: String? = nil,
        targetLensID: String? = nil
    ) {
        self.active = active
        self.sceneID = sceneID
        self.validationError = validationError
        self.targetLensID = targetLensID
    }

    public static let inactive = FaberPluginFixtureOutcome()
}

/// Narrow host callbacks passed to a mounted `FaberPluginUI` so plugins never couple to `WorkbenchViewModel`.
@MainActor
public struct FaberPluginHostActions {
    public var projectDisplayName: () -> String
    public var projectURL: () -> URL?
    public var primaryBundleIdentifier: () -> String?
    public var canReplaceReview: () -> Bool
    public var openProjectImporter: () -> Void
    public var activateHostLens: (_ lensID: String) -> Void
    public var switchToWorkbenchMode: () -> Void
    public var activeLensID: () -> String?
    public var activeWorkspaceID: () -> String?

    public init(
        projectDisplayName: @escaping () -> String,
        projectURL: @escaping () -> URL?,
        primaryBundleIdentifier: @escaping () -> String?,
        canReplaceReview: @escaping () -> Bool,
        openProjectImporter: @escaping () -> Void,
        activateHostLens: @escaping (_ lensID: String) -> Void,
        switchToWorkbenchMode: @escaping () -> Void,
        activeLensID: @escaping () -> String? = { nil },
        activeWorkspaceID: @escaping () -> String? = { nil }
    ) {
        self.projectDisplayName = projectDisplayName
        self.projectURL = projectURL
        self.primaryBundleIdentifier = primaryBundleIdentifier
        self.canReplaceReview = canReplaceReview
        self.openProjectImporter = openProjectImporter
        self.activateHostLens = activateHostLens
        self.switchToWorkbenchMode = switchToWorkbenchMode
        self.activeLensID = activeLensID
        self.activeWorkspaceID = activeWorkspaceID
    }
}

/// Menu placement slot inside the host app's `.commands`.
public enum FaberPluginCommandPlacement: String, Sendable {
    case afterNewItem
    case afterToolbar
}

/// Placement slot inside the host workbench shell.
public enum FaberPluginPlacement: String, Sendable {
    case primaryWorkbench
    case secondaryTool
}

/// Normalized keyboard shortcut chord used for deterministic collision detection across
/// host shell commands and plugin-contributed `MenuCommandsPlugin` sections.
public struct FaberShortcutChord: Hashable, Sendable {
    public let key: Character
    public let command: Bool
    public let shift: Bool
    public let option: Bool
    public let control: Bool

    public init(key: KeyEquivalent, modifiers: EventModifiers) {
        let raw = key.character
        let hasImplicitShift = raw.isASCII && raw.isUppercase
        self.key = raw.isASCII ? Character(String(raw).lowercased()) : raw
        self.command = modifiers.contains(.command)
        self.shift = modifiers.contains(.shift) || hasImplicitShift
        self.option = modifiers.contains(.option)
        self.control = modifiers.contains(.control)
    }
}

/// Declarative menu command entry contributed by a `MenuCommandsPlugin`.
@MainActor
public struct FaberPluginCommandItem: Identifiable {
    public enum Kind {
        case button(action: () -> Void)
        case toggle(isOn: Binding<Bool>)
        case divider
    }

    public let id: String
    public let title: String
    public let shortcutKey: KeyEquivalent?
    public let shortcutModifiers: EventModifiers
    public let isDisabled: Bool
    public let kind: Kind

    public init(
        id: String,
        title: String,
        shortcutKey: KeyEquivalent? = nil,
        shortcutModifiers: EventModifiers = .command,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.id = id
        self.title = title
        self.shortcutKey = shortcutKey
        self.shortcutModifiers = shortcutModifiers
        self.isDisabled = isDisabled
        self.kind = .button(action: action)
    }

    public init(
        id: String,
        title: String,
        shortcutKey: KeyEquivalent? = nil,
        shortcutModifiers: EventModifiers = .command,
        isDisabled: Bool = false,
        isOn: Binding<Bool>
    ) {
        self.id = id
        self.title = title
        self.shortcutKey = shortcutKey
        self.shortcutModifiers = shortcutModifiers
        self.isDisabled = isDisabled
        self.kind = .toggle(isOn: isOn)
    }

    public static func divider(id: String) -> Self {
        Self(id: id, title: "", shortcutKey: nil, shortcutModifiers: [], isDisabled: false, kind: .divider)
    }

    /// Returns a copy of this command item without its keyboard shortcut binding.
    public func strippingShortcut() -> Self {
        Self(
            id: id,
            title: title,
            shortcutKey: nil,
            shortcutModifiers: [],
            isDisabled: isDisabled,
            kind: kind
        )
    }

    private init(
        id: String,
        title: String,
        shortcutKey: KeyEquivalent?,
        shortcutModifiers: EventModifiers,
        isDisabled: Bool,
        kind: Kind
    ) {
        self.id = id
        self.title = title
        self.shortcutKey = shortcutKey
        self.shortcutModifiers = shortcutModifiers
        self.isDisabled = isDisabled
        self.kind = kind
    }
}

/// Group of plugin-contributed menu items placed in a host menu slot.
@MainActor
public struct FaberPluginCommandSection: Identifiable {
    public let id: String
    public let placement: FaberPluginCommandPlacement
    public let items: [FaberPluginCommandItem]

    public init(id: String, placement: FaberPluginCommandPlacement, items: [FaberPluginCommandItem]) {
        self.id = id
        self.placement = placement
        self.items = items
    }
}

/// Deterministically merges `MenuCommandsPlugin` sections in registry priority order,
/// stripping colliding keyboard shortcuts so host shell bindings and higher-priority
/// plugins always take precedence.
public enum FaberPluginCommandResolver {
    public static let reservedHostChords: Set<FaberShortcutChord> = {
        var chords: [FaberShortcutChord] = [
            FaberShortcutChord(key: "d", modifiers: [.command, .shift]),
            FaberShortcutChord(key: "o", modifiers: .command),
            FaberShortcutChord(key: "r", modifiers: [.command, .shift]),
            FaberShortcutChord(key: "s", modifiers: [.command, .control]),
            FaberShortcutChord(key: "i", modifiers: [.command, .option]),
            FaberShortcutChord(key: "0", modifiers: .command),
            FaberShortcutChord(key: "i", modifiers: [.command, .shift]),
            FaberShortcutChord(key: "h", modifiers: [.command, .shift]),
            FaberShortcutChord(key: "0", modifiers: [.command, .option, .control]),
        ]
        for digit in ["1", "2", "3", "4", "5", "6"] as [KeyEquivalent] {
            chords.append(FaberShortcutChord(key: digit, modifiers: .command))
        }
        return Set(chords)
    }()

    @MainActor
    public static func resolveSections(
        from plugins: [any FaberPluginUI],
        host: FaberPluginHostActions,
        additionalReservedChords: Set<FaberShortcutChord> = []
    ) -> [FaberPluginCommandSection] {
        var claimed = reservedHostChords.union(additionalReservedChords)
        var resolved: [FaberPluginCommandSection] = []
        for plugin in plugins {
            guard let menuPlugin = plugin as? any MenuCommandsPlugin else { continue }
            for section in menuPlugin.makeCommandSections(host: host) {
                let items = section.items.map { item -> FaberPluginCommandItem in
                    guard let key = item.shortcutKey, !item.isDisabled else {
                        return item
                    }
                    let chord = FaberShortcutChord(key: key, modifiers: item.shortcutModifiers)
                    if claimed.contains(chord) {
                        return item.strippingShortcut()
                    }
                    claimed.insert(chord)
                    return item
                }
                resolved.append(
                    FaberPluginCommandSection(
                        id: "\(plugin.plugin.id)::\(section.id)",
                        placement: section.placement,
                        items: items
                    )
                )
            }
        }
        return resolved
    }
}

/// Lean Tier-2 compile-time SwiftUI plugin mounting contract.
///
/// Strictly isolated from `SQLiteLedger`, `FaberDaemonCore`, and sibling plugins.
/// Optional host integrations live in dedicated capability protocols below so plugins
/// never carry empty no-op stubs.
@MainActor
public protocol FaberPluginUI: AnyObject {
    var plugin: any FaberPlugin { get }
    var lensID: String { get }
    var displayName: String { get }
    var symbolName: String { get }
    var placement: FaberPluginPlacement { get }
    var shortcutHint: Character? { get }

    func makeSidebarView() -> AnyView
    func makeStageView() -> AnyView
    func makeInspectorView() -> AnyView
    func makeStageHeaderBar(host: FaberPluginHostActions) -> AnyView
    var showsStageHeaderBar: Bool { get }
}

public extension FaberPluginUI {
    var showsStageHeaderBar: Bool { true }

    func makeStageHeaderBar(host: FaberPluginHostActions) -> AnyView {
        AnyView(EmptyView())
    }
}

/// Opt-in capability for plugins that support isolated design fixture launch scenes.
@MainActor
public protocol FixtureCapablePlugin: FaberPluginUI {
    func configureFixtureMode(_ isFixtureMode: Bool)
    func parseFixtureLaunch(arguments: [String], environment: [String: String]) -> FaberPluginFixtureOutcome
    func makeIsolatedFixtureDefaults() -> UserDefaults?
    func applyFixtureIfActive()
}

/// Opt-in capability for plugins that expose an export sheet route target.
@MainActor
public protocol ExportSheetOpeningPlugin: FaberPluginUI {
    func openExportSheet()
}

/// Opt-in capability for plugins that contribute dynamic macOS menu bar commands.
@MainActor
public protocol MenuCommandsPlugin: FaberPluginUI {
    func makeCommandSections(host: FaberPluginHostActions) -> [FaberPluginCommandSection]
    /// Observable values read during `Commands.body` so SwiftUI re-evaluates dynamic menu
    /// enablement, shortcuts, and toggle checkmarks immediately when plugin state changes.
    var commandStateSnapshot: [String] { get }
}

public extension MenuCommandsPlugin {
    var commandStateSnapshot: [String] { [] }
}

/// Opt-in capability for plugins that supply the macOS menu bar template icon.
@MainActor
public protocol TrayIconPlugin: FaberPluginUI {
    func makeTrayTemplateImage(pointSize: CGFloat) -> NSImage?
}

/// Opt-in capability for plugins that maintain live filesystem or asset watchers.
@MainActor
public protocol LiveWatchPlugin: FaberPluginUI {
    func startLiveWatch()
    func stopLiveWatch()
}

/// Opt-in capability for plugins that persist unsaved state across self-update restarts.
@MainActor
public protocol UpdateSnapshotPlugin: FaberPluginUI {
    func savePendingUpdateSnapshot() throws
    func restorePendingUpdateSnapshotIfPresent() -> Bool
    func clearPendingUpdateSnapshot()
}

/// Opt-in capability for plugins that sync state with the host workbench's active project.
@MainActor
public protocol ProjectSyncPlugin: FaberPluginUI {
    func applyStartupPolicy(
        hasProject: Bool,
        restoredPendingUpdate: Bool,
        projectName: String,
        bundleIdentifier: String?,
        projectURL: URL?
    )
    func syncFromHostProject(
        name: String,
        bundleIdentifier: String?,
        projectURL: URL?,
        forceReload: Bool
    )
}

/// Opt-in capability for plugins that attach sheets or file importers to the host shell.
@MainActor
public protocol DialogAttachingPlugin: FaberPluginUI {
    func attachDialogs(to content: AnyView, fixtureMode: Bool) -> AnyView
}

/// Opt-in capability for plugins that publish a preview thumbnail image to the host sidebar.
@MainActor
public protocol PreviewImagePlugin: FaberPluginUI {
    var usedNativePreview: Bool { get }
    var previewImage: CGImage? { get }
}

/// Main-actor host registry for statically linked Tier-2 `FaberPluginUI` modules.
@MainActor
public final class FaberPluginUIRegistry {
    public static let shared = FaberPluginUIRegistry()

    private var pluginsByID: [String: any FaberPluginUI] = [:]
    private var pluginsByLensID: [String: any FaberPluginUI] = [:]

    public init() {}

    public func register(_ pluginUI: any FaberPluginUI) {
        pluginsByID[pluginUI.plugin.id] = pluginUI
        pluginsByLensID[pluginUI.lensID] = pluginUI
    }

    public func plugin(id: String) -> (any FaberPluginUI)? {
        pluginsByID[id]
    }

    public func plugin(forLensID lensID: String) -> (any FaberPluginUI)? {
        pluginsByLensID[lensID]
    }

    public func allPlugins() -> [any FaberPluginUI] {
        pluginsByID.values.sorted { lhs, rhs in
            if lhs.plugin.manifest.match.priority != rhs.plugin.manifest.match.priority {
                return lhs.plugin.manifest.match.priority > rhs.plugin.manifest.match.priority
            }
            return lhs.plugin.id < rhs.plugin.id
        }
    }

    public func secondaryToolPlugins() -> [any FaberPluginUI] {
        allPlugins().filter { $0.placement == .secondaryTool }
    }

    public func secondaryToolPlugin(forLensID lensID: String) -> (any FaberPluginUI)? {
        guard let found = pluginsByLensID[lensID], found.placement == .secondaryTool else {
            return nil
        }
        return found
    }

    /// Deterministically assigns keyboard shortcuts `⌘4`–`⌘9` across registered `.secondaryTool`
    /// plugins in priority order. Pass 1 honors preferred `shortcutHint` digits in `"4"..."9"`;
    /// Pass 2 fills remaining plugins with the lowest unclaimed digit in `"4"..."9"`.
    public func resolvedSecondaryToolShortcuts(
        reservedDigits: Set<Character> = []
    ) -> [(plugin: any FaberPluginUI, digit: Character?)] {
        let candidateDigits: [Character] = ["4", "5", "6", "7", "8", "9"]
        let allowed = Set(candidateDigits)
        var claimed = reservedDigits
        let tools = secondaryToolPlugins()
        var assigned: [String: Character] = [:]

        for tool in tools {
            if let hint = tool.shortcutHint, allowed.contains(hint), !claimed.contains(hint) {
                assigned[tool.plugin.id] = hint
                claimed.insert(hint)
            }
        }
        for tool in tools where assigned[tool.plugin.id] == nil {
            if let free = candidateDigits.first(where: { !claimed.contains($0) }) {
                assigned[tool.plugin.id] = free
                claimed.insert(free)
            }
        }
        return tools.map { (plugin: $0, digit: assigned[$0.plugin.id]) }
    }

    public func resetForTesting() {
        pluginsByID.removeAll()
        pluginsByLensID.removeAll()
    }
}
