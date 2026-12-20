#if !FABER_APP_STORE
import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Linux preview project boundaries")
struct LinuxPreviewTests {
    @Test(arguments: LinuxDesktop.allCases)
    func explicitConsoleUsesCurrentRuntimePrefix(_ desktop: LinuxDesktop) throws {
        let dev = "dev-faber-linux-" + desktop.rawValue
        try FaberRuntimeProfile.$currentOverride.withValue(.dev) { () throws -> Void in
            #expect(try LinuxPreview(path: nil, targetId: "console", device: dev) == nil)
        }
        FaberRuntimeProfile.$currentOverride.withValue(.stable) { () -> Void in
            #expect(throws: JSONRPCError.self) { try LinuxPreview(path: nil, targetId: "console", device: dev) }
        }
    }

    @Test("Desktop-only targets resolve without a client and reject partial recipes", arguments: LinuxDesktop.allCases)
    func console(_ desktop: LinuxDesktop) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("faber.yaml")
        let text = """
        version: 1
        project: {id: linux-desktops, name: Linux Desktops}
        routes: {}
        targets:
          desktop:
            platform: linux
            desktop: \(desktop.rawValue)
            posture: desktop
            viewport: [1440, 900]
        """
        try text.write(to: file, atomically: true, encoding: .utf8)
        let runtime = RuntimeSessions(paths: .init(rootURL: root))
        let request = SessionStart(targetId: "desktop", platform: .linux, device: nil, posture: .desktop,
                                   viewport: nil, baseURL: nil, bundleId: nil, manifestPath: file.path)
        #expect(try runtime.resolvedGuestDevice(for: request) == desktop.defaultDevice)
        #expect(try LinuxPreview(path: file.path, targetId: "desktop", device: desktop.defaultDevice) == nil)
        try (text + "\n    app: incomplete").write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: JSONRPCError.self) { try runtime.resolvedGuestDevice(for: request) }
    }

    @Test(arguments: LinuxDesktop.allCases)
    func bind(_ desktop: LinuxDesktop) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = "linux/" + desktop.rawValue
        let other = desktop == .gnome ? LinuxDesktop.kde : .gnome
        for dir in [path, "core", "linux/" + other.rawValue] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true)
            for file in ["go.mod", "Makefile"] {
                try "module demo".write(to: root.appendingPathComponent("\(dir)/\(file)"), atomically: true, encoding: .utf8)
            }
        }
        let file = root.appendingPathComponent("faber.yaml")
        let text = """
        version: 1
        project: {id: demo, name: Demo}
        targets:
          custom:
            platform: linux
            desktop: \(desktop.rawValue)
            app: \(path)/build/mochie-\(desktop.rawValue)
            sourcePaths: [\(path), core]
            build: {on: target, argv: [make, -C, \(path), build], timeoutMs: 300000}
        routes:
          settings: {title: Settings, custom: {open: "demo:prefs"}}
          external: {title: Link, custom: {open: "https://example.invalid"}}
        """
        try text.write(to: file, atomically: true, encoding: .utf8)
        let preview = try #require(try LinuxPreview(path: file.path, targetId: "custom", device: nil))
        #expect(try preview.scene("settings") == "prefs")
        #expect(throws: JSONRPCError.self) { try preview.scene("external") }
        #expect(throws: JSONRPCError.self) { try LinuxPreview(path: file.path, targetId: "custom", device: other.defaultDevice) }
        #expect(try LinuxPreview(path: nil, targetId: "custom", device: desktop.defaultDevice) == nil)
        #expect(throws: JSONRPCError.self) {
            try LinuxPreview(path: nil, targetId: "custom", device: desktop.defaultDevice, bundle: "missing")
        }
        let runtime = RuntimeSessions(paths: .init(rootURL: root))
        let start = SessionStart(targetId: "custom", platform: .linux, device: nil, posture: .desktop,
                                 viewport: nil, baseURL: nil, bundleId: nil, manifestPath: file.path)
        #expect(try runtime.resolvedGuestDevice(for: start) == desktop.defaultDevice)
        #expect(!preview.buildDev)
        try text.replacingOccurrences(of: ", build]", with: ", build-dev]")
            .write(to: file, atomically: true, encoding: .utf8)
        let dev = try #require(try LinuxPreview(path: file.path, targetId: "custom", device: desktop.defaultDevice))
        #expect(dev.buildDev)
        try text.replacingOccurrences(of: ", build]", with: ", build-dev, clean]")
            .write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: JSONRPCError.self) { try runtime.resolvedGuestDevice(for: start) }
        try text.replacingOccurrences(of: "on: target", with: "on: build")
            .write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: JSONRPCError.self) { try runtime.resolvedGuestDevice(for: start) }

        func signature(_ kind: LinuxDesktop) throws -> Int {
            try LinuxSourceStamp.signature(root: root, desktop: kind)
        }
        let initial = try signature(desktop), peer = try signature(other)
        try "package main".write(to: root.appendingPathComponent(path + "/main.go"), atomically: true, encoding: .utf8)
        let changed = try signature(desktop)
        #expect(changed != initial)
        #expect(try signature(other) == peer)
        try "package core".write(to: root.appendingPathComponent("core/shared.go"), atomically: true, encoding: .utf8)
        #expect(try signature(other) != peer)
        #expect(try signature(desktop) != changed)
    }

    @Test func stableRefreshAndBounds() throws {
        var stamp = LinuxSourceStamp()
        let events = [1, 2, 3, 3, 3].map { stamp.changed($0) }
        #expect(events == [false, false, false, true, false])
        #expect(try LinuxPreview.size(nil) == [1120, 740])
        for size in [[], [1], [400, 0], [1441, 500], [640, 500, 300]] {
            #expect(throws: JSONRPCError.self) { try LinuxPreview.size(size) }
        }
    }
}
#endif
