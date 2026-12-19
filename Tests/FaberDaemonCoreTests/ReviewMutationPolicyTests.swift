#if !FABER_APP_STORE
import CoreGraphics
import FaberCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Review history transitions through the transactional daemon")
struct ReviewMutationPolicyTests {
    @Test func automaticChangesPublishExactlyOnceAcrossRestart() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let file = root.appendingPathComponent("review.png")
        let daemon = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
        let engine = ReviewEngine(ledger: daemon.ledger, artifacts: daemon.artifacts)
        let canvas = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
                                           space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        func paint(_ gray: CGFloat) throws -> Data {
            canvas.setFillColor(gray: gray, alpha: 1)
            canvas.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
            return try LayerNormalizer.pngData(from: #require(canvas.makeImage()))
        }
        let first = try paint(0)
        try first.write(to: file)
        let opened = engine.run(.init(op: .open, operationId: "open", path: file.path))
        let id = try #require(opened.outputId)
        func poll() -> ReviewReceipt {
            engine.run(.init(op: .observe, operationId: "watch", outputId: id), automatic: true)
        }
        #expect(poll().events.isEmpty)
        try FileManager.default.removeItem(at: file)
        let gap = poll()
        #expect(gap.code == "gap" && gap.cursor == 2)
        #expect(poll().events.isEmpty)
        try first.write(to: file)
        let recovered = poll()
        #expect(recovered.ok && recovered.cursor == 3 && recovered.revisionId == opened.revisionId)
        try paint(1).write(to: file, options: .atomic)
        #expect(poll().cursor == 4)
        // Reverting the pixels creates a new revision even though its bytes are deduplicated.
        try first.write(to: file, options: .atomic)
        #expect(poll().cursor == 5)
        let restarted = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
        let request = ReviewRequest(op: .get, outputId: id)
        let history = try restarted.handle("review.run", JSONValue(encoding: request)).decode(ReviewReceipt.self)
        #expect(history.revisions.map(\.sequence) == [1, 2, 3])
        #expect(history.revisions.first?.digest == history.revisions.last?.digest)
        #expect(history.revisions.first?.id != history.revisions.last?.id)
        #expect(history.events.map(\.sequence) == [1, 2, 3, 4, 5])
        #expect(try restarted.ledger.query("SELECT COUNT(*) FROM review_ops") == [["1"]])

        // Corrupt only the payload, leaving SQL cursor and receipt intact.
        try restarted.ledger.query("UPDATE review_events SET event_json=(SELECT event_json FROM review_events WHERE cursor=2) WHERE cursor=1")
        let reader = ReviewEngine(ledger: restarted.ledger, artifacts: restarted.artifacts)
        #expect(reader.run(request).code == "failed")
        #expect(reader.run(.init(op: .events, outputId: id, after: 0)).code == "failed")
        #expect(reader.run(.init(op: .open, operationId: "open", path: file.path)).code == "failed")
        try restarted.ledger.query("DELETE FROM review_events WHERE cursor=3")
        #expect(reader.run(.init(op: .events, outputId: id, after: 2)).code == "failed")
        #expect(throws: SQLiteLedger.Failure.self) {
            try restarted.ledger.insertReviewEvent(ReviewEvent(sequence: 7, op: .observe, outputId: id))
        }
    }

    @Test func fenceAndOverflow() throws {
        let original = ReviewOutput(id: "A", title: "A", following: true, revisionId: "r1")
        var changed = original
        changed.revisionId = "r2"
        let observe = ReviewRequest(op: .observe, operationId: "watch", outputId: "A")
        #expect(throws: ReviewFailure.self) {
            try ReviewHistoryPlan(observe, current: changed, original: original, automatic: true)
        }
        changed = original
        changed.following = false
        #expect(throws: ReviewFailure.self) {
            try ReviewHistoryPlan(observe, current: changed, original: original, automatic: true)
        }
        #expect(throws: ReviewFailure.self) {
            try ReviewReceiptPlan(.observe, cursor: .max, append: true, automatic: true)
        }
        let quiet = try ReviewReceiptPlan(.observe, cursor: .max, append: false, automatic: true)
        #expect(quiet.cursor == .max && !quiet.saveOperation)
    }
}
#endif
