import Foundation
import Testing
@testable import FaberApp

@Suite("FaberApp --faber-route & FABER_ROUTE Automation Contract")
struct FaberRouteTests {
    @Test("Parses --faber-route <value>, --faber-route=<value>, and FABER_ROUTE env fallback")
    func parsesRouteFlagsAndEnv() {
        let space = FaberAppRoute.parse(
            arguments: ["FaberApp", "--faber-route", "settings-updates"],
            environment: [:]
        )
        #expect(space.route == .settingsUpdates)
        #expect(space.error == nil)

        let equals = FaberAppRoute.parse(
            arguments: ["FaberApp", "--faber-route=design-atlas"],
            environment: ["FABER_ROUTE": "workspace"]
        )
        #expect(equals.route == .designAtlas)
        #expect(equals.error == nil)

        let envOnly = FaberAppRoute.parse(
            arguments: ["FaberApp"],
            environment: ["FABER_ROUTE": "health-doctor-sheet"]
        )
        #expect(envOnly.route == .healthDoctorSheet)
        #expect(envOnly.error == nil)

        let empty = FaberAppRoute.parse(arguments: ["FaberApp"], environment: [:])
        #expect(empty.route == nil)
        #expect(empty.error == nil)
    }

    @Test("Rejects unknown or missing --faber-route values explicitly")
    func rejectsInvalidOrMissingRoute() {
        let unknown = FaberAppRoute.parse(
            arguments: ["FaberApp", "--faber-route", "not-a-real-route"],
            environment: [:]
        )
        #expect(unknown.route == nil)
        #expect(unknown.error?.contains("Unknown --faber-route") == true)

        let missing = FaberAppRoute.parse(
            arguments: ["FaberApp", "--faber-route"],
            environment: [:]
        )
        #expect(missing.route == nil)
        #expect(missing.error?.contains("Missing value") == true)
    }

    @Test("All 16 routes map cleanly onto FaberWorkspaceNavigationState and non-empty a11y identifiers")
    @MainActor
    func appliesAllRoutesToNavigationState() {
        let suite = "review.faber.tests.routes.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        var seenIDs = Set<String>()
        for route in FaberAppRoute.allCases {
            let nav = FaberWorkspaceNavigationState(defaults: defaults)
            nav.applyRoute(route)
            #expect(nav.activeRoute == route)
            #expect(!route.readyAccessibilityIdentifier.isEmpty)
            #expect(seenIDs.insert(route.readyAccessibilityIdentifier).inserted)

            switch route {
            case .settingsPermissions:
                #expect(nav.requestedSettingsTab == "permissions")
            case .settingsUpdates:
                #expect(nav.requestedSettingsTab == "updates")
            case .designAtlas:
                #expect(nav.activeWorkspaceID == FaberWorkspaceNavigationState.designAtlasWorkspaceID)
            case .patchPreviewSheet, .scarPromotionSheet, .tracePopover:
                #expect(nav.activeLensID == "artifacts")
            case .exportSheet:
                #expect(nav.activeLensID == "icon")
            case .stageRenderer:
                #expect(nav.activeLensID == "stage")
            case .browserPinEditorSheet, .browserBoardsPopover:
                #expect(nav.activeLensID == "compare")
            case .workspace:
                #expect(nav.activeLensID == FaberWorkspaceNavigationState.defaultLensID)
            case .healthDoctorSheet, .pinConfirmPopover, .consoleEvidenceSheet, .consoleNotePopover, .screenSharingSheet:
                #expect(nav.activeWorkspaceID == FaberWorkspaceNavigationState.workbenchWorkspaceID)
            }
        }
    }
}
