#if DirectStudio && !FABER_APP_STORE
import AppKit
import FaberCore
import FaberDaemonCore
import FaberProtocol
import Foundation
import Observation
import SQLite3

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
        self.profile = profile
        if let checker {
            self.checker = checker
        } else {
            let source = SparkleUpdateSource()
            self.checker = FaberUpdateChecker(discovery: { try await source.check() })
        }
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
        guard profile.selfUpdateEnabled else { return }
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
        guard profile.selfUpdateEnabled, !isFixtureMode else { return }
        _ = await checker.checkForUpdates(manual: manual)
        if manual && ProcessInfo.processInfo.environment["FABER_DISABLE_UPDATE_CHECK"] != "1" {
            checker.startPeriodicChecks()
        }
    }

    func setSimulatedAvailableUpdate(_ update: FaberAvailableUpdate?) {
        checker.setSimulatedAvailableUpdate(update)
    }

    func installAvailableUpdateAndRestart() async {
        guard profile.selfUpdateEnabled else {
            checker.markState(.failed(Self.devUpdateDisabledMessage))
            return
        }
        guard !isFixtureMode, !isInstalling, !state.isBusy, let update = availableUpdate else { return }
        isInstalling = true
        defer { isInstalling = false }

        if update.downloadURL != nil {
            let targetAppURL = targetAppURLProvider()
            // Ad-hoc / unsigned Direct builds cannot satisfy publisher codesign verification;
            // open the release page directly instead of downloading an archive that will fail verification.
            let hasSignedPublisher = await Task.detached(priority: .userInitiated) {
                FaberMacUpdateInstaller.hasVerifiablePublisherSignature(at: targetAppURL)
            }.value
            if !hasSignedPublisher {
                if let releaseURL = update.releasePageURL {
                    urlOpener(releaseURL)
                } else {
                    checker.markState(.failed("This build is ad-hoc signed and cannot self-update in place. Download \(update.displayVersion) from GitHub Releases."))
                }
                return
            }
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
                    if let activeReason = await Self.activeStandardDaemonBlockerReason() {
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
                    if helper.isRunning {
                        helper.terminate()
                    }
                    await Task.detached(priority: .utility) {
                        helper.waitUntilExit()
                    }.value
                    try? FileManager.default.removeItem(at: staged.stagingRootURL)
                    onCancelTermination?()
                    if consumePersistedUpdateFailureIfAny() == nil {
                        checker.markState(.available(update))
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

    private nonisolated static func activeStandardDaemonBlockerReason() async -> String? {
        return await Task.detached(priority: .utility) {
            // 1. Check active queued/running/cancelling/reconciling design jobs in SQLite ledger (fail closed on DB errors).
            let dbPath = DaemonPaths.standard.databaseURL.path
            if FileManager.default.fileExists(atPath: dbPath) {
                var db: OpaquePointer?
                guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
                    return "Unable to verify faberd design ledger state before restarting. Retry shortly."
                }
                defer { sqlite3_close(db) }
                // Confirm whether design_jobs table exists before querying.
                var tableStmt: OpaquePointer?
                let tableSQL = "SELECT 1 FROM sqlite_master WHERE type='table' AND name='design_jobs' LIMIT 1"
                guard sqlite3_prepare_v2(db, tableSQL, -1, &tableStmt, nil) == SQLITE_OK, let tableStmt else {
                    return "Unable to inspect faberd design ledger schema before restarting."
                }
                let tableStep = sqlite3_step(tableStmt)
                sqlite3_finalize(tableStmt)
                if tableStep == SQLITE_ROW {
                    var stmt: OpaquePointer?
                    let sql = "SELECT COUNT(*) FROM design_jobs WHERE state IN ('queued', 'running', 'cancelling', 'reconciling')"
                    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                        return "Unable to query active faberd design jobs before restarting."
                    }
                    defer { sqlite3_finalize(stmt) }
                    let step = sqlite3_step(stmt)
                    guard step == SQLITE_ROW else {
                        return "Failed to read active faberd design jobs before restarting."
                    }
                    if sqlite3_column_int(stmt, 0) > 0 {
                        return "Active faberd design jobs are in flight. Wait for them to finish before restarting."
                    }
                } else if tableStep != SQLITE_DONE {
                    return "Unable to inspect faberd design ledger before restarting."
                }
            }

            // 1b. Check active guest reservations in state/guest-reservations.sqlite (fail closed on DB errors).
            let resDBPath = DaemonPaths.standard.rootURL
                .appendingPathComponent("state/guest-reservations.sqlite").path
            if FileManager.default.fileExists(atPath: resDBPath) {
                var resDB: OpaquePointer?
                guard sqlite3_open_v2(resDBPath, &resDB, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let resDB else {
                    return "Unable to verify guest VM reservations before restarting."
                }
                defer { sqlite3_close(resDB) }
                var tableStmt: OpaquePointer?
                let tableSQL = "SELECT 1 FROM sqlite_master WHERE type='table' AND name='guest_reservations' LIMIT 1"
                guard sqlite3_prepare_v2(resDB, tableSQL, -1, &tableStmt, nil) == SQLITE_OK, let tableStmt else {
                    return "Unable to inspect guest reservation schema before restarting."
                }
                let tableStep = sqlite3_step(tableStmt)
                sqlite3_finalize(tableStmt)
                if tableStep == SQLITE_ROW {
                    var stmt: OpaquePointer?
                    let sql = "SELECT COUNT(*) FROM guest_reservations WHERE state NOT IN ('stopped', 'released', 'failed', 'expired')"
                    guard sqlite3_prepare_v2(resDB, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                        return "Unable to query active guest reservations before restarting."
                    }
                    defer { sqlite3_finalize(stmt) }
                    guard sqlite3_step(stmt) == SQLITE_ROW else {
                        return "Failed to read active guest reservations before restarting."
                    }
                    if sqlite3_column_int(stmt, 0) > 0 {
                        return "A guest VM or runtime launch is active. Wait for it to finish before restarting."
                    }
                } else if tableStep != SQLITE_DONE {
                    return "Unable to inspect guest reservations before restarting."
                }
            }

            // 2. Check active runtime sessions via daemon RPC when control socket is present.
            let socketPath = DaemonPaths.standard.controlURL.path
            guard FileManager.default.fileExists(atPath: socketPath) else { return nil }
            let client = FaberDaemonClient(paths: .standard, timeout: 2)
            do {
                let response = try client.call("session.list", params: nil, autoLaunch: false)
                if case .object(let dict) = response,
                   case .array(let sessions) = dict["sessions"],
                   !sessions.isEmpty {
                    return "Active faberd sessions are running. Stop active sessions before installing the update and restarting."
                }
                return nil
            } catch let posix as POSIXError where posix.code == .ECONNREFUSED || posix.code == .ENOENT {
                // Stale socket file with no listening daemon -> confirmed absent.
                return nil
            } catch {
                // Unresponsive/busy daemon -> fail closed instead of treating timeout as idle.
                return "Unable to confirm faberd is idle before restarting. Retry after current daemon work completes."
            }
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
        compositeTrayIconWithDot(baseIcon, color: .systemRed)
    }

    static func compositeTrayIconWithAmberDot(_ baseIcon: NSImage) -> NSImage {
        compositeTrayIconWithDot(baseIcon, color: .systemOrange)
    }

    private static func compositeTrayIconWithDot(_ baseIcon: NSImage, color: NSColor) -> NSImage {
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
            color.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
            return true
        }
        composited.isTemplate = false
        return composited
    }
}
#endif
