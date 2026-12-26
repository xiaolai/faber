import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization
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

    @Test("Non-legacy Linux recipes fail closed and direct custom projects to bare_metal_ssh")
    func rejectsMochieShapedAndCustomLinuxManifests() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let file = root.appendingPathComponent("faber.yaml")
        let mochieYAML = """
        version: 1
        project: {id: mochie, name: Mochie}
        routes: {}
        targets:
          linux:
            platform: linux
            app: linux/nsh/build/linux/Mochie/Mochie
            sourcePaths: [linux/nsh, crates/mochie-core]
            build: {on: target, argv: [make, -C, linux, build], timeoutMs: 300000}
        """
        let kdeCustomYAML = mochieYAML.replacingOccurrences(of: "platform: linux\n", with: "platform: linux\n    desktop: kde\n")
        let omittedBuildYAML = """
        version: 1
        project: {id: mochie, name: Mochie}
        routes: {}
        targets:
          linux:
            platform: linux
            desktop: gnome
            app: linux/gnome/build/mochie-gnome
            sourcePaths: [linux/gnome, core]
        """
        let omittedSourcesYAML = """
        version: 1
        project: {id: mochie, name: Mochie}
        routes: {}
        targets:
          linux:
            platform: linux
            desktop: gnome
            app: linux/gnome/build/mochie-gnome
            build: {on: target, argv: [make, -C, linux/gnome, build], timeoutMs: 300000}
        """
        let customAppYAML = """
        version: 1
        project: {id: mochie, name: Mochie}
        routes: {}
        targets:
          linux:
            platform: linux
            desktop: gnome
            app: linux/gnome/build/custom-app
            sourcePaths: [linux/gnome, core]
            build: {on: target, argv: [make, -C, linux/gnome, build], timeoutMs: 300000}
        """
        let cwdYAML = """
        version: 1
        project: {id: mochie, name: Mochie}
        routes: {}
        targets:
          linux:
            platform: linux
            desktop: gnome
            app: linux/gnome/build/mochie-gnome
            sourcePaths: [linux/gnome, core]
            build: {on: target, cwd: linux/gnome, argv: [make, -C, linux/gnome, build], timeoutMs: 300000}
        """
        for badYAML in [mochieYAML, kdeCustomYAML, omittedBuildYAML, omittedSourcesYAML, customAppYAML, cwdYAML] {
            try badYAML.write(to: file, atomically: true, encoding: .utf8)
            do {
                _ = try LinuxPreview(path: file.path, targetId: "linux", device: nil)
                Issue.record("Expected JSONRPCError.invalid for non-legacy Linux recipe:\n\(badYAML)")
            } catch let error as JSONRPCError {
                #expect(error.code == -32602)
                #expect(error.message.contains("bare_metal_ssh"))
            }
        }
    }

    @Test("Bug #1: callResult never swallows JSON-RPC -32602 when DaemonServer attaches requestId/correlationId")
    func callResultPreservesInvalidParamsError() throws {
        let dir = URL(fileURLWithPath: "/tmp/fr-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = DaemonPaths(rootURL: dir)
        let server = DaemonServer(controlURL: paths.controlURL, mediaURL: paths.mediaURL) { _, _ in
            throw JSONRPCError.invalid("Invalid Linux preview recipe.")
        }
        try server.start()
        defer { server.stop() }

        let result = try FaberDaemonClient(paths: paths).callResult(method: "session.start", params: ["targetId": "linux"])
        #expect(result.exitCode == 2)
        let obj = try #require(try JSONSerialization.jsonObject(with: result.data) as? [String: Any])
        #expect(obj["ok"] as? Bool == false)
        #expect(obj["requestId"] as? String == "1")
        #expect(obj["correlationId"] as? String == "1")
        let error = try #require(obj["error"] as? [String: Any])
        #expect(error["code"] as? String == "INVALID_PARAMS")
        #expect((error["message"] as? String)?.contains("Invalid Linux preview recipe.") == true)

        // Ensure error.data.exitCode=0 is normalized to 1 in BOTH exitCode and JSON payload.
        let zeroDir = URL(fileURLWithPath: "/tmp/fr-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: zeroDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: zeroDir) }
        let zeroPaths = DaemonPaths(rootURL: zeroDir)
        let zeroServer = DaemonServer(controlURL: zeroPaths.controlURL, mediaURL: zeroPaths.mediaURL) { _, _ in
            throw JSONRPCError(code: -32000, message: "Failure with zero exitCode", data: .object(["exitCode": .integer(0)]))
        }
        try zeroServer.start()
        defer { zeroServer.stop() }
        let zeroResult = try FaberDaemonClient(paths: zeroPaths).callResult(method: "session.start", params: [:])
        #expect(zeroResult.exitCode == 1)
        let zeroObj = try #require(try JSONSerialization.jsonObject(with: zeroResult.data) as? [String: Any])
        #expect(zeroObj["ok"] as? Bool == false)
        #expect(zeroObj["exitCode"] as? Int == 1)
    }

    @Test("Remote bare_metal_ssh Linux bypasses local LinuxPreview VM resolution")
    func remoteBareMetalLinuxBypassesLocalPreview() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let cfgDir = paths.machinesConfigURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: cfgDir, withIntermediateDirectories: true)
        let doc = """
        {
          "schemaVersion": 1,
          "machines": [{
            "id": "hp",
            "name": "hp",
            "kind": "lan_ssh",
            "platforms": ["linux"],
            "host": "linux-host.example",
            "transport": "ssh",
            "warmHelperInstalled": false,
            "linuxRemoteKind": "bare_metal_ssh",
            "enabled": true
          }],
          "platforms": {
            "linux": {"activeMode": "lan_ssh", "selectedMachineId": "hp"}
          }
        }
        """
        let rootPath = root.standardizedFileURL.path
        let cfgPath = paths.machinesConfigURL.standardizedFileURL.path
        try #require(cfgPath == rootPath || cfgPath.hasPrefix(rootPath + "/"),
                     "Refusing to overwrite non-isolated machinesConfigURL \(cfgPath)")
        try Data(doc.utf8).write(to: paths.machinesConfigURL)
        let file = root.appendingPathComponent("faber.yaml")
        let yaml = """
        version: 1
        project: {id: mochie, name: Mochie}
        routes: {}
        targets:
          linux:
            platform: linux
            desktop: gnome
            app: linux/nsh/build/linux/Mochie/Mochie
            sourcePaths: [linux/nsh]
            build: {on: target, argv: [make, -C, linux, build], timeoutMs: 300000}
        """
        try yaml.write(to: file, atomically: true, encoding: .utf8)
        let runtime = RuntimeSessions(paths: paths)
        let start = SessionStart(targetId: "linux", platform: .linux, device: nil, posture: .desktop,
                                 viewport: nil, baseURL: nil, bundleId: nil, manifestPath: file.path)
        #expect(try runtime.resolvedGuestDevice(for: start) == "linux-host.example")
    }

    @Test("Remote remote_lima Linux does not bypass local guest device resolution with SSH hostname")
    func remoteLimaLinuxKeepsGuestDevice() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let cfgDir = paths.machinesConfigURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: cfgDir, withIntermediateDirectories: true)
        let doc = """
        {
          "schemaVersion": 1,
          "machines": [{
            "id": "mac-lima",
            "name": "mac-lima",
            "kind": "lan_ssh",
            "platforms": ["linux"],
            "host": "linux-ssh-host.example",
            "transport": "ssh",
            "warmHelperInstalled": false,
            "linuxRemoteKind": "remote_lima",
            "enabled": true
          }],
          "platforms": {
            "linux": {"activeMode": "lan_ssh", "selectedMachineId": "mac-lima"}
          }
        }
        """
        let rootPath = root.standardizedFileURL.path
        let cfgPath = paths.machinesConfigURL.standardizedFileURL.path
        try #require(cfgPath == rootPath || cfgPath.hasPrefix(rootPath + "/"),
                     "Refusing to overwrite non-isolated machinesConfigURL \(cfgPath)")
        try Data(doc.utf8).write(to: paths.machinesConfigURL)
        let file = root.appendingPathComponent("faber.yaml")
        let yaml = """
        version: 1
        project: {id: demo, name: Demo}
        routes: {}
        targets:
          desktop:
            platform: linux
            desktop: gnome
            posture: desktop
            viewport: [1440, 900]
        """
        try yaml.write(to: file, atomically: true, encoding: .utf8)
        let runtime = RuntimeSessions(paths: paths)
        let start = SessionStart(targetId: "desktop", platform: .linux, device: nil, posture: .desktop,
                                 viewport: nil, baseURL: nil, bundleId: nil, manifestPath: file.path)
        #expect(try runtime.resolvedGuestDevice(for: start) == LinuxDesktop.gnome.defaultDevice)
    }

    @Test("bare_metal_ssh bypasses CapabilityGate, prefers remote host, skips LinuxPreview on target.set, and detaches on stop")
    func bareMetalSSHEndToEndBypassAndDetach() throws {
        let root = URL(fileURLWithPath: "/tmp/faber-bm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        final class RecordingExecutor: RuntimeCommandExecutor {
            let specs = Mutex<[RuntimeCommandSpec]>([])
            // Valid 1x1 RGBA PNG bytes for bare-metal grim capture mock.
            private static let onePixelPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==") ?? Data()
            private static let minimalAXJSON = #"{"controlType":"frame","name":"Home","automationId":"home","bounds":{"x":0,"y":0,"width":1440,"height":900},"isEnabled":true,"hasKeyboardFocus":false,"isOffscreen":false,"children":[{"controlType":"push button","name":"OK","automationId":"ok","bounds":{"x":10,"y":10,"width":80,"height":30},"isEnabled":true,"hasKeyboardFocus":false,"isOffscreen":false,"children":[]}]}"#
            func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                specs.withLock { $0.append(spec) }
                let cmd = spec.displayString
                if cmd.contains("grim") {
                    return RuntimeCommandOutput(exitCode: 0, stdout: Self.onePixelPNG, stderr: Data())
                }
                if cmd.contains("pyatspi") || cmd.contains("Atspi") || cmd.contains("python3") {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: Self.minimalAXJSON)
                }
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
            }
        }
        let paths = DaemonPaths(rootURL: root)
        let cfgDir = paths.machinesConfigURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: cfgDir, withIntermediateDirectories: true)
        let doc = """
        {
          "schemaVersion": 1,
          "machines": [{
            "id": "hp",
            "name": "hp",
            "kind": "lan_ssh",
            "platforms": ["linux"],
            "host": "linux-host.example",
            "transport": "ssh",
            "warmHelperInstalled": false,
            "linuxRemoteKind": "bare_metal_ssh",
            "enabled": true
          }],
          "platforms": {
            "linux": {"activeMode": "lan_ssh", "selectedMachineId": "hp"}
          }
        }
        """
        let rootPath = root.standardizedFileURL.path
        let cfgPath = paths.machinesConfigURL.standardizedFileURL.path
        try #require(cfgPath == rootPath || cfgPath.hasPrefix(rootPath + "/"),
                     "Refusing to overwrite non-isolated machinesConfigURL \(cfgPath)")
        try Data(doc.utf8).write(to: paths.machinesConfigURL)
        let manifestURL = root.appendingPathComponent("faber.yaml")
        let yaml = """
        version: 1
        project: {id: custom, name: Custom}
        routes:
          home:
            title: Home
            linux: {open: /home}
        targets:
          linux:
            platform: linux
            desktop: gnome
            app: target/release/custom-app
            sourcePaths: [src]
            build: {on: target, argv: [cargo, build], timeoutMs: 300000}
        """
        try yaml.write(to: manifestURL, atomically: true, encoding: .utf8)

        let recorder = RecordingExecutor()
        let runtime = RuntimeSessions(paths: paths, windows: LocalVMManager(executor: recorder, vmRootDirectory: root))
        let governor = ResourceGovernor(physicalRAM: 64 << 30, capacity: { _ in 100 << 30 })
        let router = try DaemonRouter(paths: paths, runtime: runtime, governor: governor)

        // Even with default desktop device passed, bare_metal_ssh prefers remote host; explicit non-default host is preserved.
        let defaultStart = SessionStart(
            targetId: "linux", platform: .linux, device: LinuxDesktop.gnome.defaultDevice, posture: .desktop,
            viewport: nil, baseURL: nil, bundleId: nil, manifestPath: manifestURL.path
        )
        #expect(try runtime.resolvedGuestDevice(for: defaultStart) == "linux-host.example")
        let overrideStart = SessionStart(
            targetId: "linux", platform: .linux, device: "other-linux.example", posture: .desktop,
            viewport: nil, baseURL: nil, bundleId: nil, manifestPath: manifestURL.path
        )
        #expect(try runtime.resolvedGuestDevice(for: overrideStart) == "other-linux.example")

        // Reject "local" / "LOCAL" overrides so bare-metal requests can never escape to local Lima execution.
        for forbidden in ["local", "LOCAL"] {
            let localOverride = SessionStart(
                targetId: "linux", platform: .linux, device: forbidden, posture: .desktop,
                viewport: nil, baseURL: nil, bundleId: nil, manifestPath: manifestURL.path
            )
            #expect(throws: JSONRPCError.self) { _ = try runtime.resolvedGuestDevice(for: localOverride) }
            #expect(throws: JSONRPCError.self) { _ = try runtime.start(localOverride) }
        }

        // CapabilityGate must NOT reject bare_metal_ssh with -32602 for custom Linux manifest.
        try router.requireStartCapability(defaultStart, pinned: runtime)

        // Exercise actual daemon RPC handlers: session.start -> target.set -> session.stop.
        let startReply = try router.handle("session.start", .object([
            "targetId": .string("linux"),
            "platform": .string("linux"),
            "device": .string(LinuxDesktop.gnome.defaultDevice),
            "posture": .string("desktop"),
            "manifestPath": .string(manifestURL.path),
        ]))
        guard case .object(let startedObj) = startReply,
              case .string(let sessionId) = startedObj["session"] else {
            Issue.record("Expected session.start object reply")
            return
        }
        let persisted = try #require(try runtime.registrations().first { $0.sessionId == sessionId })
        #expect(persisted.host == "linux-host.example")
        #expect(persisted.device == "linux-host.example")
        #expect(LinuxLiveAdapter.isBareMetalSSH(metadata: persisted.metadata))

        // Explicit non-default override must align BOTH guest scheduler lease host and SSH destination.
        let overrideReply = try router.handle("session.start", .object([
            "targetId": .string("linux"),
            "platform": .string("linux"),
            "device": .string("other-linux.example"),
            "posture": .string("desktop"),
            "manifestPath": .string(manifestURL.path),
        ]))
        guard case .object(let overrideObj) = overrideReply,
              case .string(let overrideSessionId) = overrideObj["session"] else {
            Issue.record("Expected session.start object reply for override")
            return
        }
        let overrideRecord = try #require(try router.guestScheduler().store.activeRecords().first { $0.processIdentity == overrideSessionId })
        #expect(overrideRecord.host == "other-linux.example")
        #expect(overrideRecord.guest == "vm:linux:other-linux.example")
        let overrideLive = try #require(try runtime.registrations().first { $0.sessionId == overrideSessionId })
        #expect(overrideLive.host == "other-linux.example")
        #expect(overrideLive.device == "other-linux.example")
        // Execute target.set on the override session and assert SSH targets other-linux.example (not default).
        let overrideSet = try router.handle("target.set", .object([
            "session": .string(overrideSessionId),
            "routeId": .string("home"),
        ]))
        guard case .object(let overrideSetObj) = overrideSet,
              case .object(let overrideBySession) = overrideSetObj["resultsBySession"],
              case .object = overrideBySession[overrideSessionId] else {
            Issue.record("Expected target.set resultsBySession reply for override, got \(overrideSet)")
            return
        }
        #expect(recorder.specs.withLock { $0 }.contains { $0.displayString.contains("other-linux.example") })
        _ = try router.handle("session.stop", .object(["session": .string(overrideSessionId)]))

        // Dispatch actual target.set RPC handler and confirm LinuxPreview is bypassed.
        let setReply = try router.handle("target.set", .object([
            "session": .string(sessionId),
            "routeId": .string("home"),
        ]))
        guard case .object(let setObj) = setReply,
              case .object(let bySession) = setObj["resultsBySession"],
              case .object(let sessionResult) = bySession[sessionId] else {
            Issue.record("Expected target.set resultsBySession reply, got \(setReply)")
            return
        }
        #expect(sessionResult["linux"] == nil)

        let stopReply = try router.handle("session.stop", .object(["session": .string(sessionId)]))
        guard case .object(let stoppedObj) = stopReply else {
            Issue.record("Expected session.stop object reply")
            return
        }
        #expect(stoppedObj["ok"] == .bool(true))
        #expect(stoppedObj["detached"] == .bool(true))
        #expect(try runtime.registrations().isEmpty)
        let commands = recorder.specs.withLock { $0 }
        #expect(!commands.contains { spec in
            spec.executable.contains("limactl") || spec.arguments.contains { $0.contains("limactl") }
        })
    }

    @Test("bare_metal_ssh target.set with viewport + theme navigates and records viewport in unverifiedSettings")
    func bareMetalSSHTargetSetAllowsViewportAsUnverified() throws {
        let root = URL(fileURLWithPath: "/tmp/faber-bm-vp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        final class RecordingExecutor: RuntimeCommandExecutor {
            let specs = Mutex<[RuntimeCommandSpec]>([])
            private static let onePixelPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==") ?? Data()
            private static let minimalAXJSON = #"{"controlType":"frame","name":"Vault","automationId":"vault","bounds":{"x":0,"y":0,"width":1280,"height":840},"isEnabled":true,"hasKeyboardFocus":false,"isOffscreen":false,"children":[]}"#
            func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                specs.withLock { $0.append(spec) }
                let cmd = spec.displayString
                if cmd.contains("grim") { return RuntimeCommandOutput(exitCode: 0, stdout: Self.onePixelPNG, stderr: Data()) }
                if cmd.contains("pyatspi") || cmd.contains("Atspi") || cmd.contains("python3") {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: Self.minimalAXJSON)
                }
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
            }
        }
        let paths = DaemonPaths(rootURL: root)
        try FileManager.default.createDirectory(at: paths.machinesConfigURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("""
        {"schemaVersion":1,"machines":[{"id":"hp","name":"hp","kind":"lan_ssh","platforms":["linux"],"host":"linux-host.example","transport":"ssh","warmHelperInstalled":false,"linuxRemoteKind":"bare_metal_ssh","enabled":true}],"platforms":{"linux":{"activeMode":"lan_ssh","selectedMachineId":"hp"}}}
        """.utf8).write(to: paths.machinesConfigURL)
        let manifestURL = root.appendingPathComponent("faber.yaml")
        try """
        version: 1
        project: {id: claviger, name: Claviger}
        routes: {vault: {title: Vault, linux: {open: "claviger://route/vault"}}}
        targets: {linux: {platform: linux, desktop: gnome, app: target/release/claviger, sourcePaths: [src], build: {on: target, argv: [cargo, build], timeoutMs: 300000}}}
        """.write(to: manifestURL, atomically: true, encoding: .utf8)

        let recorder = RecordingExecutor()
        let runtime = RuntimeSessions(paths: paths, windows: LocalVMManager(executor: recorder, vmRootDirectory: root))
        let router = try DaemonRouter(paths: paths, runtime: runtime, governor: ResourceGovernor(physicalRAM: 64 << 30, capacity: { _ in 100 << 30 }))
        guard case .object(let started) = try router.handle("session.start", .object(["targetId": .string("linux"), "platform": .string("linux"), "posture": .string("desktop"), "manifestPath": .string(manifestURL.path)])),
              case .string(let sid) = started["session"] else {
            Issue.record("Expected session.start object reply")
            return
        }
        defer { _ = try? router.handle("session.stop", .object(["session": .string(sid)])) }

        let setReply = try router.handle("target.set", .object(["session": .string(sid), "routeId": .string("vault"), "viewport": .array([.integer(1280), .integer(840)]), "theme": .string("light")]))
        guard case .object(let obj) = setReply, case .object(let bySid) = obj["resultsBySession"], case .object(let res) = bySid[sid] else {
            Issue.record("Expected target.set resultsBySession reply, got \(setReply)")
            return
        }
        #expect(res["unverifiedSettings"] == .array([.string("viewport")]))
        #expect(recorder.specs.withLock { $0 }.contains { $0.displayString.contains("claviger://route/vault") })
    }
}
