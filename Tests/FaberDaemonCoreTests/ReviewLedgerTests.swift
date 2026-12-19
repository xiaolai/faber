#if !FABER_APP_STORE
import CoreGraphics
import FaberCore
import FaberProtocol
import Foundation
import Testing
import Synchronization
@testable import FaberDaemonCore

@Suite("Local PNG review ledger")
struct ReviewLedgerTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var paths: DaemonPaths { DaemonPaths(rootURL: root) }
    private var image: URL { root.appendingPathComponent("screen.png") }

    private func router() throws -> DaemonRouter {
        try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
    }

    @discardableResult
    private func save(_ gray: CGFloat, to file: URL? = nil) throws -> Data {
        let context = try #require(CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 128,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: gray, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        let data = try LayerNormalizer.pngData(from: #require(context.makeImage()))
        try data.write(to: file ?? image, options: .atomic)
        return data
    }

    @Test func futureReviewSchemaSurvivesReopenAndOtherDaemonFeaturesStillWork() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let old = try router()
        let session = try old.ledger.startSession(targetId: "desktop", platform: .web)
        try old.ledger.query("UPDATE review_schema SET version=2")
        let reopened = try router()
        #expect(try !reopened.ledger.supportsReviewSchemaLocked())
        #expect(try run(reopened, .init(op: .list)).code == "unsupported")
        #expect(try reopened.ledger.sessions().first == session)
        #expect(try reopened.ledger.query("PRAGMA foreign_key_check").isEmpty)
        #expect(try reopened.ledger.query("PRAGMA integrity_check") == [["ok"]])
    }

    private func run(_ daemon: DaemonRouter, _ request: ReviewRequest) throws -> ReviewReceipt {
        try daemon.handle("review.run", JSONValue(encoding: request)).decode(ReviewReceipt.self)
    }

    @Test func stableEvidenceDoesNotMoveWhenANoteArrivesAfterTheFileWasReplaced() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = try router()
        let pixels = try save(0)
        let open = ReviewRequest(op: .open, operationId: "open", path: image.path)
        let first = try run(daemon, open)
        let id = try #require(first.outputId)
        let a = try #require(first.revisionId)
        #expect(first.outputs.first?.following == true)
        #expect(first.revisions.first?.width == 32 && first.revisions.first?.height == 24)
        let duplicate = try run(daemon, .init(op: .observe, operationId: "duplicate", outputId: id))
        #expect(duplicate.revisionId == a)

        let replacement = try save(1)
        let b = try run(daemon, .init(op: .observe, operationId: "b", outputId: id))
        #expect(b.revisionId != nil && b.revisionId != a)
        let feedback = ReviewRequest(op: .mark, operationId: "mark", outputId: id, revisionId: a,
                                     note: "  Keep 金额位置  ", x: 0, y: 1, zoom: 3)
        let mark = try run(daemon, feedback)
        let saved = try #require(mark.issues.first)
        #expect(saved.note == feedback.note && saved.revisionId == a)
        #expect(saved.x == 0 && saved.y == 1 && saved.zoom == 3)
        #expect(mark.revisionId == a && mark.outputs.first?.revisionId == b.revisionId)

        try replacement.prefix(30).write(to: image, options: .atomic)
        let partial = try run(daemon, .init(op: .observe, operationId: "partial", outputId: id))
        #expect(!partial.ok && partial.code == "gap" && partial.retry)
        #expect(partial.outputs.first?.problem != nil && partial.revisionId == b.revisionId)
        let failedRead = try #require(partial.events.first)
        #expect(failedRead.code == "gap" && failedRead.revisionId == nil && failedRead.digest == nil)
        let reopened = try router()
        let proof = try run(reopened, .init(op: .evidence, outputId: id, revisionId: a))
        #expect(proof.data == pixels)
        let replay = try run(reopened, feedback)
        #expect(replay.replayed && !replay.current && replay.issues == mark.issues)
        var changed = feedback
        changed.note = "different"
        #expect(try run(reopened, changed).code == "conflict")

        try pixels.write(to: image, options: .atomic)
        let again = try run(reopened, .init(op: .observe, operationId: "again", outputId: id))
        #expect(again.revisionId != a && again.outputs.first?.problem == nil)
        let history = try run(reopened, .init(op: .get, outputId: id))
        #expect(history.revisions.map(\.sequence) == [1, 2, 3])
        #expect(history.revisions.map(\.digest) == [pixels, replacement, pixels].map(ArtifactStore.sha256))
        #expect(history.issues == [saved])
        #expect(history.events.filter { $0.op == .mark }.count == 1)
        let same = try run(reopened, .init(op: .open, operationId: "reopen", path: image.path, following: false))
        #expect(same.outputId == id && same.revisionId == again.revisionId)
        #expect(same.outputs.first?.following == false)
        let oldReceipt = try run(reopened, open)
        #expect(oldReceipt.replayed && !oldReceipt.current && oldReceipt.revisionId == a)
        let exported = try run(reopened, .init(op: .export, outputId: id))
        #expect(exported.data == nil && exported.issues == [saved])
        #expect(try !SQLiteLedger.json(exported).contains(root.lastPathComponent))
    }

    // The standalone Rust CLI replays these same rows in check-review-core.sh.
    @Test func sharedReviewLeaseTrace() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let trace = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("examples/review-lease-trace.json")
        let rows = try JSONDecoder().decode([[Int]].self, from: Data(contentsOf: trace))
        try #require(!rows.isEmpty)
        let daemon = try router()
        try save(0)
        let open = try run(daemon, .init(op: .open, operationId: "open", path: image.path))
        let output = try #require(open.outputId)
        let digest = try #require(open.revisions.first?.digest)
        let mark = try run(daemon, .init(op: .mark, operationId: "mark", outputId: output,
                                         revisionId: open.revisionId, note: "Original"))
        let issue = try #require(mark.issueId)
        let clock = Mutex<Int64>(0)
        let ledger = try SQLiteLedger(url: paths.databaseURL, nowMs: { clock.withLock { $0 } })
        let engine = ReviewEngine(ledger: ledger, artifacts: daemon.artifacts)
        let ops: [Int: ReviewOp] = [1: .claim, 2: .renew, 3: .release, 4: .deliver, 5: .observe, 6: .reply]
        for (index, row) in rows.enumerated() {
            try #require(row.count == 10)
            let op = try #require(ops[row[0]])
            clock.withLock { $0 = Int64(row[1]) }
            let expected = row[4] == 1 ? digest : String(repeating: "a", count: 64)
            let result = engine.run(.init(op: op, operationId: "trace-\(index)", outputId: output,
                                          issueId: op == .observe ? nil : issue,
                                          note: op == .reply ? "Reply" : nil,
                                          agent: row[2] == 0 ? nil : String(row[2]),
                                          generation: row[3] == 0 ? nil : row[3],
                                          digest: op == .observe || op == .deliver ? expected : nil))
            let stored = try #require(try ledger.reviewIssue(issue, output: output))
            let observed = result.events.contains { $0.op == .observe && $0.digest == digest }
            let actual = [result.ok ? 1 : 0, Int(stored.agent ?? "0") ?? -1, stored.generation,
                          Int(((stored.expiresAt ?? 0) * 1000).rounded()), observed ? 1 : 0]
            #expect(actual == Array(row.suffix(5)), "step \(index)")
            #expect(stored.revisionId == open.revisionId)
            if !result.ok { #expect(result.code == (op == .observe ? "gap" : "conflict")) }
        }
    }

    @Test func leaseCompetitionExpiryDeclarationAndIndependentObservation() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = try router()
        try save(0)
        let first = try run(daemon, .init(op: .open, operationId: "open", path: image.path))
        let id = try #require(first.outputId)
        let mark = try run(daemon, .init(op: .mark, operationId: "mark", outputId: id,
                                        revisionId: first.revisionId, note: "Keep the title."))
        let issue = try #require(mark.issueId)
        let clock = Mutex<Int64>(0)
        let engines = try (0...1).map { _ in
            ReviewEngine(ledger: try SQLiteLedger(url: paths.databaseURL, nowMs: { clock.withLock { $0 } }),
                         artifacts: daemon.artifacts)
        }
        let claims = ["first", "second"].map { ReviewRequest(op: .claim, operationId: $0, outputId: id, issueId: issue, agent: $0) }
        let results = Mutex<[Int: ReviewReceipt]>([:])
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            let result = engines[index].run(claims[index])
            results.withLock { $0[index] = result }
        }
        let received = results.withLock { $0 }
        #expect(received.values.filter(\.ok).count == 1)
        #expect(received.values.filter { $0.code == "conflict" }.count == 1)
        let winner = try #require(received.first { $0.value.ok }?.key)
        let engine = engines[winner]
        let agent = claims[winner].agent
        let generation = try #require(received[winner]?.generation)
        #expect(generation == 1)
        clock.withLock { $0 = 30_000 }
        let renew = engine.run(.init(op: .renew, operationId: "renew", outputId: id, issueId: issue,
                                     agent: agent, generation: generation))
        #expect(renew.issues.first?.expiresAt == 120)
        clock.withLock { $0 = 100_000 }
        let reply = engine.run(.init(op: .reply, operationId: "reply", outputId: id, issueId: issue,
                                     note: "Please review.", agent: agent, generation: generation))
        #expect(reply.ok && reply.generation == generation)
        #expect(reply.issues.first?.note == "Keep the title.")
        let declared = String(repeating: "a", count: 64)
        let delivered = engine.run(.init(op: .deliver, operationId: "deliver", outputId: id, issueId: issue,
                                         agent: agent, generation: generation, digest: declared))
        #expect(delivered.ok && delivered.revisionId == nil && delivered.events.first?.digest == declared)
        let missing = engine.run(.init(op: .observe, operationId: "check", outputId: id, digest: declared))
        #expect(missing.code == "gap" && missing.revisionId == first.revisionId)
        let rejected = try #require(missing.events.first)
        #expect(rejected.code == "gap" && rejected.revisionId == nil && rejected.digest == nil)
        #expect(engine.run(.init(op: .get, outputId: id)).revisions.count == 1)
        clock.withLock { $0 = 120_000 }
        #expect(engine.run(.init(op: .get, outputId: id)).issues.first?.agent == nil)
        let stale = engine.run(claims[winner])
        #expect(stale.replayed && !stale.current)
        let next = engine.run(.init(op: .claim, operationId: "next", outputId: id, issueId: issue, agent: agent))
        #expect(next.ok && next.generation == 2)
        for op in [ReviewOp.renew, .release, .reply, .deliver] {
            let late = engine.run(.init(op: op, operationId: "late-\(op)", outputId: id, issueId: issue,
                                        note: op == .reply ? "late" : nil, agent: agent, generation: generation,
                                        digest: op == .deliver ? declared : nil))
            #expect(late.code == "conflict")
        }
        let release = engine.run(.init(op: .release, operationId: "release", outputId: id, issueId: issue,
                                       agent: agent, generation: 2))
        #expect(release.ok && release.issues.first?.agent == nil)
    }

    @Test func replayUsesExactAgentAndGenerationWithoutReapplyingWrites() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = try router()
        try save(0)
        let open = try run(daemon, .init(op: .open, operationId: "open", path: image.path))
        let id = try #require(open.outputId)
        let mark = try run(daemon, .init(op: .mark, operationId: "mark", outputId: id,
                                         revisionId: open.revisionId, note: "Keep"))
        let issue = try #require(mark.issueId)
        let claim = ReviewRequest(op: .claim, operationId: "claim", outputId: id, issueId: issue, agent: "测试")
        let first = try run(daemon, claim)
        let generation = try #require(first.generation)
        var altered = claim
        altered.agent = "测试2"
        #expect(try run(daemon, altered).code == "conflict")
        let reply = try run(daemon, .init(op: .reply, operationId: "reply", outputId: id, issueId: issue,
                                           note: "Ready", agent: claim.agent, generation: generation))
        #expect(reply.ok && reply.cursor == first.cursor + 1)
        let replay = try run(daemon, claim)
        #expect(replay.replayed && replay.current && replay.cursor == first.cursor)
        let release = ReviewRequest(op: .release, operationId: "release", outputId: id, issueId: issue,
                                    agent: claim.agent, generation: generation)
        let released = try run(daemon, release)
        #expect(released.ok && released.cursor == reply.cursor + 1)
        #expect(try run(daemon, release).current)
        #expect(try !run(daemon, claim).current)
        altered.operationId = "other"
        #expect(try run(daemon, altered).generation == generation + 1)
        #expect(try !run(daemon, release).current)
    }

    @Test func generationExhaustionDoesNotWrapOrRecordAnEvent() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = try router()
        try save(0)
        let open = try run(daemon, .init(op: .open, operationId: "open", path: image.path))
        let id = try #require(open.outputId)
        let mark = try run(daemon, .init(op: .mark, operationId: "mark", outputId: id,
                                         revisionId: open.revisionId, note: "Keep"))
        var issue = try #require(mark.issues.first)
        issue.generation = Int.max
        try daemon.ledger.updateReviewIssue(issue, output: id)
        let failed = try run(daemon, .init(op: .claim, operationId: "claim", outputId: id,
                                           issueId: issue.id, agent: "agent"))
        #expect(failed.code == "invalidRequest")
        #expect(try daemon.ledger.reviewCursor(id) == mark.cursor)
        #expect(try daemon.ledger.reviewIssue(issue.id, output: id) == issue)
    }

    @Test func revokedAndUnrelatedOutputsCannotReadEvidenceOrReplay() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = try router()
        let data = try save(0)
        let open = ReviewRequest(op: .open, operationId: "open", path: image.path)
        let first = try run(daemon, open)
        let id = try #require(first.outputId)
        let other = root.appendingPathComponent("second.png")
        try data.write(to: other)
        let b = try run(daemon, .init(op: .open, operationId: "second", path: other.path))
        let otherID = try #require(b.outputId)
        #expect(otherID != id && b.revisionId != first.revisionId)
        let wrong = try run(daemon, .init(op: .evidence, outputId: otherID, revisionId: first.revisionId))
        #expect(wrong.code == "denied" && wrong.data == nil)
        let wrongNote = try run(daemon, .init(op: .mark, operationId: "wrong", outputId: otherID,
                                             revisionId: first.revisionId, note: "wrong output"))
        #expect(wrongNote.code == "denied")
        let alternate: FaberRuntimeProfile = FaberRuntimeProfile.current.isDev ? .stable : .dev
        try FaberRuntimeProfile.$currentOverride.withValue(alternate) {
            #expect(try run(daemon, .init(op: .list)).outputs.isEmpty)
            #expect(try run(daemon, .init(op: .get, outputId: id)).code == "denied")
            let isolated = try run(daemon, open)
            #expect(isolated.ok && !isolated.replayed && isolated.outputId != id)
        }
        let evidence = ReviewRequest(op: .evidence, outputId: id, revisionId: first.revisionId)
        let revoked = try run(daemon, .init(op: .revokeAccess, operationId: "revoke", outputId: id))
        #expect(revoked.ok && revoked.outputs.isEmpty)
        #expect(try run(daemon, open).code == "denied")
        #expect(try run(daemon, evidence).code == "denied")
        #expect(try run(daemon, .init(op: .list)).outputs.map(\.id) == [otherID])
        #expect(try run(daemon, .init(op: .evidence, outputId: otherID, revisionId: b.revisionId)).data == data)
        let fresh = try run(daemon, .init(op: .open, operationId: "fresh", path: image.path))
        #expect(fresh.ok && fresh.outputId != id)
    }

    @Test func replayRejectsAnEventAndReceiptRewrittenToAnotherOperation() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = try router()
        try save(0)
        let open = ReviewRequest(op: .open, operationId: "open", path: image.path)
        #expect(try run(daemon, open).ok)
        #expect(try run(router(), open).replayed)
        try daemon.ledger.query("""
            UPDATE review_events SET event_json=json_set(event_json, '$.op', 'observe')
            """)
        try daemon.ledger.query("""
            UPDATE review_ops SET receipt_json=json_set(receipt_json, '$.events[0].op', 'observe')
            """)
        let replay = try run(router(), open)
        #expect(!replay.ok && !replay.replayed)
        #expect(try daemon.ledger.query("SELECT count(*) FROM review_events") == [["1"]])
    }

    @Test func rollbackLeavesNoEventOrHeadAndRetryCommitsExactlyOnce() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = try router()
        try save(0)
        let first = try run(daemon, .init(op: .open, operationId: "open", path: image.path))
        let id = try #require(first.outputId)
        try save(1)
        try daemon.ledger.query("""
            CREATE TRIGGER abort_receipt BEFORE INSERT ON review_ops BEGIN
                SELECT RAISE(ABORT, 'injected failure');
            END
            """)
        let observe = ReviewRequest(op: .observe, operationId: "observe", outputId: id)
        #expect(try run(daemon, observe).code == "failed")
        let restarted = try router()
        let before = try run(restarted, .init(op: .get, outputId: id))
        #expect(before.cursor == 1 && before.revisionId == first.revisionId && before.revisions.count == 1)
        try restarted.ledger.query("DROP TRIGGER abort_receipt")
        let retry = try run(restarted, observe)
        #expect(retry.ok && retry.cursor == 2 && retry.revisionId != first.revisionId)
        #expect(try run(daemon, observe).replayed)
        #expect(try daemon.ledger.query("PRAGMA foreign_key_check").isEmpty)
        #expect(try daemon.ledger.query("PRAGMA integrity_check") == [["ok"]])
    }

    @Test func budgetDeduplicatesAndRefusesNewImagesWithoutDiscardingHistory() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = try router()
        let data = try save(0)
        let first = try run(daemon, .init(op: .open, operationId: "open", path: image.path))
        let id = try #require(first.outputId)
        let used = try daemon.ledger.query("SELECT bytes FROM review_objects")
        #expect(used == [[String(data.count)]])
        try daemon.ledger.query("UPDATE review_objects SET bytes=2147483648")
        let same = try run(daemon, .init(op: .observe, operationId: "same", outputId: id))
        #expect(same.ok && first.revisionId == same.revisionId)
        let changed = try save(1)
        let denied = try run(daemon, .init(op: .observe, operationId: "different", outputId: id))
        #expect(denied.code == "gap" && denied.message.contains("2 GiB"))
        #expect(denied.revisionId == first.revisionId && denied.outputs.first?.problem != nil)
        #expect((try? daemon.artifacts.read(ArtifactStore.sha256(changed))) == nil)
        #expect(try run(daemon, .init(op: .evidence, outputId: id, revisionId: first.revisionId)).data == data)
    }

    @Test func paginatedEventsAndEvidenceDamage() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = try router()
        try save(0)
        let first = try run(daemon, .init(op: .open, operationId: "open", path: image.path))
        let id = try #require(first.outputId)
        let revision = try #require(first.revisions.first)
        for index in 1...102 {
            let result = try run(daemon, .init(op: .mark, operationId: "m\(index)", outputId: id,
                                               revisionId: revision.id, note: "Note \(index)"))
            #expect(result.ok)
        }
        let page1 = try run(daemon, .init(op: .events, outputId: id, after: 0))
        let page2 = try run(daemon, .init(op: .events, outputId: id, after: page1.cursor))
        #expect(page1.cursor == 100 && page2.cursor == 103)
        #expect((page1.events + page2.events).map(\.sequence) == Array(1...103))
        #expect(try run(daemon, .init(op: .events, outputId: id, after: 104)).code == "conflict")
        let view = try run(daemon, .init(op: .get, outputId: id))
        #expect(view.cursor == 103 && view.issues.count == 100 && view.events.last?.note == "Note 102")
        let stored = try daemon.artifacts.url(for: revision.digest)
        try FileManager.default.removeItem(at: stored)
        let noImage = try run(daemon, .init(op: .evidence, outputId: id, revisionId: revision.id))
        #expect(noImage.code == "gap" && noImage.data == nil)
        #expect(try run(daemon, .init(op: .get, outputId: id)).revisionId == revision.id)
    }

    @Test func foregroundFollowsOnlyWhileViewedAndDoesNotOverrideExplicitClients() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = try router()
        try save(0)
        let engine = ReviewEngine(ledger: daemon.ledger, artifacts: daemon.artifacts)
        let first = try run(daemon, .init(op: .open, operationId: "view", path: image.path, foreground: true))
        let id = try #require(first.outputId)
        #expect(try engine.following().count == 1)
        try daemon.ledger.transaction { daemon.ledger.reviewActivity[id] = .now - .seconds(4) }
        #expect(try engine.following().isEmpty)
        _ = try run(daemon, .init(op: .status, outputId: id))
        #expect(try engine.following().count == 1)
        _ = try run(daemon, .init(op: .follow, operationId: "cli", outputId: id))
        _ = try run(daemon, .init(op: .open, operationId: "second", path: image.path, foreground: true))
        try daemon.ledger.transaction { daemon.ledger.reviewActivity[id] = nil }
        #expect(try engine.following().count == 1)
    }

    @Test func followingConvergesThenStopsAndCannotReadReplacedFolder() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = try router()
        let folder = root.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = folder.appendingPathComponent("screen.png")
        try save(0, to: file)
        let first = try run(daemon, .init(op: .open, operationId: "open", path: file.path))
        let id = try #require(first.outputId)
        let engine = ReviewEngine(ledger: daemon.ledger, artifacts: daemon.artifacts)
        let watcher = ReviewWatcher(engine: engine)
        defer { withExtendedLifetime(watcher) {} }
        let new = try save(1, to: file)
        let deadline = ContinuousClock.now + .seconds(4)
        while ContinuousClock.now < deadline {
            if engine.run(.init(op: .status, outputId: id)).revisionId != first.revisionId { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let followed = engine.run(.init(op: .get, outputId: id))
        #expect(followed.revisions.last?.digest == ArtifactStore.sha256(new))
        #expect(followed.revisions.count == 2 && followed.events.last?.op == .observe)
        #expect(engine.run(.init(op: .unfollow, operationId: "u", outputId: id)).ok)
        #expect(try engine.following().isEmpty)
        try save(0, to: file)
        let late = engine.run(.init(op: .observe, operationId: "late", outputId: id), automatic: true)
        #expect(!late.ok && engine.run(.init(op: .get, outputId: id)).revisions.count == 2)
        try FileManager.default.moveItem(at: folder, to: root.appendingPathComponent("moved"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try save(0.5, to: file)
        let replaced = engine.run(.init(op: .observe, operationId: "replaced", outputId: id))
        #expect(replaced.code == "denied")
        #expect(engine.run(.init(op: .get, outputId: id)).code == "denied")
        #expect(engine.run(.init(op: .revokeAccess, operationId: "revoke", outputId: id)).ok)
    }
}
#endif
