import AppKit
import FaberCore
import FaberIconCore
import FaberPluginHostUI
import FaberProtocol
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Validation error thrown when an unknown design scene, fixture, or appearance is supplied.
public enum FaberDesignFixtureLaunchError: Error, Equatable, LocalizedError {
    case unknownSceneOrFixture(String)
    case unknownAppearance(String)
    case invalidSelection

    public var errorDescription: String? {
        switch self {
        case .unknownSceneOrFixture(let raw):
            return "Unknown design scene/fixture '\(raw)'. Expected '\(FaberDesignFixtureLaunchConfig.canonicalExportSheetSceneID)'."
        case .invalidSelection: return "Invalid design fixture selection."
        case .unknownAppearance(let raw):
            return "Unknown design fixture appearance '\(raw)'. Expected one of: default-light, light, dark, clear, tinted."
        }
    }
}

/// Restricted fixture launch configuration parsed from CLI flags (`--design-scene` / `--design-fixture`)
/// or environment (`FABER_DESIGN_SCENE` / `FABER_DESIGN_FIXTURE`). Owned by `FaberPluginIconStudio`.
public struct FaberDesignFixtureLaunchConfig: Equatable, Sendable {
    public static let canonicalExportSheetSceneID = "icon-studio.export-sheet"
    public static let canonicalExportFixtureAppName = "Faber Export Fixture"

    public let fixtureID: String?
    public let canonicalSceneID: String?
    public let syntheticAppName: String
    public let appearance: IconAppearance
    public let selectedTargets: Set<PlatformTarget>
    public let failure: FaberDesignFixtureLaunchError?
    public var validationError: String? { failure?.localizedDescription }

    public var isExportSheetFixture: Bool {
        validationError == nil && canonicalSceneID == Self.canonicalExportSheetSceneID
    }

    public static func current() -> FaberDesignFixtureLaunchConfig {
        parse(
            arguments: ProcessInfo.processInfo.arguments,
            environment: ProcessInfo.processInfo.environment
        )
    }

    public static func parseStrict(
        arguments: [String],
        environment: [String: String]
    ) throws -> FaberDesignFixtureLaunchConfig {
        let parsed = parse(arguments: arguments, environment: environment)
        if let error = parsed.failure { throw error }
        return parsed
    }

    public static func parse(
        arguments: [String],
        environment: [String: String]
    ) -> FaberDesignFixtureLaunchConfig {
        let options = IconFixturePolicy.options(arguments, environment: environment)
        let fixtureID = options.scene
        let appName = options.name
        let rawAppearance = options.appearance?.lowercased()
        let plan = IconFixturePolicy.launch(
            scene: fixtureID?.lowercased() ?? "",
            appearance: rawAppearance ?? "",
            targets: options.selection
        )
        let failure: FaberDesignFixtureLaunchError? = switch plan.status {
        case 0: nil
        case 2: .unknownAppearance(rawAppearance ?? "")
        case 3: .invalidSelection
        default: .unknownSceneOrFixture(fixtureID ?? "")
        }
        return FaberDesignFixtureLaunchConfig(
            fixtureID: fixtureID,
            canonicalSceneID: plan.active ? Self.canonicalExportSheetSceneID : nil,
            syntheticAppName: appName,
            appearance: plan.appearance,
            selectedTargets: plan.targets,
            failure: failure
        )
    }

    /// Creates an ephemeral isolated `UserDefaults` domain for fixture launches.
    public static func makeIsolatedDefaults(suiteName: String? = nil) -> (suiteName: String, defaults: UserDefaults) {
        let resolvedSuite = suiteName ?? "review.faber.fixture.\(ProcessInfo.processInfo.processIdentifier).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: resolvedSuite) ?? UserDefaults()
        defaults.removePersistentDomain(forName: resolvedSuite)
        return (resolvedSuite, defaults)
    }

    @MainActor
    func applyIfActive(to studioViewModel: StudioViewModel) {
        guard isExportSheetFixture else { return }
        studioViewModel.project.name = syntheticAppName
        studioViewModel.selectedAppearance = appearance
        studioViewModel.presentIsolatedExportFixture()
    }
}

