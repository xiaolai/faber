import FaberProtocol
import Foundation
import SwiftUI

/// Narrow daemon health snapshot returned to host settings UI without coupling to `AppDaemonBridge`.
public struct FaberCompanionHealthSnapshot: Equatable, Sendable {
    public let version: String
    public let sessionsCount: Int

    public init(version: String, sessionsCount: Int) {
        self.version = version
        self.sessionsCount = sessionsCount
    }
}

/// Narrow daemon health probe contract consumed by `FaberPermissionsManager` & `FaberSettingsView`.
public protocol FaberCompanionHealthProviding: Sendable {
    func healthSnapshot() async throws -> FaberCompanionHealthSnapshot
}

/// Narrow `review.v2` transport contract consumed by host `UniversalReviewView` (`⌘5` Artifacts lens).
/// Keeps the microkernel Artifacts lens completely decoupled from `FaberPluginUICraft` / `LiveWall`.
public protocol FaberReviewV2Transport: Sendable {
    var usesLiveDaemonSocket: Bool { get }
    var controlSocketExists: Bool { get }
    func reviewV2(_ request: ReviewV2Request) async throws -> ReviewV2Receipt
    func fetchArtifactData(digest: String) async throws -> Data?
}

public extension FaberReviewV2Transport {
    func fetchArtifactData(digest: String) async throws -> Data? {
        nil
    }
}

/// Host-provided callbacks passed into the mounted `FaberWorkbenchHostUI` plugin (`FaberPluginUICraft`).
@MainActor
public struct FaberWorkbenchShellHost {
    public var makeArtifactsLens: (_ projectRootURL: URL?) -> AnyView
    public var isFixtureMode: Bool
    public var iconPlugin: any FaberPluginUI
    public var stagePlugin: (any FaberPluginUI)?
    public var registerOpenSettings: (@escaping () -> Void) -> Void

    public init(
        makeArtifactsLens: @escaping (_ projectRootURL: URL?) -> AnyView,
        isFixtureMode: Bool,
        iconPlugin: any FaberPluginUI,
        stagePlugin: (any FaberPluginUI)? = nil,
        registerOpenSettings: @escaping (@escaping () -> Void) -> Void = { _ in }
    ) {
        self.makeArtifactsLens = makeArtifactsLens
        self.isFixtureMode = isFixtureMode
        self.iconPlugin = iconPlugin
        self.stagePlugin = stagePlugin
        self.registerOpenSettings = registerOpenSettings
    }
}

/// Compile-time Tier-2 SwiftUI Workbench host contract implemented by `FaberPluginUICraft`.
///
/// `FaberApp` interacts with Workbench, Live Wall, Browser Parity, Design Atlas, and
/// Screen Sharing strictly through this protocol and `FaberPluginUIRegistry` — holding zero
/// direct `FaberPluginUICraft` or `LiveWall` imports outside `PluginBootstrap.swift`.
@MainActor
public protocol FaberWorkbenchHostUI: FaberPluginUI {
    var appDisplayTitle: String { get }
    var companionHealthProvider: any FaberCompanionHealthProviding { get }
    var reviewV2Transport: any FaberReviewV2Transport { get }
    var permissionsManager: FaberPermissionsManager { get }
    var isRunningStaticAudit: Bool { get }
    var hasProjectURL: Bool { get }
    var projectDisplayName: String { get }
    var projectURL: URL? { get }
    var primaryBundleIdentifier: String? { get }
    var canReplaceReview: Bool { get }
    var higAtlasNeedsAttention: Bool { get }
    var activeLensID: String { get set }
    var activeWorkspaceID: String { get set }
    var availableLensDescriptors: [FaberWorkbenchLensDescriptor] { get }
    var availableWorkspaceDescriptors: [FaberWorkbenchWorkspaceDescriptor] { get }

    func configure(
        defaults: UserDefaults,
        isExportSheetFixture: Bool,
        fixtureTargetLensID: String?
    )
    func loadProject(at url: URL)
    func requestOpenProjectImporter()
    func connectAndSyncWithDaemon() async
    func runStaticAndAssetAudit() async
    func savePendingUpdatePinsSnapshot() throws
    func restorePendingUpdatePinsIfPresent()
    func clearPendingUpdatePinsSnapshot()
    func syncIconPluginOnLaunch(restoredPendingUpdate: Bool)
    func selectLensID(_ lensID: String)
    func selectWorkspaceID(_ workspaceID: String)
    func openOnboardingHealth()

    func makeMainWindowView(
        host: FaberWorkbenchShellHost,
        leftSidebarVisible: Binding<Bool>,
        isInspectorPresented: Binding<Bool>,
        toolbarDisplayMode: Binding<FaberToolbarDisplayMode>,
        userCustomizedWindowFrame: Binding<Bool>,
        resetStageRequestCount: Int
    ) -> AnyView

    func makeCompareOverflowView(targetId: String) -> AnyView
}

/// Descriptor for a top-level workspace mode exposed by the mounted `FaberWorkbenchHostUI`.
public struct FaberWorkbenchWorkspaceDescriptor: Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let symbolName: String
    public let tooltip: String
    public let shortcutKey: String
    public let shiftCommand: Bool

    public init(
        id: String,
        displayName: String,
        symbolName: String,
        tooltip: String,
        shortcutKey: String,
        shiftCommand: Bool
    ) {
        self.id = id
        self.displayName = displayName
        self.symbolName = symbolName
        self.tooltip = tooltip
        self.shortcutKey = shortcutKey
        self.shiftCommand = shiftCommand
    }
}

/// Descriptor for a stage lens exposed by the mounted `FaberWorkbenchHostUI`.
public struct FaberWorkbenchLensDescriptor: Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let symbolName: String
    public let tooltip: String
    public let shortcutDigit: Character

    public init(
        id: String,
        displayName: String,
        symbolName: String,
        tooltip: String,
        shortcutDigit: Character
    ) {
        self.id = id
        self.displayName = displayName
        self.symbolName = symbolName
        self.tooltip = tooltip
        self.shortcutDigit = shortcutDigit
    }
}
