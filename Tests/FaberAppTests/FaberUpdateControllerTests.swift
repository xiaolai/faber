import AppKit
import Foundation
import FaberCore
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp
@testable import FaberIconCore
@testable import FaberPluginIconStudio

@Suite("FaberApp Update Controller — Dock & Menu Bar Red-Dot Badges (Decision #272)")
struct FaberUpdateControllerTests {
    @Test("Update controller transitions Dock badge and Menu Bar tray icon between template and red-dot composite")
    @MainActor
    func dockAndMenuBarBadgeTransitions() {
        var recordedDockBadges: [String?] = []
        let checker = FaberUpdateChecker(
            feedURL: FaberUpdateChecker.defaultFeedURL,
            currentVersion: FaberVersionIdentity(version: "0.3.4", build: 8)
        )
        let controller = FaberUpdateController(
            checker: checker,
            dockBadgeApplier: { label in
                recordedDockBadges.append(label)
            },
            appTerminationRequester: {},
            urlOpener: { _ in }
        )

        #expect(controller.badgeState.showsBadge == false)
        #expect(controller.menuBarIcon.isTemplate == true)
        #expect(controller.menuBarIcon.size == NSSize(width: 18, height: 18))
        #expect(controller.menuBarAccessibilityLabel == "Faber")

        let update = FaberAvailableUpdate(
            version: "0.3.5",
            notes: "New release",
            downloadURL: URL(string: "https://github.com/xiaolai/faber/releases/download/v0.3.5/Faber-0.3.5-arm64.dmg"),
            releasePageURL: URL(string: "https://github.com/xiaolai/faber/releases/tag/v0.3.5")
        )
        controller.setSimulatedAvailableUpdate(update)

        #expect(controller.badgeState.showsBadge == true)
        #expect(controller.badgeState.dockBadgeLabel == "●")
        #expect(controller.badgeState.trayMenuTitle == "Update to v0.3.5 & Restart…")
        #expect(controller.menuBarIcon.isTemplate == false)
        #expect(controller.menuBarIcon.size == NSSize(width: 18, height: 18))
        #expect(controller.menuBarAccessibilityLabel == "Faber — Update v0.3.5 Available")
        #expect(recordedDockBadges == ["●"])

        // Clearing the update restores the template tray icon and removes the Dock badge.
        controller.setSimulatedAvailableUpdate(nil)
        #expect(controller.badgeState.showsBadge == false)
        #expect(controller.menuBarIcon.isTemplate == true)
        #expect(controller.menuBarAccessibilityLabel == "Faber")
        #expect(recordedDockBadges == ["●", nil])
    }

