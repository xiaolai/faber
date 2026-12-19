import Foundation
import Testing
@testable import FaberRuntime

struct LiveWorkflowTests {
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
