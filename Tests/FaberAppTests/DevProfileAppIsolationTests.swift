import AppKit
import FaberCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp
@testable import FaberIconCore
@testable import FaberPluginIconStudio

@Suite("FaberApp Dev Profile Isolation — Update Guard, Title & Tray Indicator (Decision #279)")
struct DevProfileAppIsolationTests {
    @Test("FaberUpdateController disables periodic checks and self-update in Dev profile and uses amber tray icon")
    @MainActor
    func devProfileDisablesSelfUpdateAndBadgesTray() async {
        var didTerminate = false
        var didOpenURL = false
        let checker = FaberUpdateChecker(
            feedURL: FaberUpdateChecker.defaultFeedURL,
            currentVersion: FaberVersionIdentity(version: "0.3.5", build: 9)
        )
        let controller = FaberUpdateController(
            profile: .dev,
            checker: checker,
            dockBadgeApplier: { _ in },
            appTerminationRequester: { didTerminate = true },
            urlOpener: { _ in didOpenURL = true }
        )

        #expect(controller.isDevProfile == true)
        #expect(controller.selfUpdateEnabled == false)
        #expect(controller.menuBarAccessibilityLabel == "Faber Dev")
        #expect(controller.menuBarIcon.isTemplate == false)
        #expect(controller.statusSummary == FaberUpdateController.devUpdateDisabledMessage)

        controller.startPeriodicChecksIfNeeded(fixtureMode: false)
        #expect(controller.state == .idle)

        await controller.installAvailableUpdateAndRestart()
        #expect(controller.state == .failed(FaberUpdateController.devUpdateDisabledMessage))
        #expect(didTerminate == false)
        #expect(didOpenURL == false)
    }

    @Test("Dev profile updates applicationDisplayTitle and recovery paths")
    @MainActor
    func devProfileTitleAndRecoveryPaths() {
        let fakeHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-dev-app-iso-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        FaberRuntimeProfile.$currentOverride.withValue(.dev) {
            #expect(WorkbenchMode.applicationDisplayTitle == "Faber Dev")
            let prodDev = FaberEnvironment.resolve(
                profile: .dev,
                environment: [:],
                explicitHomeDirectory: fakeHome,
                isTestProcess: false
            )
            #expect(prodDev.dataDir.path == fakeHome.appendingPathComponent(".faber-dev", isDirectory: true).path)
            let activeRoot = FaberEnvironment.current.dataDir.path
            #expect(StudioViewModel.pendingUpdateRecoveryDirectoryURL.path.hasPrefix(activeRoot))
            #expect(WorkbenchViewModel.pendingUpdatePinsURL.path.hasPrefix(activeRoot))
        }
    }

    @Test("App defaults resolver avoids own-bundle UserDefaults suite name and preserves cross-bundle isolation (#2619)")
    func resolveAppDefaultsAvoidsOwnBundleSuite() {
        let stableDefaults = FaberAppPreferences.resolveDefaults(
            profile: .stable,
            bundleIdentifier: FaberRuntimeProfile.stable.bundleIdentifier,
            isExportSheetFixture: false
        )
        #expect(stableDefaults === FaberEnvironment.defaultUserDefaults)
        #expect(stableDefaults !== UserDefaults.standard)

        let devOwnBundle = FaberAppPreferences.resolveDefaults(
            profile: .dev,
            bundleIdentifier: FaberRuntimeProfile.dev.bundleIdentifier,
            isExportSheetFixture: false
        )
        #expect(devOwnBundle === FaberEnvironment.defaultUserDefaults)
        #expect(devOwnBundle !== UserDefaults.standard)

        let devForeignBundle = FaberAppPreferences.resolveDefaults(
            profile: .dev,
            bundleIdentifier: "com.example.host",
            isExportSheetFixture: false
        )
        #expect(devForeignBundle !== UserDefaults.standard)

        let fixtureDefaults = FaberAppPreferences.resolveDefaults(
            profile: .dev,
            bundleIdentifier: FaberRuntimeProfile.dev.bundleIdentifier,
            isExportSheetFixture: true
        )
        #expect(fixtureDefaults !== UserDefaults.standard)
    }

    @Test("Workspace navigation state switches live between Workbench and Design Atlas and persists (#2619)")
    @MainActor
    func workspaceNavigationStateSwitchesAndPersists() {
        let (suite, defaults) = FaberDesignFixtureLaunchConfig.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let nav = FaberWorkspaceNavigationState(
            defaults: defaults,
            isExportSheetFixture: false
        )
        #expect(nav.activeWorkspaceID == FaberWorkspaceNavigationState.workbenchWorkspaceID)
        #expect(nav.activeLensID == "focus")

        nav.selectWorkspace(FaberWorkspaceNavigationState.designAtlasWorkspaceID)
        #expect(nav.activeWorkspaceID == FaberWorkspaceNavigationState.designAtlasWorkspaceID)
        #expect(defaults.string(forKey: FaberAppPreferences.activeWorkspaceKey) == WorkbenchMode.designAtlas.rawValue)

        let restored = FaberWorkspaceNavigationState(
            defaults: defaults,
            isExportSheetFixture: false
        )
        #expect(restored.activeWorkspaceID == FaberWorkspaceNavigationState.designAtlasWorkspaceID)

        restored.workspaceBinding.wrappedValue = FaberWorkspaceNavigationState.workbenchWorkspaceID
        #expect(restored.activeWorkspaceID == FaberWorkspaceNavigationState.workbenchWorkspaceID)
        #expect(defaults.string(forKey: FaberAppPreferences.activeWorkspaceKey) == WorkbenchMode.workbench.rawValue)

        defaults.set(WorkbenchMode.iconStudio.rawValue, forKey: FaberAppPreferences.activeWorkspaceKey)
        let migrated = FaberWorkspaceNavigationState(
            defaults: defaults,
            isExportSheetFixture: false
        )
        #expect(migrated.activeWorkspaceID == FaberWorkspaceNavigationState.workbenchWorkspaceID)
        #expect(migrated.activeLensID == "icon")
        #expect(defaults.string(forKey: FaberAppPreferences.activeWorkspaceKey) == WorkbenchMode.workbench.rawValue)
    }
}