/// Tier-2 compile-time SwiftUI mounting adapter for `FaberPluginIconStudio`.
@MainActor
public final class IconStudioPluginUI: FaberPluginUI,
    FixtureCapablePlugin,
    ExportSheetOpeningPlugin,
    ProjectSyncPlugin,
    UpdateSnapshotPlugin,
    LiveWatchPlugin,
    DialogAttachingPlugin,
    MenuCommandsPlugin,
    TrayIconPlugin,
    PreviewImagePlugin {
    public let plugin: any FaberPlugin
    public let lensID: String = IconStudioPlugin.lensID
    public let displayName: String = "App Icon"
    public let symbolName: String = "app.dashed"
    public let placement: FaberPluginPlacement = .secondaryTool
    public let shortcutHint: Character? = "4"

    private(set) var viewModel: StudioViewModel
    private var fixtureConfig: FaberDesignFixtureLaunchConfig = .current()

    public init(fixtureMode: Bool = false) {
        if IconComparisonBoard.fallbackImageDecoder == nil {
            IconComparisonBoard.fallbackImageDecoder = { url in
                guard let nsImage = NSImage(contentsOf: url) else { return nil }
                var proposedRect = CGRect(origin: .zero, size: nsImage.size)
                return nsImage.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil)
            }
        }
        self.plugin = IconStudioPlugin()
        self.viewModel = StudioViewModel(fixtureMode: fixtureMode)
    }

    public var isStandaloneMode: Bool { viewModel.isStandaloneIconMode }
    public var usedNativePreview: Bool { viewModel.usedNativeIctool }
    public var previewImage: CGImage? { viewModel.studioPreviewImage ?? viewModel.previewImage }

    public func configureFixtureMode(_ isFixtureMode: Bool) {
        viewModel = StudioViewModel(fixtureMode: isFixtureMode)
    }

    public func parseFixtureLaunch(arguments: [String], environment: [String: String]) -> FaberPluginFixtureOutcome {
        let parsed = FaberDesignFixtureLaunchConfig.parse(arguments: arguments, environment: environment)
        fixtureConfig = parsed
        return FaberPluginFixtureOutcome(
            active: parsed.isExportSheetFixture,
            sceneID: parsed.canonicalSceneID,
            validationError: parsed.validationError,
            targetLensID: parsed.isExportSheetFixture ? lensID : nil
        )
    }

    public func makeIsolatedFixtureDefaults() -> UserDefaults? {
        FaberDesignFixtureLaunchConfig.makeIsolatedDefaults().defaults
    }

    public func applyFixtureIfActive() {
        fixtureConfig.applyIfActive(to: viewModel)
    }

    public func openExportSheet() {
        viewModel.isShowingExportSheet = true
    }

    public func applyStartupPolicy(
        hasProject: Bool,
        restoredPendingUpdate: Bool,
        projectName: String,
        bundleIdentifier: String?,
        projectURL: URL?
    ) {
        let startup = IconFixturePolicy.startup(project: hasProject, restored: restoredPendingUpdate)
        switch startup {
        case .sync, .reload:
            guard let projectURL else { return }
            viewModel.syncFromWorkbenchProject(
                name: projectName,
                bundleIdentifier: bundleIdentifier,
                projectURL: projectURL,
                forceReloadIcons: startup == .reload
            )
        case .standalone:
            viewModel.resumeStandaloneIconMode()
        case .keep:
            break
        }
    }

    public func syncFromHostProject(
        name: String,
        bundleIdentifier: String?,
        projectURL: URL?,
        forceReload: Bool
    ) {
        viewModel.syncFromWorkbenchProject(
            name: name,
            bundleIdentifier: bundleIdentifier,
            projectURL: projectURL,
            forceReloadIcons: forceReload
        )
    }

    public func savePendingUpdateSnapshot() throws {
        try viewModel.savePendingUpdateRecoverySnapshot()
    }

    public func restorePendingUpdateSnapshotIfPresent() -> Bool {
        viewModel.restorePendingUpdateRecoverySnapshotIfPresent()
    }

    public func clearPendingUpdateSnapshot() {
        StudioViewModel.clearPendingUpdateRecoverySnapshot()
    }

    public func startLiveWatch() {
        viewModel.rebindLiveFileWatch()
    }

    public func stopLiveWatch() {
        viewModel.stopLiveFileWatch()
    }

    public func makeSidebarView() -> AnyView {
        AnyView(SidebarView(viewModel: viewModel))
    }

    public func makeStageHeaderBar(host: FaberPluginHostActions) -> AnyView {
        AnyView(IconLensStageHeaderView(viewModel: viewModel, host: host))
    }

    public func makeStageView() -> AnyView {
        AnyView(CenterStageView(viewModel: viewModel))
    }

    public func makeInspectorView() -> AnyView {
        AnyView(InspectorView(viewModel: viewModel))
    }

    public func attachDialogs(to content: AnyView, fixtureMode: Bool) -> AnyView {
        AnyView(content.modifier(StudioDialogsModifier(viewModel: viewModel, fixtureMode: fixtureMode)))
    }

    public var commandStateSnapshot: [String] {
        let vm = viewModel
        return [
            "\(vm.project.foregroundLayers.count)",
            vm.selectedLayerID?.uuidString ?? "none",
            vm.selectedLayerIndex.map(String.init) ?? "none",
            "\(vm.showKeylineGrid)",
            vm.activeImporter?.rawValue ?? "none",
        ]
    }

    public func makeCommandSections(host: FaberPluginHostActions) -> [FaberPluginCommandSection] {
        let vm = viewModel
        func isIconLensActive() -> Bool {
            let workspaceOK = (host.activeWorkspaceID() ?? "workbench") == "workbench"
            let lensOK = (host.activeLensID() ?? IconStudioPlugin.lensID) == IconStudioPlugin.lensID
            return workspaceOK && lensOK
        }
        let inIconLens = isIconLensActive()
        let layerCount = vm.project.foregroundLayers.count
        let selectedIndex = vm.selectedLayerIndex
        let canMoveUp = inIconLens && layerCount >= 2 && selectedIndex.map { $0 > 0 } == true
        let canMoveDown = inIconLens && layerCount >= 2 && selectedIndex.map { $0 < layerCount - 1 } == true
        return [
            FaberPluginCommandSection(
                id: "faber.icon-asset.file",
                placement: .afterNewItem,
                items: [
                    .divider(id: "icon-file-divider"),
                    FaberPluginCommandItem(
                        id: "icon.import-foreground",
                        title: "Import Foreground…",
                        shortcutKey: inIconLens ? "i" : nil,
                        shortcutModifiers: .command,
                        isDisabled: !inIconLens
                    ) {
                        guard isIconLensActive() else { return }
                        vm.isImportingForeground = true
                    },
                    FaberPluginCommandItem(
                        id: "icon.sample-background",
                        title: "Sample Background Texture…",
                        shortcutKey: inIconLens ? "b" : nil,
                        shortcutModifiers: [.command, .shift],
                        isDisabled: !inIconLens
                    ) {
                        guard isIconLensActive() else { return }
                        vm.isSamplingBackground = true
                    },
                    FaberPluginCommandItem(
                        id: "icon.export-all",
                        title: "Export All Platforms…",
                        shortcutKey: inIconLens ? "e" : nil,
                        shortcutModifiers: .command,
                        isDisabled: !inIconLens
                    ) {
                        guard isIconLensActive() else { return }
                        vm.isShowingExportSheet = true
                    },
                ]
            ),
            FaberPluginCommandSection(
                id: "faber.icon-asset.view",
                placement: .afterToolbar,
                items: [
                    .divider(id: "icon-view-divider"),
                    FaberPluginCommandItem(
                        id: "icon.compare",
                        title: "Compare Icons",
                        shortcutKey: inIconLens ? "9" : nil,
                        shortcutModifiers: .command,
                        isDisabled: !inIconLens
                    ) {
                        guard isIconLensActive() else { return }
                        vm.contextMode = .compare
                    },
                    FaberPluginCommandItem(
                        id: "icon.move-layer-up",
                        title: "Move Layer Up",
                        shortcutKey: inIconLens ? .upArrow : nil,
                        shortcutModifiers: [.command, .option],
                        isDisabled: !canMoveUp
                    ) {
                        guard isIconLensActive() else { return }
                        vm.moveSelectedLayer(by: -1, undoManager: vm.activeUndoManager)
                    },
                    FaberPluginCommandItem(
                        id: "icon.move-layer-down",
                        title: "Move Layer Down",
                        shortcutKey: inIconLens ? .downArrow : nil,
                        shortcutModifiers: [.command, .option],
                        isDisabled: !canMoveDown
                    ) {
                        guard isIconLensActive() else { return }
                        vm.moveSelectedLayer(by: 1, undoManager: vm.activeUndoManager)
                    },
                    .divider(id: "icon-grid-divider"),
                    FaberPluginCommandItem(
                        id: "icon.keyline-grid",
                        title: "Show Apple Keyline Grid",
                        shortcutKey: inIconLens ? "g" : nil,
                        shortcutModifiers: .command,
                        isDisabled: !inIconLens,
                        isOn: Binding(
                            get: { vm.showKeylineGrid },
                            set: { vm.showKeylineGrid = $0 }
                        )
                    ),
                ]
            ),
        ]
    }

    public func makeTrayTemplateImage(pointSize: CGFloat) -> NSImage? {
        guard let svgData = StarterArtwork.loadIconTemplateSVGData(),
              let cgImage = try? SVGRasterizer.rasterize(data: svgData, canvasSize: Int(pointSize * 2))
        else {
            return nil
        }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: pointSize, height: pointSize))
        image.isTemplate = true
        return image
    }
}

