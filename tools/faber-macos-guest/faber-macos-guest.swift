import AppKit
import ApplicationServices
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import OSLog
import ScreenCaptureKit

// MARK: - Faber macOS Isolated Guest Runner (Protocol v3)
// Compiles cleanly with `swiftc -import-objc-header GuestPolicy.h faber-macos-guest.swift GuestPolicy.o -o faber-macos-guest` inside an isolated
// macOS Tart/VZ VM and services VirtioFSMailbox (`--mailbox <dir>`) or single-shot JSON CLI verbs:
// `ax-tree`, `input` (base64 JSON), `logs`, `capture --output -`, `identity`, `clean-launch`, `clean-quit`.

let guestProtocolVersion = 3

struct BoundsJSON: Codable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
}

struct AXNodeJSON: Codable {
    let automationId: String
    let name: String
    let controlType: String
    let bounds: BoundsJSON
    let isEnabled: Bool
    let hasKeyboardFocus: Bool
    let isInteractive: Bool?
    let toggleState: String?
    let children: [AXNodeJSON]
}

struct GuestIdentityJSON: Codable {
    let ok: Bool
    let errorCode: String?
    let detail: String?
    let protocolVersion: Int
    let bundleIdentifier: String
    let pid: Int32
    let launchGeneration: String
    let executablePath: String
    let binarySHA256: String
    let isFrontmost: Bool
    let foregroundWindowTitle: String?
    let foregroundWindowOwnerPID: Int32?
    let foregroundWindowID: Int?
    let hasActiveSheet: Bool
    let sheetTitle: String?
    let sheetOwnerPID: Int32?
    let matchingPIDs: [Int32]
}

struct CleanQuitJSON: Codable {
    let ok: Bool
    let errorCode: String?
    let detail: String
    let protocolVersion: Int
    let bundleIdentifier: String
    let terminatedPIDs: [Int32]
    let verifiedGone: Bool
}

struct MailboxReq: Codable {
    let id: String
    let action: String
    let routeId: String?
    let deepLink: String?
    let fixture: String?
    let theme: String?
    let payload: [String: String]?
}

struct MailboxResp: Codable {
    let requestId: String
    let ok: Bool
    let detail: String
    let artifactRelativePath: String?
    let metadata: [String: String]
    let timestamp: String
}

enum TargetResolutionError: Error {
    case notRunning(String)
    case ambiguousPID(String, [Int32])
}

// MARK: - Strict Process, Binary & Window Identity Verification

func activeRunningApps(bundleId: String) -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
        .filter { !$0.isTerminated && $0.processIdentifier > 0 }
}

/// Strictly resolves a single target process. Refuses multiple PIDs for the same bundle
/// rather than silently picking `.first`.
func resolveSingleTargetApp(bundleId: String?) -> Result<NSRunningApplication, TargetResolutionError> {
    if let bundleId, !bundleId.isEmpty {
        let apps = activeRunningApps(bundleId: bundleId)
        if apps.isEmpty {
            return .failure(.notRunning(bundleId))
        }
        if apps.count > 1 {
            return .failure(.ambiguousPID(bundleId, apps.map(\.processIdentifier).sorted()))
        }
        return .success(apps[0])
    }
    guard let front = NSWorkspace.shared.frontmostApplication, !front.isTerminated else {
        return .failure(.notRunning("frontmost"))
    }
    return .success(front)
}

func targetPID(bundleId: String?) -> pid_t? {
    switch resolveSingleTargetApp(bundleId: bundleId) {
    case .success(let app):
        return app.processIdentifier
    case .failure:
        return nil
    }
}

func resolveProcPIDPath(_ pid: pid_t) -> String? {
    var buffer = [CChar](repeating: 0, count: 4096)
    let len = proc_pidpath(pid, &buffer, UInt32(buffer.count))
    guard len > 0 else { return nil }
    let bytes = buffer.prefix(Int(len)).map { UInt8(bitPattern: $0) }
    return String(decoding: bytes, as: UTF8.self)
}

func sha256Hex(filePath: String) -> String? {
    guard let handle = FileHandle(forReadingAtPath: filePath) else { return nil }
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
        let chunk = handle.readData(ofLength: 65_536)
        if chunk.isEmpty { break }
        hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

func launchGenerationToken(for app: NSRunningApplication) -> String {
    let micros: Int64 = app.launchDate.map { Int64(($0.timeIntervalSince1970 * 1_000_000).rounded()) } ?? 0
    return "\(app.processIdentifier)-\(micros)"
}

func isPIDAlive(_ pid: pid_t) -> Bool {
    guard pid > 0 else { return false }
    if kill(pid, 0) == 0 { return true }
    return errno != ESRCH
}

func inspectForegroundWindowAndSheet(pid: pid_t) -> (title: String?, ownerPID: Int32?, windowID: Int?, hasSheet: Bool, sheetTitle: String?, sheetOwnerPID: Int32?) {
    var windowTitle: String?
    var windowOwnerPID: Int32?
    var windowID: Int?
    if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
        let normalWindows = list.filter { info in
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: Double],
                  (bounds["Width"] ?? 0) > 10, (bounds["Height"] ?? 0) > 10 else {
                return false
            }
            return true
        }
        if let top = normalWindows.first {
            windowOwnerPID = top[kCGWindowOwnerPID as String] as? Int32
            windowID = top[kCGWindowNumber as String] as? Int
            if let name = top[kCGWindowName as String] as? String, !name.isEmpty {
                windowTitle = name
            }
        }
    }

    var hasSheet = false
    var sheetTitle: String?
    var sheetOwnerPID: Int32?
    if AXIsProcessTrusted() {
        let appEl = AXUIElementCreateApplication(pid)
        var focusedWinRef: CFTypeRef?
        var targetWindow: AXUIElement?
        if AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &focusedWinRef) == .success,
           let win = focusedWinRef, CFGetTypeID(win) == AXUIElementGetTypeID() {
            targetWindow = unsafeDowncast(win, to: AXUIElement.self)
        } else {
            var winsRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &winsRef) == .success,
               let wins = winsRef as? [AXUIElement] {
                targetWindow = wins.first
            }
        }
        if let win = targetWindow {
            var titleRef: CFTypeRef?
            if windowTitle == nil,
               AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success,
               let t = titleRef as? String, !t.isEmpty {
                windowTitle = t
            }
            var sheetsRef: CFTypeRef?
            let sheetCandidate: AXUIElement? = {
                // A focused sheet can itself be returned as AXFocusedWindow.
                var focusedRole: CFTypeRef?
                if AXUIElementCopyAttributeValue(win, kAXRoleAttribute as CFString, &focusedRole) == .success,
                   focusedRole as? String == "AXSheet" { return win }
                if AXUIElementCopyAttributeValue(win, "AXSheets" as CFString, &sheetsRef) == .success,
                   let sheets = sheetsRef as? [AXUIElement], let first = sheets.first {
                    return first
                }
                var chRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(win, kAXChildrenAttribute as CFString, &chRef) == .success,
                   let children = chRef as? [AXUIElement] {
                    return children.first { el in
                        var roleRef: CFTypeRef?
                        return AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleRef) == .success
                            && (roleRef as? String) == "AXSheet"
                    }
                }
                return nil
            }()
            if let firstSheet = sheetCandidate {
                var owner: pid_t = 0
                if AXUIElementGetPid(firstSheet, &owner) == .success {
                    hasSheet = true
                    sheetOwnerPID = owner
                    var stRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(firstSheet, kAXTitleAttribute as CFString, &stRef) == .success,
                       let st = stRef as? String, !st.isEmpty {
                        sheetTitle = st
                    }
                }
            }
        }
    }
    return (windowTitle, windowOwnerPID, windowID, hasSheet, sheetTitle, sheetOwnerPID)
}

