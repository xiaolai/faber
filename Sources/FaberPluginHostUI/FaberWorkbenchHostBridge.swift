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
    func loadSourcePaths() async throws -> [String: String]?
    func persistSourcePath(outputId: String, path: String) async throws -> [String: String]?
    func verifyLocalSourcePath(
        outputId: String,
        sourceDigest: String,
        sourceBytes: Int,
        isBundle: Bool,
        candidatePath: String?
    ) async throws -> String?
}

public extension FaberReviewV2Transport {
    func fetchArtifactData(digest: String) async throws -> Data? {
        nil
    }

    func loadSourcePaths() async throws -> [String: String]? {
        nil
    }

    func persistSourcePath(outputId: String, path: String) async throws -> [String: String]? {
        nil
    }

    func verifyLocalSourcePath(
        outputId: String,
        sourceDigest: String,
        sourceBytes: Int,
        isBundle: Bool,
        candidatePath: String?
    ) async throws -> String? {
        nil
    }
}

/// Compile-time Tier-2 SwiftUI Workbench peer plugin contract implemented by `FaberPluginUICraft`.
///
/// `FaberApp` owns the host shell (`FaberMainWindowView`, `FaberWorkspaceNavigationState`,
/// dynamic `Tools` switcher) and interacts with Workbench, Live Wall, Browser Parity,
/// Design Atlas, and Health Doctor strictly through this protocol and `FaberPluginUIRegistry` —
/// holding zero direct `FaberPluginUICraft` or `LiveWall` imports outside `PluginBootstrap.swift`.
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
    var isFocusedPNGActive: Bool { get }
    var isBrowserCompareActive: Bool { get }
    var activeLensID: String { get set }
    var activeWorkspaceID: String { get set }
    var availableLensDescriptors: [FaberWorkbenchLensDescriptor] { get }
    var availableWorkspaceDescriptors: [FaberWorkbenchWorkspaceDescriptor] { get }

    var onHostProjectChanged: ((_ name: String, _ bundleIdentifier: String?, _ projectURL: URL?, _ forceReload: Bool) -> Void)? { get set }
    var onExternalNavigationRequested: ((_ workspaceID: String?, _ lensID: String?) -> Void)? { get set }
    var onOpenSecondaryLensRequested: ((_ lensID: String) -> Void)? { get set }
    var onCoreLensChanged: ((_ lensID: String) -> Void)? { get set }
    var activeLensIDProvider: (() -> String)? { get set }

    func configure(
        defaults: UserDefaults,
        isExportSheetFixture: Bool,
        fixtureTargetLensID: String?
    )
    func loadProject(at url: URL)
    func applyProjectSwitch(
        url: URL,
        workspace: String?,
        lens: String?,
        requestSeq: UInt64?,
        fromExternal: Bool
    )
    func requestOpenProjectImporter()
    func connectAndSyncWithDaemon() async
    func runStaticAndAssetAudit() async
    func savePendingUpdatePinsSnapshot() throws
    func restorePendingUpdatePinsIfPresent()
    func clearPendingUpdatePinsSnapshot()
    func selectLensID(_ lensID: String)
    func selectWorkspaceID(_ workspaceID: String)
    func openOnboardingHealth()
    func openOnboardingHealth(tab: String?)
    func handleAppRoute(_ routeID: String)
    func reloadAtlasDigest()
    func handleStageKeyPress(_ press: KeyPress) -> KeyPress.Result

    func makeWorkspaceSidebarView(workspaceID: String) -> AnyView
    func makeWorkspaceStageView(workspaceID: String, onSwitchProject: @escaping (URL) -> Void) -> AnyView
    func makeWorkspaceInspectorView(workspaceID: String) -> AnyView
    func makeHealthToolbarButton() -> AnyView
    func makeWorkspaceTrailingToolbarItems(
        workspaceID: String,
        isInspectorPresented: Binding<Bool>
    ) -> AnyView?
    func attachWorkbenchChrome(
        to content: AnyView,
        activeWorkspaceID: Binding<String>,
        activeLensID: Binding<String>,
        fixtureMode: Bool
    ) -> AnyView

    func makeCompareOverflowView(targetId: String) -> AnyView
}

public extension FaberWorkbenchHostUI {
    func openOnboardingHealth(tab: String?) {
        openOnboardingHealth()
    }

    func handleAppRoute(_ routeID: String) {
        if routeID == "health-doctor-sheet" {
            openOnboardingHealth(tab: nil)
        }
    }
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
