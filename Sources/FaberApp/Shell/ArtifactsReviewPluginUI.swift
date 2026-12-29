import FaberPluginHostUI
import FaberProtocol
import Foundation
import Observation
import SwiftUI

/// First-party host-owned `FaberPlugin` descriptor for the Universal Artifact Reviewer (`⌘5`).
struct ArtifactsReviewPlugin: FaberPlugin {
    static let pluginID = "faber.artifacts-review"
    static let lensID = "artifacts"

    let manifest: BladeManifestV1

    init() {
        self.manifest = BladeManifestV1(
            schemaVersion: "1.0",
            id: Self.pluginID,
            version: FaberVersion.current,
            displayName: "Artifacts",
            transport: .init(kind: "builtin", command: [], timeoutMs: 30_000),
            match: .init(extensions: [], mediaTypes: [], priority: 50),
            anchorSchemes: [ReviewAnchorScheme.ui.rawValue],
            capabilities: .init(inspect: true, renderIR: "review-view.v1", diff: [], edit: false, scar: true, stream: false),
            quotaPolicy: .init(maxArtifactBytes: 64 * 1024 * 1024, maxFolderBytes: 256 * 1024 * 1024),
            permissions: .init(fs: "read-packet-only", network: false, exec: false),
            conformanceProfiles: [],
            uiTier: .tier2Native
        )
    }

    func match(path: URL) -> FaberPluginMatchResult { .noMatch }

    func inspect(request: FaberPluginInspectRequest) async throws -> ReviewCheckReceiptV2 {
        ReviewCheckReceiptV2(
            source: Self.pluginID,
            status: .skipped,
            blocking: 0,
            advisory: 0,
            digest: "",
            summary: "Universal Artifact Reviewer delegates inspection to the matched blade."
        )
    }

    func executeAction(
        _ actionID: String,
        params: [String: JSONValue],
        context: FaberPluginActionContext
    ) async throws -> ReviewV2Receipt {
        .failure("unsupported", "ArtifactsReviewPlugin routes mutations through ReviewV2 transport.")
    }

    func promoteScar(request: FaberPluginScarRequest) async throws -> ReviewScarRecord? {
        nil
    }
}

/// Shared observable model container owned by `ArtifactsReviewPluginUI` so the `⌘5` left sidebar
/// packet list and center review stage operate on one `UniversalReviewModel` and reset cleanly
/// whenever the host project URL changes.
@Observable
@MainActor
final class UniversalReviewModelStore {
    private let transportProvider: () -> any FaberReviewV2Transport
    private let projectURLProvider: () -> URL?
    private let fallbackProvider: (any FaberReviewFallbackProviding)?
    private let errorMirror: (any FaberGUIErrorMirroring)?

    private(set) var projectKey: String
    private(set) var model: UniversalReviewModel

    init(
        transportProvider: @escaping () -> any FaberReviewV2Transport,
        projectURLProvider: @escaping () -> URL?,
        fallbackProvider: (any FaberReviewFallbackProviding)?,
        errorMirror: (any FaberGUIErrorMirroring)?
    ) {
        self.transportProvider = transportProvider
        self.projectURLProvider = projectURLProvider
        self.fallbackProvider = fallbackProvider
        self.errorMirror = errorMirror
        let initialURL = projectURLProvider()
        self.projectKey = Self.key(for: initialURL)
        self.model = UniversalReviewModel(
            transport: transportProvider(),
            projectRootURL: initialURL,
            errorStateStore: errorMirror,
            fallbackProvider: fallbackProvider
        )
    }

    @discardableResult
    func syncProjectIfNeeded(explicitProjectURL: URL? = nil, useExplicit: Bool = false) -> UniversalReviewModel {
        let projectURL = useExplicit ? explicitProjectURL : projectURLProvider()
        let nextKey = Self.key(for: projectURL)
        if nextKey != projectKey {
            projectKey = nextKey
            model = UniversalReviewModel(
                transport: transportProvider(),
                projectRootURL: projectURL,
                errorStateStore: errorMirror,
                fallbackProvider: fallbackProvider
            )
        }
        return model
    }

    private static func key(for url: URL?) -> String {
        url?.standardizedFileURL.path ?? "<no-project>"
    }
}

private struct ArtifactsReviewSidebarHost: View {
    let store: UniversalReviewModelStore