func buildIdentityReport(
    bundleId: String,
    expectedPID: Int32? = nil,
    expectedBinaryPath: String? = nil,
    expectedSHA256: String? = nil,
    expectedWindowTitle: String? = nil,
    requireSheet: Bool = false
) -> GuestIdentityJSON {
    switch resolveSingleTargetApp(bundleId: bundleId) {
    case .failure(.notRunning(let bid)):
        return GuestIdentityJSON(
            ok: false, errorCode: "process_not_running",
            detail: "No running process for bundle '\(bid)'.",
            protocolVersion: guestProtocolVersion,
            bundleIdentifier: bid, pid: 0, launchGeneration: "",
            executablePath: "", binarySHA256: "", isFrontmost: false,
            foregroundWindowTitle: nil, foregroundWindowOwnerPID: nil, foregroundWindowID: nil,
            hasActiveSheet: false, sheetTitle: nil, sheetOwnerPID: nil, matchingPIDs: []
        )
    case .failure(.ambiguousPID(let bid, let pids)):
        return GuestIdentityJSON(
            ok: false, errorCode: "ambiguous_pid",
            detail: "Refused ambiguous bundle '\(bid)' with multiple PIDs: \(pids).",
            protocolVersion: guestProtocolVersion,
            bundleIdentifier: bid, pid: 0, launchGeneration: "",
            executablePath: "", binarySHA256: "", isFrontmost: false,
            foregroundWindowTitle: nil, foregroundWindowOwnerPID: nil, foregroundWindowID: nil,
            hasActiveSheet: false, sheetTitle: nil, sheetOwnerPID: nil, matchingPIDs: pids
        )
    case .success(let app):
        let pid = app.processIdentifier
        let procPath = resolveProcPIDPath(pid) ?? app.executableURL?.standardizedFileURL.path ?? ""
        let sha = procPath.isEmpty ? "" : (sha256Hex(filePath: procPath) ?? "")
        let isFrontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        let winInfo = inspectForegroundWindowAndSheet(pid: pid)

        var errorCode: String?
        var detail: String?
        let identity = faber_guest_identity_v1(
            expectedPID == nil || Int32(pid) == expectedPID,
            expectedBinaryPath == nil || procPath == expectedBinaryPath,
            expectedSHA256?.isEmpty != false || sha.lowercased() == expectedSHA256?.lowercased(),
            expectedWindowTitle?.isEmpty != false || winInfo.title == expectedWindowTitle,
            requireSheet, winInfo.hasSheet && winInfo.sheetOwnerPID == Int32(pid))
        if identity == 1, let expectedPID {
            errorCode = "stale_process"
            detail = "Observed PID \(pid) does not match expected PID \(expectedPID)."
        } else if identity == 2, let expectedBinaryPath {
            errorCode = "stale_process"
            detail = "Loaded binary '\(procPath)' does not match expected '\(expectedBinaryPath)'."
        } else if identity == 3, let expectedSHA256 {
            errorCode = "stale_process"
            detail = "Loaded binary SHA-256 '\(sha)' does not match expected '\(expectedSHA256)'."
        } else if identity == 4, let expectedWindowTitle {
            errorCode = "window_mismatch"
            detail = "Foreground window '\(winInfo.title ?? "nil")' does not match '\(expectedWindowTitle)'."
        } else if identity == 5 {
            errorCode = "window_mismatch"
            detail = "Required active sheet owned by PID \(pid) was not observed."
        }

        return GuestIdentityJSON(
            ok: errorCode == nil,
            errorCode: errorCode,
            detail: detail ?? "Verified identity for '\(bundleId)' (pid=\(pid)).",
            protocolVersion: guestProtocolVersion,
            bundleIdentifier: app.bundleIdentifier ?? bundleId,
            pid: Int32(pid),
            launchGeneration: launchGenerationToken(for: app),
            executablePath: procPath,
            binarySHA256: sha,
            isFrontmost: isFrontmost,
            foregroundWindowTitle: winInfo.title,
            foregroundWindowOwnerPID: winInfo.ownerPID,
            foregroundWindowID: winInfo.windowID,
            hasActiveSheet: winInfo.hasSheet,
            sheetTitle: winInfo.sheetTitle,
            sheetOwnerPID: winInfo.sheetOwnerPID,
            matchingPIDs: [Int32(pid)]
        )
    }
}

func isAllowedAppBundlePath(_ path: String) -> Bool {
    guard !path.isEmpty, path.hasPrefix("/"), path.hasSuffix(".app"), !path.contains("..") else { return false }
    let allowedPrefixes = ["/Applications/", "/Users/", "/tmp/faber-staging/"]
    guard allowedPrefixes.contains(where: { path.hasPrefix($0) }) else { return false }
    var st = stat()
    if lstat(path, &st) != 0 || (st.st_mode & S_IFMT) == S_IFLNK { return false }
    return true
}

