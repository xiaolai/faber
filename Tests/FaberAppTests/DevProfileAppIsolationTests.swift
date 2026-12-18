import AppKit
import FaberCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberApp

#if DirectStudio && !FABER_APP_STORE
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
        FaberRuntimeProfile.$currentOverride.withValue(.dev) {
            #expect(WorkbenchMode.applicationDisplayTitle == "Faber Dev")
            if ProcessInfo.processInfo.environment["FABER_HOME"]?.isEmpty != false {
                #expect(StudioViewModel.pendingUpdateRecoveryDirectoryURL.path.contains("/.faber-dev/"))
                #expect(WorkbenchViewModel.pendingUpdatePinsURL.path.contains("/.faber-dev/"))
            }
        }
    }
}
#endif