private struct IconLensStageHeaderView: View {
    @Bindable var viewModel: StudioViewModel
    let host: FaberPluginHostActions

    private var isLinkedToWorkbenchProject: Bool {
        host.projectURL() != nil && !viewModel.isStandaloneIconMode
    }

    var body: some View {
        HStack(spacing: StudioMetrics.spaceMD) {
            Menu {
                if isLinkedToWorkbenchProject {
                    Text("Linked to \(host.projectDisplayName())")
                    Divider()
                } else if let projectURL = host.projectURL() {
                    Button {
                        viewModel.syncFromWorkbenchProject(
                            name: host.projectDisplayName(),
                            bundleIdentifier: host.primaryBundleIdentifier(),
                            projectURL: projectURL,
                            forceReloadIcons: true
                        )
                    } label: {
                        Label("Link to \(host.projectDisplayName())", systemImage: "link")
                    }
                    Divider()
                }
                Button {
                    viewModel.enterStandaloneIconMode()
                } label: {
                    Label("New Standalone Icon", systemImage: "app.dashed")
                }
                Button {
                    host.openProjectImporter()
                } label: {
                    Label("Open Project or PNG…", systemImage: "folder.badge.plus")
                }
                .disabled(!host.canReplaceReview())
            } label: {
                HStack(spacing: StudioMetrics.spaceXS) {
                    Image(systemName: isLinkedToWorkbenchProject ? "link" : "app.dashed")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isLinkedToWorkbenchProject ? Color.accentColor : Color.secondary)
                    Text(isLinkedToWorkbenchProject ? host.projectDisplayName() : "Standalone Icon")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
            }
            .menuStyle(.borderedButton)
            .controlSize(.small)
            .fixedSize()
            .help(
                isLinkedToWorkbenchProject
                    ? "Linked to \(host.projectDisplayName()) — switch to Standalone Icon or open another project"
                    : "Standalone Icon — link to a Workbench project or start a new standalone icon"
            )

            ContextNavigatorBar(viewModel: viewModel)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, StudioMetrics.spaceLG)
        .frame(height: StudioMetrics.stageEnvironmentBarHeight)
        .background(.bar)
    }
}