func performCleanQuit(bundleId: String, expectedPID: Int32? = nil, generation: String? = nil) -> CleanQuitJSON {
    let apps = activeRunningApps(bundleId: bundleId)
    let disposition = faber_guest_pid_v1(apps.count, expectedPID != nil, expectedPID.map(isPIDAlive) == true)
    if disposition == 1 || disposition == 2 {
        if disposition == 1, let expectedPID {
            return CleanQuitJSON(
                ok: false, errorCode: "stale_process",
                detail: "Expected PID \(expectedPID) is still alive outside runningApplications.",
                protocolVersion: guestProtocolVersion, bundleIdentifier: bundleId,
                terminatedPIDs: [], verifiedGone: false
            )
        }
        return CleanQuitJSON(
            ok: true, errorCode: nil,
            detail: "No running process for '\(bundleId)'.",
            protocolVersion: guestProtocolVersion, bundleIdentifier: bundleId,
            terminatedPIDs: [], verifiedGone: true
        )
    }
    if disposition == 3 {
        return CleanQuitJSON(
            ok: false, errorCode: "ambiguous_pid",
            detail: "Refused clean-quit for '\(bundleId)': multiple PIDs running (\(apps.map(\.processIdentifier))).",
            protocolVersion: guestProtocolVersion, bundleIdentifier: bundleId,
            terminatedPIDs: [], verifiedGone: false
        )
    }
    let targets: [NSRunningApplication]
    if let expectedPID {
        targets = apps.filter { $0.processIdentifier == expectedPID }
        if targets.isEmpty {
            return CleanQuitJSON(
                ok: false, errorCode: "stale_process",
                detail: "Expected PID \(expectedPID) not found among active processes for '\(bundleId)'.",
                protocolVersion: guestProtocolVersion, bundleIdentifier: bundleId,
                terminatedPIDs: [], verifiedGone: false
            )
        }
    } else {
        targets = apps
    }

    let pids = targets.map { Int32($0.processIdentifier) }
    if let generation {
        guard bundleId == "review.faber.app",
              let pid = expectedPID, let app = targets.first, !generation.isEmpty,
              app.bundleURL?.standardizedFileURL.path == "/Applications/Faber.app",
              app.launchDate != nil, launchGenerationToken(for: app) == generation,
              app.processIdentifier == pid, !app.isTerminated else {
            return CleanQuitJSON(ok: false, errorCode: "stale_process", detail: "Launch generation changed.",
                                 protocolVersion: guestProtocolVersion, bundleIdentifier: bundleId,
                                 terminatedPIDs: [], verifiedGone: false)
        }
        // Dedicated disposable fixture. A modal sheet can veto a normal Quit Apple event.
        // Signal only the exact launch owned by the caller. Still require verified exit below.
        _ = kill(pid, SIGTERM)
    } else {
        for app in targets { _ = app.terminate() }
    }
    let deadline = Date().addingTimeInterval(5.0)
    while Date() < deadline {
        let anyAlive = pids.contains { isPIDAlive($0) }
        let anyInWorkspace = !activeRunningApps(bundleId: bundleId).filter { pids.contains(Int32($0.processIdentifier)) }.isEmpty
        if !anyAlive && !anyInWorkspace {
            return CleanQuitJSON(
                ok: true, errorCode: nil,
                detail: "Cleanly quit '\(bundleId)' and verified PID(s) \(pids) exited.",
                protocolVersion: guestProtocolVersion, bundleIdentifier: bundleId,
                terminatedPIDs: pids, verifiedGone: true
            )
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    return CleanQuitJSON(
        ok: false, errorCode: "stale_process",
        detail: "Old PID(s) \(pids) for '\(bundleId)' did not exit before timeout.",
        protocolVersion: guestProtocolVersion, bundleIdentifier: bundleId,
        terminatedPIDs: pids, verifiedGone: false
    )
}

func forwardedArguments(_ tail: ArraySlice<String>) -> [String]? {
    var remaining = tail
    var values: [String] = []
    while !remaining.isEmpty {
        guard remaining.popFirst() == "--launch-arg", let value = remaining.popFirst() else { return nil }
        values.append(value)
    }
    return values
}

func mailboxArguments(_ payload: [String: String]) -> [String]? {
    let allowed: Set<String> = ["bundleId", "appPath", "expectedSha256", "previousPid",
                                "sceneID", "fixtureAppName", "fixtureAppearance", "fixtureSelection"]
    guard Set(payload.keys).isSubset(of: allowed) else { return nil }
    guard let scene = payload["sceneID"] else {
        return payload["fixtureAppName"] == nil && payload["fixtureAppearance"] == nil && payload["fixtureSelection"] == nil ? [] : nil
    }
    var args = ["--design-scene", scene, "--design-fixture-app-name", payload["fixtureAppName"] ?? "Faber Export Fixture"]
    if let appearance = payload["fixtureAppearance"] { args += ["--design-fixture-appearance", appearance] }
    if let selection = payload["fixtureSelection"] { args += ["--design-fixture-selection", selection] }
    return args
}

func openArguments(bundleId: String, appPath: String, launch: [String]?) -> [String]? {
    guard let launch else { return nil }
    let args = ["-n", appPath]
    let appearance = launch.dropFirst(4).first == "--design-fixture-appearance"
    let index = appearance ? 6 : 4
    let selection = launch.dropFirst(index).first == "--design-fixture-selection"
    let title = launch.dropFirst(3).first ?? ""
    guard launch.isEmpty || faber_guest_argv_v1(launch.count, appearance, selection, title.utf8.count) else { return nil }
    let validScene = launch.count >= 4 && launch[0] == "--design-scene" && launch[1] == "icon-studio.export-sheet"
        && launch[2] == "--design-fixture-app-name"
    let validTitle = !title.hasPrefix("-") && title == title.trimmingCharacters(in: .whitespacesAndNewlines)
        && title.rangeOfCharacter(from: .controlCharacters) == nil
    let validAppearance = !appearance || ["default-light", "light", "dark", "clear", "tinted"].contains(launch[5])
    let value = selection ? launch[index + 1] : "none"
    let items = value == "none" ? [] : value.components(separatedBy: ",")
    let validSelection = Set(items).count == items.count &&
        Set(items).isSubset(of: ["apple", "android", "windows", "linux", "harmony", "web"])
    switch faber_guest_launch_v1(launch.isEmpty, bundleId == "review.faber.app" && appPath == "/Applications/Faber.app",
                                 validScene, validTitle, validAppearance, validSelection) {
    case 1: return args
    case 2: return args + ["--args"] + launch
    default: return nil
    }
}

func performCleanLaunch(
    bundleId: String,
    appPath: String,
    expectedSHA256: String? = nil,
    previousPID: Int32? = nil,
    launchArguments: [String]?
) -> GuestIdentityJSON {
    guard let openArgs = openArguments(bundleId: bundleId, appPath: appPath, launch: launchArguments),
          isAllowedAppBundlePath(appPath),
          Bundle(path: appPath)?.bundleIdentifier == bundleId else {
        return GuestIdentityJSON(
            ok: false, errorCode: "unverified_clean_launch",
            detail: "Rejected app bundle or design launch arguments.",
            protocolVersion: guestProtocolVersion, bundleIdentifier: bundleId,
            pid: 0, launchGeneration: "", executablePath: "", binarySHA256: "",
            isFrontmost: false, foregroundWindowTitle: nil, foregroundWindowOwnerPID: nil,
            foregroundWindowID: nil, hasActiveSheet: false, sheetTitle: nil,
            sheetOwnerPID: nil, matchingPIDs: []
        )
    }
    let existing = activeRunningApps(bundleId: bundleId)
    if !existing.isEmpty {
        return GuestIdentityJSON(
            ok: false, errorCode: existing.count > 1 ? "ambiguous_pid" : "stale_process",
            detail: "Refused clean-launch: '\(bundleId)' already has running PID(s) \(existing.map(\.processIdentifier)).",
            protocolVersion: guestProtocolVersion, bundleIdentifier: bundleId,
            pid: 0, launchGeneration: "", executablePath: "", binarySHA256: "",
            isFrontmost: false, foregroundWindowTitle: nil, foregroundWindowOwnerPID: nil,
            foregroundWindowID: nil, hasActiveSheet: false, sheetTitle: nil,
            sheetOwnerPID: nil, matchingPIDs: existing.map(\.processIdentifier)
        )
    }
    if let previousPID, isPIDAlive(previousPID) {
        return GuestIdentityJSON(
            ok: false, errorCode: "stale_process",
            detail: "Refused clean-launch: previous PID \(previousPID) is still alive.",
            protocolVersion: guestProtocolVersion, bundleIdentifier: bundleId,
            pid: 0, launchGeneration: "", executablePath: "", binarySHA256: "",
            isFrontmost: false, foregroundWindowTitle: nil, foregroundWindowOwnerPID: nil,
            foregroundWindowID: nil, hasActiveSheet: false, sheetTitle: nil,
            sheetOwnerPID: nil, matchingPIDs: [previousPID]
        )
    }
    guard runShell("/usr/bin/open", openArgs) == 0 else {
        return GuestIdentityJSON(
            ok: false, errorCode: "unverified_clean_launch",
            detail: "open -n '\(appPath)' failed.",
            protocolVersion: guestProtocolVersion, bundleIdentifier: bundleId,
            pid: 0, launchGeneration: "", executablePath: "", binarySHA256: "",
            isFrontmost: false, foregroundWindowTitle: nil, foregroundWindowOwnerPID: nil,
            foregroundWindowID: nil, hasActiveSheet: false, sheetTitle: nil,
            sheetOwnerPID: nil, matchingPIDs: []
        )
    }
    let deadline = Date().addingTimeInterval(10.0)
    while Date() < deadline {
        let report = buildIdentityReport(bundleId: bundleId, expectedSHA256: expectedSHA256)
        if report.matchingPIDs.count > 1 {
            return report
        }
        if report.pid > 0 {
            // open(1) can return before the app has created its sheet. Never bind
            // a pending process with an unavailable launch date to a new session.
            if openArgs.count > 2 && (report.launchGeneration.hasSuffix("-0") || !report.hasActiveSheet) {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                continue
            }
            if let previousPID, report.pid == previousPID {
                return GuestIdentityJSON(
                    ok: false, errorCode: "stale_process",
                    detail: "Launched process reused stale PID \(previousPID).",
                    protocolVersion: guestProtocolVersion, bundleIdentifier: bundleId,
                    pid: report.pid, launchGeneration: report.launchGeneration,
                    executablePath: report.executablePath, binarySHA256: report.binarySHA256,
                    isFrontmost: report.isFrontmost, foregroundWindowTitle: report.foregroundWindowTitle,
                    foregroundWindowOwnerPID: report.foregroundWindowOwnerPID,
                    foregroundWindowID: report.foregroundWindowID, hasActiveSheet: report.hasActiveSheet,
                    sheetTitle: report.sheetTitle, sheetOwnerPID: report.sheetOwnerPID,
                    matchingPIDs: report.matchingPIDs
                )
            }
            let normalizedBundlePrefix = URL(fileURLWithPath: appPath).standardizedFileURL.path + "/"
            if !report.executablePath.hasPrefix(normalizedBundlePrefix) {
                return GuestIdentityJSON(
                    ok: false, errorCode: "stale_process",
                    detail: "Launched binary '\(report.executablePath)' is outside '\(appPath)'.",
                    protocolVersion: guestProtocolVersion, bundleIdentifier: bundleId,
                    pid: report.pid, launchGeneration: report.launchGeneration,
                    executablePath: report.executablePath, binarySHA256: report.binarySHA256,
                    isFrontmost: report.isFrontmost, foregroundWindowTitle: report.foregroundWindowTitle,
                    foregroundWindowOwnerPID: report.foregroundWindowOwnerPID,
                    foregroundWindowID: report.foregroundWindowID, hasActiveSheet: report.hasActiveSheet,
                    sheetTitle: report.sheetTitle, sheetOwnerPID: report.sheetOwnerPID,
                    matchingPIDs: report.matchingPIDs
                )
            }
            return report
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    return GuestIdentityJSON(
        ok: false, errorCode: "unverified_clean_launch",
        detail: "Timed out waiting for clean launch of '\(bundleId)' from '\(appPath)'.",
        protocolVersion: guestProtocolVersion, bundleIdentifier: bundleId,
        pid: 0, launchGeneration: "", executablePath: "", binarySHA256: "",
        isFrontmost: false, foregroundWindowTitle: nil, foregroundWindowOwnerPID: nil,
        foregroundWindowID: nil, hasActiveSheet: false, sheetTitle: nil,
        sheetOwnerPID: nil, matchingPIDs: []
    )
}

// MARK: - AX Tree Extraction (Preserving Numeric 0/1/Mixed Checkbox States)

func isToggleControl(role: String, subrole: String) -> Bool {
    let r = role.lowercased()
    let sr = subrole.lowercased()
    return r == "axcheckbox" || r == "axswitch" || r == "axradiobutton" || r == "axtoggle"
        || sr == "axswitch" || sr == "axtoggle"
}

/// Extracts explicit `on` | `off` | `unknown` state from `kAXValueAttribute`.
/// Handles CFBoolean, NSNumber (0 / 1 / 2 mixed), and String values without dropping numeric states.
/// Missing or mixed values ALWAYS return `"unknown"`, NEVER `"off"` or `"on"`.
func extractToggleState(_ element: AXUIElement, role: String, subrole: String) -> String? {
    guard isToggleControl(role: role, subrole: subrole) else { return nil }
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &ref) == .success,
          let value = ref else {
        return "unknown"
    }
    if CFGetTypeID(value) == CFBooleanGetTypeID() {
        let boolVal = (value as? Bool) ?? false
        return boolVal ? "on" : "off"
    }
    if let number = value as? NSNumber {
        switch number.intValue {
        case 1: return "on"
        case 0: return "off"
        default: return "unknown"
        }
    }
    if let str = value as? String {
        switch str.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true", "on": return "on"
        case "0", "false", "off": return "off"
        default: return "unknown"
        }
    }
    return "unknown"
}

func dumpAXNode(_ element: AXUIElement, depth: Int, maxDepth: Int) -> AXNodeJSON {
    func str(_ attr: CFString) -> String {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr, &ref) == .success else { return "" }
        return (ref as? String) ?? ""
    }
    var bounds = BoundsJSON(x: 0, y: 0, width: 0, height: 0)
    var posRef: CFTypeRef?
    var szRef: CFTypeRef?
    if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
       AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &szRef) == .success,
       let p = posRef, CFGetTypeID(p) == AXValueGetTypeID(),
       let s = szRef, CFGetTypeID(s) == AXValueGetTypeID() {
        var pt = CGPoint.zero
        var sz = CGSize.zero
        AXValueGetValue(unsafeDowncast(p, to: AXValue.self), .cgPoint, &pt)
        AXValueGetValue(unsafeDowncast(s, to: AXValue.self), .cgSize, &sz)
        bounds = BoundsJSON(x: Int(pt.x.rounded()), y: Int(pt.y.rounded()), width: Int(sz.width.rounded()), height: Int(sz.height.rounded()))
    }
    var enRef: CFTypeRef?
    let isEnabled = (AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enRef) == .success) ? ((enRef as? Bool) ?? true) : true
    var focRef: CFTypeRef?
    let hasFocus = (AXUIElementCopyAttributeValue(element, kAXFocusedAttribute as CFString, &focRef) == .success) ? ((focRef as? Bool) ?? false) : false

    var children: [AXNodeJSON] = []
    if depth < maxDepth {
        var chRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &chRef) == .success,
           let list = chRef as? [AXUIElement] {
            children = list.prefix(64).compactMap { child in
                guard !CFEqual(child, element) else { return nil }
                return dumpAXNode(child, depth: depth + 1, maxDepth: maxDepth)
            }
        }
    }
    var actions: CFArray?
    let supportsPress = AXUIElementCopyActionNames(element, &actions) == .success
        && (actions as? [String])?.contains(kAXPressAction as String) == true
    let title = str(kAXTitleAttribute as CFString)
    let desc = str(kAXDescriptionAttribute as CFString)
    let val = str(kAXValueAttribute as CFString)
    let role = str(kAXRoleAttribute as CFString)
    let subrole = str(kAXSubroleAttribute as CFString)
    let toggle = extractToggleState(element, role: role, subrole: subrole)
    return AXNodeJSON(
        automationId: str(kAXIdentifierAttribute as CFString),
        name: !title.isEmpty ? title : (!desc.isEmpty ? desc : val),
        controlType: role,
        bounds: bounds,
        isEnabled: isEnabled,
        hasKeyboardFocus: hasFocus,
        isInteractive: supportsPress ? true : nil,
        toggleState: toggle,
        children: children
    )
}

