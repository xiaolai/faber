import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ScreenCaptureKit
import OSLog

// MARK: - Faber macOS Isolated Guest Runner
// Compiles cleanly with `swiftc faber-macos-guest.swift -o faber-macos-guest` inside an isolated
// macOS Tart/VZ VM and services VirtioFSMailbox (`--mailbox <dir>`) or single-shot JSON CLI verbs:
// `ax-tree`, `input` (base64 JSON), `logs`, `capture --output -`.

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
    let children: [AXNodeJSON]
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
            children = list.prefix(64).map { dumpAXNode($0, depth: depth + 1, maxDepth: maxDepth) }
        }
    }
    var actions: CFArray?
    let supportsPress = AXUIElementCopyActionNames(element, &actions) == .success
        && (actions as? [String])?.contains(kAXPressAction as String) == true
    let title = str(kAXTitleAttribute as CFString)
    let desc = str(kAXDescriptionAttribute as CFString)
    let val = str(kAXValueAttribute as CFString)
    return AXNodeJSON(
        automationId: str(kAXIdentifierAttribute as CFString),
        name: !title.isEmpty ? title : (!desc.isEmpty ? desc : val),
        controlType: str(kAXRoleAttribute as CFString),
        bounds: bounds,
        isEnabled: isEnabled,
        hasKeyboardFocus: hasFocus,
        isInteractive: supportsPress ? true : nil,
        children: children
    )
}

func targetPID(bundleId: String?) -> pid_t? {
    if let bundleId, !bundleId.isEmpty {
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first?.processIdentifier
    }
    return NSWorkspace.shared.frontmostApplication?.processIdentifier
}

func runAXTree(bundleId: String?, maxDepth: Int) -> Data? {
    guard AXIsProcessTrusted(), let pid = targetPID(bundleId: bundleId) else { return nil }
    let root = dumpAXNode(AXUIElementCreateApplication(pid), depth: 1, maxDepth: maxDepth)
    return try? JSONEncoder().encode(root)
}

func postClick(x: Double, y: Double) {
    let pt = CGPoint(x: x, y: y)
    let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left)
    let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left)
    let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)
    move?.post(tap: .cghidEventTap)
    down?.post(tap: .cghidEventTap)
    up?.post(tap: .cghidEventTap)
}

func postDrag(x1: Double, y1: Double, x2: Double, y2: Double, durationMs: Int = 200) {
    let steps = max(1, min(120, durationMs / 16))
    let p1 = CGPoint(x: x1, y: y1)
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: p1, mouseButton: .left)?.post(tap: .cghidEventTap)
    for i in 1...steps {
        let t = Double(i) / Double(steps)
        let cur = CGPoint(x: x1 + (x2 - x1) * t, y: y1 + (y2 - y1) * t)
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: cur, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(useconds_t(durationMs * 1000 / steps))
    }
    let p2 = CGPoint(x: x2, y: y2)
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: p2, mouseButton: .left)?.post(tap: .cghidEventTap)
}

func postUnicodeText(_ text: String) {
    let src = CGEventSource(stateID: .hidSystemState)
    for scalar in text.unicodeScalars {
        var utf16 = Array(String(scalar).utf16)
        let down = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false)
        down?.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
        up?.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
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
    try? p.run()
    p.waitUntilExit()
    return p.terminationStatus
}

