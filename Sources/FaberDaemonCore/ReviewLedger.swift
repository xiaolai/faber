#if !FABER_APP_STORE
import FaberProtocol
import Foundation
import SQLite3
#if FABER_RUST_CORE
import FaberRust
#endif

/// An event page is valid only if every durable cursor and decoded event
/// agrees with the contiguous range derived from this transaction's head.
private struct ReviewEventWindow {
    let first, cursor, count, page: Int

    init(head: Int, position: Int, history: Bool) throws {
        guard head >= 0, position >= 0 else { throw SQLiteLedger.Failure.corruptRecord }
        #if FABER_RUST_CORE
        let w = faber_review_window_v1(UInt64(head), UInt64(position), history ? 1 : 0)
        guard w.page != 0 else { throw ReviewFailure.conflict("Cursor is ahead of the review.") }
        first = Int(w.first)
        cursor = Int(w.cursor)
        count = Int(w.count)
        page = Int(w.page)
        #else
        guard history || position <= head else { throw ReviewFailure.conflict("Cursor is ahead of the review.") }
        page = 100
        let remaining = max(head - position, 0)
        count = min(page, remaining)
        cursor = history ? remaining : position + count
        first = count == 0 ? 0 : cursor - count + 1
        #endif
    }
}

extension SQLiteLedger {
    // Independent from design sessions, pins, snapshots and their migration history.
    // Older daemons can continue to serve those tables if a newer review schema exists.
    func migrateReviewSchemaLocked() throws {
        try query(ReviewStatement.createSchema.sql())
        guard try query(ReviewStatement.version.sql()).isEmpty else { return }
        let schema = try ReviewStatement.schema.sql()
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else { throw sqliteError }
    }

    func supportsReviewSchemaLocked() throws -> Bool {
        try query(ReviewStatement.version.sql()).first?[0] == "1"
    }

    /// Account once per digest in each authorized folder. Check before staging a
    /// new object and again in the transaction that makes it visible.
    func reviewBudget(profile: String, root: String, digest: String, bytes: Int, commit: Bool) throws -> Bool {
        let key = [profile, root, digest]
        guard try query(ReviewStatement.object.sql(), key).isEmpty
        else { return true }
        let used = try query(ReviewStatement.usage.sql(),
                             [profile, root])
        guard let raw = used.first?[0], let count = Int(raw) else { throw Failure.corruptRecord }
        guard bytes > 0, count >= 0 else { throw Failure.corruptRecord }
        #if FABER_RUST_CORE
        guard faber_review_fits_v1(UInt64(count), UInt64(bytes)) == 1 else { return false }
        #else
        guard count <= 2 * 1024 * 1024 * 1024 - bytes else { return false }
        #endif
        if commit {
            try query(ReviewStatement.charge.sql(), key + [String(bytes)])
        }
        return true
    }

    // All helpers below run inside the caller's transaction, including replay checks.
    private func reviewDecode<T: Decodable>(_ text: String?) throws -> T {
        guard let text else { throw Failure.corruptRecord }
        return try JSONDecoder().decode(T.self, from: Data(text.utf8))
    }

    private func reviewSource(_ row: [String?]) throws -> ReviewSource {
        guard let path = row[0], let rootID = row[1] else { throw Failure.corruptRecord }
        return ReviewSource(path: path, rootID: rootID, output: try reviewDecode(row[2]))
    }

    func reviewSource(id: String, profile: String) throws -> ReviewSource? {
        try query(ReviewStatement.output.sql(), [id, profile]).first.map(reviewSource)
    }

    func reviewSources(profile: String) throws -> [ReviewSource] {
        try query(ReviewStatement.outputs.sql(), [profile]).map(reviewSource)
    }

    func reviewSource(path: String, rootID: String, profile: String) throws -> ReviewSource? {
        try query(ReviewStatement.lookup.sql(), [path, rootID, profile]).first.map(reviewSource)
    }

    func insertReviewSource(_ source: ReviewSource, profile: String) throws {
        try query(ReviewStatement.createOutput.sql(), [source.output.id, profile, source.path, source.rootID, try Self.json(source.output)])
    }

    func updateReviewOutput(_ output: ReviewOutput, revoked: Bool = false) throws {
        try query(ReviewStatement.updateOutput.sql(),
                  [try Self.json(output), revoked ? "1" : "0", output.id])
    }

    func reviewRevision(_ id: String, output: String) throws -> ReviewRevision? {
        try query(ReviewStatement.revision.sql(),
                  [output, id]).first.map { try reviewDecode($0[0]) }
    }