func runAXTree(bundleId: String?, maxDepth: Int) -> Result<Data, TargetResolutionError> {
    guard AXIsProcessTrusted() else { return .failure(.notRunning("ax-untrusted")) }
    switch resolveSingleTargetApp(bundleId: bundleId) {
    case .failure(let err):
        return .failure(err)
    case .success(let app):
        let root = dumpAXNode(AXUIElementCreateApplication(app.processIdentifier), depth: 1, maxDepth: maxDepth)
        guard let data = try? JSONEncoder().encode(root) else {
            return .failure(.notRunning(bundleId ?? "encode-failed"))
        }
        return .success(data)
    }
}

// MARK: - Input Injection with Strict Single-PID & Mid-Input Focus Verification

func isTargetStillFrontmost(expectedPID: pid_t?) -> Bool {
    guard let expectedPID else { return true }
    return NSWorkspace.shared.frontmostApplication?.processIdentifier == expectedPID
}

func postClick(x: Double, y: Double, expectedPID: pid_t?) -> Bool {
    guard isTargetStillFrontmost(expectedPID: expectedPID) else { return false }
    let pt = CGPoint(x: x, y: y)
    let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left)
    let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left)
    let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)
    move?.post(tap: .cghidEventTap)
    guard isTargetStillFrontmost(expectedPID: expectedPID) else { return false }
    down?.post(tap: .cghidEventTap)
    up?.post(tap: .cghidEventTap)
    return isTargetStillFrontmost(expectedPID: expectedPID)
}

func postDrag(x1: Double, y1: Double, x2: Double, y2: Double, durationMs: Int = 200, expectedPID: pid_t?) -> Bool {
    guard isTargetStillFrontmost(expectedPID: expectedPID) else { return false }
    let steps = max(1, min(120, durationMs / 16))
    let p1 = CGPoint(x: x1, y: y1)
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: p1, mouseButton: .left)?.post(tap: .cghidEventTap)
    for i in 1...steps {
        guard isTargetStillFrontmost(expectedPID: expectedPID) else {
            CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: p1, mouseButton: .left)?.post(tap: .cghidEventTap)
            return false
        }
        let t = Double(i) / Double(steps)
        let cur = CGPoint(x: x1 + (x2 - x1) * t, y: y1 + (y2 - y1) * t)
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: cur, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(useconds_t(durationMs * 1000 / steps))
    }
    let p2 = CGPoint(x: x2, y: y2)
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: p2, mouseButton: .left)?.post(tap: .cghidEventTap)
    return isTargetStillFrontmost(expectedPID: expectedPID)
}

func postUnicodeText(_ text: String, expectedPID: pid_t?) -> Bool {
    let src = CGEventSource(stateID: .hidSystemState)
    for scalar in text.unicodeScalars {
        guard isTargetStillFrontmost(expectedPID: expectedPID) else { return false }
        var utf16 = Array(String(scalar).utf16)
        let down = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false)
        down?.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
        up?.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
    return isTargetStillFrontmost(expectedPID: expectedPID)
}

func captureScreenCaptureKit(to url: URL?) -> Bool {
    let group = DispatchGroup()
    let box = CaptureBox()
    group.enter()
    Task.detached {
        defer { group.leave() }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
                fputs("ScreenCaptureKit found no display.\n", stderr)
                return
            }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            // Align output to AX / CGEvent screen points even on Retina guests.
            config.width = Int(display.frame.width)
            config.height = Int(display.frame.height)
            config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let rep = NSBitmapImageRep(cgImage: image)
            guard let png = rep.representation(using: .png, properties: [:]) else {
                fputs("ScreenCaptureKit PNG encode failed.\n", stderr)
                return
            }
            if let url { try png.write(to: url, options: .atomic) }
            else { try FileHandle.standardOutput.write(contentsOf: png) }
            box.ok = true
        } catch {
            fputs("ScreenCaptureKit failed: \(error)\n", stderr)
        }
    }
    group.wait()
    return box.ok
}

final class CaptureBox: @unchecked Sendable {
    var ok = false
}

func runShell(_ executable: String, _ args: [String]) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: executable)
    p.arguments = args
    do { try p.run() } catch { return -1 }
    p.waitUntilExit()
    return p.terminationStatus
}