/// Match mailbox and CLI input, with all payload validation before the
/// first CGEvent. Never post to another application after focus changes.
func sendInput(_ action: String, payload: [String: String], bundle: String?) -> Bool {
    guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else { return false }
    if let bundle, NSWorkspace.shared.frontmostApplication?.bundleIdentifier != bundle { return false }
    func point(_ x: String, _ y: String) -> CGPoint? {
        guard let a = Double(payload[x] ?? ""), let b = Double(payload[y] ?? ""), a.isFinite, b.isFinite,
              CGDisplayBounds(CGMainDisplayID()).contains(CGPoint(x: a, y: b)) else { return nil }
        return CGPoint(x: a, y: b)
    }
    switch action {
    case "tap":
        guard let p = point("x", "y") else { return false }
        postClick(x: p.x, y: p.y)
    case "type":
        guard let text = payload["text"] else { return false }
        postUnicodeText(text)
    case "key":
        let keys: [String: CGKeyCode] = [
            "back": 33, "return": 36, "enter": 36, "tab": 48, "space": 49, "backspace": 51, "delete": 117,
            "escape": 53, "esc": 53, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
            "left": 123, "right": 124, "down": 125, "up": 126,
            "arrowleft": 123, "arrowright": 124, "arrowdown": 125, "arrowup": 126,
        ]
        guard let key = payload["key"] else { return false }
        if let code = keys[key.lowercased()] {
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else { return false }
            if key.lowercased() == "back" { down.flags = .maskCommand; up.flags = .maskCommand }
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        } else if key.count == 1 {
            postUnicodeText(key)
        } else { return false }
    case "swipe":
        guard let start = point("x1", "y1"), let end = point("x2", "y2"),
              let ms = Int(payload["durationMs"] ?? "200"), (0...30_000).contains(ms) else { return false }
        postDrag(x1: start.x, y1: start.y, x2: end.x, y2: end.y, durationMs: ms)
    default: return false
    }
    return true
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

let args = Array(CommandLine.arguments.dropFirst())
func argument(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
let targetBundle = argument("--bundle-id") ?? ProcessInfo.processInfo.environment["FABER_TARGET_BUNDLE_ID"]
if let mbIdx = args.firstIndex(of: "--mailbox"), mbIdx + 1 < args.count {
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
            var stdoutText: String?

            switch req.action {
            case "theme":
                let dark = (req.theme?.lowercased() == "dark") ? "true" : "false"
                ok = runShell("/usr/bin/osascript", ["-e", "tell application \"System Events\" to tell appearance preferences to set dark mode to \(dark)"]) == 0
            case "navigate":
                if let link = req.deepLink {
                    ok = runShell("/usr/bin/open", [link]) == 0
                }
            case "install":
                if let appPath = req.payload?["appPath"] {
                    ok = runShell("/usr/bin/open", [appPath]) == 0
                }
            case "capture":
                let name = "\(req.id).png"
                let out = artDir.appendingPathComponent(name)
                ok = captureScreenCaptureKit(to: out)
                if ok { relArt = "artifacts/\(name)" }
                else { detail = "ScreenCaptureKit capture failed" }
            case "tap", "type", "key", "swipe":
                ok = sendInput(req.action, payload: req.payload ?? [:], bundle: req.payload?["bundleId"])
                if !ok { detail = "Invalid input, inaccessible guest or changed foreground app" }
            case "ax-tree":
                let depth = Int(req.payload?["maxDepth"] ?? "8") ?? 8
                if let json = runAXTree(bundleId: req.payload?["bundleId"], maxDepth: depth) {
                    stdoutText = String(data: json, encoding: .utf8)
                } else {
                    ok = false; detail = "No matching macOS process for AX inspection"
                }
            default:
                ok = false; detail = "Unsupported action '\(req.action)'"
            }

            let resp = MailboxResp(
                requestId: req.id,
                ok: ok,
                detail: detail,
                artifactRelativePath: relArt,
                metadata: stdoutText.map { ["stdout": $0] } ?? [:],
                timestamp: ISO8601DateFormatter().string(from: Date())
            )
            if let encoded = try? JSONEncoder().encode(resp) {
                try? encoded.write(to: respDir.appendingPathComponent("\(req.id).json"), options: .atomic)
            }
        }
        Thread.sleep(forTimeInterval: 0.1)
    }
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
    if let data = runAXTree(bundleId: targetBundle, maxDepth: max(1, min(16, depth))),
       let str = String(data: data, encoding: .utf8) {
        print(str)
        exit(0)
    }
    fputs("No matching macOS application for AX inspection.\n", stderr)
    exit(1)
} else if args.first == "logs" {
    guard let pid = targetPID(bundleId: targetBundle) else { exit(1) }
    do { try printLogTail(pid: pid) }
    catch { fputs("Unable to read the guest unified log.\n", stderr); exit(1) }
} else if args.first == "input" {
    guard args.count >= 2, let json = Data(base64Encoded: args[1]),
          let payload = try? JSONDecoder().decode([String: String].self, from: json),
          let action = payload["action"], sendInput(action, payload: payload, bundle: targetBundle) else {
        fputs("Invalid input, inaccessible guest or changed foreground app.\n", stderr)
        exit(1)
    }
    print("ok")
} else {
    fputs("Expected capture, ax-tree, logs, input, or --mailbox.\n", stderr)
    exit(2)
}
