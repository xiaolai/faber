#if !FABER_APP_STORE
import Foundation
import Testing
import FaberRust
@testable import FaberDaemonCore

@Suite("Review storage transaction port")
struct ReviewTransactionTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var database: URL { root.appendingPathComponent("review.db") }

    @Test func ledgerStatementSignatures() throws {
        for statement in LedgerStatement.allCases {
            let counts = (0...32).filter { faber_sql_statement_v1(statement.rawValue, $0) != nil }
            switch statement {
            case .resolvePin, .foregroundReservation:
                #expect(counts == [2, 3])
            default:
                #expect(counts.count == 1, "Missing or ambiguous signature for \(statement.rawValue)")
            }
        }
        #expect(faber_sql_statement_v1("unknown", 0) == nil)
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = try SQLiteLedger(url: database)
        #expect(throws: SQLiteLedger.Failure.self) { try ledger.query(.resolvePin, ["incomplete"]) }
    }

    @Test func rollbackAfterFailedCommitAndRestart() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = try SQLiteLedger(url: database)
        try ledger.query("PRAGMA defer_foreign_keys=ON")
        var bodyCompleted = false
        #expect(throws: SQLiteLedger.Failure.self) {
            try ledger.reviewTransaction {
                ledger.reviewActivity["pending"] = .now
                try ledger.query("INSERT INTO review_objects VALUES('dev','root','blob',1)")
                try ledger.query("INSERT INTO review_events VALUES('missing',1,'{}')")
                try ledger.query("INSERT INTO review_ops VALUES('dev','op','digest','missing','{}')")
                bodyCompleted = true
            }
        }
        #expect(bodyCompleted)
        #expect(ledger.reviewActivity.isEmpty)
        let empty: String? = try ledger.reviewTransaction { nil }
        #expect(empty == nil)
        let reopened = try SQLiteLedger(url: database)
        for table in ["review_objects", "review_events", "review_ops"] {
            #expect(try reopened.query("SELECT COUNT(*) FROM " + table) == [["0"]])
        }
    }

    @Test func failedBeginLeavesCallerTransactionIntact() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = try SQLiteLedger(url: database)
        try ledger.query("BEGIN IMMEDIATE")
        #expect(throws: SQLiteLedger.Failure.self) {
            try ledger.reviewTransaction { Issue.record("Body must not run") }
        }
        try ledger.query("COMMIT")
    }

    @Test func capacityIsScopedAndDuplicateDigestsAreFree() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = try SQLiteLedger(url: database)
        func reserve(_ key: String, _ amount: Int, profile: String = "dev") throws -> Bool {
            try ledger.reviewTransaction {
                try ledger.reviewBudget(profile: profile, root: "root", digest: key, bytes: amount, commit: true)
            }
        }
        #expect(try reserve("one", 1 << 31))
        #expect(try reserve("one", 1 << 31))
        #expect(try !reserve("two", 1))
        #expect(try !reserve("two", Int.max))
        #expect(try reserve("two", 1, profile: "stable"))
    }
}
#endif