/// Match mailbox and CLI input, with all payload validation before the
/// first CGEvent. Refuses ambiguous multi-PID bundles and focus changes mid-input.
func sendInput(_ action: String, payload: [String: String], bundle: String?) -> Bool {
    guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else { return false }
    var expectedPID: pid_t?
    if let bundle, !bundle.isEmpty {
        switch resolveSingleTargetApp(bundleId: bundle) {
        case .success(let app):
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
                return false
            }
            expectedPID = app.processIdentifier
        case .failure:
            return false
        }
    }
    func point(_ x: String, _ y: String) -> CGPoint? {
        guard let a = Double(payload[x] ?? ""), let b = Double(payload[y] ?? ""), a.isFinite, b.isFinite,
              CGDisplayBounds(CGMainDisplayID()).contains(CGPoint(x: a, y: b)) else { return nil }
        return CGPoint(x: a, y: b)
    }
    switch action {
    case "tap":
        guard let p = point("x", "y") else { return false }
        return postClick(x: p.x, y: p.y, expectedPID: expectedPID)
    case "type":
        guard let text = payload["text"] else { return false }
        return postUnicodeText(text, expectedPID: expectedPID)
    case "key":
        let keys: [String: CGKeyCode] = [
            "back": 33, "return": 36, "enter": 36, "tab": 48, "space": 49, "backspace": 51, "delete": 117,
            "escape": 53, "esc": 53, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
            "left": 123, "right": 124, "down": 125, "up": 126,
            "arrowleft": 123, "arrowright": 124, "arrowdown": 125, "arrowup": 126,
        ]
        guard let key = payload["key"], isTargetStillFrontmost(expectedPID: expectedPID) else { return false }
        if let code = keys[key.lowercased()] {
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else { return false }
            if key.lowercased() == "back" { down.flags = .maskCommand; up.flags = .maskCommand }
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            return isTargetStillFrontmost(expectedPID: expectedPID)
        } else if key.count == 1 {
            return postUnicodeText(key, expectedPID: expectedPID)
        } else { return false }
    case "swipe":
        guard let start = point("x1", "y1"), let end = point("x2", "y2"),
              let ms = Int(payload["durationMs"] ?? "200"), (0...30_000).contains(ms) else { return false }
        return postDrag(x1: start.x, y1: start.y, x2: end.x, y2: end.y, durationMs: ms, expectedPID: expectedPID)
    default: return false
    }
}

func printLogTail(pid: pid_t) throws {
    let store = try OSLogStore.local()
    let recent = try store.getEntries(with: .reverse, at: nil, matching: nil)
    let cutoff = Date().addingTimeInterval(-60)
    var tail: [String] = []
    for entry in recent.prefix(20_000) {
        if entry.date < cutoff || tail.count >= 2_000 { break }
        guard let line = entry as? OSLogEntryLog, line.processIdentifier == pid else { continue }
        let message = line.composedMessage.prefix(4096).split(whereSeparator: \.isNewline).joined(separator: " ")
        tail.append("\(line.date.timeIntervalSince1970) [\(line.level.rawValue)] \(message)")
    }
    for line in tail.reversed() { print(line) }
}

// MARK: - Warm Guest Daemon (`--serve`: Unix Socket / Stdio / Vsock JSON-RPC 2.0)

final class WarmGuestState: @unchecked Sendable {
    struct CachedApp {
        let app: NSRunningApplication
        let launchGeneration: String
        let axElement: AXUIElement
    }

    private let lock = NSLock()
    private var appCache: [String: CachedApp] = [:]
    private var cachedDisplay: SCDisplay?
    private var cachedFilter: SCContentFilter?
    private var cachedDisplayID: CGDirectDisplayID = 0
    private var cachedDisplayAt: Date = .distantPast
    private let displayCacheTTL: TimeInterval = 5.0
    private var requestsServed: UInt64 = 0
    private let startedAt = ISO8601DateFormatter().string(from: Date())

    func resolveWarmApp(bundleId: String?) -> Result<(app: NSRunningApplication, ax: AXUIElement?), TargetResolutionError> {
        if let bundleId, !bundleId.isEmpty {
            let cached: CachedApp? = lock.withLock { appCache[bundleId] }
            if let cached,
               !cached.app.isTerminated,
               isPIDAlive(cached.app.processIdentifier),
               launchGenerationToken(for: cached.app) == cached.launchGeneration {
                // Confirm still single PID for the bundle (no silent ambiguity).
                let all = activeRunningApps(bundleId: bundleId)
                if all.count == 1 && all[0].processIdentifier == cached.app.processIdentifier {
                    return .success((cached.app, cached.axElement))
                }
                lock.withLock { _ = appCache.removeValue(forKey: bundleId) }
                if all.isEmpty { return .failure(.notRunning(bundleId)) }
                if all.count > 1 { return .failure(.ambiguousPID(bundleId, all.map(\.processIdentifier).sorted())) }
                let fresh = all[0]
                let el = AXUIElementCreateApplication(fresh.processIdentifier)
                lock.withLock {
                    appCache[bundleId] = CachedApp(app: fresh, launchGeneration: launchGenerationToken(for: fresh), axElement: el)
                }
                return .success((fresh, el))
            }
            switch resolveSingleTargetApp(bundleId: bundleId) {
            case .success(let app):
                let el = AXUIElementCreateApplication(app.processIdentifier)
                lock.withLock {
                    appCache[bundleId] = CachedApp(app: app, launchGeneration: launchGenerationToken(for: app), axElement: el)
                }
                return .success((app, el))
            case .failure(let err):
                lock.withLock { _ = appCache.removeValue(forKey: bundleId) }
                return .failure(err)
            }
        }
        return resolveSingleTargetApp(bundleId: nil).map { ($0, nil) }
    }

    func invalidate(bundleId: String?) {
        lock.withLock {
            if let bundleId, !bundleId.isEmpty {
                appCache.removeValue(forKey: bundleId)
            } else {
                appCache.removeAll()
            }
        }
    }

    func captureWarmPNGData() -> (png: Data, width: Int, height: Int)? {
        let group = DispatchGroup()
        final class ResultBox: @unchecked Sendable {
            var value: (Data, Int, Int)?
        }
        let box = ResultBox()
        group.enter()
        Task.detached {
            defer { group.leave() }
            let mainID = CGMainDisplayID()
            let cachedPair: (SCDisplay, SCContentFilter)? = self.lock.withLock {
                guard let disp = self.cachedDisplay,
                      let filter = self.cachedFilter,
                      self.cachedDisplayID == mainID,
                      Date().timeIntervalSince(self.cachedDisplayAt) < self.displayCacheTTL else {
                    return nil
                }
                return (disp, filter)
            }
            do {
                let display: SCDisplay
                let filter: SCContentFilter
                if let pair = cachedPair {
                    display = pair.0
                    filter = pair.1
                } else {
                    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                    guard let found = content.displays.first(where: { $0.displayID == mainID }) else { return }
                    let newFilter = SCContentFilter(display: found, excludingWindows: [])
                    self.lock.withLock {
                        self.cachedDisplay = found
                        self.cachedFilter = newFilter
                        self.cachedDisplayID = mainID
                        self.cachedDisplayAt = Date()
                    }
                    display = found
                    filter = newFilter
                }
                let config = SCStreamConfiguration()
                config.width = Int(display.frame.width)
                config.height = Int(display.frame.height)
                config.showsCursor = false
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                let rep = NSBitmapImageRep(cgImage: image)
                guard let png = rep.representation(using: .png, properties: [:]) else { return }
                box.value = (png, image.width, image.height)
            } catch {
                self.lock.withLock {
                    self.cachedDisplay = nil
                    self.cachedFilter = nil
                }
                fputs("Warm ScreenCaptureKit failed: \(error)\n", stderr)
            }
        }
        group.wait()
        return box.value
    }

    func incrementServed() -> UInt64 {
        lock.withLock {
            requestsServed += 1
            return requestsServed
        }
    }

    func snapshot() -> (served: UInt64, cachedApps: Int, startedAt: String) {
        lock.withLock { (requestsServed, appCache.count, startedAt) }
    }
}

private var gServeStopFlag: sig_atomic_t = 0

private func handleServeSignal(_ sig: Int32) {
    gServeStopFlag = 1
}

private func jsonRPCResult(id: Any, result: [String: Any]) -> Data {
    let payload: [String: Any] = ["jsonrpc": "2.0", "id": id, "result": result]
    return (try? JSONSerialization.data(withJSONObject: payload, options: [])) ?? Data("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32603,\"message\":\"encode failed\"}}".utf8)
}

private func jsonRPCError(id: Any, code: Int, message: String, errorCode: String? = nil) -> Data {
    var err: [String: Any] = ["code": code, "message": message]
    if let errorCode { err["errorCode"] = errorCode }
    let payload: [String: Any] = ["jsonrpc": "2.0", "id": id, "error": err]
    return (try? JSONSerialization.data(withJSONObject: payload, options: [])) ?? Data("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32603,\"message\":\"encode failed\"}}".utf8)
}

private func stringParam(_ params: [String: Any], _ key: String) -> String? {
    if let s = params[key] as? String { return s }
    if let n = params[key] as? NSNumber { return n.stringValue }
    return nil
}

private func intParam(_ params: [String: Any], _ key: String) -> Int? {
    if let i = params[key] as? Int { return i }
    if let n = params[key] as? NSNumber { return n.intValue }
    if let s = params[key] as? String { return Int(s) }
    return nil
}

