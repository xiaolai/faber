import FaberProtocol
import Foundation
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp

private let sampleReviewPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!

private actor ReviewClientStub: PNGReviewClient {
    var calls: [ReviewRequest] = []
    private var snapshot = ReviewReceipt()
    private var denied = false
    private var failMark = true

    func publish(_ id: String) {
        snapshot.outputId = "file"
        snapshot.revisionId = id
        snapshot.outputs = [ReviewOutput(id: "file", title: "sample.png", following: true, revisionId: id)]
        snapshot.revisions.append(ReviewRevision(id: id, outputId: "file", digest: id,
                                                 width: 1, height: 1, sequence: snapshot.revisions.count + 1))
        snapshot.cursor += 1
    }

    func revoke() { denied = true }

    func review(_ request: ReviewRequest) async throws -> ReviewReceipt {
        try request.validate()
        calls.append(request)
        if denied { return .failure("denied", "Access removed.") }
        switch request.op {
        case .open, .status, .get:
            return snapshot
        case .evidence:
            var result = ReviewReceipt()
            result.outputId = request.outputId
            result.revisionId = request.revisionId
            result.data = sampleReviewPNG
            return result
        case .mark:
            if failMark {
                failMark = false
                throw CocoaError(.fileWriteUnknown)
            }
            snapshot.issues = [ReviewIssue(id: "note", revisionId: request.revisionId!, note: request.note!,
                                           x: request.x, y: request.y, zoom: request.zoom)]
            snapshot.cursor += 1
            snapshot.events = [ReviewEvent(sequence: snapshot.cursor, op: .reply, outputId: "file",
                                           issueId: "note", note: "Working on this.", agent: "Editor")]
            return ReviewReceipt()
        case .stop, .follow, .revokeAccess:
            return ReviewReceipt()
        default:
            return .failure("unsupported", "Unexpected call.")
        }
    }
}

@Suite("PNG review in Focus")
@MainActor
struct PNGReviewSessionTests {
    @Test func markerLeavesTheReviewedPointVisibleEvenAtEdges() {
        let size = CGSize(width: 400, height: 300)
        for anchor in [CGPoint.zero, CGPoint(x: 400, y: 300), CGPoint(x: 215, y: 120)] {
            let bubble = PNGReviewStage.markerCenter(at: anchor, in: size, side: 22)
            #expect((11...389).contains(bubble.x))
            #expect((11...289).contains(bubble.y))
            #expect(abs(bubble.y - anchor.y) > 11)
        }
    }

    private func session(_ client: ReviewClientStub) -> PNGReviewSession {
        PNGReviewSession(file: URL(fileURLWithPath: "/sample.png"), daemon: client,
                         enableReview: true, canConnect: true)
    }

    @Test("A draft stays on A while B and C arrive, retries reuse the operation ID and pins stay behind")
    func draftRetainsDisplayedPixels() async throws {
        let client = ReviewClientStub()
        let model = session(client)
        await client.publish("A")
        await model.refresh()
        #expect(model.frame?.revision.id == "A")
        model.zoom = 4
        model.placePin(CGPoint(x: 0.25, y: 0.75))
        model.draft = "  Keep this detail.  "
        for id in ["B", "C"] {
            await client.publish(id)
            await model.refresh()
            #expect(model.frame?.revision.id == "A")
            #expect(model.hasNewer)
        }
        await model.save()
        #expect(model.writeProblem != nil)
        #expect(model.draft == "  Keep this detail.  ")
        await model.save()
        let marks = await client.calls.filter { $0.op == .mark }
        #expect(marks.count == 2)
        #expect(marks.first == marks.last)
        #expect(marks.first?.revisionId == "A")
        #expect(marks.first?.zoom == 4)
        #expect(marks.first?.x == 0.25)
        #expect(marks.first?.y == 0.75)
        #expect(model.canLeave)
        #expect(model.writeProblem == nil)
        await model.refresh()
        #expect(model.visibleIssues.first?.note == "  Keep this detail.  ")
        #expect(model.replies.first?.agent == "Editor")
        model.select(nil)
        await model.refresh()
        #expect(model.frame?.revision.id == "C")
        #expect(model.visibleIssues.isEmpty)
        let original = try #require(model.revisions.first)
        model.select(original)
        await model.refresh()
        #expect(model.frame?.revision.id == "A")
        #expect(model.visibleIssues.count == 1)
    }

    @Test("Polling follows new data only and revocation removes all evidence")
    func followsAndRevokes() async {
        let client = ReviewClientStub()
        let model = session(client)
        await client.publish("A")
        await model.refresh()
        await model.refresh()
        await client.publish("B")
        await model.refresh()
        #expect(model.frame?.revision.id == "B")
        let reads = await client.calls.filter { $0.op == .evidence }
        #expect(reads.map(\.revisionId) == ["A", "B"])
        model.placePin(CGPoint(x: 1, y: 0))
        model.draft = "Private"
        await client.revoke()
        await model.refresh()
        #expect(model.revoked)
        #expect(model.frame == nil)
        #expect(model.output == nil)
        #expect(model.revisions.isEmpty)
        #expect(model.draft.isEmpty)
        #expect(!model.canEnableReview)
        #expect(!model.title.contains("sample"))
    }

    @Test("A selected file in preview can recover from a partial write without any daemon calls")
    func previewOnly() async throws {
        let client = ReviewClientStub()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let model = PNGReviewSession(file: url, daemon: client, enableReview: true, canConnect: false)
        try sampleReviewPNG.write(to: url)
        await model.refresh()
        let digest = try #require(model.frame?.revision.digest)
        try Data(sampleReviewPNG.prefix(12)).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 10)], ofItemAtPath: url.path)
        await model.refresh()
        #expect(model.frame?.revision.digest == digest)
        #expect(model.problem != nil)
        try sampleReviewPNG.write(to: url, options: .atomic)
        await model.refresh()
        #expect(model.problem == nil)
        #expect(model.previewOnly)
        #expect(await client.calls.isEmpty)
    }
}
