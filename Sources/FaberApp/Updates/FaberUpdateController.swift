#if DirectStudio && !FABER_APP_STORE
import AppKit
import FaberCore
import FaberDaemonCore
import Foundation
import Observation

/// Direct-build update controller wiring `FaberUpdateChecker`, Dock tile red-dot badge,
/// Menu Bar tray icon red-dot composite, and 1-click Update & Restart with `faberd` LaunchAgent sync (Decision #272).
@Observable
@MainActor
final class FaberUpdateController {
    static let trayIconPointSize: CGFloat = 18
    static let redDotDiameter: CGFloat = 5.0

    private let checker: FaberUpdateChecker
    private let installer: FaberMacUpdateInstaller
    private let dockBadgeApplier: @MainActor (String?) -> Void
    private let appTerminationRequester: @MainActor () -> Void
    private let urlOpener: @MainActor (URL) -> Void
    private let daemonPlistURLProvider: () -> URL
    private let failureLogURLProvider: () -> URL
    private let targetAppURLProvider: () -> URL
    private let baseTrayIcon: NSImage
    private let badgedTrayIcon: NSImage

    private(set) var state: FaberUpdateState = .idle
    private(set) var availableUpdate: FaberAvailableUpdate?
    private(set) var lastCheckedAt: Date?
    private(set) var badgeState: FaberUpdateBadgeState = .from(availableUpdate: nil)
    var onBeforeTermination: (@MainActor () throws -> Void)?
    var onCancelTermination: (@MainActor () -> Void)?
    private var didStartPeriodicChecks = false
    private var isInstalling = false
    private var isFixtureMode = false

    init(
        checker: FaberUpdateChecker = FaberUpdateChecker(),
        installer: FaberMacUpdateInstaller = FaberMacUpdateInstaller(),
        daemonPlistURLProvider: @escaping () -> URL = {
            // Always match DaemonLaunchAgent's global standard LaunchAgent location.
            DaemonPaths.standard.directory
                .appendingPathComponent("\(FaberUpdateVerifier.daemonLaunchAgentLabel).plist")
        },
        failureLogURLProvider: @escaping () -> URL = {
            DaemonPaths.standard.directory
                .appendingPathComponent(FaberUpdateVerifier.lastUpdateErrorFilename)
        },
        targetAppURLProvider: @escaping () -> URL = { Bundle.main.bundleURL },
        dockBadgeApplier: (@MainActor (String?) -> Void)? = nil,
        appTerminationRequester: (@MainActor () -> Void)? = nil,
        urlOpener: (@MainActor (URL) -> Void)? = nil
    ) {
        self.checker = checker
        self.installer = installer
        self.daemonPlistURLProvider = daemonPlistURLProvider
        self.failureLogURLProvider = failureLogURLProvider
        self.targetAppURLProvider = targetAppURLProvider
        self.dockBadgeApplier = dockBadgeApplier ?? { label in
            NSApp?.dockTile.badgeLabel = label
        }
        self.appTerminationRequester = appTerminationRequester ?? {
            NSApp?.terminate(nil)
        }
        self.urlOpener = urlOpener ?? { url in
            NSWorkspace.shared.open(url)
        }

        let base = Self.loadTrayTemplateImage()
        self.baseTrayIcon = base
        self.badgedTrayIcon = Self.compositeTrayIconWithRedDot(base)

        self.checker.onStateChanged = { [weak self] newState, update in
            self?.applyCheckerTransition(newState: newState, available: update)
        }
    }

    var currentVersion: FaberVersionIdentity {
        checker.currentVersion
    }

    var menuBarIcon: NSImage {
        badgeState.showsBadge ? badgedTrayIcon : baseTrayIcon
    }

    var menuBarAccessibilityLabel: String {
        if let update = availableUpdate {
            return "Faber — Update \(update.displayVersion) Available"
        }
        return "Faber"
    }

    var statusSummary: String {
        switch state {
        case .idle:
            return "Ready to check for updates"
        case .checking:
            return "Checking for updates…"
        case .upToDate:
            return "Faber \(currentVersion.version) is up to date"
        case .available(let update):
            return "Update \(update.displayVersion) is available"
        case .downloading(let progress):
            if let progress {
                let pct = Int((min(max(progress, 0), 1) * 100).rounded())
                return "Downloading update… \(pct)%"
            }
            return "Downloading update…"
        case .verifying:
            return "Verifying signature and checksum…"
        case .readyToRestart(let update):
            return "Restarting to install \(update.displayVersion)…"
        case .failed(let message):
            return message
        }
    }

    func startPeriodicChecksIfNeeded(fixtureMode: Bool = false, onPersistedFailure: (() -> Void)? = nil) {
        if fixtureMode {
            isFixtureMode = true
            return
        }
        guard !didStartPeriodicChecks else { return }
        let persistedFailure = consumePersistedUpdateFailureIfAny()
        if persistedFailure != nil {
            // Surface rollback failure visibly and defer automatic background overwrite until manual check.
            onPersistedFailure?()
            didStartPeriodicChecks = true
            return
        }
        if ProcessInfo.processInfo.environment["FABER_DISABLE_UPDATE_CHECK"] == "1" {
            return
        }
        didStartPeriodicChecks = true
        checker.startPeriodicChecks()
    }