    var body: some View {
        UniversalReviewSidebarView(model: store.model)
            .id(store.projectKey)
    }
}

private struct ArtifactsReviewStageHost: View {
    let store: UniversalReviewModelStore

    var body: some View {
        UniversalReviewView(
            model: store.model,
            showsPacketPicker: ArtifactsReviewPluginUI.stageShowsPacketPicker
        )
        .id(store.projectKey)
    }
}

/// Host-owned thin `FaberPluginUI` wrapper around `UniversalReviewView` so `Artifacts` (`⌘5`)
/// mounts dynamically through `FaberPluginUIRegistry` with a shared sidebar packet list and
/// zero `FaberDaemonCore` / `FaberRuntime` imports.
@MainActor
final class ArtifactsReviewPluginUI: FaberPluginUI, ProjectSyncPlugin {
    static let stageShowsPacketPicker: Bool = false
    let plugin: any FaberPlugin
    let lensID: String = ArtifactsReviewPlugin.lensID
    let displayName: String = "Artifacts"
    let symbolName: String = "doc.viewfinder"
    let placement: FaberPluginPlacement = .secondaryTool
    let shortcutHint: Character? = "5"
    let showsStageHeaderBar: Bool = false
    let modelStore: UniversalReviewModelStore

    init(
        transportProvider: @escaping () -> any FaberReviewV2Transport,
        projectURLProvider: @escaping () -> URL?,
        fallbackProvider: (any FaberReviewFallbackProviding)? = nil,
        errorMirror: (any FaberGUIErrorMirroring)? = nil,
        hostSidebarProvider: @escaping () -> AnyView,
        hostInspectorProvider: @escaping () -> AnyView
    ) {
        self.plugin = ArtifactsReviewPlugin()
        self.modelStore = UniversalReviewModelStore(
            transportProvider: transportProvider,
            projectURLProvider: projectURLProvider,
            fallbackProvider: fallbackProvider,
            errorMirror: errorMirror
        )
        _ = hostSidebarProvider
        _ = hostInspectorProvider
    }

    convenience init(
        workbenchHost: any FaberWorkbenchHostUI,
        fallbackProvider: (any FaberReviewFallbackProviding)? = nil,
        errorMirror: (any FaberGUIErrorMirroring)? = nil
    ) {
        self.init(
            transportProvider: { workbenchHost.reviewV2Transport },
            projectURLProvider: { workbenchHost.projectURL },
            fallbackProvider: fallbackProvider,
            errorMirror: errorMirror,
            hostSidebarProvider: { workbenchHost.makeWorkspaceSidebarView(workspaceID: FaberWorkspaceNavigationState.workbenchWorkspaceID) },
            hostInspectorProvider: { workbenchHost.makeWorkspaceInspectorView(workspaceID: FaberWorkspaceNavigationState.workbenchWorkspaceID) }
        )
    }

    func applyStartupPolicy(
        hasProject: Bool,
        restoredPendingUpdate: Bool,
        projectName: String,
        bundleIdentifier: String?,
        projectURL: URL?
    ) {
        if hasProject {
            modelStore.syncProjectIfNeeded(explicitProjectURL: projectURL, useExplicit: true)
        } else {
            modelStore.syncProjectIfNeeded()
        }
    }

    func syncFromHostProject(
        name: String,
        bundleIdentifier: String?,
        projectURL: URL?,
        forceReload: Bool
    ) {
        modelStore.syncProjectIfNeeded(explicitProjectURL: projectURL, useExplicit: true)
    }

    func makeSidebarView() -> AnyView {
        modelStore.syncProjectIfNeeded()
        return AnyView(
            ArtifactsReviewSidebarHost(store: modelStore)
                .id(modelStore.projectKey)
        )
    }

    func makeStageView() -> AnyView {
        modelStore.syncProjectIfNeeded()
        return AnyView(
            ArtifactsReviewStageHost(store: modelStore)
                .id(modelStore.projectKey)
        )
    }

    func makeInspectorView() -> AnyView {
        AnyView(EmptyView())
    }

    func openRouteOverlay(_ route: FaberAppRoute) {
        modelStore.syncProjectIfNeeded()
        switch route {
        case .patchPreviewSheet:
            modelStore.model.showPatchSheet = true
        case .scarPromotionSheet:
            modelStore.model.showScarSheet = true
        case .tracePopover:
            modelStore.model.showTracePopover = true
        default:
            break
        }
    }
}