    func insertReviewRevision(_ revision: ReviewRevision) throws {
        try query(ReviewStatement.appendRevision.sql(), [revision.outputId, String(revision.sequence), revision.id, try Self.json(revision)])
    }

    func reviewIssue(_ id: String, output: String) throws -> ReviewIssue? {
        try query(ReviewStatement.issue.sql(),
                  [output, id]).first.map { try reviewDecode($0[0]) }
    }

    func insertReviewIssue(_ issue: ReviewIssue, output: String) throws {
        try query(ReviewStatement.createIssue.sql(),
                  [output, issue.id, try Self.json(issue)])
    }

    func updateReviewIssue(_ issue: ReviewIssue, output: String) throws {
        try query(ReviewStatement.updateIssue.sql(),
                  [try Self.json(issue), output, issue.id])
    }

    func reviewCursor(_ output: String) throws -> Int {
        guard let raw = try query(ReviewStatement.cursor.sql(), [output])
            .first?[0], let cursor = Int(raw), cursor >= 0 else { throw Failure.corruptRecord }
        return cursor
    }

    func insertReviewEvent(_ event: ReviewEvent) throws {
        let rows = try query(ReviewStatement.appendEvent.sql(),
                             [event.outputId, String(event.sequence), try Self.json(event)])
        guard rows == [[String(event.sequence)]] else { throw Failure.corruptRecord }
    }

    private func decodeEvents(_ rows: [[String?]], output: String, window: ReviewEventWindow) throws -> [ReviewEvent] {
        guard rows.count == window.count else { throw Failure.corruptRecord }
        return try rows.enumerated().map { index, row in
            let event: ReviewEvent = try reviewDecode(row[1])
            let sequence = window.first + index
            guard row[0] == String(sequence), event.sequence == sequence, event.outputId == output
            else { throw Failure.corruptRecord }
            return event
        }
    }

    func reviewEvents(output: String, after: Int, receipt: inout ReviewReceipt) throws {
        let window = try ReviewEventWindow(head: receipt.cursor, position: after, history: false)
        let rows = try query(ReviewStatement.events.sql(), [output, String(after)])
        receipt.events = try decodeEvents(rows, output: output, window: window)
        receipt.cursor = window.cursor
    }

    func reviewHistory(output: String, receipt: inout ReviewReceipt, offset: Int = 0) throws {
        let window = try ReviewEventWindow(head: receipt.cursor, position: offset, history: true)
        let values = [output, String(offset)]
        let revisions = try query(ReviewStatement.revisionsPage.sql(), values)
        let issues = try query(ReviewStatement.issuesPage.sql(), values)
        let events = try query(ReviewStatement.eventsPage.sql(), values)
        receipt.revisions = try revisions.prefix(window.page).reversed().map { try reviewDecode($0[0]) }
        receipt.issues = try issues.prefix(window.page).reversed().map { try reviewDecode($0[0]) }
        receipt.events = try decodeEvents(Array(events.prefix(window.page).reversed()), output: output, window: window)
        let largest = max(revisions.count, issues.count, events.count)
        #if FABER_RUST_CORE
        let stride = Int(faber_review_page_v1(UInt64(largest)))
        #else
        let stride = largest > 100 ? 100 : 0
        #endif
        guard offset >= 0, offset <= Int.max - stride else { throw Failure.corruptRecord }
        receipt.nextOffset = stride == 0 ? nil : offset + stride
    }

    func reviewReplay(profile: String, operation: String) throws -> (String, String, ReviewReceipt)? {
        guard let row = try query(ReviewStatement.replay.sql(), [profile, operation]).first else { return nil }
        guard let id = row[0], let digest = row[1] else { throw Failure.corruptRecord }
        let receipt: ReviewReceipt = try reviewDecode(row[2])
        let event: ReviewEvent = try reviewDecode(row[3])
        guard receipt.outputId == id, event.outputId == id, event.sequence == receipt.cursor,
              receipt.events == [event] else { throw Failure.corruptRecord }
        return (id, digest, receipt)
    }

    func insertReviewOperation(profile: String, operation: String, digest: String,
                               output: String, receipt: ReviewReceipt) throws {
        guard receipt.outputId == output, receipt.events.count == 1, let event = receipt.events.first,
              event.outputId == output, event.sequence == receipt.cursor else { throw Failure.corruptRecord }
        let rows = try query(ReviewStatement.record.sql(),
                             [profile, operation, digest, output, try Self.json(receipt), try Self.json(event)])
        guard rows == [[operation]] else { throw Failure.corruptRecord }
    }
}
#endif