    @discardableResult
    func consumePersistedUpdateFailureIfAny() -> String? {
        let logURL = failureLogURLProvider()
        guard FileManager.default.fileExists(atPath: logURL.path) else { return nil }
        defer { try? FileManager.default.removeItem(at: logURL) }
        guard let raw = try? String(contentsOf: logURL, encoding: .utf8) else { return nil }
        let message = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return nil }
        checker.markState(.failed(message))
        return message
    }

    func stopPeriodicChecks() {
        didStartPeriodicChecks = false
        checker.stopPeriodicChecks()
    }

    func checkForUpdates(manual: Bool = true) async {
        guard !isFixtureMode else { return }
        _ = await checker.checkForUpdates(manual: manual)
        if manual && ProcessInfo.processInfo.environment["FABER_DISABLE_UPDATE_CHECK"] != "1" {
            checker.startPeriodicChecks()
        }
    }

    func setSimulatedAvailableUpdate(_ update: FaberAvailableUpdate?) {
        checker.setSimulatedAvailableUpdate(update)
    }

    func installAvailableUpdateAndRestart() async {
        guard !isFixtureMode, !isInstalling, !state.isBusy, let update = availableUpdate else { return }
        isInstalling = true
        defer { isInstalling = false }

        if update.downloadURL != nil {
            if await Self.hasActiveStandardDaemonWork() {
                checker.markState(.failed("Active faberd sessions are running. Stop active sessions before installing the update and restarting."))
                return
            }
            let allowHTTP = ProcessInfo.processInfo.environment["FABER_UPDATE_FEED_URL"] != nil
            let targetAppURL = targetAppURLProvider()
            do {
                let staged = try await installer.downloadVerifyAndStage(
                    update: update,
                    targetAppURL: targetAppURL,
                    allowInsecureHTTP: allowHTTP
                ) { [weak self] nextState in
                    self?.checker.markState(nextState)
                }
                var didSaveRecoverySnapshot = false
                do {
                    try onBeforeTermination?()
                    didSaveRecoverySnapshot = true
                    let helper = try installer.syncDaemonAndLaunchSwap(
                        stagedAppURL: staged.stagedAppURL,
                        stagingRootURL: staged.stagingRootURL,
                        targetAppURL: targetAppURL,
                        daemonPlistURL: daemonPlistURLProvider(),
                        failureLogURL: failureLogURLProvider(),
                        requestAppTermination: appTerminationRequester
                    )
                    // If app termination was cancelled, disarm the detached swap helper promptly
                    // so a later user quit never triggers a stale swap over newer edits.
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(1.5))
                        guard let self, case .readyToRestart(let pending) = self.state else { return }
                        if helper.isRunning {
                            helper.terminate()
                        }
                        await Task.detached(priority: .utility) {
                            helper.waitUntilExit()
                        }.value
                        self.onCancelTermination?()
                        if self.consumePersistedUpdateFailureIfAny() == nil {
                            self.checker.markState(.available(pending))
                        }
                    }
                } catch {
                    if didSaveRecoverySnapshot {
                        onCancelTermination?()
                    }
                    try? FileManager.default.removeItem(at: staged.stagingRootURL)
                    throw error
                }
            } catch {
                checker.markState(.failed(error.localizedDescription))
            }
        } else if let releaseURL = update.releasePageURL {
            urlOpener(releaseURL)
        } else {
            checker.markState(.failed(FaberUpdateError.missingDownloadURL.localizedDescription))
        }
    }

    private nonisolated static func hasActiveStandardDaemonWork() async -> Bool {
        let socketPath = DaemonPaths.standard.controlURL.path
        guard FileManager.default.fileExists(atPath: socketPath) else { return false }
        return await Task.detached(priority: .utility) {
            let client = FaberDaemonClient(paths: .standard, timeout: 2)
            guard let response = try? client.call("session.list", params: nil, autoLaunch: false),
                  case .object(let dict) = response,
                  case .array(let sessions) = dict["sessions"] else {
                return false
            }
            return !sessions.isEmpty
        }.value
    }

    private func applyCheckerTransition(newState: FaberUpdateState, available: FaberAvailableUpdate?) {
        state = newState
        availableUpdate = available
        lastCheckedAt = checker.lastCheckedAt
        let nextBadge = FaberUpdateBadgeState.from(availableUpdate: available)
        if nextBadge != badgeState {
            badgeState = nextBadge
            dockBadgeApplier(nextBadge.dockBadgeLabel)
        }
    }

    static func loadTrayTemplateImage() -> NSImage {
        let pointSize = NSSize(width: trayIconPointSize, height: trayIconPointSize)
        if let svgData = StarterArtwork.loadIconTemplateSVGData(),
           let cgImage = try? SVGRasterizer.rasterize(data: svgData, canvasSize: Int(trayIconPointSize * 2)) {
            let image = NSImage(cgImage: cgImage, size: pointSize)
            image.isTemplate = true
            return image
        }
        let fallback = NSImage(
            systemSymbolName: "hammer.fill",
            accessibilityDescription: "Faber"
        ) ?? NSImage(size: pointSize)
        fallback.size = pointSize
        fallback.isTemplate = true
        return fallback
    }

    static func compositeTrayIconWithRedDot(_ baseIcon: NSImage) -> NSImage {
        let size = baseIcon.size
        let composited = NSImage(size: size, flipped: false) { rect in
            // Render the base glyph in NSColor.labelColor so it stays crisp in Light and Dark menu bars.
            let tinted = NSImage(size: size, flipped: false) { glyphRect in
                baseIcon.draw(in: glyphRect, from: .zero, operation: .sourceOver, fraction: 1.0)
                NSColor.labelColor.set()
                glyphRect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)

            let dotDiameter = redDotDiameter
            let dotRect = NSRect(
                x: rect.maxX - dotDiameter,
                y: rect.maxY - dotDiameter,
                width: dotDiameter,
                height: dotDiameter
            )
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
            return true
        }
        composited.isTemplate = false
        return composited
    }
}
#endif
