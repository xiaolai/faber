import FaberProtocol
@testable import FaberRuntime
import Foundation
import Synchronization
import Testing
@testable import FaberDaemonCore

@Suite("Direct preview input without accessibility")
struct NativePreviewInputTests {
    private final class Guest: NativeObservationDriver {
        let actions = Mutex<[LiveInputAction]>([])
        let reject = Mutex(false)
        func frame(_ session: LiveSession) throws -> NativeFrame {
            .init(png: InMemoryWebTransport.solidPNG(width: 320, height: 240), scale: 2, captureKind: .sampledPreview)
        }
        func tree(_ session: LiveSession) throws -> [RawAccessibilityNode] {
            Issue.record("Preview input must not read the accessibility tree")
            return []
        }
        func logs(_ session: LiveSession) throws -> [WebConsoleLine] { [] }
        func send(_ action: LiveInputAction, session: LiveSession) throws {
            actions.withLock { $0.append(action) }
            if reject.withLock({ $0 }) { throw POSIXError(.ECONNRESET) }
        }
    }

    @Test(arguments: FaberPlatform.allCases.filter { $0 != .web })
    func dispatch(_ platform: FaberPlatform) throws {
        try exercise(platform, desktop: nil)
    }

    @Test(arguments: LinuxDesktop.allCases)
    func managedLinux(_ desktop: LinuxDesktop) throws {
        try exercise(.linux, desktop: desktop)
    }

    private func exercise(_ platform: FaberPlatform, desktop: LinuxDesktop?) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let driver = Guest()
        let runtime = RuntimeSessions(paths: paths, nativeDriver: driver)
        let router = try DaemonRouter(paths: paths, runtime: runtime)
        let device: String
        var info = ["targetId": "client"]
        var host = "local"
        var manifestPath: String?
        switch platform {
        case .ios:
            device = UUID().uuidString
            info["simulator"] = device
        case .android:
            device = "emulator-5554"
            info["serial"] = device
            info["avdName"] = "test"
        case .harmony:
            device = "127.0.0.1:5555"
            info["target"] = device
            info["emulatorName"] = "test"
        case .linux:
            device = desktop?.defaultDevice ?? "linux-test"
            if let desktop {
                let path = "linux/" + desktop.rawValue
                let file = root.appending(path: "faber.yaml")
                let manifest = """
                version: 1
                project: {id: demo, name: Demo}
                targets:
                  client:
                    platform: linux
                    desktop: \(desktop.rawValue)
                    app: \(path)/build/mochie-\(desktop.rawValue)
                    sourcePaths: [\(path), core]
                    build: {on: target, argv: [make, -C, \(path), build-dev], timeoutMs: 300000}
                routes:
                  home: {title: Home, client: {open: "demo:populated"}}
                """
                try manifest.write(to: file, atomically: true, encoding: .utf8)
                manifestPath = file.path
                info["linuxDesktop"] = desktop.rawValue
                info["linuxProject"] = LinuxDesktopEvidence.key(for: root)
                info["linuxPID"] = "99"
            }
            info["backend"] = "lima"
            info["instance"] = device
        case .macos:
            device = "mac-test"
            info["vmName"] = device
            info["mode"] = "vz-vm"
        case .windows:
            device = "win-test"
            host = "runner.example.invalid"
            info["transport"] = "ssh-win-agent"
            let doc = #"{"schemaVersion":"1.0","runners":{"windows":{"transport":"ssh","host":"runner.example.invalid","enabled":true}}}"#
            try FileManager.default.createDirectory(at: paths.runnersConfigURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try doc.write(to: paths.runnersConfigURL,
                          atomically: true, encoding: .utf8)
        case .web: return
        }
        let session = try router.ledger.startSession(targetId: "client", platform: platform, device: device, sessionId: "preview",
                                                     manifestPath: manifestPath)
        func register(_ metadata: [String: String], endpoint: String? = nil) throws {
            let live = LiveSession(sessionId: session.session, platform: try #require(LivePlatform(rawValue: platform.rawValue)),
                device: device, posture: nil, host: endpoint ?? host, status: "running", startedAt: "", metadata: metadata)
            try JSONEncoder().encode([live]).write(to: root.appending(path: "state/live-sessions.json"))
        }
        func send(_ action: ActRequest.Action, width: Int = 320, epoch: UInt64? = nil) throws {
            let request = try PreviewInputRequest(session: session.session, epoch: epoch ?? session.epoch,
                                                  width: width, height: 240, action: action)
            try runtime.sendNativeInput(request, session: session)
        }
        try register(info)
        let tap = try ActRequest.Action(op: .tap, norm: [0.25, 1])
        if platform == .windows {
            try register(info, endpoint: "127.0.0.1")
            let bytes = InMemoryWebTransport.solidPNG(width: 320, height: 240)
            let header = try MediaFrameHeader(codec: .png, captureKind: .sampledPreview, flags: [.keyframe],
                sessionHash: MediaFrameHeader.sessionHash(session.session), generation: session.epoch,
                seq: 1, ptsNs: 1, width: 320, height: 240, payloadLen: UInt32(bytes.count))
            try router.media.publish(MediaFrame(header: header, payload: bytes))
            let request = try PreviewInputRequest(session: session.session, epoch: session.epoch,
                                                   width: 320, height: 240, action: tap)
            do {
                _ = try router.handle("preview.input", JSONValue(encoding: request))
                Issue.record("Unmanaged loopback accepted input")
            } catch let error as JSONRPCError {
                #expect(error.code == -32602)
                #expect(error.message.contains("Input not sent"))
            }
            try register(info)
        }
        #expect(throws: JSONRPCError.self) { try send(tap, width: 250) }
        #expect(throws: JSONRPCError.self) { try send(tap, epoch: session.epoch + 1) }
        #expect(driver.actions.withLock { $0.isEmpty })
        try send(tap)
        try send(.init(op: .swipe, xy: [40, 80], endXY: [240, 10], durationMs: 300))
        try send(.init(op: .key, key: "Enter"))
        var expected: [LiveInputAction] = [.tap(x: 40, y: 119.5, target: nil),
            .swipe(x1: 20, y1: 40, x2: 120, y2: 5, durationMs: 300), .key(name: "Enter")]
        let scroll = try ActRequest.Action(op: .scroll, norm: [0.5, 0.5], delta: [-10, 260])
        if [.ios, .android, .harmony].contains(platform) {
            try send(scroll)
            expected.append(.swipe(x1: 80, y1: 60, x2: 85, y2: 0, durationMs: 250))
        } else {
            #expect(throws: JSONRPCError.self) { try send(scroll) }
        }
        if platform != .harmony {
            try send(.init(op: .type, text: "demo"))
            expected.append(.type(text: "demo", target: nil))
        }
        #expect(driver.actions.withLock { $0 } == expected)
        driver.reject.withLock { $0 = true }
        #expect(throws: POSIXError.self) { try send(tap) }
        let count = expected.count + 1
        #expect(driver.actions.withLock { $0.count } == count)
        info["targetId"] = "different"
        try register(info)
        #expect(throws: JSONRPCError.self) { try send(tap) }
        info["targetId"] = "client"
        if platform == .ios { info["simulator"] = UUID().uuidString }
        else { info["mode"] = "local-window" }
        try register(info)
        #expect(throws: JSONRPCError.self) { try send(tap) }
        #expect(driver.actions.withLock { $0.count } == count)
    }
}