private func dispatchServeRequest(_ line: Data, state: WarmGuestState, defaultBundle: String?) -> (response: Data, shouldStop: Bool) {
    guard let obj = (try? JSONSerialization.jsonObject(with: line, options: [])) as? [String: Any] else {
        return (jsonRPCError(id: NSNull(), code: -32700, message: "Parse error: invalid JSON.", errorCode: "PROTOCOL_ERROR"), false)
    }
    let reqId = obj["id"] ?? NSNull()
    guard let method = obj["method"] as? String, !method.isEmpty else {
        return (jsonRPCError(id: reqId, code: -32600, message: "Invalid Request: missing method.", errorCode: "PROTOCOL_ERROR"), false)
    }
    let params = (obj["params"] as? [String: Any]) ?? [:]
    _ = state.incrementServed()

    switch method {
    case "ping":
        let snap = state.snapshot()
        return (jsonRPCResult(id: reqId, result: [
            "ok": true,
            "pong": true,
            "protocolVersion": guestProtocolVersion,
            "serveProtocol": "json-rpc-2.0",
            "requestsServed": snap.served,
            "cachedApps": snap.cachedApps,
            "axTrusted": AXIsProcessTrusted(),
            "postEventAccess": CGPreflightPostEventAccess(),
        ]), false)

    case "health":
        let snap = state.snapshot()
        let bounds = CGDisplayBounds(CGMainDisplayID())
        return (jsonRPCResult(id: reqId, result: [
            "ok": true,
            "agent": "faber-macos-guest",
            "protocolVersion": guestProtocolVersion,
            "serveProtocol": "json-rpc-2.0",
            "startedAt": snap.startedAt,
            "requestsServed": snap.served,
            "cachedApps": snap.cachedApps,
            "axTrusted": AXIsProcessTrusted(),
            "postEventAccess": CGPreflightPostEventAccess(),
            "displayWidth": Int(bounds.width),
            "displayHeight": Int(bounds.height),
            "capabilities": ["ping", "health", "capture", "ax-tree", "input", "identity", "clean-launch", "clean-quit", "logs", "shutdown"],
        ]), false)

    case "capture":
        guard let shot = state.captureWarmPNGData() else {
            return (jsonRPCError(id: reqId, code: -32002, message: "ScreenCaptureKit capture failed.", errorCode: "GUEST_ERROR"), false)
        }
        let digest = SHA256.hash(data: shot.png).map { String(format: "%02x", $0) }.joined()
        if let outPath = stringParam(params, "output"), !outPath.isEmpty, outPath != "-" {
            do {
                try shot.png.write(to: URL(fileURLWithPath: outPath), options: .atomic)
                return (jsonRPCResult(id: reqId, result: [
                    "ok": true,
                    "outputPath": outPath,
                    "width": shot.width,
                    "height": shot.height,
                    "bytes": shot.png.count,
                    "sha256": digest,
                ]), false)
            } catch {
                return (jsonRPCError(id: reqId, code: -32002, message: "Failed writing capture PNG.", errorCode: "GUEST_ERROR"), false)
            }
        }
        return (jsonRPCResult(id: reqId, result: [
            "ok": true,
            "format": "png",
            "width": shot.width,
            "height": shot.height,
            "bytes": shot.png.count,
            "sha256": digest,
            "base64": shot.png.base64EncodedString(),
        ]), false)

    case "ax-tree":
        guard AXIsProcessTrusted() else {
            return (jsonRPCError(id: reqId, code: -32004, message: "Accessibility permission not granted in guest.", errorCode: "HELPER_UNAVAILABLE"), false)
        }
        let bid = stringParam(params, "bundleId") ?? defaultBundle
        let depth = max(1, min(16, intParam(params, "maxDepth") ?? 8))
        switch state.resolveWarmApp(bundleId: bid) {
        case .success(let resolved):
            let axRoot = resolved.ax ?? AXUIElementCreateApplication(resolved.app.processIdentifier)
            let node = dumpAXNode(axRoot, depth: 1, maxDepth: depth)
            guard let data = try? JSONEncoder().encode(node),
                  let treeObj = try? JSONSerialization.jsonObject(with: data, options: []) else {
                return (jsonRPCError(id: reqId, code: -32002, message: "Failed encoding AX tree.", errorCode: "GUEST_ERROR"), false)
            }
            return (jsonRPCResult(id: reqId, result: ["ok": true, "pid": resolved.app.processIdentifier, "tree": treeObj]), false)
        case .failure(.ambiguousPID(let target, let pids)):
            return (jsonRPCError(id: reqId, code: -32002, message: "ambiguous_pid: multiple PIDs \(pids) for '\(target)'.", errorCode: "GUEST_ERROR"), false)
        case .failure(.notRunning(let target)):
            return (jsonRPCError(id: reqId, code: -32002, message: "No running process for '\(target)'.", errorCode: "GUEST_ERROR"), false)
        }

    case "input":
        let action = stringParam(params, "action") ?? ""
        var payload: [String: String] = [:]
        for (k, v) in params where k != "bundleId" {
            if let s = v as? String { payload[k] = s }
            else if let n = v as? NSNumber { payload[k] = n.stringValue }
        }
        let bid = stringParam(params, "bundleId") ?? defaultBundle
        guard !action.isEmpty, sendInput(action, payload: payload, bundle: bid) else {
            return (jsonRPCError(id: reqId, code: -32002, message: "Invalid input, ambiguous PID, inaccessible guest or changed foreground app.", errorCode: "GUEST_ERROR"), false)
        }
        return (jsonRPCResult(id: reqId, result: ["ok": true, "action": action]), false)

    case "identity":
        guard let bid = stringParam(params, "bundleId") ?? defaultBundle, !bid.isEmpty else {
            return (jsonRPCError(id: reqId, code: -32602, message: "identity requires bundleId.", errorCode: "INVALID_REQUEST"), false)
        }
        let report = buildIdentityReport(
            bundleId: bid,
            expectedPID: intParam(params, "expectedPid").map(Int32.init),
            expectedBinaryPath: stringParam(params, "expectedBinaryPath"),
            expectedSHA256: stringParam(params, "expectedSha256"),
            expectedWindowTitle: stringParam(params, "expectedWindowTitle"),
            requireSheet: (params["requireSheet"] as? Bool) == true || stringParam(params, "requireSheet") == "true"
        )
        guard let encoded = try? JSONEncoder().encode(report),
              let dict = (try? JSONSerialization.jsonObject(with: encoded, options: [])) as? [String: Any] else {
            return (jsonRPCError(id: reqId, code: -32002, message: "Failed encoding identity report.", errorCode: "GUEST_ERROR"), false)
        }
        return (jsonRPCResult(id: reqId, result: dict), false)

    case "clean-launch":
        guard let bid = stringParam(params, "bundleId") ?? defaultBundle, !bid.isEmpty,
              let appPath = stringParam(params, "appPath") else {
            return (jsonRPCError(id: reqId, code: -32602, message: "clean-launch requires bundleId and appPath.", errorCode: "INVALID_REQUEST"), false)
        }
        state.invalidate(bundleId: bid)
        var stringPayload: [String: String] = [:]
        for (k, v) in params {
            if let s = v as? String { stringPayload[k] = s }
        }
        let report = performCleanLaunch(
            bundleId: bid,
            appPath: appPath,
            expectedSHA256: stringParam(params, "expectedSha256"),
            previousPID: intParam(params, "previousPid").map(Int32.init),
            launchArguments: mailboxArguments(stringPayload)
        )
        guard let encoded = try? JSONEncoder().encode(report),
              let dict = (try? JSONSerialization.jsonObject(with: encoded, options: [])) as? [String: Any] else {
            return (jsonRPCError(id: reqId, code: -32002, message: "Failed encoding clean-launch report.", errorCode: "GUEST_ERROR"), false)
        }
        return (jsonRPCResult(id: reqId, result: dict), false)

    case "clean-quit":
        guard let bid = stringParam(params, "bundleId") ?? defaultBundle, !bid.isEmpty else {
            return (jsonRPCError(id: reqId, code: -32602, message: "clean-quit requires bundleId.", errorCode: "INVALID_REQUEST"), false)
        }
        state.invalidate(bundleId: bid)
        let report = performCleanQuit(
            bundleId: bid,
            expectedPID: intParam(params, "expectedPid").map(Int32.init),
            generation: stringParam(params, "launchGeneration")
        )
        guard let encoded = try? JSONEncoder().encode(report),
              let dict = (try? JSONSerialization.jsonObject(with: encoded, options: [])) as? [String: Any] else {
            return (jsonRPCError(id: reqId, code: -32002, message: "Failed encoding clean-quit report.", errorCode: "GUEST_ERROR"), false)
        }
        return (jsonRPCResult(id: reqId, result: dict), false)

    case "logs":
        let bid = stringParam(params, "bundleId") ?? defaultBundle
        guard let pid = targetPID(bundleId: bid) else {
            return (jsonRPCError(id: reqId, code: -32002, message: "No running target PID for logs.", errorCode: "GUEST_ERROR"), false)
        }
        do {
            let store = try OSLogStore.local()
            let recent = try store.getEntries(with: .reverse, at: nil, matching: nil)
            let cutoff = Date().addingTimeInterval(-60)
            var tail: [String] = []
            for entry in recent.prefix(20_000) {
                if entry.date < cutoff || tail.count >= 2_000 { break }
                guard let entryLog = entry as? OSLogEntryLog, entryLog.processIdentifier == pid else { continue }
                let msg = entryLog.composedMessage.prefix(4096).split(whereSeparator: \.isNewline).joined(separator: " ")
                tail.append("\(entryLog.date.timeIntervalSince1970) [\(entryLog.level.rawValue)] \(msg)")
            }
            return (jsonRPCResult(id: reqId, result: ["ok": true, "lines": Array(tail.reversed())]), false)
        } catch {
            return (jsonRPCError(id: reqId, code: -32002, message: "Unable to read guest unified log.", errorCode: "GUEST_ERROR"), false)
        }

    case "shutdown":
        return (jsonRPCResult(id: reqId, result: ["ok": true, "shuttingDown": true]), true)

    default:
        return (jsonRPCError(id: reqId, code: -32601, message: "Unknown method '\(method)'.", errorCode: "PROTOCOL_ERROR"), false)
    }
}

