import AppKit
import FaberCore
import FaberPluginHostUI
import FaberRust
import FaberProtocol
import Foundation
import Observation

/// Direct-build update controller wiring `FaberUpdateChecker`, Dock tile red-dot badge,
/// Menu Bar tray icon red-dot composite, and 1-click Update & Restart with `faberd` LaunchAgent sync (Decision #272).
@Observable
@MainActor
final class FaberUpdateController {
    static let trayIconPointSize: CGFloat = 18
    static let redDotDiameter: CGFloat = 5.0

    let profile: FaberRuntimeProfile
    private let checker: FaberUpdateChecker
    private let installer: FaberMacUpdateInstaller
    private let dockBadgeApplier: @MainActor (String?) -> Void
    private let appTerminationRequester: @MainActor () -> Void
    private let urlOpener: @MainActor (URL) -> Void
    private let daemonUpdateProvider: (any FaberDaemonUpdateProviding)?
    private let daemonPlistURLProvider: () -> URL
    private let failureLogURLProvider: () -> URL
    private let targetAppURLProvider: () -> URL
    private let baseTrayIcon: NSImage
    private let badgedTrayIcon: NSImage
    private let devTrayIcon: NSImage

    private(set) var state: FaberUpdateState = .idle
    private(set) var availableUpdate: FaberAvailableUpdate?
    private(set) var lastCheckedAt: Date?
    private(set) var badgeState: FaberUpdateBadgeState = .from(availableUpdate: nil)
    var onBeforeTermination: (@MainActor () throws -> Void)?
    var onCancelTermination: (@MainActor () -> Void)?
    private var didStartPeriodicChecks = false
    private var isInstalling = false
    private var isFixtureMode = false

    static let devUpdateDisabledMessage = "Dev build — update via scripts/install-local.sh"

    init(
        profile: FaberRuntimeProfile = .current,
        checker: FaberUpdateChecker? = nil,
        installer: FaberMacUpdateInstaller = FaberMacUpdateInstaller(),
        updateProvider: (any FaberDaemonUpdateProviding)? = nil,
        daemonPlistURLProvider: (() -> URL)? = nil,
        failureLogURLProvider: (() -> URL)? = nil,
        targetAppURLProvider: @escaping () -> URL = { Bundle.main.bundleURL },
        dockBadgeApplier: (@MainActor (String?) -> Void)? = nil,
        appTerminationRequester: (@MainActor () -> Void)? = nil,
        urlOpener: (@MainActor (URL) -> Void)? = nil
    ) {
        self.profile = profile
        self.daemonUpdateProvider = updateProvider
        if let checker {
            self.checker = checker
        } else {
            let source = SparkleUpdateSource()
            self.checker = FaberUpdateChecker(discovery: { try await source.check() })
        }
        self.installer = installer
        let resolvedDaemonDir = {
            updateProvider?.standardDaemonDirectory ?? FaberEnvironment.current.dataDir.appendingPathComponent("daemon", isDirectory: true)
        }
        self.daemonPlistURLProvider = daemonPlistURLProvider ?? {
            resolvedDaemonDir()
                .appendingPathComponent("\(FaberUpdateVerifier.daemonLaunchAgentLabel).plist")
        }
        self.failureLogURLProvider = failureLogURLProvider ?? {
            resolvedDaemonDir()
                .appendingPathComponent(FaberUpdateVerifier.lastUpdateErrorFilename)
        }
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
        self.devTrayIcon = Self.compositeTrayIconWithAmberDot(base)

        self.checker.onStateChanged = { [weak self] newState, update in
            self?.applyCheckerTransition(newState: newState, available: update)
        }
    }

    var isDevProfile: Bool {
        profile.isDev
    }

    var selfUpdateEnabled: Bool {
        profile.selfUpdateEnabled
    }

    var currentVersion: FaberVersionIdentity {
        checker.currentVersion
    }

    var menuBarIcon: NSImage {
        if profile.isDev {
            return devTrayIcon
        }
        return badgeState.showsBadge ? badgedTrayIcon : baseTrayIcon
    }

    var menuBarAccessibilityLabel: String {
        if profile.isDev {
            return profile.appName
        }
        if let update = availableUpdate {
            return "\(profile.appName) — Update \(update.displayVersion) Available"
        }
        return profile.appName
    }

