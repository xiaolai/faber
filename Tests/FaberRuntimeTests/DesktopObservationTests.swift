import FaberRuntime
import Foundation
import Synchronization
import Testing

@Suite("Desktop observation guest boundaries")
struct DesktopObservationTests {
    private final class Guest: RuntimeCommandExecutor, Sendable {
        private let commands = Mutex<[RuntimeCommandSpec]>([])
        private let responses: Mutex<[RuntimeCommandOutput]>

        init(_ responses: [RuntimeCommandOutput]) {
            self.responses = Mutex(responses)
        }

        var history: [RuntimeCommandSpec] { commands.withLock { $0 } }

        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            commands.withLock { $0.append(spec) }
            return try responses.withLock {
                guard !$0.isEmpty else { throw LiveRuntimeError.ioFailed("Unexpected guest command") }
                return $0.removeFirst()
            }
        }
    }

    private func session(_ platform: LivePlatform, host: String = "local",
                         metadata: [String: String] = [:]) -> LiveSession {
        LiveSession(sessionId: "session", platform: platform, device: "test-guest", posture: .desktop,
                    host: host, status: "running", startedAt: "", metadata: metadata)
    }

    private func response(_ text: String) -> RuntimeCommandOutput {
        .init(exitCode: 0, stdoutString: text)
    }

    private var image: Data {
        Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
    }

    private func tree(_ role: String, offscreen: Bool? = nil, interactive: Bool? = nil) throws -> RuntimeCommandOutput {
        let root = LiveAXNode(automationId: "form", name: "Form", controlType: "Window",
                              bounds: LiveAXBounds(x: 0, y: 0, width: 900, height: 600),
                              isEnabled: true, hasKeyboardFocus: false, children: [
            LiveAXNode(automationId: "confirm", name: "Send", controlType: role,
                       bounds: LiveAXBounds(x: 15, y: 30, width: 150, height: 90),
                       isEnabled: true, hasKeyboardFocus: false,
                       isOffscreen: offscreen, isInteractive: interactive)
        ])
        return .init(exitCode: 0, stdout: try JSONEncoder().encode(root))
    }

    private func powershell(_ command: RuntimeCommandSpec) throws -> String {
        #expect(command.executable == "/usr/bin/ssh")
        #expect(command.arguments.contains("BatchMode=yes"))
        let arg = try #require(command.arguments.last?.split(separator: " ").last)
        return try #require(WindowsLiveAdapter.decodePowerShellCommand(String(arg)))
    }

    @Test("Tart delivers raw sampled frames, scoped AX, timestamped tails and one acknowledged input")
    func macGuest() throws {
        let guest = try Guest([.init(exitCode: 0, stdout: image), tree("AXButton"), response("12.5 App event\n"), response("ok\n")])
        let driver = DesktopObservationDriver(executor: guest)
        let live = session(.macos, metadata: ["bundleId": "org.example.fixture"])
        let frame = try driver.frame(live)
        #expect(frame.png == image && frame.captureKind == .sampledPreview && frame.scale == 1)
        let nodes = try AXNormalizer.normalize(driver.tree(live))
        #expect(nodes.map(\.ref) == ["@e1", "@e2"])
        #expect(nodes[1].nativeId == "confirm" && nodes[1].parentRef == "@e1" && nodes[1].interactive)
        #expect(try driver.logs(live).first?.message == "12.5 App event")
        let text = "--mailbox 'special' 字"
        try driver.send(.type(text: text, target: nil), session: live)
        let calls = guest.history
        #expect(calls.count == 4)
        #expect(calls.allSatisfy { $0.executable == "tart" && $0.arguments.prefix(3) == ["exec", "test-guest", QualifiedDesktopDrivers.guestBinary] })
        #expect(calls[0].arguments.suffix(2) == ["--output", "-"])
        #expect(calls[1].arguments.contains("ax-tree") && calls[2].arguments.contains("logs"))
        #expect(calls.dropFirst().allSatisfy { $0.arguments.suffix(2) == ["--bundle-id", "org.example.fixture"] })
        #expect(!calls[3].displayString.contains(text))
        let payload = try #require(Data(base64Encoded: calls[3].arguments[4]))
        let request = try JSONDecoder().decode([String: String].self, from: payload)
        #expect(request == ["action": "type", "text": text])
    }

    @Test("Lima binds the same instance and logical display, preserves native actions and redacts the bounded tail")
    func linuxGuest() throws {
        let tail = (0...2049).map { "\($0) Bearer fixture" }.joined(separator: "\n")
        let guest = try Guest([.init(exitCode: 0, stdout: image), tree("custom", interactive: true), response(tail), response("")])
        let driver = DesktopObservationDriver(executor: guest)
        let live = session(.linux)
        let frame = try driver.frame(live)
        #expect(frame.png == image && frame.scale == 1 && frame.captureKind == .sampledPreview)
        let node = try #require(driver.tree(live).first?.children.first)
        #expect(node.interactive && node.x == 15 && node.y == 30)
        let lines = try driver.logs(live)
        #expect(lines.count == 2_000)
        #expect(lines.first?.message == "50 Bearer [REDACTED]")
        #expect(lines.last?.message == "2049 Bearer [REDACTED]")
        try driver.send(.tap(x: 90, y: 75, target: nil), session: live)
        let calls = guest.history
        #expect(calls.count == 4)
        #expect(calls.allSatisfy { $0.executable == "limactl" && $0.arguments.prefix(3) == ["shell", "test-guest", "--"] })
        #expect(calls[0].displayString.contains("grim -s 1 -"))
        #expect(calls[1].displayString.contains("Atspi.CoordType.SCREEN"))
        #expect(calls[2].displayString.contains("journalctl --user"))
        #expect(calls[3].displayString.contains("ydotool mousemove --absolute -x 90 -y 75"))
    }

    @Test("Windows uses interactive guest screen coordinates and round-trips UIA pixels through DIPs")
    func windowsGuest() throws {
        let dpi = response(#"{"ok":true,"dpiScale":1.5,"osVersion":"11","arch":"arm64","theme":"dark","dotnetVersion":"8"}"#)
        // dpiScale is cached per session: only the initial frame queries health.
        let guest = try Guest([dpi, response(image.base64EncodedString()), tree("Button"), response("{}"),
                               tree("Button", offscreen: true), response("12:00 #12 Info test\r\n")])
        let driver = DesktopObservationDriver(executor: guest)
        let live = session(.windows, host: "guest.invalid:2300", metadata: ["process": "ExampleApp"])
        let frame = try driver.frame(live)
        #expect(frame.png == image && frame.scale == 1.5 && frame.captureKind == .sampledPreview)
        let node = try #require(driver.tree(live).first?.children.first)
        #expect(node.interactive && node.x == 10 && node.y == 20 && node.width == 100 && node.height == 60)
        try driver.send(.tap(x: 60, y: 50, target: nil), session: live)
        let hidden = try #require(driver.tree(live).first?.children.first)
        #expect(!hidden.interactive && hidden.visible == false)
        #expect(try driver.logs(live).first?.message == "12:00 #12 Info test")
        let calls = guest.history
        #expect(calls.count == 6 && calls.allSatisfy { $0.arguments.contains("2300") })
        let capture = try powershell(calls[1])
        #expect(capture.contains("'capture'") && !capture.contains("--process"))
        #expect(try powershell(calls[2]).contains("'ax-tree' '--process' 'ExampleApp'"))
        #expect(try powershell(calls[3]).contains("'tap' '--target' '90,75'"))
        #expect(try powershell(calls[5]).contains("'logs'"))
    }

    @Test("No host desktop, local pwsh, invalid VM, or unsupported platform fallback")
    func isolation() throws {
        let guest = Guest([])
        let driver = DesktopObservationDriver(executor: guest)
        for live in [session(.macos, metadata: ["allowHostWindow": "1"]),
                     session(.macos, metadata: ["vmName": "-bad"]), session(.windows), session(.web)] {
            #expect(throws: LiveRuntimeError.self) { try driver.frame(live) }
            #expect(throws: LiveRuntimeError.self) { try driver.tree(live) }
            #expect(throws: LiveRuntimeError.self) { try driver.logs(live) }
            #expect(throws: LiveRuntimeError.self) { try driver.send(.key(name: "enter"), session: live) }
        }
        #expect(guest.history.isEmpty)
    }

    @Test("Direct input refuses a remote macOS window capture fallback")
    func fullDisplayOnly() throws {
        let guest = Guest([.init(exitCode: 1, stdoutString: "")])
        let driver = DesktopObservationDriver(executor: guest)
        let live = session(.macos, host: "runner.example.invalid", metadata: ["bundleId": "org.example.demo"])
        #expect(throws: LiveRuntimeError.self) { try driver.frame(live, allowWindowFallback: false) }
        #expect(guest.history.count == 1)
        #expect(guest.history.first?.executable == "/usr/bin/ssh")
    }

    @Test("Dropped input reply is never replayed and cannot echo text or guest diagnostics")
    func droppedReply() throws {
        let guest = Guest([.init(exitCode: 1, stdoutString: "", stderrString: "guest diagnostic")])
        let driver = DesktopObservationDriver(executor: guest)
        do {
            try driver.send(.type(text: "sample input", target: nil), session: session(.linux))
            Issue.record("Missing guest input failure")
        } catch {
            #expect(!error.localizedDescription.contains("sample input"))
            #expect(!error.localizedDescription.contains("guest diagnostic"))
        }
        #expect(guest.history.count == 1)
        #expect(throws: LiveRuntimeError.self) { try driver.send(.tap(x: .nan, y: 2, target: nil), session: session(.linux)) }
        #expect(guest.history.count == 1)
    }

    @Test("Linux AT-SPI2 script recognizes GTK4 SENSITIVE, resolves Wayland window offsets, and supports do_action fallback")
    func linuxGTK4SensitivityAndWaylandActionFallback() throws {
        let guest = try Guest([tree("button")])
        let driver = DesktopObservationDriver(executor: guest)
        _ = try driver.tree(session(.linux))
        let script = try #require(guest.history.first?.displayString)
        #expect(script.contains("Atspi.StateType.SENSITIVE"))
        #expect(script.contains("Atspi.CoordType.WINDOW"))
        #expect(script.contains("hyprctl"))
        #expect(script.contains("swaymsg"))

        let actionCmd = try LinuxLiveAdapter().buildBareMetalAXActionCommand(
            target: "Sign In",
            process: "claviger",
            host: "linux.example.invalid"
        )
        #expect(actionCmd.executable == "/usr/bin/ssh")
        #expect(actionCmd.displayString.contains("do_action"))
        #expect(actionCmd.displayString.contains("Sign In"))
    }

    @Test("Remote macOS send falls back to single cliclick dispatch only when helper is missing (127)")
    func remoteMacOSSendFallback() throws {
        let missingGuest = Guest([
            .init(exitCode: 127, stdoutString: "", stderrString: "command not found"),
            .init(exitCode: 0, stdoutString: ""),
        ])
        let driver = DesktopObservationDriver(executor: missingGuest)
        let remote = session(.macos, host: "runner.example.invalid", metadata: ["bundleId": "org.example.demo"])
        try driver.send(.tap(x: 120, y: 80, target: nil), session: remote)
        try #require(missingGuest.history.count == 2)
        #expect(missingGuest.history[1].displayString.contains("lsappinfo"))
        #expect(missingGuest.history[1].displayString.contains("org.example.demo"))
        #expect(missingGuest.history[1].displayString.contains("cliclick"))
        #expect(missingGuest.history[1].displayString.contains("c:120,80"))
        #expect(missingGuest.history[1].displayString.contains("import AppKit\nimport CoreGraphics\nimport Foundation"))
        #expect(!missingGuest.history[1].displayString.contains("import AppKit, CoreGraphics"))
        #expect(missingGuest.history[1].displayString.contains("/opt/homebrew/bin:/usr/local/bin"))

        // Without bundleId, missing helper fallback still puts Homebrew bin dirs on PATH.
        let unbundledFallback = Guest([
            .init(exitCode: 127, stdoutString: "", stderrString: "command not found"),
            .init(exitCode: 0, stdoutString: ""),
        ])
        let unbundledRemote = session(.macos, host: "runner.example.invalid")
        try DesktopObservationDriver(executor: unbundledFallback).send(.tap(x: 50, y: 60, target: nil), session: unbundledRemote)
        try #require(unbundledFallback.history.count == 2)
        #expect(unbundledFallback.history[1].displayString.contains("/opt/homebrew/bin:/usr/local/bin"))
        #expect(unbundledFallback.history[1].displayString.contains("cliclick"))

        // Remote macOS helper returning exit 0 with "ok" succeeds; empty stdout (dropped reply) fails with zero replay.
        let okGuest = Guest([.init(exitCode: 0, stdoutString: "ok\n")])
        try DesktopObservationDriver(executor: okGuest).send(.tap(x: 10, y: 20, target: nil), session: remote)
        #expect(okGuest.history.count == 1)

        let droppedStdoutGuest = Guest([.init(exitCode: 0, stdoutString: "")])
        #expect(throws: LiveRuntimeError.self) {
            try DesktopObservationDriver(executor: droppedStdoutGuest).send(.tap(x: 10, y: 20, target: nil), session: remote)
        }
        #expect(droppedStdoutGuest.history.count == 1)

        // Bare-metal Wayland Linux tap includes /usr/local/bin on PATH, confirms exit 0, and never replays dropped SSH (255).
        let waylandOK = Guest([.init(exitCode: 0, stdoutString: "")])
        let waylandSession = session(.linux, host: "wayland.example.invalid", metadata: ["linuxRemoteKind": "bare_metal_ssh"])
        try DesktopObservationDriver(executor: waylandOK).send(.tap(x: 42, y: 84, target: nil), session: waylandSession)
        try #require(waylandOK.history.count == 1)
        #expect(waylandOK.history[0].displayString.contains("/usr/local/bin"))
        #expect(waylandOK.history[0].displayString.contains("ydotool mousemove --absolute -x 42 -y 84"))

        let waylandDropped = Guest([.init(exitCode: 255, stdoutString: "", stderrString: "connection closed")])
        #expect(throws: LiveRuntimeError.self) {
            try DesktopObservationDriver(executor: waylandDropped).send(.tap(x: 42, y: 84, target: nil), session: waylandSession)
        }
        #expect(waylandDropped.history.count == 1)

        let mismatchedFG = Guest([
            .init(exitCode: 127, stdoutString: "", stderrString: "command not found"),
            .init(exitCode: 75, stdoutString: "", stderrString: "foreground_mismatch"),
        ])
        let fgDriver = DesktopObservationDriver(executor: mismatchedFG)
        do {
            try fgDriver.send(.tap(x: 120, y: 80, target: nil), session: remote)
            Issue.record("Expected foreground mismatch refusal")
        } catch {
            #expect(error.localizedDescription.contains("foreground app"))
        }

        let outsideWindow = Guest([
            .init(exitCode: 127, stdoutString: "", stderrString: "command not found"),
            .init(exitCode: 76, stdoutString: "", stderrString: "outside_window"),
        ])
        let boundsDriver = DesktopObservationDriver(executor: outsideWindow)
        do {
            try boundsDriver.send(.tap(x: 900, y: 900, target: nil), session: remote)
            Issue.record("Expected outside-window tap refusal")
        } catch {
            #expect(error.localizedDescription.contains("outside target app window"))
        }

        let failedGuest = Guest([.init(exitCode: 1, stdoutString: "", stderrString: "foreground mismatch")])
        let noReplayDriver = DesktopObservationDriver(executor: failedGuest)
        #expect(throws: LiveRuntimeError.self) {
            try noReplayDriver.send(.tap(x: 120, y: 80, target: nil), session: remote)
        }
        #expect(failedGuest.history.count == 1)
    }
}