private func writeAllFD(_ fd: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { rawBuf in
        guard let base = rawBuf.baseAddress else { return true }
        var offset = 0
        while offset < data.count {
            let n = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
            if n > 0 {
                offset += n
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                return false
            }
        }
        return true
    }
}

private func serveJSONLinesLoop(readFD: Int32, writeFD: Int32, state: WarmGuestState, defaultBundle: String?) -> Bool {
    var buffer = Data()
    var chunk = [UInt8](repeating: 0, count: 65_536)
    let maxFrameBytes = 16 * 1024 * 1024
    while gServeStopFlag == 0 {
        if let nl = buffer.firstIndex(of: 0x0A) {
            var line = buffer.prefix(upTo: nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            if line.last == 0x0D { line = line.dropLast() }
            if line.isEmpty { continue }
            var (resp, stop) = dispatchServeRequest(Data(line), state: state, defaultBundle: defaultBundle)
            resp.append(0x0A)
            if !writeAllFD(writeFD, resp) { return false }
            if stop { return true }
            continue
        }
        if buffer.count > maxFrameBytes {
            var err = jsonRPCError(id: NSNull(), code: -32600, message: "Request exceeds \(maxFrameBytes) bytes.", errorCode: "PROTOCOL_ERROR")
            err.append(0x0A)
            _ = writeAllFD(writeFD, err)
            return false
        }
        var pfd = pollfd(fd: readFD, events: Int16(POLLIN), revents: 0)
        let ready = poll(&pfd, 1, 200)
        if ready == 0 { continue }
        if ready < 0 {
            if errno == EINTR { continue }
            return false
        }
        let n = Darwin.read(readFD, &chunk, chunk.count)
        if n > 0 {
            buffer.append(contentsOf: chunk.prefix(n))
        } else if n == 0 {
            return false
        } else if errno != EINTR {
            return false
        }
    }
    return true
}

private func runServeUnixSocket(path: String, defaultBundle: String?) -> Int32 {
    guard !path.isEmpty, !path.utf8.contains(0) else {
        fputs("Invalid --socket path.\n", stderr)
        return 2
    }
    let url = URL(fileURLWithPath: path)
    let dir = url.deletingLastPathComponent()
    do {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var dirStat = stat()
        guard lstat(dir.path, &dirStat) == 0, (dirStat.st_mode & S_IFMT) != S_IFLNK else {
            fputs("Refusing symlinked socket parent directory.\n", stderr)
            return 2
        }
        _ = chmod(dir.path, 0o700)
    } catch {
        fputs("Failed creating socket directory: \(error)\n", stderr)
        return 1
    }
    var existing = stat()
    if lstat(path, &existing) == 0 {
        if (existing.st_mode & S_IFMT) != S_IFSOCK {
            fputs("Refusing to overwrite non-socket file at '\(path)'.\n", stderr)
            return 2
        }
        unlink(path)
    }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
        fputs("Socket path exceeds sun_path limit.\n", stderr)
        return 2
    }
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        for (i, b) in bytes.enumerated() { raw[i] = b }
        raw[bytes.count] = 0
    }

    let listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
    guard listenFD >= 0 else {
        fputs("Failed creating AF_UNIX socket.\n", stderr)
        return 1
    }
    defer {
        Darwin.close(listenFD)
        unlink(path)
    }
    let bound = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
            Darwin.bind(listenFD, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard bound == 0 else {
        fputs("Failed binding AF_UNIX socket at '\(path)' (errno \(errno)).\n", stderr)
        return 1
    }
    _ = chmod(path, 0o600)
    guard listen(listenFD, 8) == 0 else {
        fputs("Failed listening on AF_UNIX socket (errno \(errno)).\n", stderr)
        return 1
    }

    signal(SIGTERM, handleServeSignal)
    signal(SIGINT, handleServeSignal)
    signal(SIGPIPE, SIG_IGN)
    let state = WarmGuestState()
    while gServeStopFlag == 0 {
        var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
        let ready = poll(&pfd, 1, 200)
        if ready <= 0 { continue }
        let clientFD = accept(listenFD, nil, nil)
        if clientFD < 0 { continue }
        var one: Int32 = 1
        setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let requestedStop = serveJSONLinesLoop(readFD: clientFD, writeFD: clientFD, state: state, defaultBundle: defaultBundle)
        Darwin.close(clientFD)
        if requestedStop { break }
    }
    return 0
}

// MARK: - CLI & Mailbox Entrypoint