private struct StudioDialogsModifier: ViewModifier {
    @Bindable var viewModel: StudioViewModel
    var fixtureMode: Bool = false
    @Environment(\.undoManager) private var undoManager
    @State private var lastImporterKind: StudioViewModel.StudioImporterKind?

    func body(content: Content) -> some View {
        let isImporterPresented = Binding<Bool>(
            get: { viewModel.activeImporter != nil },
            set: { presented in
                if !presented {
                    viewModel.activeImporter = nil
                }
            }
        )
        let activeKind = viewModel.activeImporter ?? lastImporterKind

        content
            .onChange(of: viewModel.activeImporter, initial: true) { _, newValue in
                if let newValue {
                    lastImporterKind = newValue
                }
            }
            .background {
                ZStack {
                    Color.clear
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .fileImporter(
                            isPresented: isImporterPresented,
                            allowedContentTypes: [.image],
                            allowsMultipleSelection: activeKind == .comparisonIcons
                        ) { result in
                            let kind = lastImporterKind ?? viewModel.activeImporter
                            defer {
                                lastImporterKind = nil
                                viewModel.activeImporter = nil
                            }
                            switch result {
                            case .success(let urls):
                                guard !urls.isEmpty else { return }
                                switch kind {
                                case .foreground:
                                    if let url = urls.first {
                                        viewModel.importForeground(from: url)
                                    }
                                case .backgroundSample:
                                    if let url = urls.first {
                                        viewModel.sampleBackground(from: url, undoManager: undoManager)
                                    }
                                case .textureOverlay:
                                    if let url = urls.first {
                                        viewModel.importTextureOverlay(from: url, undoManager: undoManager)
                                    }
                                case .customTray:
                                    if let url = urls.first {
                                        viewModel.importCustomTray(from: url)
                                    }
                                case .comparisonIcons:
                                    _ = viewModel.addComparisonIcons(from: urls)
                                case nil:
                                    break
                                }
                            case .failure(let error):
                                if (error as? CocoaError)?.code == .userCancelled { return }
                                viewModel.errorMessage = error.localizedDescription
                            }
                        }

                    Color.clear
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .sheet(isPresented: $viewModel.isShowingExportSheet) {
                            ExportSheetView(viewModel: viewModel, fixtureMode: fixtureMode)
                        }
                }
            }
    }
}
