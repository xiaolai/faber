import FaberProtocol
import Foundation
import Testing
@testable import FaberRuntime

struct LiveWorkflowTests {
    @Test func webShutdownRequiresAcknowledgementAndRetirement() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let state = root.appendingPathComponent("daemon.json")
        let mock = MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0, stdoutString: "ack") }
        let adapter = WebLiveAdapter(executor: mock, daemonDirectory: root)
        let invalid = Data("invalid".utf8)
        try invalid.write(to: state)
        #expect(throws: DecodingError.self) { try adapter.stop(sessionId: "web", host: nil) }
        #expect(try Data(contentsOf: state) == invalid)
        let record = try JSONSerialization.data(withJSONObject: [
            "pid": ProcessInfo.processInfo.processIdentifier, "port": 12345, "token": UUID().uuidString
        ])
        try record.write(to: state)
        #expect(throws: LiveRuntimeError.self) { try adapter.stop(sessionId: "web", host: nil) }
        #expect(try Data(contentsOf: state) == record)
        #expect(mock.executedSpecs.count == 1)
        #expect(mock.executedSpecs.first?.executable == "node")
    }

    @Test func reassignedAndroidSerialCannotBeStopped() throws {
        let mock = MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0, stdoutString: "OtherDevice\nOK\n") }
        let session = LiveSession(sessionId: "android-test", platform: .android, device: "emulator-5554",
                                  posture: .phone, host: "local", status: "running", startedAt: "now",
                                  metadata: ["avdName": "OriginalDevice"])
        let adapter = AndroidLiveAdapter(executor: mock)
        #expect(throws: LiveRuntimeError.self) { try adapter.resolveActiveTargetDevice(session: session, host: nil) }
        #expect(!mock.executedSpecs.contains { $0.arguments.contains("kill") })
    }

    @Test func isolationAndEnginePoliciesAreFailClosed() {
        #expect(AdapterWorkflow.macTarget(remote: false, permitted: false) == .isolated)
        #expect(AdapterWorkflow.macTarget(remote: true, permitted: true) == .remote)
        #expect(AdapterWorkflow.guestStart(provisioned: false, running: true, allowCreate: false) == .unavailable)
        #expect(AdapterWorkflow.guestStart(provisioned: false, running: false, allowCreate: true) == .start)
        #expect(AdapterWorkflow.connectedDevice(specified: true, present: false, emulator: true, physical: true) == .disconnected)
        #expect(AdapterWorkflow.connectedDevice(specified: false, present: false, emulator: false, physical: true) == .physicalOnly)
        #expect(AdapterWorkflow.previewEngine(blank: true, chromium: true, webkit: true, branded: true) == .branded)
        #expect(AdapterWorkflow.simulatorStart(specified: true, known: true, ready: false) == .wait)
        #expect(AdapterWorkflow.simulatorStart(specified: false, known: false, ready: false) == .discover)
    }

    @Test func explicitManifestPreservesItsContainingFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("routes.json")
        try RouteManifest.sampleStarter().save(to: source)
        let manager = LiveSessionManager(sessionsFileURL: root.appendingPathComponent("sessions.json"),
                                         liveWallStateURL: root.appendingPathComponent("wall.json"))
        let receipt = try manager.openWorkspace(repoURL: source)
        #expect(receipt.repoPath == root.standardizedFileURL.path)
        #expect(manager.wallStateReport().state.manifestPath == source.standardizedFileURL.path)
    }

    @Test func corruptWallAndRegistryCannotReportSuccess() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let route = RouteDefinition(id: "home", title: "Home", group: "Sample", deepLink: "example://home",
                                    webPath: "/", fixtures: [], platforms: [.web])
        let manifest = RouteManifest(app: "Example", deepLinkScheme: "example", routes: [route])
        try manifest.save(to: RouteManifest.manifestURL(inRepo: root))
        let file = root.appendingPathComponent("wall.json")
        let registry = root.appendingPathComponent("sessions.json")
        let manager = LiveSessionManager(sessionsFileURL: registry, liveWallStateURL: file)
        _ = try manager.openWorkspace(repoURL: root)
        let invalid = Data("bad".utf8)
        try invalid.write(to: file)
        #expect(throws: (any Error).self) { try manager.openWorkspace(repoURL: root) }
        #expect(try Data(contentsOf: file) == invalid)
        try invalid.write(to: registry)
        #expect(throws: (any Error).self) { try manager.readActiveSessions() }
        #expect(try Data(contentsOf: registry) == invalid)
    }

    @Test func receiptNeedsMatchingImageAndIdentity() throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: output) }
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        func accepted(_ size: Int, _ platform: LivePlatform = .web, ok: Bool = true) -> Bool {
            let receipt = LiveCaptureReceipt(ok: ok, platform: platform, outputPath: output.path, bytes: size)
            return LiveWorkflow.accepted(receipt, on: .web, at: output)
        }
        #expect(!accepted(png.count))
        try png.prefix(8).write(to: output)
        #expect(!accepted(8))
        try png.write(to: output)
        #expect(!accepted(png.count, .android))
        #expect(!accepted(png.count, ok: false))
        #expect(!accepted(8))
        #expect(accepted(png.count))
    }

    @Test func comparisonTokenInQuotedTextDoesNotChangeOperation() throws {
        let value = try #require(LiveWorkflow.Expression("🖥.name contains 'a==b'"))
        #expect(value.key == "🖥.name")
        #expect(value.op == "contains")
        #expect(value.accessibility)
        #expect(value.rhs == "'a==b'")
    }
}
