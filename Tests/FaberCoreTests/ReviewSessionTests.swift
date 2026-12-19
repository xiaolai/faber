import FaberCore
import FaberProtocol
import Foundation
import Testing

private actor HistoryTransport: PNGReviewClient {
    var version = 1
    var mismatch = false
    func misrouteEvidence() { mismatch = true }
    func publish() { version += 1 }

    func review(_ request: ReviewRequest) async throws -> ReviewReceipt {
        try request.validate()
        var receipt = ReviewReceipt()
        receipt.cursor = version
        receipt.outputId = "output"
        receipt.revisionId = "frame-\(version)"
        switch request.op {
        case .get:
            receipt.outputs = [ReviewOutput(id: "output", title: "preview.png", following: true,
                                            revisionId: receipt.revisionId)]
            receipt.revisions = (1...version).map { index in
                ReviewRevision(id: "frame-\(index)", outputId: "output", digest: "digest",
                               width: 1, height: 1, sequence: index)
            }
        case .evidence:
            if mismatch { receipt.revisionId = "unrequested" }
            receipt.data = Data([UInt8(version)])
        case .open, .status, .revokeAccess: break
        default: throw CocoaError(.featureUnsupported)
        }
        return receipt
    }
}

@Suite("Headless Review session")
@MainActor
struct ReviewSessionTests {
    @Test func wrongRevisionCannotReplaceVisiblePixels() async {
        let client = HistoryTransport()
        let model = ReviewSession<Data>(file: URL(fileURLWithPath: "/preview.png"), daemon: client,
                                        enableReview: true, canConnect: true) { data, _ in data }
        await model.refresh()
        await client.publish()
        await client.misrouteEvidence()
        await model.refresh()
        #expect(model.frame?.image == Data([1]))
        #expect(model.hasNewer)
        #expect(model.problem != nil)
    }

    @Test(arguments: [true, false])
    func latePixelsCannotOverrideRevocationOrDraft(revoke: Bool) async {
        let client = HistoryTransport()
        let entered = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let model = ReviewSession<Data>(file: URL(fileURLWithPath: "/preview.png"), daemon: client,
                                        enableReview: true, canConnect: true) { data, revision in
            if revision.sequence == 2 {
                entered.continuation.yield()
                for await _ in resume.stream { break }
            }
            return data
        }
        await model.refresh()
        #expect(model.frame?.image == Data([1]))
        await client.publish()
        let read = Task {
            await model.refresh()
            entered.continuation.finish()
        }
        var reachedDecoder = false
        for await _ in entered.stream { reachedDecoder = true; break }
        #expect(reachedDecoder)
        if revoke {
            await model.changeAccess(.revokeAccess)
        } else {
            model.draft = "Keep the original."
        }
        resume.continuation.yield()
        await read.value
        #expect(model.revoked == revoke)
        if revoke {
            #expect(model.frame == nil)
            #expect(model.output == nil)
            #expect(model.revisions.isEmpty)
            #expect(!model.previewOnly)
        } else {
            #expect(model.frame?.image == Data([1]))
            #expect(model.hasNewer)
            #expect(!model.canLeave)
        }
    }
}
