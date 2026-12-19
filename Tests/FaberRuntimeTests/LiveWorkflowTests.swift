import Foundation
import Testing
@testable import FaberRuntime

struct LiveWorkflowTests {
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