    var statusSummary: String {
        if !profile.selfUpdateEnabled {
            return Self.devUpdateDisabledMessage
        }
        switch state {
        case .idle:
            return "Ready to check for updates"
        case .checking:
            return "Checking for updates…"
        case .upToDate:
            return "\(profile.appName) \(currentVersion.version) is up to date"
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
        let enabled = profile.selfUpdateEnabled
        let initial = HostPolicy.checks(enabled: enabled, fixture: fixtureMode, started: didStartPeriodicChecks,
                                        failure: false, disabled: false)
        if initial == .fixture { isFixtureMode = true }
        guard initial == .start else { return }
        let decision = HostPolicy.checks(enabled: enabled, fixture: isFixtureMode, started: didStartPeriodicChecks,
            failure: consumePersistedUpdateFailureIfAny() != nil,
            disabled: ProcessInfo.processInfo.environment["FABER_DISABLE_UPDATE_CHECK"] == "1")
        switch decision {
        case .reportFailure:
            didStartPeriodicChecks = true
            onPersistedFailure?()
        case .start:
            didStartPeriodicChecks = true
            checker.startPeriodicChecks()
        case .fixture, .wait: return
        }
    }

    @discardableResult
    func consumePersistedUpdateFailureIfAny() -> String? {
        let logURL = failureLogURLProvider()
        guard FileManager.default.fileExists(atPath: logURL.path) else { return nil }
        guard let raw = try? String(contentsOf: logURL, encoding: .utf8) else { return nil }
        try? FileManager.default.removeItem(at: logURL)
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
        let action = HostPolicy.manual(enabled: profile.selfUpdateEnabled, fixture: isFixtureMode, requested: manual,
                                       disabled: ProcessInfo.processInfo.environment["FABER_DISABLE_UPDATE_CHECK"] == "1")
        guard action != .skip else { return }
        _ = await checker.checkForUpdates(manual: manual)
        if action == .checkAndSchedule {
            checker.startPeriodicChecks()
        }
    }

    func setSimulatedAvailableUpdate(_ update: FaberAvailableUpdate?) {
        checker.setSimulatedAvailableUpdate(update)
    }

    func installAvailableUpdateAndRestart() async {
        let initial = HostPolicy.destination(enabled: profile.selfUpdateEnabled,
            busy: faber_update_busy_v1(isFixtureMode, isInstalling, state.isBusy), available: availableUpdate != nil,
            download: availableUpdate?.downloadURL != nil, signed: false, page: availableUpdate?.releasePageURL != nil)
        if initial == .disabled {
            checker.markState(.failed(Self.devUpdateDisabledMessage))
            return
        }
        guard initial != .wait, let update = availableUpdate else { return }
        isInstalling = true
        defer { isInstalling = false }
        let targetAppURL = targetAppURLProvider()
        var signed = false
        if update.downloadURL != nil {
            signed = await Task.detached(priority: .userInitiated) {
                FaberMacUpdateInstaller.hasVerifiablePublisherSignature(at: targetAppURL)
            }.value
        }
        let destination = HostPolicy.destination(enabled: profile.selfUpdateEnabled, busy: faber_update_busy_v1(isFixtureMode, false, state.isBusy),
            available: availableUpdate == update, download: update.downloadURL != nil,
            signed: signed, page: update.releasePageURL != nil)
        switch destination {
        case .install:
            do {
                let staged = try await installer.downloadVerifyAndStage(
                    update: update,
                    targetAppURL: targetAppURL,
                    allowInsecureHTTP: false
                ) { [weak self] nextState in
                    self?.checker.markState(nextState)
                }
                var didSaveRecoverySnapshot = false
                do {
                    if let activeReason = await daemonUpdateProvider?.activeUpdateBlocker() {
                        throw FaberUpdateError.daemonBusy(activeReason)
                    }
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
                    // NSApp.terminate(nil) only returns when termination was cancelled.
                    // Disarm the detached swap helper immediately and remove staged artifacts so nothing leaks.
                    _ = await Task.detached(priority: .utility) {
                        SafeSubprocess.terminateAndReap(helper, gracePeriod: 0.3)
                    }.value
                    try? FileManager.default.removeItem(at: staged.stagingRootURL)
                    onCancelTermination?()
                    if HostPolicy.recover(snapshot: didSaveRecoverySnapshot, failed: false,
                                          logged: consumePersistedUpdateFailureIfAny() != nil) == .cancelAndRestore {
                        checker.markState(.available(update))
                    }
                } catch {
                    if HostPolicy.recover(snapshot: didSaveRecoverySnapshot, failed: true, logged: false) == .cancel {
                        onCancelTermination?()
                    }
                    try? FileManager.default.removeItem(at: staged.stagingRootURL)
                    throw error
                }
            } catch {
                checker.markState(.failed(error.localizedDescription))
            }
        case .page:
            if let releaseURL = update.releasePageURL { urlOpener(releaseURL) }
        case .unsigned:
            checker.markState(.failed("This build is ad-hoc signed and cannot self-update in place. Download \(update.displayVersion) from GitHub Releases."))
        case .missing:
            checker.markState(.failed(FaberUpdateError.missingDownloadURL.localizedDescription))
        case .disabled, .wait: return
        }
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
        if let pluginImage = (FaberPluginUIRegistry.shared
            .plugin(id: "faber.icon-asset") as? any TrayIconPlugin)?
            .makeTrayTemplateImage(pointSize: trayIconPointSize) {
            return pluginImage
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
        compositeTrayIconWithDot(baseIcon, color: .systemRed)
    }

    static func compositeTrayIconWithAmberDot(_ baseIcon: NSImage) -> NSImage {
        compositeTrayIconWithDot(baseIcon, color: .systemOrange)
    }

    private static func compositeTrayIconWithDot(_ baseIcon: NSImage, color: NSColor) -> NSImage {
        let size = baseIcon.size
        let dotDiameter = redDotDiameter
        let composited = NSImage(size: size, flipped: false) { rect in
            // Resolve NSColor.labelColor at draw time inside the active NSAppearance
            // so Light <-> Dark menu-bar switches update the glyph live without re-init.
            if let cgContext = NSGraphicsContext.current?.cgContext {
                cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
                baseIcon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
                NSColor.labelColor.setFill()
                rect.fill(using: .sourceAtop)
                cgContext.endTransparencyLayer()
            } else {
                baseIcon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
            }

            let dotRect = NSRect(
                x: rect.maxX - dotDiameter,
                y: rect.maxY - dotDiameter,
                width: dotDiameter,
                height: dotDiameter
            )
            color.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
            return true
        }
        composited.isTemplate = false
        return composited
    }
}