    @Test("Red-dot tray icon composite draws red pixels in the top-right quadrant")
    @MainActor
    func redDotCompositeDrawsTopRightDot() throws {
        let base = FaberUpdateController.loadTrayTemplateImage()
        let badged = FaberUpdateController.compositeTrayIconWithRedDot(base)
        #expect(badged.isTemplate == false)

        var rect = NSRect(origin: .zero, size: badged.size)
        guard let cgImage = badged.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            Issue.record("Expected CGImage from composited tray icon")
            return
        }
        let width = cgImage.width
        let height = cgImage.height
        #expect(width >= 18 && height >= 18)

        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            Issue.record("Failed to create CGContext for pixel inspection")
            return
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        // In CGImage top-down pixel coordinates, top-right is high X, low Y.
        var foundRedPixel = false
        for y in 0..<(height / 2) {
            for x in (width / 2)..<width {
                let offset = y * bytesPerRow + x * 4
                let r = Int(buffer[offset])
                let g = Int(buffer[offset + 1])
                let b = Int(buffer[offset + 2])
                let a = Int(buffer[offset + 3])
                if a > 180 && r > 180 && r > g + 60 && r > b + 60 {
                    foundRedPixel = true
                    break
                }
            }
            if foundRedPixel { break }
        }
        #expect(foundRedPixel == true)
    }

    @Test("Install falls back to release page URL when no direct download asset is present")
    @MainActor
    func installFallsBackToReleasePage() async {
        var openedURLs: [URL] = []
        let checker = FaberUpdateChecker(
            feedURL: FaberUpdateChecker.defaultFeedURL,
            currentVersion: FaberVersionIdentity(version: "0.3.4", build: 8)
        )
        let controller = FaberUpdateController(
            checker: checker,
            dockBadgeApplier: { _ in },
            appTerminationRequester: {},
            urlOpener: { url in openedURLs.append(url) }
        )

        let releaseURL = URL(string: "https://github.com/xiaolai/faber/releases/tag/v0.3.5")!
        controller.setSimulatedAvailableUpdate(
            FaberAvailableUpdate(version: "0.3.5", downloadURL: nil, releasePageURL: releaseURL)
        )
        await controller.installAvailableUpdateAndRestart()
        #expect(openedURLs == [releaseURL])
    }

    @Test("Installer rejects non-.app target bundles before spawning swap helper")
    @MainActor
    func installerRejectsNonAppBundle() {
        let installer = FaberMacUpdateInstaller()
        var didRequestTermination = false
        #expect(throws: FaberUpdateError.self) {
            try installer.syncDaemonAndLaunchSwap(
                stagedAppURL: URL(fileURLWithPath: "/tmp/Faber.app"),
                targetAppURL: URL(fileURLWithPath: "/tmp/.build/debug/FaberApp"),
                requestAppTermination: { didRequestTermination = true }
            )
        }
        #expect(didRequestTermination == false)
    }

    @Test("Controller surfaces persisted post-termination swap failure on next launch and clears log file")
    @MainActor
    func controllerSurfacesPersistedSwapFailure() throws {
        let logURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-last-err-\(UUID().uuidString).txt")
        try "Updated faberd failed daemon.health readiness check after kickstart.\n"
            .write(to: logURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: logURL) }

        let controller = FaberUpdateController(
            checker: FaberUpdateChecker(
                feedURL: FaberUpdateChecker.defaultFeedURL,
                currentVersion: FaberVersionIdentity(version: "0.3.4", build: 8)
            ),
            failureLogURLProvider: { logURL },
            dockBadgeApplier: { _ in },
            appTerminationRequester: {},
            urlOpener: { _ in }
        )

        let surfaced = controller.consumePersistedUpdateFailureIfAny()
        #expect(surfaced == "Updated faberd failed daemon.health readiness check after kickstart.")
        #expect(controller.state == .failed("Updated faberd failed daemon.health readiness check after kickstart."))
        #expect(!FileManager.default.fileExists(atPath: logURL.path))
    }

    @Test("FaberUpdateController preserves persisted failure log when read fails")
    @MainActor
    func controllerPreservesFailureLogOnReadError() throws {
        let logURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-unreadable-err-\(UUID().uuidString).txt")
        try Data([0xFF, 0xFE, 0xFD]).write(to: logURL)
        defer { try? FileManager.default.removeItem(at: logURL) }

        let controller = FaberUpdateController(
            checker: FaberUpdateChecker(
                feedURL: FaberUpdateChecker.defaultFeedURL,
                currentVersion: FaberVersionIdentity(version: "0.3.4", build: 8)
            ),
            failureLogURLProvider: { logURL },
            dockBadgeApplier: { _ in },
            appTerminationRequester: {},
            urlOpener: { _ in }
        )

        #expect(controller.consumePersistedUpdateFailureIfAny() == nil)
        #expect(FileManager.default.fileExists(atPath: logURL.path))
    }

    @Test("StudioViewModel preserves and restores full project including hidden layers across update restart")
    @MainActor
    func studioViewModelPreservesProjectAcrossUpdateRestart() throws {
        let recoveryDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-recovery-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: recoveryDir) }

        let originalVM = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: false
        )
        originalVM.project.name = "My Unexported Icon"
        originalVM.selectPreset(.emeraldGlow)
        originalVM.setTextureEnabled(true)
        let firstID = try #require(originalVM.project.foregroundLayers.first?.id)
        originalVM.toggleLayerVisibility(firstID)
        #expect(originalVM.project.foregroundLayers.count == 1)
        #expect(originalVM.visibleProject.foregroundLayers.isEmpty)
        #expect(originalVM.backgroundFillMode == .gradient)
        #expect(originalVM.isTextureEnabled == true)

        // Active export must block saving recovery snapshot / terminating.
        originalVM.isExporting = true
        #expect(throws: StudioViewModel.UpdateRestartPreconditionError.exportInProgress) {
            try originalVM.savePendingUpdateRecoverySnapshot(to: recoveryDir)
        }
        originalVM.isExporting = false

        try originalVM.savePendingUpdateRecoverySnapshot(to: recoveryDir)

        let relaunchedVM = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: false
        )
        #expect(relaunchedVM.project.name != "My Unexported Icon")
        // Same-PID restore must be ignored so cancelled updates cannot overwrite live edits.
        #expect(relaunchedVM.restorePendingUpdateRecoverySnapshotIfPresent(from: recoveryDir) == false)
        #expect(FileManager.default.fileExists(atPath: recoveryDir.path))

        // Cross-process restore recovers project, hidden layer visibility, and backgroundFillMode.
        let restored = relaunchedVM.restorePendingUpdateRecoverySnapshotIfPresent(
            from: recoveryDir,
            allowSamePIDForTesting: true
        )
        #expect(restored == true)
        #expect(relaunchedVM.project.name == "My Unexported Icon")
        #expect(relaunchedVM.project.foregroundLayers.count == 1)
        #expect(relaunchedVM.isLayerVisible(firstID) == false)
        #expect(relaunchedVM.visibleProject.foregroundLayers.isEmpty)
        #expect(relaunchedVM.backgroundFillMode == .gradient)
        #expect(relaunchedVM.isTextureEnabled == true)
        #expect(!FileManager.default.fileExists(atPath: recoveryDir.path))
    }
}