let rawArgs = Array(CommandLine.arguments.dropFirst())
let splitIndex = rawArgs.first == "clean-launch" ? rawArgs.firstIndex(of: "--launch-arg") ?? rawArgs.endIndex : rawArgs.endIndex
let args = Array(rawArgs[..<splitIndex])
func argument(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
let targetBundle = argument("--bundle-id") ?? ProcessInfo.processInfo.environment["FABER_TARGET_BUNDLE_ID"]

if args.first == "--serve" || args.first == "serve" {
    if let sockPath = argument("--socket") {
        exit(runServeUnixSocket(path: sockPath, defaultBundle: targetBundle))
    } else if let vsockRaw = argument("--vsock") {
        guard let port = Int(vsockRaw), (1...65535).contains(port) else {
            fputs("Invalid --vsock port '\(vsockRaw)'; expected 1...65535.\n", stderr)
            exit(2)
        }
        var err = jsonRPCError(id: NSNull(), code: -32004, message: "AF_VSOCK port \(port) is unsupported on this macOS guest kernel; use --socket or --stdio.", errorCode: "HELPER_UNAVAILABLE")
        err.append(0x0A)
        _ = writeAllFD(STDOUT_FILENO, err)
        exit(1)
    } else {
        signal(SIGTERM, handleServeSignal)
        signal(SIGINT, handleServeSignal)
        signal(SIGPIPE, SIG_IGN)
        _ = serveJSONLinesLoop(readFD: STDIN_FILENO, writeFD: STDOUT_FILENO, state: WarmGuestState(), defaultBundle: targetBundle)
        exit(0)
    }
} else if let mbIdx = args.firstIndex(of: "--mailbox"), mbIdx + 1 < args.count {
    let root = URL(fileURLWithPath: args[mbIdx + 1], isDirectory: true)
    let reqDir = root.appendingPathComponent("requests", isDirectory: true)
    let respDir = root.appendingPathComponent("responses", isDirectory: true)
    let artDir = root.appendingPathComponent("artifacts", isDirectory: true)
    try? FileManager.default.createDirectory(at: reqDir, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: respDir, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: artDir, withIntermediateDirectories: true)

    while true {
        let files = (try? FileManager.default.contentsOfDirectory(at: reqDir, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "json" }
            .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) ?? []
        for file in files {
            defer { try? FileManager.default.removeItem(at: file) }
            guard let data = try? Data(contentsOf: file),
                  let req = try? JSONDecoder().decode(MailboxReq.self, from: data) else { continue }
            var ok = true
            var detail = "Executed \(req.action)"
            var relArt: String?
            var metadata: [String: String] = ["protocolVersion": "\(guestProtocolVersion)"]

            switch req.action {
            case "theme":
                let dark = (req.theme?.lowercased() == "dark") ? "true" : "false"
                ok = runShell("/usr/bin/osascript", ["-e", "tell application \"System Events\" to tell appearance preferences to set dark mode to \(dark)"]) == 0
            case "navigate":
                if let link = req.deepLink {
                    ok = runShell("/usr/bin/open", [link]) == 0
                }
            case "install":
                if let appPath = req.payload?["appPath"], isAllowedAppBundlePath(appPath) {
                    ok = runShell("/usr/bin/open", [appPath]) == 0
                } else {
                    ok = false
                    detail = "Rejected unwhitelisted or symlinked appPath"
                }
            case "identity":
                let bid = req.payload?["bundleId"] ?? targetBundle ?? ""
                let report = buildIdentityReport(
                    bundleId: bid,
                    expectedPID: req.payload?["expectedPid"].flatMap(Int32.init),
                    expectedBinaryPath: req.payload?["expectedBinaryPath"],
                    expectedSHA256: req.payload?["expectedSha256"],
                    expectedWindowTitle: req.payload?["expectedWindowTitle"],
                    requireSheet: req.payload?["requireSheet"] == "true"
                )
                ok = report.ok
                detail = report.detail ?? detail
                if let encoded = try? JSONEncoder().encode(report), let text = String(data: encoded, encoding: .utf8) {
                    metadata["stdout"] = text
                }
            case "clean-launch":
                let bid = req.payload?["bundleId"] ?? targetBundle ?? ""
                let appPath = req.payload?["appPath"] ?? ""
                let report = performCleanLaunch(
                    bundleId: bid,
                    appPath: appPath,
                    expectedSHA256: req.payload?["expectedSha256"],
                    previousPID: req.payload?["previousPid"].flatMap(Int32.init),
                    launchArguments: mailboxArguments(req.payload ?? [:])
                )
                ok = report.ok
                detail = report.detail ?? detail
                if let encoded = try? JSONEncoder().encode(report), let text = String(data: encoded, encoding: .utf8) {
                    metadata["stdout"] = text
                }
            case "clean-quit":
                let bid = req.payload?["bundleId"] ?? targetBundle ?? ""
                let report = performCleanQuit(
                    bundleId: bid,
                    expectedPID: req.payload?["expectedPid"].flatMap(Int32.init),
                    generation: req.payload?["launchGeneration"]
                )
                ok = report.ok
                detail = report.detail
                if let encoded = try? JSONEncoder().encode(report), let text = String(data: encoded, encoding: .utf8) {
                    metadata["stdout"] = text
                }
            case "capture":
                let name = "\(req.id).png"
                let out = artDir.appendingPathComponent(name)
                ok = captureScreenCaptureKit(to: out)
                if ok { relArt = "artifacts/\(name)" }
                else { detail = "ScreenCaptureKit capture failed" }
            case "tap", "type", "key", "swipe":
                ok = sendInput(req.action, payload: req.payload ?? [:], bundle: req.payload?["bundleId"])
                if !ok { detail = "Invalid input, ambiguous PID, inaccessible guest or changed foreground app" }
            case "ax-tree":
                let depth = Int(req.payload?["maxDepth"] ?? "8") ?? 8
                switch runAXTree(bundleId: req.payload?["bundleId"], maxDepth: depth) {
                case .success(let json):
                    metadata["stdout"] = String(data: json, encoding: .utf8)
                case .failure(.ambiguousPID(let bid, let pids)):
                    ok = false
                    detail = "Refused ambiguous AX inspection for '\(bid)': multiple PIDs \(pids)"
                    metadata["errorCode"] = "ambiguous_pid"
                case .failure(.notRunning):
                    ok = false
                    detail = "No matching macOS process for AX inspection"
                }
            default:
                ok = false; detail = "Unsupported action '\(req.action)'"
            }

            let resp = MailboxResp(
                requestId: req.id,
                ok: ok,
                detail: detail,
                artifactRelativePath: relArt,
                metadata: metadata,
                timestamp: ISO8601DateFormatter().string(from: Date())
            )
            if let encoded = try? JSONEncoder().encode(resp) {
                try? encoded.write(to: respDir.appendingPathComponent("\(req.id).json"), options: .atomic)
            }
        }
        Thread.sleep(forTimeInterval: 0.1)
    }
} else if args.first == "identity" {
    guard let bid = targetBundle, !bid.isEmpty else {
        fputs("identity requires --bundle-id.\n", stderr)
        exit(2)
    }
    let report = buildIdentityReport(
        bundleId: bid,
        expectedPID: argument("--expected-pid").flatMap(Int32.init),
        expectedBinaryPath: argument("--expected-binary-path"),
        expectedSHA256: argument("--expected-sha256"),
        expectedWindowTitle: argument("--expected-window-title"),
        requireSheet: argument("--require-sheet") == "true"
    )
    if let encoded = try? JSONEncoder().encode(report), let text = String(data: encoded, encoding: .utf8) {
        print(text)
    }
    exit(report.ok ? 0 : 1)
} else if args.first == "clean-launch" {
    guard let bid = targetBundle, !bid.isEmpty, let appPath = argument("--app-path") else {
        fputs("clean-launch requires --bundle-id and --app-path.\n", stderr)
        exit(2)
    }
    let report = performCleanLaunch(
        bundleId: bid,
        appPath: appPath,
        expectedSHA256: argument("--expected-sha256"),
        previousPID: argument("--previous-pid").flatMap(Int32.init),
        launchArguments: forwardedArguments(rawArgs[splitIndex...])
    )
    if let encoded = try? JSONEncoder().encode(report), let text = String(data: encoded, encoding: .utf8) {
        print(text)
    }
    exit(report.ok ? 0 : 1)
} else if args.first == "clean-quit" {
    guard let bid = targetBundle, !bid.isEmpty else {
        fputs("clean-quit requires --bundle-id.\n", stderr)
        exit(2)
    }
    let report = performCleanQuit(bundleId: bid, expectedPID: argument("--expected-pid").flatMap(Int32.init),
                                  generation: argument("--launch-generation"))
    if let encoded = try? JSONEncoder().encode(report), let text = String(data: encoded, encoding: .utf8) {
        print(text)
    }
    exit(report.ok ? 0 : 1)
} else if args.first == "capture" {
    var output = "/tmp/faber-frame.png"
    var backend = "screencapturekit"
    var i = 1
    while i < args.count {
        let flag = args[i]
        if flag == "--output", i + 1 < args.count {
            output = args[i + 1]
            i += 2
        } else if flag == "--backend", i + 1 < args.count {
            backend = args[i + 1].lowercased()
            i += 2
        } else {
            fputs("Unknown capture option \(flag)\n", stderr)
            exit(2)
        }
    }
    guard backend == "screencapturekit" else {
        fputs("Qualified macOS capture accepts only --backend screencapturekit.\n", stderr)
        exit(2)
    }
    let url = output == "-" ? nil : URL(fileURLWithPath: output)
    if captureScreenCaptureKit(to: url) { exit(0) }
    exit(1)
} else if args.first == "ax-tree" {
    let depth = Int(argument("--max-depth") ?? ProcessInfo.processInfo.environment["FABER_AX_MAX_DEPTH"] ?? "8") ?? 8
    switch runAXTree(bundleId: targetBundle, maxDepth: max(1, min(16, depth))) {
    case .success(let data):
        if let str = String(data: data, encoding: .utf8) {
            print(str)
            exit(0)
        }
        exit(1)
    case .failure(.ambiguousPID(let bid, let pids)):
        fputs("ambiguous_pid: multiple PIDs \(pids) for bundle '\(bid)'.\n", stderr)
        exit(3)
    case .failure(.notRunning):
        fputs("No matching macOS application for AX inspection.\n", stderr)
        exit(1)
    }
} else if args.first == "logs" {
    guard let pid = targetPID(bundleId: targetBundle) else { exit(1) }
    do { try printLogTail(pid: pid) }
    catch { fputs("Unable to read the guest unified log.\n", stderr); exit(1) }
} else if args.first == "input" {
    guard args.count >= 2, let json = Data(base64Encoded: args[1]),
          let payload = try? JSONDecoder().decode([String: String].self, from: json),
          let action = payload["action"], sendInput(action, payload: payload, bundle: targetBundle) else {
        fputs("Invalid input, ambiguous PID, inaccessible guest or changed foreground app.\n", stderr)
        exit(1)
    }
    print("ok")
} else {
    fputs("Expected capture, ax-tree, logs, input, identity, clean-launch, clean-quit, or --mailbox.\n", stderr)
    exit(2)
}
