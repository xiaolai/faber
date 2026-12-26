import FaberPluginHostUI
import FaberProtocol
import Foundation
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

/// Host-owned thin `FaberPluginUI` wrapper around `UniversalReviewView` so `Artifacts` (`⌘5`)
/// mounts dynamically through `FaberPluginUIRegistry` without modifying `UniversalReviewView.swift`.
@MainActor
final class ArtifactsReviewPluginUI: FaberPluginUI {
    let plugin: any FaberPlugin
    let lensID: String = ArtifactsReviewPlugin.lensID
    let displayName: String = "Artifacts"
    let symbolName: String = "doc.viewfinder"
    let placement: FaberPluginPlacement = .secondaryTool
    let shortcutHint: Character? = "5"
    let showsStageHeaderBar: Bool = false

    private let transportProvider: () -> any FaberReviewV2Transport
    private let projectURLProvider: () -> URL?
    private let fallbackProvider: (any FaberReviewFallbackProviding)?
    private let errorMirror: (any FaberGUIErrorMirroring)?
    private let hostSidebarProvider: () -> AnyView
    private let hostInspectorProvider: () -> AnyView

    init(
        transportProvider: @escaping () -> any FaberReviewV2Transport,
        projectURLProvider: @escaping () -> URL?,
        fallbackProvider: (any FaberReviewFallbackProviding)? = nil,
        errorMirror: (any FaberGUIErrorMirroring)? = nil,
        hostSidebarProvider: @escaping () -> AnyView,
        hostInspectorProvider: @escaping () -> AnyView
    ) {
        self.plugin = ArtifactsReviewPlugin()
        self.transportProvider = transportProvider
        self.projectURLProvider = projectURLProvider
        self.fallbackProvider = fallbackProvider
        self.errorMirror = errorMirror
        self.hostSidebarProvider = hostSidebarProvider
        self.hostInspectorProvider = hostInspectorProvider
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

    func makeSidebarView() -> AnyView {
        AnyView(EmptyView())
    }

    func makeStageView() -> AnyView {
        let projectURL = projectURLProvider()
        return AnyView(
            UniversalReviewView(
                transport: transportProvider(),
                projectRootURL: projectURL,
                fallbackProvider: fallbackProvider,
                errorMirror: errorMirror
            )
            // Recreate UniversalReviewView when switching projects so @State model never
            // retains the previous repository root URL for subsequent scar promotions.
            .id(projectURL?.standardizedFileURL.path ?? "<no-project>")
        )
    }

    func makeInspectorView() -> AnyView {
        AnyView(EmptyView())
    }
}
